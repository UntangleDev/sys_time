defmodule Pentimento.SchemaTest do
  use ExUnit.Case, async: true

  defmodule Company do
    use Ecto.Schema

    schema "companies" do
      field(:name, :string)
    end
  end

  defmodule Profile do
    use Ecto.Schema

    embedded_schema do
      field(:label, :string)
    end
  end

  defmodule Shareholder do
    use Pentimento.Schema

    @primary_key {:id, :binary_id, autogenerate: true}
    @foreign_key_type :binary_id

    temporal_schema "shareholders" do
      field(:name, :string)
      belongs_to(:company, Company)
      belongs_to(:sponsor, Company, foreign_key: :sponsor_ref, type: :integer)
      has_many(:companies, Company)
      embeds_one(:profile, Profile)
      timestamps(type: :utc_datetime_usec)
    end
  end

  test "defines temporal metadata and the system period" do
    assert Shareholder.__pentimento__() == %{
             source: "shareholders",
             history: "shareholders_history",
             view: "shareholders_v",
             all: "shareholders_all",
             history_schema: Shareholder.History
           }

    assert :sys_period in Shareholder.__schema__(:fields)
    assert Shareholder.__schema__(:type, :sys_period) == Pentimento.Period
  end

  test "history has no primary key or associations" do
    assert Shareholder.History.__schema__(:primary_key) == []
    assert Shareholder.History.__schema__(:associations) == []
    assert :id in Shareholder.History.__schema__(:fields)
    assert :company_id in Shareholder.History.__schema__(:fields)
    assert :sponsor_ref in Shareholder.History.__schema__(:fields)
    assert Shareholder.History.__schema__(:type, :company_id) == :binary_id
    assert Shareholder.History.__schema__(:type, :sponsor_ref) == :integer
  end

  test "history stores embeds as their database representation" do
    assert Shareholder.History.__schema__(:type, :profile) == :map
  end

  test "rejects unsupported schema nodes with their source" do
    module = Module.concat(__MODULE__, "Invalid#{System.unique_integer([:positive])}")

    assert_raise ArgumentError, ~r/unsupported node.*index/, fn ->
      Code.compile_quoted(
        quote do
          defmodule unquote(module) do
            use Pentimento.Schema

            temporal_schema "invalid" do
              index(:not_a_schema_node)
            end
          end
        end
      )
    end
  end
end
