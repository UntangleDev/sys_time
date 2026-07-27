defmodule Pentimento.TestRepo do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :pentimento,
    adapter: Ecto.Adapters.Postgres

  use Pentimento.Repo
end
