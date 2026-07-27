defmodule Pentimento.SyncTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL
  alias Pentimento.Migration
  alias Pentimento.TestRepo, as: Repo

  setup do
    SQL.query!(
      Repo,
      "CREATE TABLE drift_items (id bigserial PRIMARY KEY, name text NOT NULL)",
      []
    )

    execute!(:install)

    on_exit(fn ->
      SQL.query!(Repo, "DROP TABLE IF EXISTS drift_items CASCADE", [])
      SQL.query!(Repo, "DROP TABLE IF EXISTS drift_items_history CASCADE", [])
    end)

    :ok
  end

  test "sync adds a trailing base column to history and rebuilds the views" do
    SQL.query!(Repo, "GRANT SELECT ON drift_items_v TO PUBLIC", [])
    SQL.query!(Repo, "CREATE VIEW drift_item_names AS SELECT id, name FROM drift_items_v", [])

    assert %{rows: [[view_oid, view_acl]]} =
             SQL.query!(
               Repo,
               "SELECT oid, relacl::text FROM pg_class WHERE relname = 'drift_items_v'",
               []
             )

    SQL.query!(Repo, "ALTER TABLE drift_items ADD COLUMN note text", [])

    refute columns("drift_items") == columns("drift_items_history")

    execute!(:sync)

    assert columns("drift_items") == columns("drift_items_history")

    assert %{rows: [["drift_items_v"], ["drift_items_all"]]} =
             SQL.query!(
               Repo,
               """
               SELECT relname
                 FROM pg_class
                WHERE relname IN ('drift_items_v', 'drift_items_all')
                ORDER BY relname DESC
               """,
               []
             )

    assert %{rows: [[^view_oid, ^view_acl]]} =
             SQL.query!(
               Repo,
               "SELECT oid, relacl::text FROM pg_class WHERE relname = 'drift_items_v'",
               []
             )

    assert %{rows: [["drift_item_names"]]} =
             SQL.query!(Repo, "SELECT to_regclass('drift_item_names')::text", [])
  end

  test "sync raises instead of repairing divergent ordinal positions" do
    SQL.query!(Repo, "DROP VIEW drift_items_all", [])
    SQL.query!(Repo, "DROP VIEW drift_items_v", [])
    SQL.query!(Repo, "ALTER TABLE drift_items_history DROP COLUMN name", [])
    SQL.query!(Repo, "ALTER TABLE drift_items_history ADD COLUMN name text", [])

    SQL.query!(
      Repo,
      """
      CREATE VIEW drift_items_v AS
        SELECT id, name, sys_period FROM drift_items
         WHERE sys_period @> pentimento.as_of()
        UNION ALL
        SELECT id, name, sys_period FROM drift_items_history
         WHERE sys_period @> pentimento.as_of()
      """,
      []
    )

    SQL.query!(
      Repo,
      """
      CREATE VIEW drift_items_all AS
        SELECT id, name, sys_period FROM drift_items
        UNION ALL
        SELECT id, name, sys_period FROM drift_items_history
      """,
      []
    )

    assert_raise Postgrex.Error, ~r/column drift at position 2/, fn ->
      execute!(:sync)
    end

    assert %{rows: [["drift_items_v"], ["drift_items_all"]]} =
             SQL.query!(
               Repo,
               """
               SELECT relname
                 FROM pg_class
                WHERE relname IN ('drift_items_v', 'drift_items_all')
                ORDER BY relname DESC
               """,
               []
             )
  end

  test "sync refuses to discard trailing history data" do
    SQL.query!(Repo, "ALTER TABLE drift_items_history ADD COLUMN obsolete text", [])

    assert_raise Postgrex.Error, ~r/remove them explicitly/, fn ->
      execute!(:sync)
    end

    assert %{rows: [["drift_items_v"], ["drift_items_all"]]} =
             SQL.query!(
               Repo,
               """
               SELECT relname
                 FROM pg_class
                WHERE relname IN ('drift_items_v', 'drift_items_all')
                ORDER BY relname DESC
               """,
               []
             )
  end

  defp execute!(action) do
    for statement <- Migration.__statements__(action, :drift_items) do
      SQL.query!(Repo, statement, [])
    end
  end

  defp columns(table) do
    Pentimento.Test.columns(Repo, nil, table)
  end
end

defmodule Pentimento.MigrationExecutionTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL
  alias Pentimento.Migration
  alias Pentimento.TestRepo, as: Repo

  defmodule InstallMigration do
    use Ecto.Migration

    def change do
      execute(
        "CREATE TABLE migration_items (id bigserial PRIMARY KEY, name text NOT NULL)",
        "DROP TABLE migration_items"
      )

      Pentimento.Migration.install(:migration_items)
    end
  end

  test "migration helpers execute and reverse through Ecto.Migrator" do
    version = 20_260_727_000_001

    assert :ok = Ecto.Migrator.up(Repo, version, InstallMigration, log: false)

    assert %{rows: [["migration_items_history"]]} =
             SQL.query!(Repo, "SELECT to_regclass('migration_items_history')::text", [])

    assert %{rows: defaults} =
             SQL.query!(
               Repo,
               """
               SELECT column_name, column_default
                 FROM information_schema.columns
                WHERE table_schema = current_schema()
                  AND table_name = 'migration_items_history'
                ORDER BY ordinal_position
               """,
               []
             )

    assert Enum.all?(defaults, fn [_column, default] -> is_nil(default) end)

    SQL.query!(
      Repo,
      "ALTER TABLE migration_items DISABLE TRIGGER pentimento_archive",
      []
    )

    try do
      SQL.query!(
        Repo,
        """
        INSERT INTO migration_items (
          id, name, sys_period, sys_transaction_id
        )
        VALUES (
          42,
          'restored',
          tstzrange(
            TIMESTAMPTZ '2020-01-01 00:00:00Z',
            NULL,
            '[)'
          ),
          '1'::xid8
        )
        """,
        []
      )

      SQL.query!(
        Repo,
        """
        UPDATE migration_items
           SET sys_transaction_id = pg_current_xact_id()
         WHERE id = 42
        """,
        []
      )
    after
      SQL.query!(
        Repo,
        """
        ALTER TABLE migration_items
          ENABLE ALWAYS TRIGGER pentimento_archive
        """,
        []
      )
    end

    assert %{rows: [[~U[2020-01-01 00:00:00.000000Z], false]]} =
             SQL.query!(
               Repo,
               """
               SELECT lower(sys_period), sys_transaction_id = '1'::xid8
                 FROM migration_items
                WHERE id = 42
               """,
               []
             )

    assert %{rows: [["A"]]} =
             SQL.query!(
               Repo,
               """
               SELECT tgenabled::text
                 FROM pg_trigger
                WHERE tgrelid = 'migration_items'::regclass
                  AND tgname = 'pentimento_archive'
               """,
               []
             )

    assert :ok = Ecto.Migrator.down(Repo, version, InstallMigration, log: false)

    assert %{rows: [[nil]]} =
             SQL.query!(Repo, "SELECT to_regclass('migration_items_history')::text", [])
  end

  test "composite keys define overlap identity and remain immutable" do
    SQL.query!(
      Repo,
      """
      CREATE TABLE composite_items (
        account_id integer NOT NULL,
        code text NOT NULL,
        name text NOT NULL,
        PRIMARY KEY (account_id, code)
      )
      """,
      []
    )

    for statement <- Migration.__statements__(:install, :composite_items) do
      SQL.query!(Repo, statement, [])
    end

    on_exit(fn ->
      SQL.query!(Repo, "DROP TABLE IF EXISTS composite_items CASCADE", [])
      SQL.query!(Repo, "DROP TABLE IF EXISTS composite_items_history CASCADE", [])
    end)

    SQL.query!(
      Repo,
      "INSERT INTO composite_items(account_id, code, name) VALUES (1, 'a', 'before')",
      []
    )

    assert_raise Postgrex.Error, ~r/primary key .*code may not be changed/, fn ->
      SQL.query!(Repo, "UPDATE composite_items SET code = 'b'", [])
    end

    SQL.query!(Repo, "UPDATE composite_items SET name = 'after'", [])

    assert %{rows: [["before"]]} =
             SQL.query!(Repo, "SELECT name FROM composite_items_history", [])

    assert %{rows: [[definition]]} =
             SQL.query!(
               Repo,
               """
               SELECT pg_get_constraintdef(oid)
                 FROM pg_constraint
                WHERE conrelid = 'composite_items_history'::regclass
                  AND contype = 'x'
               """,
               []
             )

    assert definition =~ "account_id WITH ="
    assert definition =~ "code WITH ="
    assert definition =~ "sys_period WITH &&"
  end
end
