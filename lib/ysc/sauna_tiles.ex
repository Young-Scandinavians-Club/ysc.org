defmodule Ysc.SaunaTiles do
  @moduledoc """
  Thank-you tiles for Tahoe Kitchen Fund donors.

  Donors who give enough to the Tahoe Kitchen Fund (a Stripe Payment Link
  donation) earn an engraved 4"x8" tile for the wall of the Tahoe cabin sauna.
  The money goes to the kitchen fund; the tile is only a thank-you displayed in
  the sauna. Other funds get the thank-you email but no tile.

    * $200 or more in one donation: text only
    * $250 or more in one donation: text plus country clip art

  The qualifying funds are the income account names in
  `config :ysc, :sauna_tile_funds` (default `["Tahoe Kitchen Fund"]`), matched
  against the account stored on the payment, case-insensitively.

  One tile order per qualifying donation. The order is created when the
  donation is booked (see `Ysc.Donations`) and the donor opens it from the
  emailed link, `/sauna-tiles/:token`. The token is a random secret stored on
  the order and is the only credential: donors may have no YSC account, and a
  token never opens any order but its own. The link has no time limit (the
  campaign is long and donors come back to it); it turns read-only once an
  admin finalizes the order.

  Donors whose gifts only add up to the minimum can be issued a tile by an
  admin (`issue_manual_order/3`), who checks the combined total.
  """

  import Ecto.Query, warn: false

  alias Ysc.Accounts
  alias Ysc.Ledgers.LedgerEntry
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

  @default_funds ["Tahoe Kitchen Fund"]

  @doc "Income account names whose donations earn a tile."
  def tile_funds do
    Application.get_env(:ysc, :sauna_tile_funds, @default_funds)
  end

  @doc """
  True when the payment is a donation to a fund that earns tiles. The fund is
  the QuickBooks income account stored on the payment
  (`Ysc.Stripe.DonationPaymentLink.payment_link_fund/1`).
  """
  def tile_fund?(%Payment{} = payment) do
    case Ysc.Stripe.DonationPaymentLink.payment_link_fund(payment) do
      %{account: account} -> normalize_fund(account) in tile_fund_names()
      nil -> false
    end
  end

  def tile_fund?(_), do: false

  defp tile_fund_names, do: Enum.map(tile_funds(), &normalize_fund/1)
  defp normalize_fund(name), do: name |> String.trim() |> String.downcase()

  @doc """
  Creates the tile order for a booked donation when it qualifies.

  `donor` is `%{user_id: ..., name: ..., email: ...}`. Idempotent: a payment
  has at most one order, and calling this again returns the existing one.

  Returns `{:ok, order}`, or `:none` when the donation is below the minimum or
  not to a fund that earns tiles.
  """
  def ensure_order_for_donation(%Payment{} = payment, donor)
      when is_map(donor) do
    case tile_fund?(payment) && tile_tier_for_amount(payment.amount) do
      tier when tier in [nil, false] ->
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
  Issues a tile order by hand, for a donor whose gifts add up to the minimum
  (the admin checks the total) or to try out the editor.

  `attrs` takes `"donor_name"`, `"donor_email"` (optional), `"tile_tier"`
  (`text_only` or `clip_art`), a required `"admin_note"` and an optional
  `"payment_id"` of one of the donor's kitchen-fund donations to link the tile
  to. The order is linked to the donor's account when there is one.

  Returns `{:ok, order}` or `{:error, changeset}`. A donation can have only one
  tile order, so linking one that already has one is an error.
  """
  def issue_manual_order(%Accounts.User{} = admin, attrs) when is_map(attrs) do
    payment = linked_payment(attrs["payment_id"])
    email = attrs["donor_email"] |> to_string() |> String.trim()

    user =
      (payment && payment.user_id && Accounts.get_user(payment.user_id)) ||
        (email != "" && Accounts.get_user_by_email(email)) || nil

    system = %{
      token: generate_token(),
      payment_id: payment && payment.id,
      user_id: user && user.id,
      issued_by_id: admin.id
    }

    attrs
    |> TileOrder.admin_create_changeset(system)
    |> check_linked_payment(attrs["payment_id"], payment)
    |> Repo.insert()
    |> case do
      {:ok, order} -> {:ok, %{order | payment: payment}}
      {:error, _} = error -> error
    end
  end

  defp linked_payment(id) when is_binary(id) and id != "" do
    case Repo.get(Payment, id) do
      %Payment{} = payment -> if tile_fund?(payment), do: payment
      nil -> nil
    end
  rescue
    Ecto.Query.CastError -> nil
  end

  defp linked_payment(_), do: nil

  # A donation id was chosen but is not a tile-fund donation.
  defp check_linked_payment(changeset, chosen, nil)
       when chosen not in [nil, ""],
       do:
         Ecto.Changeset.add_error(
           changeset,
           :payment_id,
           "is not a kitchen fund donation"
         )

  defp check_linked_payment(changeset, _chosen, _payment), do: changeset

  @doc """
  What the admin needs to issue a tile to the donor with this email: their
  account (if any), their completed donations to tile-earning funds with the
  combined total, and any tile orders already tied to them.

  Donations are found by the donor's account and by the email recorded in the
  ledger description at booking, which covers donors without an account.
  """
  def lookup_donor(email) when is_binary(email) do
    email = String.trim(email)
    user = if email != "", do: Accounts.get_user_by_email(email)
    donations = fund_donations(email, user)

    %{
      email: email,
      user: user,
      donations: donations,
      total: sum(Enum.map(donations, & &1.amount)),
      orders: donor_orders(email, user, donations)
    }
  end

  defp fund_donations("", nil), do: []

  defp fund_donations(email, user) do
    funds = tile_fund_names()
    user_ids = if user, do: [user.id], else: []
    pattern = "%<" <> escape_like(email) <> ">%"

    by_ledger_description =
      from e in LedgerEntry,
        where: ilike(e.description, ^pattern),
        select: e.payment_id

    Repo.all(
      from p in Payment,
        where: p.status == :completed,
        where:
          fragment("lower(?->>'quickbooks_income_account')", p.metadata) in ^funds,
        where:
          p.id in subquery(by_ledger_description) or p.user_id in ^user_ids,
        order_by: [asc: p.payment_date, asc: p.id]
    )
  end

  defp donor_orders(email, user, donations) do
    user_ids = if user, do: [user.id], else: []
    payment_ids = Enum.map(donations, & &1.id)
    lowered = String.downcase(email)

    Repo.all(
      from o in TileOrder,
        where:
          (^lowered != "" and fragment("lower(?)", o.donor_email) == ^lowered) or
            o.user_id in ^user_ids or o.payment_id in ^payment_ids,
        order_by: [asc: o.inserted_at],
        preload: [:payment]
    )
  end

  defp sum(amounts) do
    Enum.reduce(amounts, Money.new(:USD, 0), &Money.add!/2)
  end

  defp escape_like(value) do
    String.replace(value, ["\\", "%", "_"], fn char -> "\\" <> char end)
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
    # Hold the row through read, validation, and write so a concurrent finalize
    # or a second save cannot slip in after the status check.
    Repo.transaction(fn ->
      query = from o in TileOrder, where: o.id == ^id, lock: "FOR UPDATE"

      case Repo.one(query) do
        %TileOrder{status: :finalized} ->
          Repo.rollback(:finalized)

        %TileOrder{} = fresh ->
          case fresh
               |> TileOrder.submit_changeset(attrs, DateTime.utc_now())
               |> Repo.update() do
            {:ok, order} -> order
            {:error, changeset} -> Repo.rollback(changeset)
          end

        nil ->
          Repo.rollback(:not_found)
      end
    end)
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

  @doc """
  Every completed donation to a tile-earning fund, oldest first, for checking
  receipts against tile orders in the admin export.

  Each entry is `%{payment: payment, donor_name: ..., donor_email: ...}`. The
  payment has its user loaded. A payment does not store who gave, so the donor
  is read from the ledger description written when the Payment Link donation
  was booked (`... | from Name <email>`); the donor of a member's gift falls
  back to their account.
  """
  def list_fund_donations_for_export do
    funds = tile_fund_names()

    payments =
      Repo.all(
        from p in Payment,
          where: p.status == :completed,
          where:
            fragment("lower(?->>'quickbooks_income_account')", p.metadata) in ^funds,
          order_by: [asc: p.payment_date, asc: p.id],
          preload: [:user]
      )

    ids = Enum.map(payments, & &1.id)

    descriptions =
      from(e in LedgerEntry,
        where: e.payment_id in ^ids and like(e.description, "%| from %"),
        distinct: e.payment_id,
        order_by: [asc: e.payment_id, asc: e.inserted_at],
        select: {e.payment_id, e.description}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(payments, fn payment ->
      {name, email} = donor_from_description(Map.get(descriptions, payment.id))
      %{payment: payment, donor_name: name, donor_email: email}
    end)
  end

  # "... | from Name <email>", "... | from <email>"-style, or name only.
  defp donor_from_description(nil), do: {nil, nil}

  defp donor_from_description(description) do
    case Regex.run(~r/\| from (.*?)\s*(?:<([^>]*)>)?\s*$/, description) do
      [_, name, email] -> {blank_to_nil(name), blank_to_nil(email)}
      [_, name] -> {blank_to_nil(name), nil}
      _ -> {nil, nil}
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  @doc false
  def list_orders_for_export_query do
    from o in TileOrder,
      order_by: [asc: o.inserted_at, asc: o.id],
      preload: [payment: :user, user: :billing_address]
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
