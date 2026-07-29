defmodule Mix.Tasks.SysTime.Gen.Migration do
  use Mix.Task

  @shortdoc "Generates a migration installing SysTime for one table"

  @moduledoc """
  Generates a per-table migration and passes Ecto migration options through.

  Install the shared functions once with `SysTime.Migration.up/0` before
  running generated table migrations.
  """

  @impl Mix.Task
  def run([table | ecto_args]) do
    # Validation happens before delegating, so a table name cannot become code.
    SysTime.Migration.__sql__(:install, table)

    change = "    SysTime.Migration.install(:#{table})"

    Mix.Tasks.Ecto.Gen.Migration.run(
      ["install_sys_time_for_#{table}", "--change", change] ++ ecto_args
    )
  end

  def run(_args) do
    Mix.raise("expected: mix sys_time.gen.migration TABLE [ecto.gen.migration options]")
  end
end
