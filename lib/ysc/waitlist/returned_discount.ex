defmodule Ysc.Waitlist.ReturnedDiscount do
  @moduledoc """
  A discount given back to a member whose discounted ticket was sold through
  the waitlist.

  It keeps the original percentage, ticket tier and expiry, pays for one
  ticket, and never holds a seat. That last part is why it is not a
  `Ysc.Events.TicketReservation`, which counts against availability.

  `status` is `"available"`, `"claimed"` (an unpaid order is using it) or
  `"used"`.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "returned_ticket_discounts" do
    belongs_to :user, Ysc.Accounts.User
    belongs_to :ticket_tier, Ysc.Events.TicketTier
    belongs_to :source_ticket, Ysc.Events.Ticket
    belongs_to :ticket_order, Ysc.Tickets.TicketOrder

    field :discount_percentage, :decimal
    field :expires_at, :utc_datetime
    field :status, :string, default: "available"

    timestamps()
  end
end
