defmodule SysTime.RollbackError do
  @moduledoc "Raised when a `travel!` callback explicitly rolls back."

  defexception [:reason]

  @impl Exception
  def message(%__MODULE__{reason: reason}) do
    "SysTime travel rolled back: #{inspect(reason)}"
  end
end
