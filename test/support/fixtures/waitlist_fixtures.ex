defmodule Ysc.WaitlistFixtures do
  @moduledoc """
  Sold-out events with paid tickets, and members waiting for one.

  Payments go through `Ysc.Tickets.process_ticket_order_payment/2` like a real
  checkout. Every payment is charged `fee_cents/1`: 2.9% + 30¢, as Stripe does.
  """

  alias Ysc.Events
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Allocator

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  @doc "A user with a lifetime membership."
  def member_fixture(attrs \\ %{}) do
    attrs
    |> user_fixture()
    |> Ecto.Changeset.change(
      lifetime_membership_awarded_at: now(),
      state: :active
    )
    |> Repo.update!()
  end

  @doc """
  A published event 30 days away with the waitlist on and one $50 tier.
  Returns `%{event: event, tier: tier}`.
  """
  def waitlist_event_fixture(event_attrs \\ %{}, tier_attrs \\ %{}) do
    Ysc.Ledgers.ensure_basic_accounts()

    event =
      %{
        waitlist_enabled: true,
        start_date: DateTime.add(now(), 30, :day),
        end_date: DateTime.add(now(), 30, :day)
      }
      |> Map.merge(event_attrs)
      |> event_fixture()

    tier =
      %{event_id: event.id, quantity: 3, price: Money.new(50, :USD)}
      |> Map.merge(tier_attrs)
      |> ticket_tier_fixture()

    %{event: event, tier: tier}
  end

  @doc "Buys and pays for tickets. Returns the completed order."
  def buy(user, event, selections) do
    {:ok, order} = Tickets.create_ticket_order(user.id, event.id, selections)
    pay(order)
  end

  @doc "Pays for an order in checkout."
  def pay(order) do
    {:ok, order} =
      Tickets.process_ticket_order_payment(order, payment_intent(order))

    Tickets.get_ticket_order(order.id)
  end

  @doc "The succeeded Stripe payment for an order."
  def payment_intent(order) do
    cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

    %Stripe.PaymentIntent{
      id: "pi_waitlist_#{order.id}",
      status: "succeeded",
      amount: cents,
      metadata: %{
        "ticket_order_id" => order.id,
        "user_id" => order.user_id
      },
      latest_charge: %Stripe.Charge{
        id: "ch_waitlist_#{order.id}",
        balance_transaction: %Stripe.BalanceTransaction{
          id: "txn_waitlist_#{order.id}",
          fee: fee_cents(cents)
        }
      }
    }
  end

  def fee_cents(cents), do: round(cents * 0.029 + 30)

  @doc "Puts a member in line. Options: `:quantity`, `:accept_fewer`."
  def join(user, tier, opts \\ []) do
    {:ok, entry} =
      Waitlist.join(user, tier.id, %{
        quantity: Keyword.get(opts, :quantity, 1),
        accept_fewer: Keyword.get(opts, :accept_fewer, true)
      })

    entry
  end

  @doc "Gives a member a discount on one or more seats of a tier."
  def reserve(user, tier, percentage, attrs \\ %{}) do
    {:ok, reservation} =
      %{
        ticket_tier_id: tier.id,
        user_id: user.id,
        quantity: 1,
        discount_percentage: percentage,
        created_by_id: user.id
      }
      |> Map.merge(attrs)
      |> Events.create_ticket_reservation()

    reservation
  end

  @doc "Runs the waitlist as its background job would."
  def run_waitlist(event), do: Allocator.run(event.id)

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
