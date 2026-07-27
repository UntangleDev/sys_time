defmodule Pentimento.MigrationTest do
  use ExUnit.Case, async: true

  alias Pentimento.Migration

  test "generates the required table objects and ALWAYS triggers" do
    sql = Migration.__sql__(:install, :shareholders, prefix: :public)

    assert sql =~ ~s(ALTER TABLE "public"."shareholders")
    assert sql =~ "sys_transaction_id xid8"
    assert sql =~ ~s(CREATE TABLE "public"."shareholders_history")
    assert sql =~ "INCLUDING STORAGE"
    refute sql =~ "INCLUDING DEFAULTS"
    assert sql =~ "EXCLUDE USING gist"
    assert sql =~ ~s(CREATE VIEW "public"."shareholders_v")
    assert sql =~ ~s(CREATE VIEW "public"."shareholders_all")
    assert length(Regex.scan(~r/ENABLE ALWAYS TRIGGER/, sql)) == 3
  end

  test "sync compares names and types by ordinal position" do
    sql = Migration.__sql__(:sync, :shareholders, prefix: :public)

    assert sql =~ "ORDER BY attnum"
    assert sql =~ "pentimento column drift at position"
    assert sql =~ "ADD COLUMN"
    assert sql =~ "CREATE OR REPLACE VIEW"
    refute sql =~ "DROP VIEW"
  end

  test "rejects identifiers rather than escaping arbitrary input into DDL" do
    for identifier <- ["Shareholders", "public.shareholders", "x; DROP TABLE users"] do
      assert_raise ArgumentError, fn ->
        Migration.__sql__(:install, identifier)
      end
    end
  end

  test "rejects derived names beyond PostgreSQL's identifier limit" do
    table = "t" <> String.duplicate("x", 50)

    assert_raise ArgumentError, ~r/63-byte identifier limit/, fn ->
      Migration.__sql__(:install, table)
    end
  end
end
