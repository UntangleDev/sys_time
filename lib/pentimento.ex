defmodule Pentimento do
  @moduledoc """
  System-versioned temporal tables for Ecto and PostgreSQL.

  See `Pentimento.Schema`, `Pentimento.Repo`, and `Pentimento.Migration` for
  setup. Explicit temporal reads are available through `Pentimento.Query`.
  """

  alias Ecto.Adapters.SQL

  @as_of_key {__MODULE__, :as_of}

  @doc """
  Runs `fun` in a read-only transaction resolving temporal schemas at `instant`.
  Returns the repository transaction result.
  """
  @spec travel(Ecto.Repo.t(), DateTime.t(), (-> result), keyword()) ::
          {:ok, result} | {:error, term()}
        when result: term()
  def travel(repo, %DateTime{} = instant, fun, opts \\ []) when is_function(fun, 0) do
    if travelling?() do
      raise ArgumentError, "nested Pentimento.travel/4 calls are not supported"
    end

    if repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      raise ArgumentError,
            "Pentimento.travel/4 cannot run under Ecto.Adapters.SQL.Sandbox; " <>
              "the sandbox makes every write part of one outer transaction"
    end

    if repo.in_transaction?() do
      raise ArgumentError,
            "Pentimento.travel/4 must own its transaction; " <>
              "it cannot run inside Repo.transaction/2"
    end

    instant = Pentimento.Instant.normalize(instant)
    query_opts = Keyword.take(opts, [:timeout, :log, :telemetry_options])
    metadata = %{repo: repo, instant: instant}

    :telemetry.span([:pentimento, :travel], metadata, fn ->
      result =
        repo.transaction(
          fn ->
            SQL.query!(repo, "SET TRANSACTION READ ONLY", [], query_opts)

            SQL.query!(
              repo,
              "SELECT set_config('pentimento.as_of', $1, true)",
              [DateTime.to_iso8601(instant)],
              query_opts
            )

            Process.put(@as_of_key, {repo, instant})

            try do
              fun.()
            after
              Process.delete(@as_of_key)
            end
          end,
          opts
        )

      {result, Map.put(metadata, :outcome, elem(result, 0))}
    end)
  end

  @doc """
  Runs `travel/4` and returns the callback result.

  Raises `Pentimento.RollbackError` if the callback explicitly rolls back the
  read-only transaction.
  """
  @spec travel!(Ecto.Repo.t(), DateTime.t(), (-> result), keyword()) :: result
        when result: term()
  def travel!(repo, %DateTime{} = instant, fun, opts \\ []) when is_function(fun, 0) do
    case travel(repo, instant, fun, opts) do
      {:ok, result} -> result
      {:error, reason} -> raise Pentimento.RollbackError, reason: reason
    end
  end

  @doc "Returns the active travel instant, or `nil` outside travel."
  @spec as_of() :: DateTime.t() | nil
  def as_of do
    case Process.get(@as_of_key) do
      {_repo, instant} -> instant
      nil -> nil
    end
  end

  @doc "Returns whether the calling process is inside `travel/4`."
  @spec travelling?() :: boolean()
  def travelling?, do: not is_nil(as_of())

  @doc "Returns whether `schema` was defined with `temporal_schema/2`."
  @spec temporal?(module()) :: boolean()
  def temporal?(schema) when is_atom(schema) do
    function_exported?(schema, :__pentimento__, 0) or
      (Code.ensure_loaded?(schema) and function_exported?(schema, :__pentimento__, 0))
  end

  def temporal?(_schema), do: false

  @doc """
  Rewrites live sources to temporal views while travelling, changing names only.
  """
  @spec rewrite(Ecto.Query.t()) :: Ecto.Query.t()
  def rewrite(%Ecto.Query{} = query) do
    if travelling?(), do: rewrite_query(query), else: query
  end

  @doc false
  def rewrite(%Ecto.Query{} = query, repo) do
    case Process.get(@as_of_key) do
      {^repo, _instant} -> rewrite_query(query)
      _state -> query
    end
  end

  defp rewrite_query(%Ecto.Query{} = query) do
    # The views own temporal predicates; expression AST remains entirely Ecto's.
    joins = rewrite_joins(query.from, query.joins)

    %{
      query
      | from: rewrite_from(query.from),
        joins: joins,
        wheres: rewrite_expressions(query.wheres),
        havings: rewrite_expressions(query.havings),
        order_bys: rewrite_expressions(query.order_bys),
        group_bys: rewrite_expressions(query.group_bys),
        select: rewrite_expression(query.select),
        distinct: rewrite_expression(query.distinct),
        combinations: rewrite_combinations(query.combinations),
        with_ctes: rewrite_ctes(query.with_ctes)
    }
  end

  defp rewrite_from(nil), do: nil

  defp rewrite_from(%Ecto.Query.FromExpr{} = from) do
    %{from | source: rewrite_source(from.source)}
  end

  defp rewrite_joins(from, joins) do
    {joins, _schemas} =
      Enum.map_reduce(joins, [source_schema(from && from.source)], fn join, schemas ->
        rewrite_join(join, schemas)
      end)

    joins
  end

  defp rewrite_join(
         %Ecto.Query.JoinExpr{assoc: {binding, association}} = join,
         schemas
       ) do
    related = association_schema(Enum.at(schemas, binding), association)

    if temporal?(related) do
      raise ArgumentError,
            "Pentimento travel cannot safely plan association join #{inspect(association)}; " <>
              "join #{inspect(related)} explicitly"
    end

    {join, schemas ++ [related]}
  end

  defp rewrite_join(%Ecto.Query.JoinExpr{} = join, schemas) do
    source = rewrite_source(join.source)
    {%{join | source: source}, schemas ++ [source_schema(source)]}
  end

  defp rewrite_source({name, schema}) when is_binary(name) and is_atom(schema) do
    if temporal?(schema) and name == schema.__pentimento__().source do
      {schema.__pentimento__().view, schema}
    else
      {name, schema}
    end
  end

  # Ecto 3.14 leaves a direct join's source name nil until planning; the schema
  # still makes the intended base source unambiguous.
  defp rewrite_source({nil, schema}) when is_atom(schema) do
    if temporal?(schema) do
      {schema.__pentimento__().view, schema}
    else
      {nil, schema}
    end
  end

  defp rewrite_source(%Ecto.SubQuery{} = subquery) do
    %{subquery | query: rewrite_query(subquery.query)}
  end

  defp rewrite_source(%Ecto.Query{} = query), do: rewrite_query(query)
  defp rewrite_source(source), do: source

  defp source_schema({_name, schema}) when is_atom(schema), do: schema

  defp source_schema(%Ecto.SubQuery{
         query: %Ecto.Query{from: from, select: nil}
       }) do
    source_schema(from && from.source)
  end

  defp source_schema(%Ecto.Query{from: from, select: nil}) do
    source_schema(from && from.source)
  end

  defp source_schema(_source), do: nil

  defp association_schema(schema, association) when is_atom(schema) do
    case schema.__schema__(:association, association) do
      %{related: related} -> related
      _reflection -> nil
    end
  end

  defp association_schema(_schema, association) do
    raise ArgumentError,
          "Pentimento travel cannot determine whether association join " <>
            "#{inspect(association)} is temporal because its source does not " <>
            "preserve a schema; join the related schema explicitly"
  end

  defp rewrite_expressions(expressions) do
    Enum.map(expressions, &rewrite_expression/1)
  end

  defp rewrite_expression(nil), do: nil

  defp rewrite_expression(%{subqueries: subqueries} = expression) do
    %{expression | subqueries: Enum.map(subqueries, &rewrite_source/1)}
  end

  defp rewrite_expression(expression), do: expression

  defp rewrite_combinations(combinations) do
    Enum.map(combinations, fn {operation, query} ->
      {operation, rewrite_query(query)}
    end)
  end

  defp rewrite_ctes(nil), do: nil

  defp rewrite_ctes(%Ecto.Query.WithExpr{} = with_ctes) do
    queries =
      Enum.map(with_ctes.queries, fn {name, opts, query} ->
        {name, opts, rewrite_source(query)}
      end)

    %{with_ctes | queries: queries}
  end
end
