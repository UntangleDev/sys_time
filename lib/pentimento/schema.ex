defmodule Pentimento.Schema do
  @moduledoc """
  Defines a temporal Ecto schema and its read-only history counterpart.

  Use this module instead of `Ecto.Schema`, then call `temporal_schema/2`:

      defmodule MyApp.Shareholder do
        use Pentimento.Schema

        temporal_schema "shareholders" do
          field :name, :string
          belongs_to :company, MyApp.Company
        end
      end

  The generated `History` schema deliberately contains no associations and no
  primary key. Historical rows are values, not independently writable entities.
  """

  defmacro __using__(_opts) do
    quote do
      use Ecto.Schema
      import Pentimento.Schema, only: [temporal_schema: 2]
    end
  end

  @doc """
  Defines the live schema and a nested `History` schema over `<source>_history`.
  """
  defmacro temporal_schema(source_ast, do: block) do
    caller = __CALLER__
    source = literal_source!(source_ast, caller)
    _validated_nodes = history_fields!(block, :id, caller)

    quote do
      schema unquote(source) do
        unquote(block)
        field(:sys_period, Pentimento.Period, read_after_writes: true)
      end

      Pentimento.Schema.__define_history__(
        __MODULE__,
        unquote(source),
        unquote(Macro.escape(block)),
        __ENV__
      )

      @doc false
      def __pentimento__ do
        %{
          source: unquote(source),
          history: unquote(source <> "_history"),
          view: unquote(source <> "_v"),
          all: unquote(source <> "_all"),
          history_schema: __MODULE__.History
        }
      end
    end
  end

  @doc false
  def __define_history__(owner, source, block, caller) do
    primary_key = Module.get_attribute(owner, :primary_key)
    foreign_key_type = Module.get_attribute(owner, :foreign_key_type) || :id
    schema_prefix = Module.get_attribute(owner, :schema_prefix)
    history_fields = history_fields!(block, foreign_key_type, caller)
    history_primary_key = history_primary_key(primary_key)

    body =
      quote do
        use Ecto.Schema

        @primary_key false
        @foreign_key_type unquote(foreign_key_type)
        @schema_prefix unquote(schema_prefix)

        schema unquote(source <> "_history") do
          unquote_splicing(history_primary_key)
          unquote_splicing(history_fields)
          field(:sys_period, Pentimento.Period)
        end
      end

    Module.create(Module.concat(owner, History), body, caller)
  end

  defp literal_source!(source_ast, caller) do
    case Macro.expand(source_ast, caller) do
      source when is_binary(source) ->
        source

      other ->
        raise ArgumentError,
              "temporal_schema/2 requires a literal source name, got: " <>
                Macro.to_string(other)
    end
  end

  defp history_fields!({:__block__, _meta, nodes}, foreign_key_type, caller) do
    Enum.flat_map(nodes, &history_node!(&1, foreign_key_type, caller))
  end

  defp history_fields!(node, foreign_key_type, caller) do
    history_node!(node, foreign_key_type, caller)
  end

  defp history_node!({:field, meta, [name, type]}, _foreign_key_type, _caller) do
    [{:field, meta, [name, type]}]
  end

  defp history_node!({:field, meta, [name, type, opts]}, _foreign_key_type, _caller)
       when is_list(opts) do
    opts = Keyword.drop(opts, [:primary_key, :autogenerate])
    [{:field, meta, [name, type, opts]}]
  end

  defp history_node!({:timestamps, _meta, args} = node, _foreign_key_type, _caller)
       when length(args) in [0, 1] do
    [node]
  end

  defp history_node!({:belongs_to, meta, [name, _schema | rest]}, foreign_key_type, _caller)
       when is_atom(name) do
    opts = List.first(rest) || []

    if Keyword.get(opts, :define_field, true) do
      foreign_key = Keyword.get(opts, :foreign_key, :"#{name}_id")
      type = Keyword.get(opts, :type, foreign_key_type)
      [{:field, meta, [foreign_key, type]}]
    else
      []
    end
  end

  defp history_node!({association, _meta, _args}, _foreign_key_type, _caller)
       when association in [:has_many, :has_one, :many_to_many] do
    []
  end

  defp history_node!({:embeds_one, meta, [name | _rest]}, _foreign_key_type, _caller)
       when is_atom(name) do
    [{:field, meta, [name, :map]}]
  end

  defp history_node!({:embeds_many, meta, [name | _rest]}, _foreign_key_type, _caller)
       when is_atom(name) do
    [{:field, meta, [name, {:array, :map}]}]
  end

  defp history_node!(node, _foreign_key_type, caller) do
    raise ArgumentError,
          "unsupported node in temporal_schema/2 for #{inspect(caller.module)}: " <>
            Macro.to_string(node)
  end

  defp history_primary_key(false), do: []
  defp history_primary_key(nil), do: []

  defp history_primary_key({name, type, opts}) do
    opts = Keyword.drop(opts, [:primary_key, :autogenerate])
    [{:field, [], [name, type, opts]}]
  end
end
