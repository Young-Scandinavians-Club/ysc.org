defmodule Ysc.Waitlist.Offer do
  @moduledoc """
  Tickets held for one member on the waitlist until `expires_at`.

  `status` is `"open"`, then one of `"accepted"` (paid), `"declined"`,
  `"expired"` (ran out), `"cancelled"` (the ticket was withdrawn, or an admin
  ended it) or `"closed"` (the event started or was cancelled).

  `checkout_order_id` is the unpaid order while the member is in checkout.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "waitlist_offers" do
    belongs_to :entry, Ysc.Waitlist.Entry
    belongs_to :event, Ysc.Events.Event
    belongs_to :ticket_tier, Ysc.Events.TicketTier
    belongs_to :user, Ysc.Accounts.User
    belongs_to :checkout_order, Ysc.Tickets.TicketOrder

    field :quantity, :integer
    field :status, :string, default: "open"
    field :expires_at, :utc_datetime
    field :ended_at, :utc_datetime

    has_many :seats, Ysc.Waitlist.OfferSeat

    timestamps()
  end

  @doc "True while the member is paying, which keeps the offer alive past its end."
  def in_checkout?(%__MODULE__{checkout_order_id: id}), do: not is_nil(id)
end
