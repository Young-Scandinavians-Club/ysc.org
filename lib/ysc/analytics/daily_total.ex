defmodule Ysc.Analytics.DailyTotal do
  @moduledoc """
  Counts kept for a day after its raw rows are purged.

  `metric` is `views`, `source`, `section`, `scroll` or `action`; `dimension`
  holds the source name, section, scroll depth or `action:placement`.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}

  schema "analytics_daily_totals" do
    field :day, Ysc.Ecto.DateKind, kind: :california_date
    field :metric, :string
    field :page, :string, default: ""
    field :subject_id, Ecto.ULID
    field :audience, Ecto.Enum, values: [:visitor, :member]
    field :dimension, :string, default: ""
    field :count, :integer
    field :visitors, :integer
  end
end
