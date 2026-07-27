defmodule Pentimento.Period do
  @moduledoc """
  The system period of one row version.

  `to: nil` denotes the current, open-ended version.
  """

  use Ecto.Type

  @enforce_keys [:from]
  defstruct [:from, :to]

  @type t :: %__MODULE__{from: DateTime.t(), to: DateTime.t() | nil}

  @impl Ecto.Type
  def type, do: :tstzrange

  @impl Ecto.Type
  def cast(%__MODULE__{} = period), do: validate(period)

  def cast(%Postgrex.Range{} = range), do: load(range)
  def cast(_value), do: :error

  @impl Ecto.Type
  def load(%Postgrex.Range{
        lower: %DateTime{} = from,
        upper: upper,
        lower_inclusive: true,
        upper_inclusive: false
      })
      when upper in [:unbound, nil] do
    {:ok, %__MODULE__{from: from, to: nil}}
  end

  def load(%Postgrex.Range{
        lower: %DateTime{} = from,
        upper: %DateTime{} = to,
        lower_inclusive: true,
        upper_inclusive: false
      }) do
    validate(%__MODULE__{from: from, to: to})
  end

  def load(_value), do: :error

  @impl Ecto.Type
  def dump(%__MODULE__{} = period) do
    with {:ok, %__MODULE__{from: from, to: to}} <- validate(period) do
      {:ok,
       %Postgrex.Range{
         lower: from,
         upper: to || :unbound,
         lower_inclusive: true,
         upper_inclusive: false
       }}
    end
  end

  def dump(_value), do: :error

  @doc """
  Returns whether the period has no upper bound.
  """
  @spec current?(t()) :: boolean()
  def current?(%__MODULE__{to: nil}), do: true
  def current?(%__MODULE__{}), do: false

  defp validate(%__MODULE__{from: %DateTime{}, to: nil} = period), do: {:ok, period}

  defp validate(%__MODULE__{from: %DateTime{} = from, to: %DateTime{} = to} = period) do
    if DateTime.compare(from, to) == :lt, do: {:ok, period}, else: :error
  end

  defp validate(_period), do: :error
end

defimpl Inspect, for: Pentimento.Period do
  import Inspect.Algebra

  def inspect(%Pentimento.Period{from: from, to: to}, _opts) do
    destination = if to, do: DateTime.to_iso8601(to), else: "current"

    concat([
      "#Pentimento.Period<",
      DateTime.to_iso8601(from),
      " \u2192 ",
      destination,
      ">"
    ])
  end
end
