defmodule Pentimento.RepoTest do
  use ExUnit.Case, async: true

  import Ecto.Query

  defmodule Item do
    use Pentimento.Schema

    temporal_schema "items" do
      field(:name, :string)
    end
  end

  defmodule PlainItem do
    use Ecto.Schema

    schema "plain_items" do
      field(:name, :string)
    end
  end

  defmodule SandboxRepo do
    def config, do: [pool: Ecto.Adapters.SQL.Sandbox]
  end

  test "recognises only temporal schemas" do
    assert Pentimento.temporal?(Item)
    refute Pentimento.temporal?(PlainItem)
    refute Pentimento.temporal?(:not_a_module)
  end

  test "does not rewrite outside a travel transaction" do
    query = from(item in Item, join: plain in PlainItem, on: plain.id == item.id)
    assert Pentimento.rewrite(query) == query
  end

  test "period state is local to the calling process" do
    refute Pentimento.travelling?()
    assert Pentimento.as_of() == nil
  end

  test "sandbox detection reads configuration without checking out a connection" do
    assert_raise ArgumentError, ~r/cannot run under/, fn ->
      Pentimento.travel(SandboxRepo, DateTime.utc_now(), fn -> :unreachable end)
    end
  end
end
