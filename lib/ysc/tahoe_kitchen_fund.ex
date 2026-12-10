defmodule Ysc.TahoeKitchenFund do
  @moduledoc """
  Progress of the Tahoe cabin kitchen renovation fundraiser.

  The goal is **$30,000 in total**, and the club matches every donation
  100% until the goal is reached. Donors therefore need to give half the goal
  ($15,000) and the club's match supplies the other half.

  Donations come in through a Stripe Payment Link (see
  `Ysc.Stripe.DonationPaymentLink`) and are booked as completed ledger payments
  whose `metadata["quickbooks_income_account"]` is `"Tahoe Kitchen Fund"`. This
  module sums those payments minus every completed refund of them, so a full
  refund (in one piece or several) drops out and a partial refund only takes
  back what was refunded. Failed and pending payments never count.

  The booking page subscribes with `subscribe/0` and re-reads `progress/0`
  whenever `broadcast_changed/0` fires, so the progress bar moves as donations
  arrive.
  """

  import Ecto.Query

  alias Ysc.Ledgers.{Payment, Refund}
  alias Ysc.MoneyHelper
  alias Ysc.Repo

  @account "Tahoe Kitchen Fund"
  @donation_url "https://donate.stripe.com/28E5kEaLcg63aPW6nr2Ji03"
  @goal_cents 3_000_000
  @topic "tahoe_kitchen_fund"

  @type progress :: %{
          goal: Money.t(),
          donated: Money.t(),
          matched: Money.t(),
          raised: Money.t(),
          remaining: Money.t(),
          donor_count: non_neg_integer(),
          donated_percent: float(),
          matched_percent: float(),
          raised_percent: float(),
          goal_reached?: boolean()
        }

  @doc "QuickBooks income account (and ledger tag) the fund's donations post to."
  def account, do: @account

  @doc "Public Stripe Payment Link anyone can use to donate."
  def donation_url, do: @donation_url

  @doc "Fundraising goal, match included."
  def goal, do: MoneyHelper.cents_to_money(@goal_cents, :USD)

  @doc """
  Current fund progress.

  `donated` is what donors have given, `matched` is the club's 100% match
  (never more than it takes to reach the goal) and `raised` is the two
  together. Percentages are of the goal and each segment is clamped so the
  stacked bar never overflows.

  Totals are aggregated in Postgres: one row of donated cents and donor
  count, not one row per donation loaded into the LiveView.
  """
  @spec progress() :: progress()
  def progress do
    %{donated_cents: donated_cents, donor_count: donor_count} = totals()
    build_progress(donated_cents, donor_count)
  end

  @doc """
  Builds the progress map from a donated amount in cents.

  Pure, so the match and cap rules can be tested without a database.
  """
  @spec build_progress(integer(), non_neg_integer()) :: progress()
  def build_progress(donated_cents, donor_count \\ 0)
      when is_integer(donated_cents) do
    donated_cents = max(donated_cents, 0)
    matched_cents = min(donated_cents, max(@goal_cents - donated_cents, 0))
    raised_cents = donated_cents + matched_cents
    remaining_cents = max(@goal_cents - raised_cents, 0)

    %{
      goal: goal(),
      donated: MoneyHelper.cents_to_money(donated_cents, :USD),
      matched: MoneyHelper.cents_to_money(matched_cents, :USD),
      raised: MoneyHelper.cents_to_money(raised_cents, :USD),
      remaining: MoneyHelper.cents_to_money(remaining_cents, :USD),
      donor_count: donor_count,
      donated_percent: percent(min(donated_cents, @goal_cents)),
      matched_percent: percent(matched_cents),
      raised_percent: percent(min(raised_cents, @goal_cents)),
      goal_reached?: raised_cents >= @goal_cents
    }
  end

  @doc "Subscribes the caller to `{:tahoe_kitchen_fund_changed}` messages."
  def subscribe do
    Phoenix.PubSub.subscribe(Ysc.PubSub, @topic)
  end

  @doc """
  Tells subscribed pages to re-read `progress/0`.

  Call this after the donation is committed, otherwise a page can re-read
  before the new payment is visible.
  """
  def broadcast_changed do
    if Process.whereis(Ysc.PubSub) do
      Phoenix.PubSub.broadcast(
        Ysc.PubSub,
        @topic,
        {:tahoe_kitchen_fund_changed}
      )
    end

    :ok
  end

  @doc """
  True when `external_payment_id` (a Stripe PaymentIntent id) is one of the
  fund's donations, in any status. Lets refund webhooks broadcast only for
  refunds that can change the total.
  """
  def fund_payment?(external_payment_id) when is_binary(external_payment_id) do
    from(p in fund_payments_query(),
      where: p.external_payment_id == ^external_payment_id
    )
    |> Repo.exists?()
  end

  def fund_payment?(_), do: false

  @doc false
  def ci_query_explain_query, do: totals_query()

  defp totals do
    %{donated: donated, donor_count: donor_count} =
      totals_query()
      |> Repo.one()
      |> Kernel.||(%{donated: Decimal.new(0), donor_count: 0})

    donated_cents =
      donated
      |> Decimal.mult(100)
      |> Decimal.round(0, :half_up)
      |> Decimal.to_integer()

    %{donated_cents: donated_cents, donor_count: donor_count}
  end

  # One row: net donated dollars and how many gifts still have a positive
  # remainder. Postgres sums; Elixir only converts cents and applies the match.
  defp totals_query do
    from(n in subquery(donation_nets_query()),
      select: %{
        donated: type(coalesce(sum(n.net), 0), :decimal),
        donor_count:
          type(fragment("count(*) FILTER (WHERE ? > 0)", n.net), :integer)
      }
    )
  end

  # Net of each kitchen-fund payment: zero when the payment is marked
  # refunded, otherwise amount minus completed refunds of that payment (clamped
  # at zero so over-refunds cannot drag the total down).
  defp donation_nets_query do
    from(p in fund_payments_query(),
      left_join: r in subquery(fund_refund_totals_query()),
      on: r.payment_id == p.id,
      where: p.status in [:completed, :refunded],
      select: %{
        net:
          type(
            fragment(
              """
              CASE
                WHEN ? = 'refunded' THEN 0
                ELSE GREATEST((?).amount - COALESCE(?, 0), 0)
              END
              """,
              p.status,
              p.amount,
              r.refunded
            ),
            :decimal
          )
      }
    )
  end

  # Only refunds of kitchen-fund payments. The unfiltered version grouped
  # every completed refund in the ledger, then joined.
  defp fund_refund_totals_query do
    from(r in Refund,
      where: r.status == :completed,
      where: r.payment_id in subquery(fund_payment_ids_query()),
      group_by: r.payment_id,
      select: %{
        payment_id: r.payment_id,
        refunded: type(sum(fragment("(?).amount", r.amount)), :decimal)
      }
    )
  end

  defp fund_payment_ids_query do
    from(p in fund_payments_query(),
      where: p.status in [:completed, :refunded],
      select: p.id
    )
  end

  defp fund_payments_query do
    from(p in Payment,
      where:
        fragment(
          "? \\? 'quickbooks_income_account' AND ?->>'quickbooks_income_account' = ?",
          p.metadata,
          p.metadata,
          ^@account
        )
    )
  end

  defp percent(cents), do: Float.round(cents * 100 / @goal_cents, 2)
end
