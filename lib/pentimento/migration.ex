defmodule Pentimento.Migration do
  @moduledoc """
  PostgreSQL migration helpers. Install shared functions with `up/0`, then call
  `install/2` after creating each base table. `sync/1` accepts only trailing
  additions and raises on existing-position drift or removal.
  """

  alias Ecto.Adapters.SQL

  @install_path Path.expand("../../priv/sql/install.sql", __DIR__)
  @uninstall_path Path.expand("../../priv/sql/uninstall.sql", __DIR__)
  @external_resource @install_path
  @external_resource @uninstall_path
  @install_sql File.read!(@install_path)
  @uninstall_sql File.read!(@uninstall_path)
  @install_statements String.split(@install_sql, ~r/^-- pentimento:split\s*$/m, trim: true)
  @uninstall_statements String.split(@uninstall_sql, ~r/^-- pentimento:split\s*$/m, trim: true)

  @identifier ~r/\A[a-z_][a-z0-9_]*\z/
  @max_identifier_bytes 63

  @doc "Installs the shared schema, functions, and `btree_gist`."
  def up do
    reversible(@install_statements, @uninstall_statements)
  end

  @doc """
  Removes shared functions after all tables are uninstalled. Keeps `btree_gist`.
  """
  def down do
    reversible(@uninstall_statements, @install_statements)
  end

  @doc "Adds system versioning. `:prefix` defaults to the migration prefix."
  def install(table, opts \\ []) do
    names = names!(table, opts)
    reversible(statements(install_sql(names)), statements(uninstall_sql(names)))
  end

  @doc """
  Appends trailing history columns and replaces views without dropping them.

  This operation is deliberately irreversible in `change/0`; call it from an
  explicit `up/0` and write the corresponding removal DDL in `down/0`.
  """
  def sync(table) do
    names = names!(table, [])
    statements = statements(sync_sql(names))
    Ecto.Migration.execute(fn -> execute_statements(statements) end)
  end

  @doc "Removes system versioning and its stored history."
  def uninstall(table, opts \\ []) do
    names = names!(table, opts)
    reversible(statements(uninstall_sql(names)), statements(install_sql(names)))
  end

  @doc false
  def __sql__(action, table, opts \\ []) do
    names = names!(table, opts)

    case action do
      :install -> install_sql(names)
      :sync -> sync_sql(names)
      :uninstall -> uninstall_sql(names)
    end
  end

  @doc false
  def __statements__(action, table \\ nil, opts \\ [])

  def __statements__(:up, nil, _opts), do: @install_statements
  def __statements__(:down, nil, _opts), do: @uninstall_statements

  def __statements__(action, table, opts) do
    action
    |> __sql__(table, opts)
    |> statements()
  end

  defp names!(table, opts) do
    table = identifier!(table, :table)
    prefix = Keyword.get(opts, :prefix, migration_prefix())
    prefix = if prefix, do: identifier!(prefix, :prefix)
    history = derived_identifier!(table, "_history")
    view = derived_identifier!(table, "_v")
    all = derived_identifier!(table, "_all")
    constraint = derived_identifier!(history, "_sys_period_excl")

    %{
      table_name: table,
      history_name: history,
      constraint_name: constraint,
      table: qualified(prefix, table),
      history: qualified(prefix, history),
      view: qualified(prefix, view),
      all: qualified(prefix, all)
    }
  end

  defp migration_prefix do
    Ecto.Migration.prefix()
  rescue
    error in RuntimeError ->
      if String.starts_with?(
           Exception.message(error),
           "could not find migration runner process"
         ) do
        nil
      else
        reraise error, __STACKTRACE__
      end
  end

  defp install_sql(names) do
    history_literal = literal(names.history)
    table_literal = literal(names.table)

    """
    ALTER TABLE #{names.table}
      ADD COLUMN sys_period tstzrange NOT NULL
      DEFAULT tstzrange(transaction_timestamp(), NULL, '[)'),
      ADD COLUMN sys_transaction_id xid8 NOT NULL
      DEFAULT pg_current_xact_id(),
      ADD CHECK (
        NOT isempty(sys_period)
        AND lower_inc(sys_period)
        AND NOT upper_inc(sys_period)
        AND NOT lower_inf(sys_period)
        AND upper_inf(sys_period)
      );

    -- pentimento:split
    CREATE TABLE #{names.history}
      (LIKE #{names.table} INCLUDING STORAGE);

    -- pentimento:split
    ALTER TABLE #{names.history}
      ADD CHECK (
        NOT isempty(sys_period)
        AND lower_inc(sys_period)
        AND NOT upper_inc(sys_period)
        AND NOT lower_inf(sys_period)
        AND NOT upper_inf(sys_period)
      );

    -- pentimento:split
    DO $pentimento$
    DECLARE
      base_table regclass := #{table_literal}::regclass;
      history_table regclass := #{history_literal}::regclass;
      primary_key_columns text;
      primary_key_names text[];
      primary_key_arguments text;
      trigger_arguments text := format('%L', #{literal(names.history_name)});
    BEGIN
      SELECT string_agg(
               format('%I WITH =', attribute.attname),
               ', ' ORDER BY key.ordinality
             ),
             array_agg(attribute.attname ORDER BY key.ordinality)
        INTO primary_key_columns, primary_key_names
        FROM pg_constraint AS con
        CROSS JOIN LATERAL
             unnest(con.conkey)
             WITH ORDINALITY AS key(attnum, ordinality)
        JOIN pg_attribute AS attribute
          ON attribute.attrelid = con.conrelid
         AND attribute.attnum = key.attnum
       WHERE con.conrelid = base_table
         AND con.contype = 'p';

      IF primary_key_columns IS NULL THEN
        RAISE NOTICE
          'pentimento: %.% has no primary key; skipping history overlap constraint',
          #{literal(names.table_name)},
          #{literal(names.history_name)};
      ELSE
        EXECUTE format(
          'ALTER TABLE %s ADD CONSTRAINT %I EXCLUDE USING gist (%s, sys_period WITH &&)',
          history_table,
          #{literal(names.constraint_name)},
          primary_key_columns
        );
      END IF;

      IF primary_key_names IS NOT NULL THEN
        SELECT string_agg(format('%L', column_name), ', ' ORDER BY ordinality)
          INTO primary_key_arguments
          FROM unnest(primary_key_names)
               WITH ORDINALITY AS key(column_name, ordinality);

        trigger_arguments :=
          trigger_arguments || ', ' || primary_key_arguments;
      END IF;

      EXECUTE format(
        'CREATE TRIGGER pentimento_archive
           BEFORE INSERT OR UPDATE OR DELETE ON %s
           FOR EACH ROW
           EXECUTE FUNCTION pentimento.archive_row(%s)',
        base_table,
        trigger_arguments
      );

      -- ALWAYS also fires during logical-replication apply with role = replica.
      EXECUTE format(
        'ALTER TABLE %s ENABLE ALWAYS TRIGGER pentimento_archive',
        base_table
      );
    END
    $pentimento$;

    -- pentimento:split
    CREATE VIEW #{names.view} AS
      SELECT * FROM #{names.table}
       WHERE sys_period @> pentimento.as_of()
      UNION ALL
      SELECT * FROM #{names.history}
       WHERE sys_period @> pentimento.as_of();

    -- pentimento:split
    CREATE VIEW #{names.all} AS
      SELECT * FROM #{names.table}
      UNION ALL
      SELECT * FROM #{names.history};

    -- pentimento:split
    CREATE TRIGGER pentimento_close_period
      BEFORE INSERT ON #{names.history}
      FOR EACH ROW
      EXECUTE FUNCTION pentimento.close_history_period();

    -- pentimento:split
    ALTER TABLE #{names.history}
      ENABLE ALWAYS TRIGGER pentimento_close_period;

    -- pentimento:split
    CREATE TRIGGER pentimento_history_append_only
      BEFORE UPDATE OR DELETE ON #{names.history}
      FOR EACH ROW
      EXECUTE FUNCTION pentimento.reject_history_change();

    -- pentimento:split
    ALTER TABLE #{names.history}
      ENABLE ALWAYS TRIGGER pentimento_history_append_only;
    """
  end

  defp uninstall_sql(names) do
    """
    DROP VIEW #{names.all};
    -- pentimento:split
    DROP VIEW #{names.view};
    -- pentimento:split
    DROP TRIGGER pentimento_archive ON #{names.table};
    -- pentimento:split
    DROP TABLE #{names.history};
    -- pentimento:split
    ALTER TABLE #{names.table} DROP COLUMN sys_transaction_id;
    -- pentimento:split
    ALTER TABLE #{names.table} DROP COLUMN sys_period;
    """
  end

  defp sync_sql(names) do
    """
    DO $pentimento$
    DECLARE
      base_table regclass := #{literal(names.table)}::regclass;
      history_table regclass := #{literal(names.history)}::regclass;
      base_names text[];
      history_names text[];
      base_types text[];
      history_types text[];
      base_count integer;
      history_count integer;
      shared_count integer;
      position integer;
      column_name text;
      column_type text;
    BEGIN
      SELECT array_agg(attname::text ORDER BY attnum),
             array_agg(format_type(atttypid, atttypmod) ORDER BY attnum)
        INTO base_names, base_types
        FROM pg_attribute
       WHERE attrelid = base_table
         AND attnum > 0
         AND NOT attisdropped;

      SELECT array_agg(attname::text ORDER BY attnum),
             array_agg(format_type(atttypid, atttypmod) ORDER BY attnum)
        INTO history_names, history_types
        FROM pg_attribute
       WHERE attrelid = history_table
         AND attnum > 0
         AND NOT attisdropped;

      base_count := cardinality(base_names);
      history_count := cardinality(history_names);
      shared_count := LEAST(base_count, history_count);

      IF shared_count > 0 THEN
        FOR position IN 1..shared_count LOOP
          IF base_names[position] <> history_names[position]
             OR base_types[position] <> history_types[position] THEN
            RAISE EXCEPTION
              'pentimento column drift at position %: base %.%, history %.%',
              position,
              base_names[position],
              base_types[position],
              history_names[position],
              history_types[position];
          END IF;
        END LOOP;
      END IF;

      IF base_count > history_count THEN
        FOR position IN (history_count + 1)..base_count LOOP
          column_name := base_names[position];
          column_type := base_types[position];
          EXECUTE format(
            'ALTER TABLE %s ADD COLUMN %I %s',
            history_table,
            column_name,
            column_type
          );
        END LOOP;
      ELSIF history_count > base_count THEN
        RAISE EXCEPTION
          'pentimento history has % trailing column(s); remove them explicitly',
          history_count - base_count;
      END IF;
    END
    $pentimento$;

    -- pentimento:split
    CREATE OR REPLACE VIEW #{names.view} AS
      SELECT * FROM #{names.table}
       WHERE sys_period @> pentimento.as_of()
      UNION ALL
      SELECT * FROM #{names.history}
       WHERE sys_period @> pentimento.as_of();

    -- pentimento:split
    CREATE OR REPLACE VIEW #{names.all} AS
      SELECT * FROM #{names.table}
      UNION ALL
      SELECT * FROM #{names.history};
    """
  end

  defp identifier!(value, kind) do
    value = to_string(value)

    if Regex.match?(@identifier, value) and byte_size(value) <= @max_identifier_bytes do
      value
    else
      raise ArgumentError,
            "#{kind} must match #{inspect(@identifier)} and fit PostgreSQL's " <>
              "#{@max_identifier_bytes}-byte identifier limit, got: #{inspect(value)}"
    end
  end

  defp derived_identifier!(base, suffix) do
    identifier!(base <> suffix, :derived_identifier)
  end

  defp qualified(nil, name), do: quote_identifier(name)

  defp qualified(prefix, name) do
    quote_identifier(prefix) <> "." <> quote_identifier(name)
  end

  defp quote_identifier(identifier) do
    ~s("#{String.replace(identifier, "\"", "\"\"")}")
  end

  defp literal(value) do
    "'" <> String.replace(value, "'", "''") <> "'"
  end

  defp statements(sql) do
    String.split(sql, ~r/^\s*-- pentimento:split\s*$/m, trim: true)
  end

  defp reversible(up, down) do
    Ecto.Migration.execute(
      fn -> execute_statements(up) end,
      fn -> execute_statements(down) end
    )
  end

  defp execute_statements(statements) do
    repo = Ecto.Migration.repo()

    Enum.each(statements, fn statement ->
      SQL.query!(repo, statement, [], log: :info)
    end)
  end
end
