defmodule Mix.Tasks.Pentimento.Gen.Migration do
  use Mix.Task

  @shortdoc "Generates a migration installing Pentimento for one table"

  @moduledoc """
  Generates a per-table migration and passes Ecto migration options through.

  Install the shared functions once with `Pentimento.Migration.up/0` before
  running generated table migrations.
  """

  @impl Mix.Task
  def run([table | ecto_args]) do
    # Validation happens before delegating, so a table name cannot become code.
    Pentimento.Migration.__sql__(:install, table)

    change = "    Pentimento.Migration.install(:#{table})"

    Mix.Tasks.Ecto.Gen.Migration.run(
      ["install_pentimento_for_#{table}", "--change", change] ++ ecto_args
    )
  end

  def run(_args) do
    Mix.raise("expected: mix pentimento.gen.migration TABLE [ecto.gen.migration options]")
  end
end
