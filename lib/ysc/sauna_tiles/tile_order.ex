defmodule Ysc.SaunaTiles.TileOrder do
  @moduledoc """
  An engraved 4"x8" sauna wall tile ordered through a qualifying donation.

  The tile is engraved on a fixed grid: up to 3 lines of 23 characters,
  one character per box (spaces and punctuation each count as one). Tiles with
  clip art reserve the first 4 columns of every line for the art, leaving
  19 columns for text.

  Lifecycle (`status`):

    * `:pending_design` - the donor has been sent the link but not submitted
    * `:submitted` - the donor submitted a design; they can still edit it
    * `:finalized` - an admin locked the design for engraving; read-only

  `tile_tier` is a snapshot taken when the donation was booked: `:text_only`
  ($200+) or `:clip_art` ($250+), see `Ysc.SaunaTiles.tile_tier_for_amount/1`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @columns 23
  @art_columns 4
  @line_count 3
  @clip_arts [:nordics, :denmark, :finland, :iceland, :norway, :sweden, :usa]
  @line_fields [:line_1, :line_2, :line_3]

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]
  schema "sauna_tile_orders" do
    field :source, Ecto.Enum, values: [:donation, :admin], default: :donation
    field :admin_note, :string
    field :donor_name, :string
    field :donor_email, :string
    field :token, :string, redact: true
    field :tile_tier, Ecto.Enum, values: [:text_only, :clip_art]

    field :status, Ecto.Enum,
      values: [:pending_design, :submitted, :finalized],
      default: :pending_design

    field :clip_art, Ecto.Enum, values: @clip_arts
    field :line_1, :string, default: ""
    field :line_2, :string, default: ""
    field :line_3, :string, default: ""
    field :submitted_at, :utc_datetime

    belongs_to :payment, Ysc.Ledgers.Payment
    belongs_to :user, Ysc.Accounts.User
    belongs_to :issued_by, Ysc.Accounts.User

    timestamps()
  end

  @doc "Total columns on the tile grid."
  def columns, do: @columns

  @doc "Columns reserved for clip art at the start of every line."
  def art_columns, do: @art_columns

  @doc "Number of text lines on a tile."
  def line_count, do: @line_count

  @doc "Clip art choices, in the order of the original paper form."
  def clip_arts, do: @clip_arts

  @doc "The text line fields, in order."
  def line_fields, do: @line_fields

  @doc """
  Characters available per line.

  Takes a clip art choice (or `nil` for none): art takes 4 columns.
  """
  def max_line_length(nil), do: @columns
  def max_line_length(_clip_art), do: @columns - @art_columns

  @doc "Display name of a clip art choice."
  def clip_art_label(:nordics), do: "All Nordics"
  def clip_art_label(:denmark), do: "Denmark"
  def clip_art_label(:finland), do: "Finland"
  def clip_art_label(:iceland), do: "Iceland"
  def clip_art_label(:norway), do: "Norway"
  def clip_art_label(:sweden), do: "Sweden"
  def clip_art_label(:usa), do: "USA"
  def clip_art_label(_), do: nil

  @doc "True when the donation level allows clip art."
  def clip_art_allowed?(%__MODULE__{tile_tier: :clip_art}), do: true
  def clip_art_allowed?(_), do: false

  @doc "The text lines of an order as a list of three strings."
  def lines(%__MODULE__{} = order) do
    Enum.map(@line_fields, &(Map.get(order, &1) || ""))
  end

  @doc """
  Changeset for a new order, built when the donation is booked.

  `payment_id`, `user_id`, the donor details, `tile_tier` and `token` are set
  by the system, never from user input.
  """
  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :payment_id,
      :user_id,
      :donor_name,
      :donor_email,
      :token,
      :tile_tier
    ])
    |> validate_required([:payment_id, :token, :tile_tier])
    |> unique_constraint(:payment_id)
    |> unique_constraint(:token)
    |> foreign_key_constraint(:payment_id)
  end

  @doc """
  Changeset for a tile an admin issues, with or without a donation behind it
  (a donor whose gifts add up to a minimum, or a tile to try the editor).

  `attrs` is what the admin types: name, email (optional), tile type and a
  required note saying why. `system` holds what the system sets and a form
  must never: `:token`, `:payment_id`, `:user_id`, `:issued_by_id`.
  """
  def admin_create_changeset(attrs, system \\ %{token: "preview"}) do
    %__MODULE__{source: :admin}
    |> struct(system)
    |> cast(attrs, [:donor_name, :donor_email, :tile_tier, :admin_note])
    |> update_change(:donor_name, &String.trim/1)
    |> update_change(:donor_email, &String.trim/1)
    |> update_change(:admin_note, &String.trim/1)
    |> validate_required([:donor_name, :tile_tier, :admin_note, :token])
    |> validate_length(:donor_name, max: 160)
    |> validate_length(:donor_email, max: 160)
    |> validate_length(:admin_note, max: 500)
    |> validate_format(:donor_email, ~r/^[^\s@]+@[^\s@]+$/,
      message: "must be an email address"
    )
    |> unique_constraint(:token)
    |> unique_constraint(:payment_id,
      message: "already has a tile order (use Resend link below)"
    )
    |> foreign_key_constraint(:payment_id)
  end

  @doc """
  Changeset for the donor's design form.

  Enforces the grid: each line fits the text area (narrower when clip art is
  chosen), clip art only on `:clip_art` tiles, and at least one line of text.
  Trailing spaces are dropped; they cannot be seen on the tile.
  """
  def design_changeset(%__MODULE__{} = order, attrs) do
    order
    |> cast(attrs, @line_fields ++ [:clip_art])
    |> normalize_lines()
    |> validate_clip_art_allowed()
    |> validate_lines()
    |> validate_some_text()
  end

  @doc "Changeset that records a submitted design."
  def submit_changeset(%__MODULE__{} = order, attrs, %DateTime{} = now) do
    order
    |> design_changeset(attrs)
    |> put_change(:status, :submitted)
    |> put_change(:submitted_at, DateTime.truncate(now, :second))
  end

  defp normalize_lines(changeset) do
    Enum.reduce(@line_fields, changeset, fn field, acc ->
      value = get_field(acc, field) |> to_string() |> String.trim_trailing()
      put_change(acc, field, value)
    end)
  end

  defp validate_clip_art_allowed(changeset) do
    order = changeset.data

    if get_field(changeset, :clip_art) && not clip_art_allowed?(order) do
      add_error(
        changeset,
        :clip_art,
        "is only available with a donation of $250 or more"
      )
    else
      changeset
    end
  end

  defp validate_lines(changeset) do
    max = max_line_length(get_field(changeset, :clip_art))

    Enum.reduce(@line_fields, changeset, fn field, acc ->
      value = get_field(acc, field) |> to_string()

      cond do
        Regex.match?(~r/[\p{Cc}]/u, value) ->
          add_error(
            acc,
            field,
            "can't contain line breaks or control characters"
          )

        String.length(value) > max ->
          add_error(acc, field, "is too long (maximum is #{max} characters)")

        true ->
          acc
      end
    end)
  end

  defp validate_some_text(changeset) do
    blank? =
      Enum.all?(@line_fields, fn field ->
        changeset |> get_field(field) |> to_string() |> String.trim() == ""
      end)

    if blank? do
      add_error(changeset, :line_1, "needs some text on at least one line")
    else
      changeset
    end
  end
end
