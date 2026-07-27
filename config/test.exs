import Config

database_url =
  System.get_env(
    "PENTIMENTO_DATABASE_URL",
    "postgresql://postgres:postgres@localhost:55432/pentimento_test"
  )

config :pentimento, ecto_repos: [Pentimento.TestRepo]

config :pentimento, Pentimento.TestRepo,
  url: database_url,
  pool_size: 5,
  show_sensitive_data_on_connection_error: true

config :logger, level: :warning
