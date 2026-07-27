defmodule Pentimento.DriftTest do
  use ExUnit.Case, async: false

  import Pentimento.Test

  alias Ecto.Adapters.SQL
  alias Pentimento.TestRepo
  alias Pentimento.TestSchemas.Holding
  alias Pentimento.TestSchemas.Shareholder

  drift_tests Shareholder, TestRepo
  drift_tests Holding, TestRepo

  test "trigger drift checks coexist with application triggers" do
    SQL.query!(
      TestRepo,
      """
      CREATE TRIGGER application_trigger
        BEFORE UPDATE ON shareholders
        FOR EACH ROW
        EXECUTE FUNCTION pentimento.archive_row('shareholders_history', 'id')
      """,
      []
    )

    on_exit(fn ->
      SQL.query!(TestRepo, "DROP TRIGGER IF EXISTS application_trigger ON shareholders", [])
    end)

    assert Pentimento.Test.triggers(
             TestRepo,
             nil,
             "shareholders",
             "shareholders_history"
           ) == [
             {"pentimento_archive", "A"},
             {"pentimento_close_period", "A"},
             {"pentimento_history_append_only", "A"}
           ]
  end
end
