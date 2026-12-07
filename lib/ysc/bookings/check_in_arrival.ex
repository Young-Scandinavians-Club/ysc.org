defmodule Ysc.Bookings.CheckInArrival do
  @moduledoc """
  One adult's arrival for one stay (the per-visit headcount behind emergency
  evacuations, occupancy limits and TOT/audit logs).

  `kind`:
    * `"signed"`    – the person signed the waiver during this check-in
    * `"returning"` – the person confirmed arrival against an earlier signature
      that is still valid (current waiver version, within 12 months)

  `signature_id` always points at the signature that covers the person. For the
  booking member, `host_agreement_acknowledged` records the per-visit host
  responsibility agreement. Rows are append-only (database trigger).

  Each arrival also marks the person individually: `booking_guest_id` is the
  guest on the booking's guest list they were matched to (nil when they signed
  under a name nobody listed) and `user_id` is the member account, set only for
  the booking member's own arrival.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "check_in_arrivals" do
    field :client_arrival_id, :string
    field :kind, :string
    field :role, :string
    field :full_name, :string
    field :host_agreement_acknowledged, :boolean, default: false
    field :arrived_at, :utc_datetime_usec
    field :kiosk_device_id, :string

    belongs_to :check_in, Ysc.Bookings.CheckIn
    belongs_to :signature, Ysc.Bookings.CheckInSignature
    belongs_to :host_agreement_version, Ysc.Bookings.WaiverVersion
    belongs_to :booking_guest, Ysc.Bookings.BookingGuest
    belongs_to :user, Ysc.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(arrival, attrs) do
    arrival
    |> cast(attrs, [
      :client_arrival_id,
      :kind,
      :role,
      :full_name,
      :host_agreement_acknowledged,
      :arrived_at,
      :kiosk_device_id,
      :check_in_id,
      :signature_id,
      :host_agreement_version_id,
      :booking_guest_id,
      :user_id
    ])
    |> validate_required([
      :client_arrival_id,
      :kind,
      :role,
      :full_name,
      :arrived_at,
      :check_in_id,
      :signature_id
    ])
    |> validate_inclusion(:kind, ["signed", "returning"])
    |> validate_inclusion(:role, ["member", "adult_guest", "parent_guardian"])
    |> validate_length(:client_arrival_id, min: 3, max: 80)
    |> unique_constraint(:client_arrival_id)
  end
end
