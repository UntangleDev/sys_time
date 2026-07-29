defmodule SysTime.Test do
  @moduledoc "Generates database drift tests for a temporal schema."

  alias Ecto.Adapters.SQL

  @doc """
  Generates ExUnit tests for a temporal schema's database installation.

      defmodule MyApp.SysTimeDriftTest do
        use ExUnit.Case, async: false
        import SysTime.Test

        drift_tests MyApp.Shareholder, MyApp.Repo
      end

  The generated tests verify positional column identity, history-schema fields,
  the primary-key overlap constraint, and all three `ENABLE ALWAYS` triggers.
  """
  defmacro drift_tests(schema, repo) do
    schema = Macro.expand(schema, __CALLER__)
    repo = Macro.expand(repo, __CALLER__)

    quote do
      test "#{inspect(unquote(schema))} base and history columns match positionally" do
        schema = unquote(schema)
        repo = unquote(repo)
        metadata = schema.__sys_time__()

        assert SysTime.Test.columns(repo, schema.__schema__(:prefix), metadata.source) ==
                 SysTime.Test.columns(repo, schema.__schema__(:prefix), metadata.history)
      end

      test "#{inspect(unquote(schema))} history schema contains every persisted field" do
        schema = unquote(schema)
        history_fields = schema.__sys_time__().history_schema.__schema__(:fields)
        assert schema.__schema__(:fields) -- history_fields == []
      end

      test "#{inspect(unquote(schema))} has temporal constraints and triggers" do
        schema = unquote(schema)
        repo = unquote(repo)
        metadata = schema.__sys_time__()

        if Enum.any?(schema.__schema__(:primary_key)) do
          assert SysTime.Test.exclusion_constraint?(
                   repo,
                   schema.__schema__(:prefix),
                   metadata.history
                 )
        end

        assert SysTime.Test.triggers(
                 repo,
                 schema.__schema__(:prefix),
                 metadata.source,
                 metadata.history
               ) == [
                 {"sys_time_archive", "A"},
                 {"sys_time_close_period", "A"},
                 {"sys_time_history_append_only", "A"}
               ]
      end
    end
  end

  @doc false
  def columns(repo, prefix, table) do
    source = qualified(prefix, table)

    %{rows: rows} =
      SQL.query!(
        repo,
        """
        SELECT attribute.attname, format_type(attribute.atttypid, attribute.atttypmod)
          FROM pg_attribute AS attribute
         WHERE attribute.attrelid = $1::text::regclass
           AND attribute.attnum > 0
           AND NOT attribute.attisdropped
         ORDER BY attribute.attnum
        """,
        [source]
      )

    rows
  end

  @doc false
  def triggers(repo, prefix, source, history) do
    sources = [qualified(prefix, source), qualified(prefix, history)]

    names = [
      "sys_time_archive",
      "sys_time_close_period",
      "sys_time_history_append_only"
    ]

    %{rows: rows} =
      SQL.query!(
        repo,
        """
        SELECT trigger.tgname, trigger.tgenabled::text
          FROM pg_trigger AS trigger
         WHERE trigger.tgrelid IN (
                 SELECT source::regclass
                   FROM unnest($1::text[]) AS source
               )
           AND NOT trigger.tgisinternal
           AND trigger.tgname = ANY($2::text[])
         ORDER BY trigger.tgname
        """,
        [sources, names]
      )

    Enum.map(rows, &List.to_tuple/1)
  end

  @doc false
  def exclusion_constraint?(repo, prefix, history) do
    sql = """
    SELECT EXISTS (
      SELECT 1 FROM pg_constraint
       WHERE conrelid = $1::text::regclass
         AND conname = $2
         AND contype = 'x'
    )
    """

    %{rows: [[exists?]]} =
      SQL.query!(repo, sql, [qualified(prefix, history), history <> "_sys_period_excl"])

    exists?
  end

  defp qualified(nil, table), do: table
  defp qualified(prefix, table), do: "#{prefix}.#{table}"
end
