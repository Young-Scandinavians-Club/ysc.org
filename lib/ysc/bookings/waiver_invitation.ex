defmodule Ysc.Bookings.WaiverInvitation do
  @moduledoc """
  A one-person invitation to sign the property waiver on their own phone before
  arrival.

  The signing link carries a random 256-bit token. Only its SHA-256 (`token_hash`)
  is stored. The token is minted by the delivery worker at send time, goes only
  to the invitee's own email/phone, and is never shown to the member who made the
  invitation, so the member cannot sign on someone else's behalf.

  Links expire (`expires_at`) and are single use (`consumed_at`, set atomically
  when the signature is written). Re-sending mints a new token and thereby
  invalidates the previous link.

  Roles:
    * `"member"`      – the member who holds the booking
    * `"adult_guest"` – any other adult. An adult who is also the parent/legal
      guardian of children on the booking names them on the signing page.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  @roles ~w(member adult_guest)

  schema "waiver_invitations" do
    field :role, :string
    field :full_name, :string
    field :email, :string
    field :phone, :string
    field :invitee_key, :string
    field :token_hash, :string
    field :token_issued_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
    field :consumed_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    field :send_count, :integer, default: 0
    field :last_sent_at, :utc_datetime_usec
    field :email_sent_at, :utc_datetime_usec
    field :sms_sent_at, :utc_datetime_usec

    # A replacement link that has been minted but not yet delivered. It only
    # becomes the live `token_hash` once a channel delivers it, so a failed
    # re-send leaves the link the guest already has working.
    field :pending_token_hash, :string
    field :pending_token_issued_at, :utc_datetime_usec
    field :pending_expires_at, :utc_datetime_usec

    belongs_to :booking, Ysc.Bookings.Booking
    # Member invitations: the account the invitation (and its link) was issued
    # to. Survives the booking being reassigned.
    belongs_to :user, Ysc.Accounts.User

    has_many :signatures, Ysc.Bookings.CheckInSignature,
      foreign_key: :invitation_id

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc "Creates an invitation. `booking_id` is set by the caller, never cast."
  def create_changeset(invitation, attrs, booking_id) do
    invitation
    |> cast(attrs, [:role, :full_name, :email, :phone])
    |> update_change(:full_name, &squish/1)
    |> update_change(:email, &normalize_email/1)
    |> update_change(:phone, &String.trim/1)
    |> put_change(:booking_id, booking_id)
    |> validate_required([:role, :full_name])
    |> validate_inclusion(:role, @roles)
    |> validate_length(:full_name, min: 2, max: 200)
    |> validate_length(:email, max: 254)
    |> validate_length(:phone, max: 50)
    |> validate_format(:email, ~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/,
      message: "is not a valid email address"
    )
    |> validate_phone()
    |> validate_contact()
    |> put_invitee_key()
    |> unique_constraint([:booking_id, :invitee_key],
      name: :waiver_invitations_booking_invitee_live_index,
      message: "has already been invited to sign for this booking"
    )
  end

  @doc "Active = can still be used to sign (ignores expiry, which needs a clock)."
  def active?(%__MODULE__{consumed_at: nil, revoked_at: nil}), do: true
  def active?(%__MODULE__{}), do: false

  @doc "Lowercase hex SHA-256 of a link token."
  def hash_token(token) when is_binary(token) do
    :crypto.hash(:sha256, token) |> Base.encode16(case: :lower)
  end

  @doc "A fresh random URL-safe token (256 bits)."
  def generate_token do
    :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  end

  @doc "Digits-only North American number as `1XXXXXXXXXX`, or `nil`."
  def normalize_phone(nil), do: nil

  def normalize_phone(phone) do
    digits = phone |> to_string() |> String.replace(~r/\D/, "")

    case digits do
      <<"1", rest::binary-size(10)>> -> "1" <> rest
      <<rest::binary-size(10)>> -> "1" <> rest
      _ -> nil
    end
  end

  def normalize_email(nil), do: nil

  def normalize_email(email),
    do: email |> to_string() |> String.trim() |> String.downcase()

  defp squish(name), do: name |> String.trim() |> String.replace(~r/\s+/u, " ")

  defp validate_phone(changeset) do
    case get_field(changeset, :phone) do
      phone when phone in [nil, ""] ->
        changeset

      phone ->
        if normalize_phone(phone),
          do: changeset,
          else:
            add_error(changeset, :phone, "must be a 10-digit US/Canada number")
    end
  end

  defp validate_contact(changeset) do
    email = get_field(changeset, :email)
    phone = get_field(changeset, :phone)

    if blank?(email) and blank?(phone) do
      add_error(
        changeset,
        :email,
        "an email address or mobile number is required"
      )
    else
      changeset
    end
  end

  defp blank?(nil), do: true
  defp blank?(value), do: String.trim(value) == ""

  defp put_invitee_key(%Ecto.Changeset{valid?: false} = changeset),
    do: changeset

  defp put_invitee_key(changeset) do
    key =
      [
        get_field(changeset, :role),
        get_field(changeset, :full_name) |> String.downcase(),
        get_field(changeset, :email) || "",
        normalize_phone(get_field(changeset, :phone)) || ""
      ]
      |> Enum.join("|")
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    put_change(changeset, :invitee_key, key)
  end
end
