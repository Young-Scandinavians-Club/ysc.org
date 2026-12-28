defmodule Ysc.Waitlist.Entry do
  @moduledoc """
  A member's place in line for one ticket tier.

  `status` is one of:

    * `"waiting"` - in line
    * `"fulfilled"` - bought every ticket they asked for
    * `"left"` - left on their own, or declined an offer and left
    * `"removed"` - removed by an admin
    * `"expired"` - let an offer run out
    * `"closed"` - still waiting when the waitlist closed
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(waiting fulfilled left removed expired closed)

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "waitlist_entries" do
    belongs_to :event, Ysc.Events.Event
    belongs_to :ticket_tier, Ysc.Events.TicketTier
    belongs_to :user, Ysc.Accounts.User

    field :quantity, :integer
    field :quantity_bought, :integer, default: 0
    # True: "I'll take fewer if that's all there is". False: all or nothing.
    field :accept_fewer, :boolean, default: true
    field :status, :string, default: "waiting"
    field :joined_at, :utc_datetime_usec
    # Set when they turn down an offer but keep their place, so the same
    # tickets are not offered to them again.
    field :declined_at, :utc_datetime_usec
    # Set when the one "you were passed over" email was sent.
    field :passed_over_at, :utc_datetime_usec

    timestamps()
  end

  @doc "Changeset for the member's own choices: how many, and whether fewer is fine."
  def choices_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:quantity, :accept_fewer])
    |> validate_required([:quantity, :accept_fewer])
    |> validate_number(:quantity, greater_than: 0)
    |> validate_not_below_bought()
    |> unique_constraint([:ticket_tier_id, :user_id],
      name: :waitlist_entries_one_waiting_per_member,
      message: "is already on this waitlist"
    )
  end

  def status_changeset(entry, status) when status in @statuses do
    change(entry, status: status)
  end

  @doc "How many tickets the member still needs."
  def needed(%__MODULE__{quantity: quantity, quantity_bought: bought}),
    do: quantity - bought

  defp validate_not_below_bought(changeset) do
    bought = get_field(changeset, :quantity_bought) || 0

    validate_change(changeset, :quantity, fn :quantity, quantity ->
      if quantity > bought do
        []
      else
        [quantity: "must be more than the #{bought} you already bought"]
      end
    end)
  end
end
