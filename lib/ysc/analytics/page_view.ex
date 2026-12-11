defmodule Ysc.Analytics.PageView do
  @moduledoc """
  One view of a public page. Holds no user id, IP address or user agent.
  """
  use Ecto.Schema

  @audiences [:visitor, :member]

  @type t :: %__MODULE__{}

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "analytics_page_views" do
    field :day, Ysc.Ecto.DateKind, kind: :california_date
    field :visitor_hash, :binary
    field :audience, Ecto.Enum, values: @audiences
    field :page, :string
    field :subject_id, Ecto.ULID
    field :path, :string
    field :referrer_host, :string
    field :utm_source, :string
    field :utm_medium, :string
    field :utm_campaign, :string
    field :entry, :boolean, default: false
    field :device, :string
    field :max_scroll, :integer, default: 0
    field :sections, {:array, :string}, default: []

    timestamps(updated_at: false)
  end
end
