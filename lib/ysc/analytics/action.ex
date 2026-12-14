defmodule Ysc.Analytics.Action do
  @moduledoc """
  Something a visitor did that we count, such as clicking an Apply button or
  reaching a step of the membership application.
  """
  use Ecto.Schema

  @audiences [:visitor, :member]

  @type t :: %__MODULE__{}

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "analytics_actions" do
    field :day, Ysc.Ecto.DateKind, kind: :california_date
    field :visitor_hash, :binary
    field :audience, Ecto.Enum, values: @audiences
    field :name, :string
    field :placement, :string, default: ""
    field :subject_id, Ecto.ULID

    timestamps(updated_at: false)
  end
end
