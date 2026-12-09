defmodule Ysc.SaunaTiles do
  @moduledoc """
  Engraved sauna tiles for the Tahoe cabin sauna fundraiser.

  Donors who give enough through a donation Payment Link may order a custom
  4"x8" tile for the sauna wall:

    * $200 or more: text only
    * $250 or more: text plus country clip art

  One tile order per qualifying donation. The order is created when the
  donation is booked (see `Ysc.Donations`) and the donor opens it from the
  emailed link, `/sauna-tiles/:token`. The token is a random secret stored on
  the order and is the only credential: donors may have no YSC account, and a
  token never opens any order but its own. The link has no time limit (the
  campaign is long and donors come back to it); it turns read-only once an
  admin finalizes the order.
  """

  import Ecto.Query, warn: false

  alias Ysc.Ledgers.Payment
  alias Ysc.Repo
  alias Ysc.SaunaTiles.TileOrder

  @text_only_minimum Money.new(:USD, 200)
  @clip_art_minimum Money.new(:USD, 250)
  @token_bytes 32

  @doc "Minimum donation for a text-only tile."
  def text_only_minimum, do: @text_only_minimum

  @doc "Minimum donation for a tile with clip art."
  def clip_art_minimum, do: @clip_art_minimum

  @doc """
  The tile a donation of `amount` entitles the donor to.

  Returns `:clip_art` ($250.00 or more), `:text_only` ($200.00 or more) or
  `nil`.

  ## Examples

      iex> Ysc.SaunaTiles.tile_tier_for_amount(Money.new(:USD, "199.99"))
      nil

      iex> Ysc.SaunaTiles.tile_tier_for_amount(Money.new(:USD, 200))
      :text_only

      iex> Ysc.SaunaTiles.tile_tier_for_amount(Money.new(:USD, 250))
      :clip_art
  """
  def tile_tier_for_amount(%Money{currency: :USD} = amount) do
    cond do
      Money.compare(amount, @clip_art_minimum) != :lt -> :clip_art
      Money.compare(amount, @text_only_minimum) != :lt -> :text_only
      true -> nil
    end
  end

  def tile_tier_for_amount(_), do: nil

  @doc """
  Creates the tile order for a booked donation when it qualifies.

  `donor` is `%{user_id: ..., name: ..., email: ...}`. Idempotent: a payment
  has at most one order, and calling this again returns the existing one.

  Returns `{:ok, order}` or `:none` when the donation is below the minimum.
  """
  def ensure_order_for_donation(%Payment{} = payment, donor)
      when is_map(donor) do
    case tile_tier_for_amount(payment.amount) do
      nil ->
        :none

      tier ->
        attrs = %{
          payment_id: payment.id,
          user_id: Map.get(donor, :user_id) || payment.user_id,
          donor_name: Map.get(donor, :name),
          donor_email: Map.get(donor, :email),
          token: generate_token(),
          tile_tier: tier
        }

        attrs
        |> TileOrder.create_changeset()
        |> Repo.insert(
          on_conflict: :nothing,
          conflict_target: :payment_id
        )
        |> case do
          {:ok, _} -> {:ok, get_order_by_payment_id(payment.id)}
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  @doc """
  Creates a tile order for someone without a donation (an admin adding a tile
  on the club's behalf, or trying out the editor). `attrs` takes `:donor_name`,
  `:donor_email` (optional) and `:tile_tier` (`:text_only` or `:clip_art`).
  The order has no payment, and its design page works like any other.
  """
  def create_admin_order(attrs) when is_map(attrs) do
    attrs
    |> Map.put(:token, generate_token())
    |> TileOrder.admin_create_changeset()
    |> Repo.insert()
  end

  @doc "The order for a payment, or `nil`."
  def get_order_by_payment_id(payment_id) do
    Repo.one(from o in TileOrder, where: o.payment_id == ^payment_id)
  end

  @doc """
  Finds an order by its link token, with the payment loaded.

  Returns `nil` for anything that is not an existing token.
  """
  def get_order_by_token(token)
      when is_binary(token) and byte_size(token) > 0 do
    Repo.one(
      from o in TileOrder,
        where: o.token == ^token,
        preload: [:payment]
    )
  end

  def get_order_by_token(_), do: nil

  @doc "Absolute URL of a donor's design page."
  def design_url(%TileOrder{token: token}) do
    YscWeb.Endpoint.url() <> "/sauna-tiles/" <> token
  end

  @doc "True while the donor may still change the design."
  def editable?(%TileOrder{status: status}), do: status != :finalized

  @doc "Changeset for the design form (live validation and preview)."
  def change_design(%TileOrder{} = order, attrs \\ %{}) do
    TileOrder.design_changeset(order, attrs)
  end

  @doc """
  Saves the donor's design and marks the order submitted.

  Can be repeated until an admin finalizes the order, then returns
  `{:error, :finalized}`.
  """
  def submit_design(%TileOrder{status: :finalized}, _attrs),
    do: {:error, :finalized}

  def submit_design(%TileOrder{id: id}, attrs) do
    # Re-read so a finalize that happened while the donor was editing wins.
    case Repo.get(TileOrder, id) do
      %TileOrder{status: :finalized} ->
        {:error, :finalized}

      %TileOrder{} = fresh ->
        fresh
        |> TileOrder.submit_changeset(attrs, DateTime.utc_now())
        |> Repo.update()
    end
  end

  @doc """
  Locks every submitted order for engraving. Returns the number finalized.
  """
  def finalize_submitted_orders do
    {count, _} =
      Repo.update_all(
        from(o in TileOrder, where: o.status == :submitted),
        set: [status: :finalized, updated_at: DateTime.utc_now(:second)]
      )

    count
  end

  @doc "Order counts by status, for the admin settings page."
  def counts_by_status do
    counts =
      Repo.all(
        from o in TileOrder, group_by: o.status, select: {o.status, count(o.id)}
      )
      |> Map.new()

    %{
      pending_design: Map.get(counts, :pending_design, 0),
      submitted: Map.get(counts, :submitted, 0),
      finalized: Map.get(counts, :finalized, 0)
    }
  end

  @doc """
  Every order with its payment and user, oldest first, for the admin export.
  """
  def list_orders_for_export do
    Repo.all(list_orders_for_export_query())
  end

  @doc false
  def list_orders_for_export_query do
    from o in TileOrder,
      order_by: [asc: o.inserted_at, asc: o.id],
      preload: [:payment, user: :billing_address]
  end

  @doc false
  def ci_query_explain_query do
    token =
      Base.url_encode64(Ysc.Ci.QueryExplain.Fixtures.token(), padding: false)

    from o in TileOrder, where: o.token == ^token, preload: [:payment]
  end

  defp generate_token do
    @token_bytes
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end
end
