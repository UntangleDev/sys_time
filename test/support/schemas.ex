defmodule Pentimento.TestSchemas.Note do
  @moduledoc false

  use Ecto.Schema

  schema "notes" do
    field(:body, :string)
    belongs_to(:shareholder, Pentimento.TestSchemas.Shareholder)
  end
end

defmodule Pentimento.TestSchemas.Holding do
  @moduledoc false

  use Pentimento.Schema

  temporal_schema "holdings" do
    field(:quantity, :integer)
    field(:shareholder_id, :id)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Pentimento.TestSchemas.Shareholder do
  @moduledoc false

  use Pentimento.Schema

  temporal_schema "shareholders" do
    field(:name, :string)
    has_many(:holdings, Pentimento.TestSchemas.Holding)
    has_many(:notes, Pentimento.TestSchemas.Note)
    timestamps(type: :utc_datetime_usec)
  end
end
