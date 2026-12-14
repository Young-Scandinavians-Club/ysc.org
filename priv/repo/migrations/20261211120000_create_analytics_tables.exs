defmodule Ysc.Repo.Migrations.CreateAnalyticsTables do
  use Ecto.Migration

  def change do
    # One salt per local day. The visitor hash is keyed with it, and the salt
    # is deleted the next day, so a hash cannot be recomputed or linked to the
    # same visitor on another day.
    create table(:analytics_salts, primary_key: false) do
      add :day, :date, null: false, primary_key: true
      add :salt, :binary, null: false
    end

    # `id` is made up by the browser for one page view and held in memory only,
    # so a reconnect does not count the same view twice.
    create table(:analytics_page_views, primary_key: false) do
      add :id, :uuid, null: false, primary_key: true
      add :day, :date, null: false
      add :visitor_hash, :binary, null: false
      add :audience, :string, null: false
      add :page, :string, null: false
      add :subject_id, :binary_id
      add :path, :string, null: false
      add :referrer_host, :string
      add :utm_source, :string
      add :utm_medium, :string
      add :utm_campaign, :string
      add :entry, :boolean, null: false, default: false
      add :device, :string, null: false
      add :max_scroll, :integer, null: false, default: 0
      add :sections, {:array, :string}, null: false, default: []

      timestamps(updated_at: false, type: :utc_datetime_usec)
    end

    create index(:analytics_page_views, [:day])
    create index(:analytics_page_views, [:page, :subject_id, :day])

    create table(:analytics_actions, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true
      add :day, :date, null: false
      add :visitor_hash, :binary, null: false
      add :audience, :string, null: false
      add :name, :string, null: false
      add :placement, :string, null: false, default: ""

      timestamps(updated_at: false, type: :utc_datetime_usec)
    end

    create index(:analytics_actions, [:day, :name])

    # What is left of a day once its raw rows are purged: counts only.
    create table(:analytics_daily_totals, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true
      add :day, :date, null: false
      add :metric, :string, null: false
      add :page, :string, null: false, default: ""
      add :subject_id, :binary_id
      add :audience, :string, null: false
      add :dimension, :string, null: false, default: ""
      add :count, :integer, null: false
      add :visitors, :integer, null: false
    end

    create index(:analytics_daily_totals, [:day])
    create index(:analytics_daily_totals, [:page, :subject_id, :day])
  end
end
