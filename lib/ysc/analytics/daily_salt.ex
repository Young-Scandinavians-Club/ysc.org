defmodule Ysc.Analytics.DailySalt do
  @moduledoc """
  The random key for one local day's visitor hashes. See `Ysc.Analytics`.
  """
  use Ecto.Schema

  @primary_key false

  schema "analytics_salts" do
    field :day, Ysc.Ecto.DateKind, kind: :california_date, primary_key: true
    field :salt, :binary, redact: true
  end
end
