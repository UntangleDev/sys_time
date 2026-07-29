defmodule SysTime.DriftTest do
  use ExUnit.Case, async: false

  import SysTime.Test

  alias Ecto.Adapters.SQL
  alias SysTime.TestRepo
  alias SysTime.TestSchemas.Holding
  alias SysTime.TestSchemas.Shareholder

  drift_tests Shareholder, TestRepo
  drift_tests Holding, TestRepo

  test "trigger drift checks coexist with application triggers" do
    SQL.query!(
      TestRepo,
      """
      CREATE TRIGGER application_trigger
        BEFORE UPDATE ON shareholders
        FOR EACH ROW
        EXECUTE FUNCTION sys_time.archive_row('shareholders_history', 'id')
      """,
      []
    )

    on_exit(fn ->
      SQL.query!(TestRepo, "DROP TRIGGER IF EXISTS application_trigger ON shareholders", [])
    end)

    assert SysTime.Test.triggers(
             TestRepo,
             nil,
             "shareholders",
             "shareholders_history"
           ) == [
             {"sys_time_archive", "A"},
             {"sys_time_close_period", "A"},
             {"sys_time_history_append_only", "A"}
           ]
  end
end
