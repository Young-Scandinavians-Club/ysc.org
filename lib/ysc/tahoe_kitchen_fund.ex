defmodule Ysc.TahoeKitchenFund do
  @moduledoc """
  Progress of the Tahoe cabin kitchen renovation fundraiser.

  The goal is **$30,000 in total**, and the club matches every member donation
  100% until the goal is reached. Members therefore need to give half the goal
  ($15,000) and the club's match supplies the other half.

  Donations come in through a Stripe Payment Link (see
  `Ysc.Stripe.DonationPaymentLink`) and are booked as completed ledger payments
  whose `metadata["quickbooks_income_account"]` is `"Tahoe Kitchen Fund"`. This
  module sums those payments, so refunded or failed donations drop out of the
  total on their own.

  The booking page subscribes with `subscribe/0` and re-reads `progress/0`
  whenever `broadcast_changed/0` fires, so the progress bar moves as donations
  arrive.
  """

  import Ecto.Query

  alias Ysc.Ledgers.Payment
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

  @doc "Public Stripe Payment Link members use to donate."
  def donation_url, do: @donation_url

  @doc "Fundraising goal, match included."
  def goal, do: MoneyHelper.cents_to_money(@goal_cents, :USD)

  @doc """
  Current fund progress.

  `donated` is what members have given, `matched` is the club's 100% match
  (never more than it takes to reach the goal) and `raised` is the two
  together. Percentages are of the goal and each segment is clamped so the
  stacked bar never overflows.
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

  @doc false
  def ci_query_explain_query, do: donations_query()

  defp totals do
    result =
      from(p in donations_query(),
        select: %{
          donated: sum(fragment("(?).amount", p.amount)),
          donor_count: count(p.id)
        }
      )
      |> Repo.one()

    donated = MoneyHelper.usd_from_db_sum(result.donated)

    %{
      donated_cents: MoneyHelper.money_to_cents(donated),
      donor_count: result.donor_count
    }
  end

  defp donations_query do
    from(p in Payment,
      where: p.status == :completed,
      where:
        fragment("?->>'quickbooks_income_account' = ?", p.metadata, ^@account)
    )
  end

  defp percent(cents), do: Float.round(cents * 100 / @goal_cents, 2)
end
