defmodule Ysc.Bookings.CheckIn do
  @moduledoc """
  CheckIn schema and changesets.

  Represents a property check-in that can reference multiple bookings.
  `client_check_in_id` is an idempotency key supplied by the kiosk so that
  replaying a queued (offline) check-in never creates a duplicate.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "check_ins" do
    field :rules_agreed, :boolean, default: false
    field :checked_in_at, :utc_datetime
    field :client_check_in_id, :string
    field :kiosk_device_id, :string

    many_to_many :bookings, Ysc.Bookings.Booking,
      join_through: Ysc.Bookings.CheckInBooking

    has_many :check_in_vehicles, Ysc.Bookings.CheckInVehicle,
      foreign_key: :check_in_id

    has_many :signatures, Ysc.Bookings.CheckInSignature,
      foreign_key: :check_in_id

    has_many :arrivals, Ysc.Bookings.CheckInArrival, foreign_key: :check_in_id

    timestamps(type: :utc_datetime)
  end

  @doc """
  Creates a changeset for the CheckIn schema.
  """
  def changeset(check_in, attrs \\ %{}) do
    check_in
    |> cast(attrs, [
      :rules_agreed,
      :checked_in_at,
      :client_check_in_id,
      :kiosk_device_id
    ])
    |> validate_required([:rules_agreed, :checked_in_at])
    |> validate_length(:client_check_in_id, min: 8, max: 64)
    |> validate_length(:kiosk_device_id, max: 100)
    |> unique_constraint(:client_check_in_id)
    |> put_checked_in_at()
  end

  defp put_checked_in_at(changeset) do
    case get_change(changeset, :checked_in_at) do
      nil ->
        put_change(changeset, :checked_in_at, DateTime.utc_now())

      _ ->
        changeset
    end
  end
end
