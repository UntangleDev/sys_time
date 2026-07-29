defmodule SysTime.Query do
  @moduledoc """
  Explicit temporal queries which do not require a `Repo.travel/3` block.

  Snapshot queries load the generated association-free `History` schema so a
  past value cannot accidentally preload current associations.

  Entity-specific helpers require a single-column primary key. `changed/3` and
  transparent travel support composite keys because they do not construct an
  identity predicate.
  """

  import Ecto.Query

  @default_ignored_fields [:sys_period, :inserted_at, :updated_at]

  @doc """
  Returns every version of one entity, oldest first.
  """
  @spec versions(module(), term()) :: Ecto.Query.t()
  def versions(schema, id) do
    {primary_key, metadata} = metadata!(schema)

    from(row in {metadata.all, metadata.history_schema},
      where: field(row, ^primary_key) == ^id,
      order_by: [asc: fragment("lower(?)", row.sys_period)]
    )
  end

  @doc """
  Returns prior versions of one entity, oldest first.
  """
  @spec history(module(), term()) :: Ecto.Query.t()
  def history(schema, id) do
    {primary_key, metadata} = metadata!(schema)

    from(row in metadata.history_schema,
      where: field(row, ^primary_key) == ^id,
      order_by: [asc: fragment("lower(?)", row.sys_period)]
    )
  end

  @doc """
  Returns the query for the version in effect at `instant`.

  Pass the result to `Repo.one/2`.
  """
  @spec at(module(), term(), DateTime.t()) :: Ecto.Query.t()
  def at(schema, id, %DateTime{} = instant) do
    {primary_key, metadata} = metadata!(schema)
    instant = SysTime.Instant.normalize(instant)

    from(row in {metadata.all, metadata.history_schema},
      where:
        field(row, ^primary_key) == ^id and
          fragment("? @> ?::timestamptz", row.sys_period, ^instant)
    )
  end

  @doc """
  Returns every version with a period boundary inside `[from, to)`.

  Results use the association-free history schema and are ordered by their
  first boundary in the window.
  """
  @spec changed(module(), DateTime.t(), DateTime.t()) :: Ecto.Query.t()
  def changed(schema, %DateTime{} = from, %DateTime{} = to) do
    metadata = temporal_metadata!(schema)
    {from, to} = window!(from, to)

    from(row in {metadata.all, metadata.history_schema},
      where:
        fragment(
          """
          tstzrange(?::timestamptz, ?::timestamptz, '[)') @> lower(?)
          OR (
            NOT upper_inf(?)
            AND tstzrange(?::timestamptz, ?::timestamptz, '[)') @> upper(?)
          )
          """,
          ^from,
          ^to,
          row.sys_period,
          row.sys_period,
          ^from,
          ^to,
          row.sys_period
        ),
      order_by: [
        asc:
          fragment(
            """
            CASE
              WHEN lower(?) >= ?::timestamptz THEN lower(?)
              ELSE upper(?)
            END
            """,
            row.sys_period,
            ^from,
            row.sys_period,
            row.sys_period
          ),
        asc: fragment("lower(?)", row.sys_period)
      ]
    )
  end

  @doc """
  Computes field-level changes between consecutive versions.

  `:ignore` defaults to `#{inspect(@default_ignored_fields)}`.
  """
  @spec diff(Ecto.Repo.t(), module(), term(), keyword()) :: [
          %{at: DateTime.t(), changes: %{atom() => %{from: term(), to: term()}}}
        ]
  def diff(repo, schema, id, opts \\ []) do
    ignored = Keyword.get(opts, :ignore, @default_ignored_fields)
    fields = schema.__schema__(:fields) -- ignored

    schema
    |> versions(id)
    |> repo.all()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [previous, current] ->
      %{at: current.sys_period.from, changes: changes(fields, previous, current)}
    end)
    |> Enum.reject(&(&1.changes == %{}))
  end

  @doc """
  Compares the entity snapshots at two instants.

  Returns one map of changed fields. Raises if the entity does not exist at
  either instant. Accepts the same `:ignore` option as `diff/4`.
  """
  @spec diff(Ecto.Repo.t(), module(), term(), DateTime.t(), DateTime.t()) ::
          %{atom() => %{from: term(), to: term()}}
  def diff(repo, schema, id, from, to), do: diff(repo, schema, id, from, to, [])

  @doc """
  Compares the entity snapshots at two instants with options.

  `:ignore` defaults to `#{inspect(@default_ignored_fields)}`.
  """
  @spec diff(
          Ecto.Repo.t(),
          module(),
          term(),
          DateTime.t(),
          DateTime.t(),
          keyword()
        ) :: %{atom() => %{from: term(), to: term()}}
  def diff(repo, schema, id, %DateTime{} = from, %DateTime{} = to, opts) do
    {from, to} = window!(from, to)
    fields = schema.__schema__(:fields) -- Keyword.get(opts, :ignore, @default_ignored_fields)
    previous = version_at!(repo, schema, id, from)
    current = version_at!(repo, schema, id, to)
    changes(fields, previous, current)
  end

  defp changes(fields, previous, current) do
    Map.new(fields, fn field ->
      {field, %{from: Map.fetch!(previous, field), to: Map.fetch!(current, field)}}
    end)
    |> Map.reject(fn {_field, %{from: before, to: after_value}} ->
      before == after_value
    end)
  end

  defp version_at!(repo, schema, id, instant) do
    repo.one(at(schema, id, instant)) ||
      raise ArgumentError,
            "#{inspect(schema)} #{inspect(id)} does not exist at " <>
              DateTime.to_iso8601(instant)
  end

  defp window!(from, to) do
    from = SysTime.Instant.normalize(from)
    to = SysTime.Instant.normalize(to)

    if DateTime.before?(from, to) do
      {from, to}
    else
      raise ArgumentError, "temporal window must have from before to"
    end
  end

  defp metadata!(schema) do
    metadata = temporal_metadata!(schema)

    primary_key =
      case schema.__schema__(:primary_key) do
        [primary_key] ->
          primary_key

        keys ->
          raise ArgumentError,
                "#{inspect(schema)} has #{length(keys)} primary-key fields; " <>
                  "explicit temporal queries require exactly one"
      end

    {primary_key, metadata}
  end

  defp temporal_metadata!(schema) do
    if SysTime.temporal?(schema) do
      schema.__sys_time__()
    else
      raise ArgumentError, "#{inspect(schema)} is not a SysTime temporal schema"
    end
  end
end
