defmodule Pentimento.PeriodTest do
  use ExUnit.Case, async: true

  alias Pentimento.Period

  @from ~U[2025-03-14 16:00:00.000000Z]
  @to ~U[2025-03-15 16:00:00.000000Z]

  test "loads a closed Postgrex range" do
    range = %Postgrex.Range{
      lower: @from,
      upper: @to,
      lower_inclusive: true,
      upper_inclusive: false
    }

    assert {:ok, %Period{from: @from, to: @to}} = Period.load(range)
  end

  test "accepts current and historical representations of infinity" do
    for infinity <- [:unbound, nil] do
      range = %Postgrex.Range{
        lower: @from,
        upper: infinity,
        lower_inclusive: true,
        upper_inclusive: false
      }

      assert {:ok, %Period{from: @from, to: nil} = period} = Period.load(range)
      assert Period.current?(period)
    end
  end

  test "dumps an open period using Postgrex's current representation" do
    assert {:ok, %Postgrex.Range{lower: @from, upper: :unbound}} =
             Period.dump(%Period{from: @from, to: nil})
  end

  test "rejects empty and inverted periods" do
    assert :error = Period.cast(%Period{from: @to, to: @from})
    assert :error = Period.cast(%Period{from: @from, to: @from})
  end

  test "has a compact inspect representation" do
    assert inspect(%Period{from: @from, to: nil}) ==
             "#Pentimento.Period<2025-03-14T16:00:00.000000Z \u2192 current>"
  end
end
