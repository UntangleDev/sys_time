defmodule Pentimento.IntegrationTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL
  alias Pentimento.Period
  alias Pentimento.Query
  alias Pentimento.TestRepo, as: Repo
  alias Pentimento.TestSchemas.Holding
  alias Pentimento.TestSchemas.Note
  alias Pentimento.TestSchemas.Shareholder

  setup do
    on_exit(fn ->
      SQL.query!(
        Repo,
        """
        TRUNCATE notes, holdings, shareholders,
                 holdings_history, shareholders_history
        RESTART IDENTITY CASCADE
        """,
        []
      )
    end)

    :ok
  end

  test "an unchanged live row has no history and an open period" do
    shareholder = insert_shareholder!("Ada")

    assert %Period{to: nil} = shareholder.sys_period
    assert Repo.aggregate(Shareholder.History, :count) == 0
  end

  test "an update archives the outgoing version" do
    shareholder = insert_shareholder!("Ada")
    Process.sleep(10)
    current = shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()

    assert %Period{to: nil} = current.sys_period

    assert [%Shareholder.History{name: "Ada", sys_period: %Period{to: archived_at}}] =
             Repo.all(Shareholder.History)

    assert archived_at == current.sys_period.from
  end

  test "two updates in one transaction create one history row" do
    shareholder = insert_shareholder!("Ada")
    Process.sleep(10)

    {:ok, final} =
      Repo.transaction(fn ->
        shareholder
        |> Ecto.Changeset.change(name: "intermediate")
        |> Repo.update!()
        |> Ecto.Changeset.change(name: "final")
        |> Repo.update!()
      end)

    assert final.name == "final"
    assert [%Shareholder.History{name: "Ada"}] = Repo.all(Shareholder.History)
  end

  test "rows written by one transaction become visible at one boundary" do
    {:ok, {shareholder, holding}} =
      Repo.transaction(fn ->
        shareholder = insert_shareholder!("Ada")
        Process.sleep(30)
        {shareholder, insert_holding!(shareholder, 10)}
      end)

    assert shareholder.sys_period.from == holding.sys_period.from
    just_before = DateTime.add(shareholder.sys_period.from, -1, :microsecond)

    assert {:ok, {nil, []}} =
             Repo.travel(just_before, fn ->
               {
                 Repo.get(Shareholder, shareholder.id),
                 Repo.all(
                   from(row in Holding,
                     where: row.shareholder_id == ^shareholder.id
                   )
                 )
               }
             end)

    assert {:ok, {%Shareholder{}, [%Holding{}]}} =
             Repo.travel(shareholder.sys_period.from, fn ->
               {
                 Repo.get(Shareholder, shareholder.id),
                 Repo.all(
                   from(row in Holding,
                     where: row.shareholder_id == ^shareholder.id
                   )
                 )
               }
             end)
  end

  test "an older transaction archives a version committed by a newer transaction" do
    shareholder = insert_shareholder!("Ada")
    parent = self()

    older_transaction =
      Task.async(fn ->
        Repo.transaction(fn ->
          SQL.query!(Repo, "SELECT pg_current_xact_id(), transaction_timestamp()", [])
          send(parent, :older_transaction_started)

          receive do
            :continue -> :ok
          end

          shareholder.id
          |> then(&Repo.get!(Shareholder, &1))
          |> Ecto.Changeset.change(name: "Linus")
          |> Repo.update!()
        end)
      end)

    assert_receive :older_transaction_started

    shareholder
    |> Ecto.Changeset.change(name: "Grace")
    |> Repo.update!()

    send(older_transaction.pid, :continue)
    assert {:ok, %Shareholder{name: "Linus"}} = Task.await(older_transaction)

    assert [%Shareholder.History{name: "Ada"}, %Shareholder.History{name: "Grace"}] =
             Repo.all(
               from(row in Shareholder.History,
                 order_by: fragment("lower(?)", row.sys_period)
               )
             )
  end

  test "savepoint writes still collapse under their top-level transaction" do
    shareholder = insert_shareholder!("Ada")

    {:ok, final} =
      Repo.transaction(fn ->
        SQL.query!(Repo, "SAVEPOINT pentimento_inner", [])

        intermediate =
          shareholder
          |> Ecto.Changeset.change(name: "intermediate")
          |> Repo.update!()

        SQL.query!(Repo, "RELEASE SAVEPOINT pentimento_inner", [])

        intermediate
        |> Ecto.Changeset.change(name: "final")
        |> Repo.update!()
      end)

    assert final.name == "final"
    assert [%Shareholder.History{name: "Ada"}] = Repo.all(Shareholder.History)
  end

  test "the base trigger owns system periods and primary-key identity" do
    supplied_period = %Period{from: ~U[2000-01-01 00:00:00Z], to: nil}
    shareholder = Repo.insert!(%Shareholder{name: "Ada", sys_period: supplied_period})

    refute shareholder.sys_period.from == supplied_period.from

    assert {:ok, nil} =
             Repo.travel(~U[2001-01-01 00:00:00Z], fn ->
               Repo.get(Shareholder, shareholder.id)
             end)

    assert_raise Postgrex.Error, ~r/primary key .* may not be changed/, fn ->
      SQL.query!(Repo, "UPDATE shareholders SET id = id + 100 WHERE id = $1", [shareholder.id])
    end
  end

  test "history rejects updates and deletes" do
    shareholder = insert_shareholder!("Ada")
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()
    [history] = Repo.all(Shareholder.History)

    assert_raise Postgrex.Error, ~r/append-only/, fn ->
      Shareholder.History
      |> where([row], row.id == ^history.id)
      |> Repo.update_all(set: [name: "changed"])
    end

    assert_raise Postgrex.Error, ~r/append-only/, fn ->
      Shareholder.History
      |> where([row], row.id == ^history.id)
      |> Repo.delete_all()
    end
  end

  test "history inserts preserve an already closed period" do
    shareholder = insert_shareholder!("Ada")
    from = ~U[2020-01-01 00:00:00.000000Z]
    to = ~U[2020-06-01 00:00:00.000000Z]

    SQL.query!(
      Repo,
      """
      INSERT INTO shareholders_history (
        id, name, inserted_at, updated_at, sys_period, sys_transaction_id
      )
      SELECT id, 'backfill', inserted_at, updated_at,
             tstzrange($2::timestamptz, $3::timestamptz, '[)'),
             pg_current_xact_id()
        FROM shareholders
       WHERE id = $1
      """,
      [shareholder.id, from, to]
    )

    assert %{rows: [[^from, ^to]]} =
             SQL.query!(
               Repo,
               """
               SELECT lower(sys_period), upper(sys_period)
                 FROM shareholders_history
                WHERE id = $1
               """,
               [shareholder.id]
             )
  end

  test "travel resolves an updated row at an earlier instant" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()

    assert {:ok, "Ada"} =
             Repo.travel(instant, fn ->
               Repo.get!(Shareholder, shareholder.id).name
             end)
  end

  test "deleted rows remain visible in the past" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    Process.sleep(10)
    Repo.delete!(shareholder)

    assert Repo.get(Shareholder, shareholder.id) == nil

    assert {:ok, %Shareholder{name: "Ada"}} =
             Repo.travel(instant, fn -> Repo.get(Shareholder, shareholder.id) end)
  end

  test "rows created after an instant are invisible there" do
    instant = database_now()
    Process.sleep(10)
    insert_shareholder!("Ada")

    assert {:ok, []} = Repo.travel(instant, fn -> Repo.all(Shareholder) end)
  end

  test "both sides of a join travel to the same instant" do
    shareholder = insert_shareholder!("Ada")
    holding = insert_holding!(shareholder, 10)
    instant = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()
    Process.sleep(10)
    holding |> Ecto.Changeset.change(quantity: 25) |> Repo.update!()

    assert {:ok, [{"Ada", %Decimal{} = total}]} =
             Repo.travel(instant, fn ->
               Repo.all(
                 from(s in Shareholder,
                   join: h in Holding,
                   on: h.shareholder_id == s.id,
                   where: s.id == ^shareholder.id,
                   group_by: [s.id, s.name],
                   select: {s.name, sum(h.quantity)}
                 )
               )
             end)

    assert Decimal.equal?(total, 10)
  end

  test "association joins fail instead of mixing current and historical sources" do
    shareholder = insert_shareholder!("Ada")
    insert_holding!(shareholder, 10)
    instant = database_now()

    assert_raise ArgumentError, ~r/join .*Holding.* explicitly/, fn ->
      Repo.travel(instant, fn ->
        Repo.all(
          from(s in Shareholder,
            join: h in assoc(s, :holdings),
            select: {s.name, h.quantity}
          )
        )
      end)
    end
  end

  test "plain association joins work through schema-preserving subqueries" do
    shareholder = insert_shareholder!("Ada")
    Repo.insert!(%Note{shareholder_id: shareholder.id, body: "current note"})
    instant = database_now()
    parents = from(row in Shareholder)

    assert {:ok, [{"Ada", "current note"}]} =
             Repo.travel(instant, fn ->
               Repo.all(
                 from(s in subquery(parents),
                   join: note in assoc(s, :notes),
                   select: {s.name, note.body}
                 )
               )
             end)
  end

  test "expression subqueries, CTEs, and combinations travel" do
    shareholder = insert_shareholder!("Ada")
    holding = insert_holding!(shareholder, 10)
    instant = database_now()
    Process.sleep(10)
    holding |> Ecto.Changeset.change(quantity: 25) |> Repo.update!()

    current_quantity =
      from(h in Holding,
        where:
          h.shareholder_id == parent_as(:shareholder).id and
            h.quantity > 20,
        select: 1
      )

    expression_query =
      from(s in Shareholder,
        as: :shareholder,
        where: s.id == ^shareholder.id and exists(subquery(current_quantity)),
        select: s.name
      )

    past_holdings =
      from(h in Holding,
        where: h.quantity == 10,
        select: %{shareholder_id: h.shareholder_id}
      )

    cte_query =
      from(h in "past_holdings",
        join: s in Shareholder,
        on: s.id == h.shareholder_id,
        select: s.name
      )
      |> with_cte("past_holdings", as: ^past_holdings)

    empty_branch = from(h in Holding, where: false, select: h.id)
    past_branch = from(h in Holding, where: h.quantity == 10, select: h.id)
    combination_query = union_all(empty_branch, ^past_branch)

    assert {:ok, {[], ["Ada"], [holding_id]}} =
             Repo.travel(instant, fn ->
               {
                 Repo.all(expression_query),
                 Repo.all(cte_query),
                 Repo.all(combination_query)
               }
             end)

    assert holding_id == holding.id
  end

  test "preloads travel" do
    shareholder = insert_shareholder!("Ada")
    holding = insert_holding!(shareholder, 10)
    instant = database_now()
    Process.sleep(10)
    holding |> Ecto.Changeset.change(quantity: 25) |> Repo.update!()

    assert {:ok, [%Shareholder{holdings: [%Holding{quantity: 10}]}]} =
             Repo.travel(instant, fn ->
               Shareholder
               |> where([s], s.id == ^shareholder.id)
               |> Repo.one!()
               |> Repo.preload(:holdings)
               |> List.wrap()
             end)
  end

  test "aggregates travel" do
    shareholder = insert_shareholder!("Ada")
    holding = insert_holding!(shareholder, 10)
    instant = database_now()
    Process.sleep(10)
    holding |> Ecto.Changeset.change(quantity: 25) |> Repo.update!()

    assert {:ok, %Decimal{} = total} =
             Repo.travel(instant, fn ->
               Repo.aggregate(Holding, :sum, :quantity)
             end)

    assert Decimal.equal?(total, 10)
  end

  test "nested travel raises and process state is unwound" do
    instant = database_now()

    assert_raise ArgumentError, ~r/nested/, fn ->
      Repo.travel(instant, fn ->
        Repo.travel(instant, fn -> :unreachable end)
      end)
    end

    refute Pentimento.travelling?()
  end

  test "travel rejects an ordinary surrounding transaction before changing it" do
    instant = database_now()

    assert {:ok, %Shareholder{name: "still writable"}} =
             Repo.transaction(fn ->
               assert_raise ArgumentError, ~r/must own its transaction/, fn ->
                 Repo.travel(instant, fn -> :unreachable end)
               end

               insert_shareholder!("still writable")
             end)
  end

  test "queries outside travel remain current" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()

    assert {:ok, "Ada"} =
             Repo.travel(instant, fn -> Repo.get!(Shareholder, shareholder.id).name end)

    assert Repo.get!(Shareholder, shareholder.id).name == "Grace"
  end

  test "versions and diff work without travel" do
    shareholder = insert_shareholder!("Ada")
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()

    assert [
             %Shareholder.History{name: "Ada"},
             %Shareholder.History{name: "Grace"}
           ] =
             Repo.all(Query.versions(Shareholder, shareholder.id))

    assert [%{changes: %{name: %{from: "Ada", to: "Grace"}}}] =
             Query.diff(Repo, Shareholder, shareholder.id)
  end

  test "changed returns only versions with a boundary in the half-open window" do
    shareholder = insert_shareholder!("Ada")
    insert_shareholder!("Untouched")
    from = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()
    Process.sleep(10)
    insert_shareholder!("Bob")
    to = database_now()
    Process.sleep(10)
    insert_shareholder!("Outside")

    assert [
             %Shareholder.History{name: "Ada"},
             %Shareholder.History{name: "Grace"},
             %Shareholder.History{name: "Bob"}
           ] = Repo.all(Query.changed(Shareholder, from, to))
  end

  test "changed includes a version closed by deletion in the window" do
    shareholder = insert_shareholder!("Ada")
    from = database_now()
    Process.sleep(10)
    Repo.delete!(shareholder)
    to = database_now()

    assert [%Shareholder.History{name: "Ada"}] =
             Repo.all(Query.changed(Shareholder, from, to))
  end

  test "diff compares two snapshots without reporting intermediate versions" do
    shareholder = insert_shareholder!("Ada")
    from = database_now()
    Process.sleep(10)

    shareholder =
      shareholder
      |> Ecto.Changeset.change(name: "intermediate")
      |> Repo.update!()

    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()
    to = database_now()

    assert %{name: %{from: "Ada", to: "Grace"}} =
             Query.diff(Repo, Shareholder, shareholder.id, from, to)
  end

  test "snapshot diff raises when the entity is absent at either instant" do
    from = database_now()
    Process.sleep(10)
    shareholder = insert_shareholder!("Ada")
    to = database_now()

    assert_raise ArgumentError, ~r/does not exist at/, fn ->
      Query.diff(Repo, Shareholder, shareholder.id, from, to)
    end
  end

  test "at returns the version in effect without travel" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()

    assert %Shareholder.History{name: "Ada"} =
             Repo.one!(Query.at(Shareholder, shareholder.id, instant))
  end

  test "at exposes overlapping versions as a cardinality violation" do
    shareholder = insert_shareholder!("Ada")
    from = shareholder.sys_period.from
    to = DateTime.add(from, 1, :second)
    instant = DateTime.add(from, 1, :microsecond)

    SQL.query!(
      Repo,
      """
      INSERT INTO shareholders_history (
        id, name, inserted_at, updated_at, sys_period, sys_transaction_id
      )
      SELECT id, 'overlap', inserted_at, updated_at,
             tstzrange($2::timestamptz, $3::timestamptz, '[)'),
             pg_current_xact_id()
        FROM shareholders
       WHERE id = $1
      """,
      [shareholder.id, from, to]
    )

    assert_raise Ecto.MultipleResultsError, fn ->
      Repo.one(Query.at(Shareholder, shareholder.id, instant))
    end
  end

  test "travel rewrites source subqueries but leaves explicit all-version views alone" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    Process.sleep(10)
    shareholder |> Ecto.Changeset.change(name: "Grace") |> Repo.update!()
    inner = from(row in Shareholder, where: row.id == ^shareholder.id)

    assert {:ok, {"Ada", 2}} =
             Repo.travel(instant, fn ->
               old_name = Repo.one!(from(row in subquery(inner), select: row.name))
               version_count = Repo.aggregate(Query.versions(Shareholder, shareholder.id), :count)
               {old_name, version_count}
             end)
  end

  test "travel bang returns the value and emits a telemetry span" do
    shareholder = insert_shareholder!("Ada")
    instant = database_now()
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        [
          [:pentimento, :travel, :start],
          [:pentimento, :travel, :stop]
        ],
        fn event, measurements, metadata, pid ->
          send(pid, {:travel_telemetry, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert "Ada" ==
             Repo.travel!(instant, fn ->
               Repo.get!(Shareholder, shareholder.id).name
             end)

    assert_receive {:travel_telemetry, [:pentimento, :travel, :start],
                    %{monotonic_time: monotonic_time, system_time: system_time},
                    %{repo: Repo, instant: ^instant}}

    assert is_integer(monotonic_time)
    assert is_integer(system_time)

    assert_receive {:travel_telemetry, [:pentimento, :travel, :stop], %{duration: duration},
                    %{repo: Repo, instant: ^instant, outcome: :ok}}

    assert is_integer(duration)

    error =
      assert_raise Pentimento.RollbackError, ~r/rolled back: :cancelled/, fn ->
        Repo.travel!(instant, fn -> Repo.rollback(:cancelled) end)
      end

    assert error.reason == :cancelled

    assert_receive {:travel_telemetry, [:pentimento, :travel, :start], _, _}

    assert_receive {:travel_telemetry, [:pentimento, :travel, :stop], _, %{outcome: :error}}
  end

  defp insert_shareholder!(name) do
    %Shareholder{name: name}
    |> Ecto.Changeset.change()
    |> Repo.insert!()
  end

  defp insert_holding!(shareholder, quantity) do
    %Holding{shareholder_id: shareholder.id, quantity: quantity}
    |> Ecto.Changeset.change()
    |> Repo.insert!()
  end

  defp database_now do
    %{rows: [[now]]} = SQL.query!(Repo, "SELECT clock_timestamp()", [])
    now
  end
end
