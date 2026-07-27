ExUnit.start()

# Sandbox wraps a test in one outer transaction. Pentimento intentionally
# collapses writes by top-level transaction identity, so sandboxed behavioural
# coverage would be fictitious.
{:ok, _repo} = Pentimento.TestRepo.start_link()

alias Ecto.Adapters.SQL
alias Pentimento.TestRepo

for statement <- [
      "DROP TABLE IF EXISTS notes CASCADE",
      "DROP TABLE IF EXISTS holdings_history CASCADE",
      "DROP TABLE IF EXISTS holdings CASCADE",
      "DROP TABLE IF EXISTS shareholders_history CASCADE",
      "DROP TABLE IF EXISTS shareholders CASCADE",
      "DROP SCHEMA IF EXISTS pentimento CASCADE"
    ] do
  SQL.query!(TestRepo, statement, [])
end

for statement <- Pentimento.Migration.__statements__(:up) do
  SQL.query!(TestRepo, statement, [])
end

SQL.query!(
  TestRepo,
  """
  CREATE TABLE shareholders (
    id bigserial PRIMARY KEY,
    name text NOT NULL,
    inserted_at timestamptz(6) NOT NULL,
    updated_at timestamptz(6) NOT NULL
  )
  """,
  []
)

SQL.query!(
  TestRepo,
  """
  CREATE TABLE notes (
    id bigserial PRIMARY KEY,
    shareholder_id bigint NOT NULL REFERENCES shareholders(id),
    body text NOT NULL
  )
  """,
  []
)

SQL.query!(
  TestRepo,
  """
  CREATE TABLE holdings (
    id bigserial PRIMARY KEY,
    shareholder_id bigint NOT NULL REFERENCES shareholders(id),
    quantity bigint NOT NULL,
    inserted_at timestamptz(6) NOT NULL,
    updated_at timestamptz(6) NOT NULL
  )
  """,
  []
)

for table <- [:shareholders, :holdings],
    statement <- Pentimento.Migration.__statements__(:install, table) do
  SQL.query!(TestRepo, statement, [])
end
