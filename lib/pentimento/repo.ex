defmodule Pentimento.Repo do
  @moduledoc """
  Adds transparent time travel to an `Ecto.Repo`.

  Use it immediately after `use Ecto.Repo`:

      use Ecto.Repo, otp_app: :my_app, adapter: Ecto.Adapters.Postgres
      use Pentimento.Repo

  The generated `prepare_query/3` remains overridable. A repository with its own
  hook can call `super/3` to retain Pentimento's source rewrite.
  """

  defmacro __using__(_opts) do
    quote do
      @doc """
      Runs `fun` in a read-only transaction at the given system-time instant.

      Returns the same `{:ok, result} | {:error, reason}` tuple as
      `transaction/2`.
      """
      @spec travel(DateTime.t(), (-> result), keyword()) ::
              {:ok, result} | {:error, term()}
            when result: term()
      def travel(instant, fun, opts \\ []) do
        Pentimento.travel(__MODULE__, instant, fun, opts)
      end

      @doc """
      Runs `travel/3` and returns the callback result.

      Raises `Pentimento.RollbackError` if the callback explicitly rolls back
      the read-only transaction.
      """
      @spec travel!(DateTime.t(), (-> result), keyword()) :: result
            when result: term()
      def travel!(instant, fun, opts \\ []) do
        Pentimento.travel!(__MODULE__, instant, fun, opts)
      end

      def prepare_query(_operation, query, opts) do
        {Pentimento.rewrite(query, __MODULE__), opts}
      end

      defoverridable prepare_query: 3
    end
  end
end
