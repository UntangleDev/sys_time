import Config

database_url =
  System.get_env(
    "SYS_TIME_DATABASE_URL",
    "postgresql://postgres:postgres@localhost:55432/sys_time_test"
  )

config :sys_time, ecto_repos: [SysTime.TestRepo]

config :sys_time, SysTime.TestRepo,
  url: database_url,
  pool_size: 5,
  show_sensitive_data_on_connection_error: true

config :logger, level: :warning
