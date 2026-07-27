defmodule Pentimento.RollbackError do
  @moduledoc "Raised when a `travel!` callback explicitly rolls back."

  defexception [:reason]

  @impl Exception
  def message(%__MODULE__{reason: reason}) do
    "Pentimento travel rolled back: #{inspect(reason)}"
  end
end
