defmodule SysTime.TestRepo do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :sys_time,
    adapter: Ecto.Adapters.Postgres

  use SysTime.Repo
end
