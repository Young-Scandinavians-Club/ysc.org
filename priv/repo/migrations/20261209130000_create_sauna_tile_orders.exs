defmodule Ysc.Repo.Migrations.CreateSaunaTileOrders do
  @moduledoc """
  Engraved sauna tile orders (Tahoe cabin sauna fundraiser).

  One row per qualifying donation (`payment_id` is unique). `payment_id` is
  null for a tile an admin created for someone directly. `user_id` is null
  for donors without a YSC account, so the donor's name and email are kept on
  the row. `token` is the random secret in the donor's design-page link.
  """
  use Ecto.Migration

  def change do
    create table(:sauna_tile_orders, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :payment_id,
          references(:payments,
            column: :id,
            type: :binary_id,
            on_delete: :restrict
          ),
          null: true

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :nilify_all)

      # "donation" (created when a qualifying donation is booked) or "admin"
      # (issued by an admin, e.g. for a donor whose gifts add up to the minimum).
      add :source, :string, null: false, default: "donation"
      add :admin_note, :text

      add :issued_by_id,
          references(:users, column: :id, type: :binary_id, on_delete: :nilify_all)

      add :donor_name, :string
      add :donor_email, :string
      add :token, :string, null: false
      add :tile_tier, :string, null: false
      add :status, :string, null: false, default: "pending_design"
      add :clip_art, :string
      add :line_1, :string, null: false, default: ""
      add :line_2, :string, null: false, default: ""
      add :line_3, :string, null: false, default: ""
      add :submitted_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:sauna_tile_orders, [:payment_id])
    create unique_index(:sauna_tile_orders, [:token])
    create index(:sauna_tile_orders, [:user_id])
    create index(:sauna_tile_orders, [:status])
  end
end
