defmodule Pentimento.Instant do
  @moduledoc false

  @spec normalize(DateTime.t()) :: DateTime.t()
  def normalize(%DateTime{} = instant) do
    # The Unix round trip normalizes UTC offset and PostgreSQL's precision.
    instant
    |> DateTime.to_unix(:microsecond)
    |> DateTime.from_unix!(:microsecond)
  end
end
