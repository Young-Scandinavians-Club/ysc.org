defmodule Ysc.Waitlist.Listing do
  @moduledoc """
  A ticket its owner has offered to the waitlist.

  The ticket stays valid and stays theirs while `status` is `"listed"`. Other
  statuses are `"sold"`, `"withdrawn"` (by the owner, an admin, or because the
  ticket was checked in or refunded) and `"unsold"` (the event started).

  `refund_amount` and `fee_withheld` are worked out when the ticket is listed
  and again when it sells. `refund_status` is only set on sold listings:
  `"pending"`, `"refunded"` or `"failed"`.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "waitlist_listings" do
    belongs_to :ticket, Ysc.Events.Ticket
    belongs_to :event, Ysc.Events.Event
    belongs_to :ticket_tier, Ysc.Events.TicketTier
    belongs_to :user, Ysc.Accounts.User
    belongs_to :new_ticket, Ysc.Events.Ticket

    field :status, :string, default: "listed"
    # What the next buyer pays, before any discount of their own.
    field :full_price, Money.Ecto.Composite.Type, default_currency: :USD
    field :refund_amount, Money.Ecto.Composite.Type, default_currency: :USD
    field :fee_withheld, Money.Ecto.Composite.Type, default_currency: :USD
    field :listed_at, :utc_datetime_usec
    field :ended_at, :utc_datetime

    field :refund_status, :string
    field :refund_error, :string
    field :external_refund_id, :string
    field :refunded_at, :utc_datetime

    timestamps()
  end
end
