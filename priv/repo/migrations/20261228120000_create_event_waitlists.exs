defmodule Ysc.Repo.Migrations.CreateEventWaitlists do
  use Ecto.Migration

  def change do
    alter table(:events) do
      add :waitlist_enabled, :boolean, null: false, default: false
    end

    alter table(:ticket_tiers) do
      # Set the first time the tier sells out (or the event fills up) while the
      # waitlist is on. From then on the waitlist stays open until the event.
      add :waitlist_opened_at, :utc_datetime
      # Last time the club put seats back for this tier (refund, more capacity).
      add :waitlist_seats_freed_at, :utc_datetime_usec
    end

    create table(:waitlist_entries, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :event_id,
          references(:events, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :ticket_tier_id,
          references(:ticket_tiers, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :quantity, :integer, null: false
      add :quantity_bought, :integer, null: false, default: 0
      add :accept_fewer, :boolean, null: false, default: true
      add :status, :string, null: false, default: "waiting"
      add :joined_at, :utc_datetime_usec, null: false
      add :declined_at, :utc_datetime_usec
      add :passed_over_at, :utc_datetime_usec

      timestamps()
    end

    create unique_index(:waitlist_entries, [:ticket_tier_id, :user_id],
             where: "status = 'waiting'",
             name: :waitlist_entries_one_waiting_per_member
           )

    create index(:waitlist_entries, [:event_id, :status, :joined_at])
    create index(:waitlist_entries, [:user_id])

    create constraint(:waitlist_entries, :waitlist_entries_quantity_valid,
             check: "quantity > 0 AND quantity_bought >= 0 AND quantity_bought <= quantity"
           )

    create table(:waitlist_offers, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :entry_id,
          references(:waitlist_entries,
            column: :id,
            type: :binary_id,
            on_delete: :delete_all
          ),
          null: false

      add :event_id,
          references(:events, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :ticket_tier_id,
          references(:ticket_tiers, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :quantity, :integer, null: false
      add :status, :string, null: false, default: "open"
      add :expires_at, :utc_datetime, null: false
      add :ended_at, :utc_datetime

      # The unpaid order of a checkout in progress. Cleared when it is abandoned.
      add :checkout_order_id,
          references(:ticket_orders,
            column: :id,
            type: :binary_id,
            on_delete: :nilify_all
          )

      timestamps()
    end

    create unique_index(:waitlist_offers, [:entry_id],
             where: "status = 'open'",
             name: :waitlist_offers_one_open_per_entry
           )

    create index(:waitlist_offers, [:event_id, :status])
    create index(:waitlist_offers, [:ticket_tier_id])
    create index(:waitlist_offers, [:user_id])
    create index(:waitlist_offers, [:checkout_order_id])
    create index(:waitlist_offers, [:expires_at], where: "status = 'open'")

    create table(:waitlist_listings, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :ticket_id,
          references(:tickets, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :event_id,
          references(:events, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :ticket_tier_id,
          references(:ticket_tiers, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :status, :string, null: false, default: "listed"
      add :full_price, :money_with_currency, null: false
      add :refund_amount, :money_with_currency, null: false
      add :fee_withheld, :money_with_currency, null: false
      add :listed_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime

      add :new_ticket_id,
          references(:tickets, column: :id, type: :binary_id, on_delete: :nilify_all)

      add :refund_status, :string
      add :refund_error, :text
      add :external_refund_id, :string
      add :refunded_at, :utc_datetime

      timestamps()
    end

    create unique_index(:waitlist_listings, [:ticket_id],
             where: "status IN ('listed', 'sold')",
             name: :waitlist_listings_one_live_per_ticket
           )

    create index(:waitlist_listings, [:event_id, :status])
    create index(:waitlist_listings, [:ticket_tier_id, :status])
    create index(:waitlist_listings, [:user_id])
    create index(:waitlist_listings, [:new_ticket_id])
    create index(:waitlist_listings, [:external_refund_id])

    # One row per seat in an offer. `listing_id` is NULL for a seat that comes
    # from the club (a refunded ticket or added capacity).
    create table(:waitlist_offer_seats, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :offer_id,
          references(:waitlist_offers,
            column: :id,
            type: :binary_id,
            on_delete: :delete_all
          ),
          null: false

      add :listing_id,
          references(:waitlist_listings,
            column: :id,
            type: :binary_id,
            on_delete: :delete_all
          )

      add :price, :money_with_currency, null: false
      # False once the offer ends, which lets the listing go into a new offer.
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create index(:waitlist_offer_seats, [:offer_id])

    create unique_index(:waitlist_offer_seats, [:listing_id],
             where: "active",
             name: :waitlist_offer_seats_one_active_per_listing
           )

    create index(:waitlist_offer_seats, [:listing_id],
             name: :waitlist_offer_seats_listing_history
           )

    # Discounts handed back to members whose discounted ticket was sold. They
    # lower the price of one ticket and never hold a seat.
    create table(:returned_ticket_discounts, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :ticket_tier_id,
          references(:ticket_tiers, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :source_ticket_id,
          references(:tickets, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :discount_percentage, :decimal, null: false
      add :expires_at, :utc_datetime
      add :status, :string, null: false, default: "available"

      add :ticket_order_id,
          references(:ticket_orders,
            column: :id,
            type: :binary_id,
            on_delete: :nilify_all
          )

      timestamps()
    end

    create unique_index(:returned_ticket_discounts, [:source_ticket_id])
    create index(:returned_ticket_discounts, [:user_id, :ticket_tier_id, :status])
    create index(:returned_ticket_discounts, [:ticket_tier_id])
    create index(:returned_ticket_discounts, [:ticket_order_id])

    alter table(:ticket_orders) do
      add :waitlist_offer_id,
          references(:waitlist_offers,
            column: :id,
            type: :binary_id,
            on_delete: :nilify_all
          )
    end

    create index(:ticket_orders, [:waitlist_offer_id])

    alter table(:tickets) do
      # The ticket this one replaces once it is paid for. Until then the seat is
      # already counted by the old ticket.
      add :replaces_ticket_id,
          references(:tickets, column: :id, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:tickets, [:replaces_ticket_id])
  end
end
