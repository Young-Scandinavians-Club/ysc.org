defmodule Ysc.NonmemberIncome do
  @moduledoc """
  Estimates how much of the club's income comes from the general public.

  YSC is a 501(c)(7) social club. To keep its exemption, no more than 15% of
  gross receipts may come from non-members using club facilities or services
  (and no more than 35% from all outside sources, including interest). The
  only public income the app collects is event tickets bought by non-members:
  guest-checkout orders, and orders by account holders who had no active
  membership when they bought. Cabins are members-only.

  `check/1` compares that against all revenue recorded in the ledger, for the
  calendar year to date (the tax-year test) and the trailing 12 months (a
  steadier trend). The estimate is deliberately on the high side: interest
  and other income booked only in QuickBooks are missing from the
  denominator, so the true share is a little lower.

  Thresholds are configurable:

      config :ysc, Ysc.NonmemberIncome,
        warning_pct: 10,
        critical_pct: 13,
        min_gross_receipts: 10_000

  A period with less than `min_gross_receipts` of revenue is reported as
  `:insufficient_data`, so a single public event in early January does not
  trip the alert.
  """
  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Ledgers.LedgerAccount
  alias Ysc.Ledgers.LedgerEntry
  alias Ysc.Ledgers.Refund
  alias Ysc.ReportingPeriods
  alias Ysc.Repo
  alias Ysc.Tickets.TicketOrder

  @limit_pct 15
  @default_warning_pct 10
  @default_critical_pct 13
  @default_min_gross_receipts 10_000

  @status_rank %{insufficient_data: 0, ok: 1, warning: 2, critical: 3}

  @type status :: :insufficient_data | :ok | :warning | :critical

  @type period :: %{
          label: :year_to_date | :trailing_12_months,
          from: DateTime.t(),
          to: DateTime.t(),
          public_revenue: Decimal.t(),
          gross_receipts: Decimal.t(),
          share_pct: Decimal.t() | nil,
          status: status()
        }

  @doc "The IRS safe-harbor limit on public income, as a percentage."
  def limit_pct, do: @limit_pct

  @doc """
  Runs the estimate for the year to date and the trailing 12 months.

  `status` is the worse of the two periods.
  """
  @spec check(DateTime.t()) :: %{
          status: status(),
          year_to_date: period(),
          trailing_12_months: period()
        }
  def check(now \\ DateTime.utc_now()) do
    year_to_date =
      period(:year_to_date, ReportingPeriods.start_of_year(now), now)

    trailing_start =
      now
      |> ReportingPeriods.local_date()
      |> Date.shift(year: -1)
      |> ReportingPeriods.local_midnight_utc()

    trailing_12_months = period(:trailing_12_months, trailing_start, now)

    status =
      Enum.max_by(
        [year_to_date.status, trailing_12_months.status],
        &Map.fetch!(@status_rank, &1)
      )

    %{
      status: status,
      year_to_date: year_to_date,
      trailing_12_months: trailing_12_months
    }
  end

  @doc "Estimate for one period, `from` inclusive and `to` exclusive."
  @spec period(atom(), DateTime.t(), DateTime.t()) :: period()
  def period(label, %DateTime{} = from, %DateTime{} = to) do
    # Net of refunds recorded in the window, like the ledger. Can only go
    # negative from refunds of earlier sales; floor it at zero.
    public_revenue =
      public_ticket_revenue_query(from, to)
      |> sum_or_zero()
      |> Decimal.sub(sum_or_zero(public_ticket_refunds_query(from, to)))
      |> Decimal.max(0)

    gross_receipts = sum_or_zero(gross_receipts_query(from, to))

    # Thresholds compare the exact ratio; only the displayed value is rounded,
    # so 9.96% does not round up into a warning.
    exact_pct =
      if Decimal.gt?(gross_receipts, 0) do
        public_revenue
        |> Decimal.mult(100)
        |> Decimal.div(gross_receipts)
      end

    %{
      label: label,
      from: from,
      to: to,
      public_revenue: public_revenue,
      gross_receipts: gross_receipts,
      share_pct: exact_pct && Decimal.round(exact_pct, 1),
      status: status_for(gross_receipts, exact_pct)
    }
  end

  defp status_for(gross_receipts, share_pct) do
    cond do
      is_nil(share_pct) or
          Decimal.lt?(gross_receipts, setting(:min_gross_receipts)) ->
        :insufficient_data

      Decimal.compare(share_pct, setting(:critical_pct)) != :lt ->
        :critical

      Decimal.compare(share_pct, setting(:warning_pct)) != :lt ->
        :warning

      true ->
        :ok
    end
  end

  @doc "Configured threshold or floor, as a `Decimal`."
  def setting(key)
      when key in [:warning_pct, :critical_pct, :min_gross_receipts] do
    defaults = %{
      warning_pct: @default_warning_pct,
      critical_pct: @default_critical_pct,
      min_gross_receipts: @default_min_gross_receipts
    }

    :ysc
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, Map.fetch!(defaults, key))
    |> Decimal.new()
  end

  defp sum_or_zero(query) do
    case Repo.one(query) do
      nil -> Decimal.new(0)
      %Decimal{} = sum -> sum
    end
  end

  @doc """
  Ticket sales to non-members completed in `[from, to)`, before refunds.

  Counted by `completed_at` whatever the order's status now, because a fully
  refunded order is later cancelled but its sale still credited revenue in
  this window. Refunds are subtracted separately, in the window they were
  recorded (`public_ticket_refunds_query/2`), matching the ledger.
  """
  def public_ticket_revenue_query(from, to) do
    from([order: o] in public_orders_query(),
      where: o.completed_at >= ^from and o.completed_at < ^to,
      select: sum(fragment("(?.total_amount).amount", o))
    )
  end

  @doc """
  Refunds on non-member ticket orders, by the revenue debits the ledger
  recorded in `[from, to)`. Reading the debit itself (not the refund row,
  which is inserted separately) keeps a refund in the same window as the
  `gross_receipts_query/2` denominator.

  Starts from the dated ledger window so membership is checked only for
  refunds in range, not every paid order ever.
  """
  def public_ticket_refunds_query(from, to) do
    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: a.id == e.account_id,
      join: r in Refund,
      on: e.refund_id == r.id,
      join: o in TicketOrder,
      as: :order,
      on: r.payment_id == o.payment_id,
      left_join: u in assoc(o, :user),
      as: :buyer,
      left_join: p in User,
      as: :primary,
      on: p.id == u.primary_user_id,
      where: a.account_type == :revenue and e.debit_credit == :debit,
      where: e.inserted_at >= ^from and e.inserted_at < ^to,
      where: o.status in [:completed, :cancelled],
      where: not is_nil(o.completed_at),
      where: ^public_buyer_dynamic(),
      select: sum(fragment("ABS((?.amount).amount)", e))
    )
  end

  # Paid ticket orders whose buyer was not a member at purchase time.
  #
  # A buyer counts as a member when they (or the primary account of their
  # family) had a lifetime membership awarded by, or a subscription covering,
  # the purchase time. Guest-checkout orders have no user and are always
  # public. Family coverage uses the buyer's current family link, which is
  # not versioned.
  #
  # Primary lifetime is a LEFT JOIN (PK lookup) instead of a correlated
  # `EXISTS` per paid order. Covering subscriptions stay as one `EXISTS`
  # because they depend on the order's `completed_at`.
  defp public_orders_query do
    from(o in TicketOrder,
      as: :order,
      left_join: u in assoc(o, :user),
      as: :buyer,
      left_join: p in User,
      as: :primary,
      on: p.id == u.primary_user_id,
      # Paid: completed, or cancelled (refunded) after completing.
      where: o.status in [:completed, :cancelled],
      where: not is_nil(o.completed_at),
      where: ^public_buyer_dynamic()
    )
  end

  # Named bindings (`:order`, `:buyer`, `:primary`) so revenue and refund
  # queries can share the purchase-time membership filter.
  defp public_buyer_dynamic do
    dynamic(
      [order: o, buyer: u, primary: p],
      is_nil(o.user_id) or
        not fragment(
          """
          COALESCE(? <= ?, FALSE)
          OR COALESCE(? <= ?, FALSE)
          OR EXISTS (
            SELECT 1 FROM subscriptions s
            WHERE s.user_id IN (?, ?)
              AND s.stripe_status NOT IN ('incomplete', 'incomplete_expired')
              AND COALESCE(s.start_date, s.inserted_at) <= ?
              AND COALESCE(s.ends_at, s.current_period_end, 'infinity') >= ?
          )
          """,
          u.lifetime_membership_awarded_at,
          o.completed_at,
          p.lifetime_membership_awarded_at,
          o.completed_at,
          o.user_id,
          u.primary_user_id,
          o.completed_at,
          o.completed_at
        )
    )
  end

  @doc "Net credits to every revenue ledger account in `[from, to)`."
  def gross_receipts_query(from, to) do
    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: a.id == e.account_id,
      where: a.account_type == :revenue,
      where: e.inserted_at >= ^from and e.inserted_at < ^to,
      select:
        sum(
          fragment(
            """
            CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                 ELSE -ABS((?.amount).amount) END
            """,
            e.debit_credit,
            e,
            e
          )
        )
    )
  end

  @doc false
  def ci_query_explain_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    public_ticket_revenue_query(DateTime.add(now, -365, :day), now)
  end

  @doc false
  def ci_query_explain_public_ticket_refunds_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    public_ticket_refunds_query(DateTime.add(now, -365, :day), now)
  end

  @doc false
  def ci_query_explain_gross_receipts_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    gross_receipts_query(DateTime.add(now, -365, :day), now)
  end
end
