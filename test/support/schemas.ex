defmodule SysTime.TestSchemas.Note do
  @moduledoc false

  use Ecto.Schema

  schema "notes" do
    field(:body, :string)
    belongs_to(:shareholder, SysTime.TestSchemas.Shareholder)
  end
end

defmodule SysTime.TestSchemas.Holding do
  @moduledoc false

  use SysTime.Schema

  temporal_schema "holdings" do
    field(:quantity, :integer)
    field(:shareholder_id, :id)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule SysTime.TestSchemas.Shareholder do
  @moduledoc false

  use SysTime.Schema

  temporal_schema "shareholders" do
    field(:name, :string)
    has_many(:holdings, SysTime.TestSchemas.Holding)
    has_many(:notes, SysTime.TestSchemas.Note)
    timestamps(type: :utc_datetime_usec)
  end
end
