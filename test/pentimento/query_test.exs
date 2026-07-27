defmodule Pentimento.QueryTest do
  use ExUnit.Case, async: true

  alias Pentimento.Period
  alias Pentimento.Query

  defmodule Item do
    use Pentimento.Schema

    temporal_schema "items" do
      field(:name, :string)
      timestamps(type: :utc_datetime_usec)
    end
  end

  defmodule Composite do
    use Pentimento.Schema

    @primary_key false

    temporal_schema "composites" do
      field(:account_id, :integer, primary_key: true)
      field(:code, :string, primary_key: true)
    end
  end

  defmodule FakeRepo do
    @from ~U[2025-03-14 16:00:00.000000Z]
    @changed ~U[2025-03-15 16:00:00.000000Z]

    def all(_query) do
      [
        %Item{
          id: 7,
          name: "before",
          sys_period: %Period{from: @from, to: @changed}
        },
        %Item{
          id: 7,
          name: "after",
          sys_period: %Period{from: @changed, to: nil}
        }
      ]
    end
  end

  test "versions uses the unfiltered view and orders by the period lower bound" do
    query = Query.versions(Item, 7)
    assert query.from.source == {"items_all", Item.History}
    assert length(query.wheres) == 1
    assert length(query.order_bys) == 1
  end

  test "history uses the generated history schema" do
    query = Query.history(Item, 7)
    assert query.from.source == {"items_history", Item.History}
  end

  test "at leaves duplicate detection to Repo.one" do
    query = Query.at(Item, 7, ~U[2025-03-14 16:00:00Z])
    assert query.from.source == {"items_all", Item.History}
    assert query.limit == nil
  end

  test "changed uses the unfiltered view, boundary semantics, and boundary order" do
    query =
      Query.changed(
        Item,
        ~U[2025-03-14 16:00:00Z],
        ~U[2025-03-15 16:00:00Z]
      )

    assert query.from.source == {"items_all", Item.History}
    assert length(query.wheres) == 1
    assert length(query.order_bys) == 1
  end

  test "changed rejects an empty or reversed window" do
    instant = ~U[2025-03-14 16:00:00Z]

    assert_raise ArgumentError, ~r/from before to/, fn ->
      Query.changed(Item, instant, instant)
    end
  end

  test "diff reports changed fields at the later version boundary" do
    assert Query.diff(FakeRepo, Item, 7) == [
             %{
               at: ~U[2025-03-15 16:00:00.000000Z],
               changes: %{name: %{from: "before", to: "after"}}
             }
           ]
  end

  test "explicit helpers reject composite primary keys" do
    assert_raise ArgumentError, ~r/2 primary-key fields/, fn ->
      Query.versions(Composite, {1, "x"})
    end
  end
end
