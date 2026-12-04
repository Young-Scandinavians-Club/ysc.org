defmodule Ysc.Bookings.CheckInSignature do
  @moduledoc """
  One person's electronic signature on the property waiver/rules, captured on
  the kiosk in place of the paper sign-in book.

  Rows are append-only (a database trigger rejects UPDATEs). `record_hash` is a
  SHA-256 over the signature's canonical fields for tamper evidence.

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

    belongs_to :check_in, Ysc.Bookings.CheckIn
    belongs_to :waiver_version, WaiverVersion

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc """
  Builds the changeset. `check_in_id` and `waiver_version_id` are set by the
  caller (never taken from request params).
  """
  def changeset(
        signature,
        attrs,
        check_in_id,
        %WaiverVersion{} = waiver_version
      ) do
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
    |> put_change(:check_in_id, check_in_id)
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
    |> put_record_hash(waiver_version)
    |> unique_constraint(:client_signature_id)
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

  defp compute_hash(changeset, waiver_version) do
    canonical = [
      to_string(get_field(changeset, :check_in_id)),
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
