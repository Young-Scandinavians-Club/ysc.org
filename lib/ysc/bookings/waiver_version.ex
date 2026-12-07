defmodule Ysc.Bookings.WaiverVersion do
  @moduledoc """
  The exact waiver/rules text a kiosk displayed when people signed in, keyed by
  the SHA-256 of that text.

  Rows are append-only (enforced by a database trigger). The server recomputes
  the hash from `body`, so a stored row always proves which text was shown.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "waiver_versions" do
    field :sha256, :string
    field :version, :string
    field :body, :string
    field :kind, :string, default: "waiver"

    timestamps(type: :utc_datetime)
  end

  @doc "Lowercase hex SHA-256 of the UTF-8 bytes of `text`."
  @spec hash(String.t()) :: String.t()
  def hash(text) when is_binary(text) do
    :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
  end

  def changeset(waiver_version, attrs \\ %{}) do
    waiver_version
    |> cast(attrs, [:sha256, :version, :body, :kind])
    |> validate_required([:sha256, :version, :body])
    |> validate_length(:version, max: 100)
    |> validate_inclusion(:kind, ["waiver", "host_agreement"])
    |> validate_format(:sha256, ~r/\A[0-9a-f]{64}\z/)
    |> validate_hash_matches_body()
    |> unique_constraint(:sha256)
  end

  defp validate_hash_matches_body(changeset) do
    sha256 = get_field(changeset, :sha256)
    body = get_field(changeset, :body)

    if is_binary(sha256) and is_binary(body) and hash(body) != sha256 do
      add_error(
        changeset,
        :sha256,
        "does not match the SHA-256 of the waiver text"
      )
    else
      changeset
    end
  end
end
