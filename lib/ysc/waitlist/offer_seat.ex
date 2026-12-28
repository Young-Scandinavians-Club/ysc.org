defmodule Ysc.Waitlist.OfferSeat do
  @moduledoc """
  One seat in a waitlist offer: a member's listed ticket, or a seat from the
  club when `listing_id` is nil. The buyer chooses the ticket type.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "waitlist_offer_seats" do
    belongs_to :offer, Ysc.Waitlist.Offer
    belongs_to :listing, Ysc.Waitlist.Listing

    field :active, :boolean, default: true

    timestamps()
  end
end
