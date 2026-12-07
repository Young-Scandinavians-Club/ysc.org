defmodule Ysc.Bookings.CheckInSignature do
  @moduledoc """
  One person's electronic signature on the property waiver/rules, captured on
  the kiosk in place of the paper sign-in book.

  Rows are append-only (a database trigger rejects UPDATEs). `record_hash` is a
  SHA-256 over the signature's canonical fields for tamper evidence.

  A signature belongs to either a kiosk `check_in` (`source: "kiosk"`) or, when
  signed on the person's phone before arrival, directly to the `booking`
  (`source: "pre_arrival"`, with the `invitation` that authorised it). Both are
  found by `Ysc.Bookings.find_waiver_coverage/3`.

  Roles:
    * `"member"`          – the member who holds the booking (adult)
    * `"adult_guest"`     – any other adult (18+); nobody can sign for another adult
    * `"parent_guardian"` – a parent or legal guardian signing for the listed minors
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Ysc.Bookings.WaiverVersion

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  @roles ~w(member adult_guest parent_guardian)

  schema "check_in_signatures" do
    field :client_signature_id, :string
    field :role, :string
    field :full_name, :string
    field :email, :string
    field :phone, :string
    field :receipt_email, :string
    field :signature_strokes, {:array, :string}, default: []
    field :signature_width, :integer
    field :signature_height, :integer
    field :minors, {:array, :map}, default: []
    field :consent_electronic, :boolean, default: false
    field :liability_release_acknowledged, :boolean, default: false
    field :signed_at, :utc_datetime_usec
    field :kiosk_device_id, :string
    field :record_hash, :string
    field :source, :string, default: "kiosk"
    field :signed_ip, :string
    field :signed_user_agent, :string

    belongs_to :check_in, Ysc.Bookings.CheckIn
    belongs_to :booking, Ysc.Bookings.Booking
    # The member account that signed (role "member" only), snapshotted at
    # signing time so coverage never follows a booking to a new owner.
    belongs_to :user, Ysc.Accounts.User
    belongs_to :invitation, Ysc.Bookings.WaiverInvitation
    belongs_to :waiver_version, WaiverVersion

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc """
  Builds the changeset. `check_in_id`, `waiver_version_id` and `user_id` (the
  signing member's account, only kept for the `"member"` role) are set by the
  caller, never taken from request params.
  """
  def changeset(
        signature,
        attrs,
        check_in_id,
        %WaiverVersion{} = waiver_version,
        user_id \\ nil
      ) do
    signature
    |> build(attrs, waiver_version)
    |> put_change(:check_in_id, check_in_id)
    |> put_signer(user_id)
    |> put_change(:source, "kiosk")
    |> finalize(waiver_version)
  end

  @doc """
  Changeset for a signature made on the person's own phone before arrival. The
  caller supplies the booking and invitation (never from request params); the
  server stamps `signed_at`. `audit` takes `:ip`, `:user_agent` and, for a
  member signature, `:user_id` (the account the invitation was issued to).
  """
  def pre_arrival_changeset(
        signature,
        attrs,
        booking_id,
        invitation_id,
        %WaiverVersion{} = waiver_version,
        audit \\ %{}
      ) do
    signature
    |> build(attrs, waiver_version)
    |> put_change(:booking_id, booking_id)
    |> put_change(:invitation_id, invitation_id)
    |> put_signer(audit[:user_id])
    |> put_change(:source, "pre_arrival")
    |> put_change(:signed_ip, truncate(audit[:ip], 64))
    |> put_change(:signed_user_agent, truncate(audit[:user_agent], 500))
    |> finalize(waiver_version)
  end

  defp put_signer(changeset, user_id) do
    if get_field(changeset, :role) == "member" and not is_nil(user_id),
      do: put_change(changeset, :user_id, user_id),
      else: changeset
  end

  defp truncate(nil, _), do: nil
  defp truncate(value, max), do: value |> to_string() |> String.slice(0, max)

  defp build(signature, attrs, %WaiverVersion{} = waiver_version) do
    signature
    |> cast(attrs, [
      :client_signature_id,
      :role,
      :full_name,
      :email,
      :phone,
      :receipt_email,
      :signature_strokes,
      :signature_width,
      :signature_height,
      :minors,
      :consent_electronic,
      :liability_release_acknowledged,
      :signed_at,
      :kiosk_device_id
    ])
    |> update_change(:full_name, &String.trim/1)
    |> put_change(:waiver_version_id, waiver_version.id)
    |> validate_required([
      :client_signature_id,
      :role,
      :full_name,
      :signature_strokes,
      :signature_width,
      :signature_height,
      :signed_at
    ])
    |> validate_inclusion(:role, @roles)
    |> validate_length(:full_name, min: 2, max: 200)
    |> validate_length(:client_signature_id, min: 8, max: 64)
    |> validate_length(:email, max: 254)
    |> validate_length(:phone, max: 50)
    |> validate_length(:receipt_email, max: 254)
    |> validate_format(:email, ~r/\A[^\s@]+@[^\s@]+\z/)
    |> validate_format(:receipt_email, ~r/\A[^\s@]+@[^\s@]+\z/)
    |> validate_number(:signature_width, greater_than: 0)
    |> validate_number(:signature_height, greater_than: 0)
    |> require_true(:consent_electronic, "must consent to sign electronically")
    |> require_true(
      :liability_release_acknowledged,
      "must acknowledge the liability release"
    )
    |> validate_strokes()
    |> validate_minors()
  end

  defp finalize(changeset, waiver_version) do
    changeset
    |> put_record_hash(waiver_version)
    |> unique_constraint(:client_signature_id)
    |> check_constraint(:check_in_id,
      name: :check_in_signatures_scope,
      message: "must belong to a check-in or a booking, not both or neither"
    )
  end

  # Ecto validate_acceptance only validates when the param was supplied, so make
  # absence an error too: consent must be affirmatively recorded.
  defp require_true(changeset, field, message) do
    if get_field(changeset, field) == true do
      changeset
    else
      add_error(changeset, field, message)
    end
  end

  defp validate_strokes(changeset) do
    case get_field(changeset, :signature_strokes) do
      strokes when is_list(strokes) and strokes != [] ->
        if Enum.any?(strokes, &(String.trim(&1) == "")) do
          add_error(
            changeset,
            :signature_strokes,
            "must not contain empty strokes"
          )
        else
          changeset
        end

      _ ->
        add_error(
          changeset,
          :signature_strokes,
          "a drawn signature is required"
        )
    end
  end

  defp validate_minors(changeset) do
    role = get_field(changeset, :role)
    minors = get_field(changeset, :minors) || []

    cond do
      role == "parent_guardian" and minors == [] ->
        add_error(
          changeset,
          :minors,
          "a parent/guardian signature must list the minors"
        )

      role != "parent_guardian" and minors != [] ->
        add_error(
          changeset,
          :minors,
          "only a parent/guardian may sign for minors"
        )

      not Enum.all?(minors, &valid_minor?/1) ->
        add_error(changeset, :minors, "each minor needs a first and last name")

      true ->
        changeset
    end
  end

  defp valid_minor?(%{"first_name" => f, "last_name" => l})
       when is_binary(f) and is_binary(l),
       do: String.trim(f) != "" and String.trim(l) != ""

  defp valid_minor?(_), do: false

  defp put_record_hash(%Ecto.Changeset{valid?: false} = changeset, _),
    do: changeset

  defp put_record_hash(changeset, waiver_version) do
    put_change(changeset, :record_hash, compute_hash(changeset, waiver_version))
  end

  # Kiosk signatures keep hashing the bare check-in id (as before); web
  # signatures hash the booking and invitation they belong to.
  defp scope_key(changeset) do
    case get_field(changeset, :check_in_id) do
      nil ->
        "booking:#{get_field(changeset, :booking_id)}:#{get_field(changeset, :invitation_id)}"

      check_in_id ->
        to_string(check_in_id)
    end
  end

  defp compute_hash(changeset, waiver_version) do
    canonical = [
      scope_key(changeset),
      get_field(changeset, :client_signature_id),
      get_field(changeset, :role),
      get_field(changeset, :full_name),
      waiver_version.sha256,
      DateTime.to_iso8601(get_field(changeset, :signed_at)),
      get_field(changeset, :signature_strokes),
      get_field(changeset, :minors)
    ]

    :crypto.hash(:sha256, Jason.encode!(canonical))
    |> Base.encode16(case: :lower)
  end
end
