defmodule Ysc.Subscriptions.CancelAndRefundRunTest do
  @moduledoc """
  End-to-end `CancelAndRefund.run/1`: cancel in Stripe (through the
  `:stripe_subscription_module` seam), then refund and record it in the ledger.

  Not async: it relies on the global `:stripe_client` being the test client.
  """
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures

  alias Ysc.Ledgers
  alias Ysc.Ledgers.Refund
  alias Ysc.Subscriptions
  alias Ysc.Subscriptions.CancelAndRefund
  alias Ysc.Subscriptions.Subscription

  setup do
    previous = Application.get_env(:ysc, :stripe_client)
    Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)
    on_exit(fn -> Application.put_env(:ysc, :stripe_client, previous) end)
    Ledgers.ensure_basic_accounts()
    :ok
  end

  defp subscription_for(user) do
    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_#{System.unique_integer([:positive])}",
        stripe_status: "active",
        name: "Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    subscription
  end

  defp membership_payment(user, subscription, external_payment_id) do
    {:ok, payment} =
      Ledgers.create_payment(%{
        user_id: user.id,
        external_provider: :stripe,
        external_payment_id: external_payment_id,
        amount: Money.new(:USD, 100),
        status: :completed,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    for {account, debit_credit} <- [
          {"stripe_account", :debit},
          {"membership_revenue", :credit}
        ] do
      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: Ledgers.get_account_by_name(account).id,
          payment_id: payment.id,
          related_entity_type: :membership,
          related_entity_id: subscription.id,
          amount: payment.amount,
          debit_credit: debit_credit
        })
    end

    payment
  end

  defp refunds_for(payment) do
    Repo.all(from(r in Refund, where: r.payment_id == ^payment.id))
  end

  test "cancels the subscription, refunds the payment in Stripe and records it" do
    user = user_fixture()
    sub = subscription_for(user)
    payment = membership_payment(user, sub, "pi_cancelrefund_ok")

    assert {:ok, %{subscription: cancelled, payment: paid, refund: refund}} =
             CancelAndRefund.run(sub)

    assert cancelled.stripe_status == "cancelled"
    assert Repo.get!(Subscription, sub.id).stripe_status == "cancelled"
    assert paid.id == payment.id

    # Deterministic key: payment id + amount in cents.
    assert refund.external_refund_id ==
             "re_test_admin_membership_refund_#{payment.id}_10000"

    assert Money.equal?(refund.amount, Money.new(:USD, 100))
    assert [%Refund{}] = refunds_for(payment)
  end

  test "refunds only what is left after an earlier partial refund" do
    user = user_fixture()
    sub = subscription_for(user)
    payment = membership_payment(user, sub, "pi_cancelrefund_partial")

    {:ok, _} =
      Ledgers.process_refund(%{
        payment_id: payment.id,
        refund_amount: Money.new(:USD, 30),
        reason: "partial",
        external_refund_id: "re_partial_#{System.unique_integer([:positive])}"
      })

    assert {:ok, %{refund: refund}} = CancelAndRefund.run(sub)

    assert Money.equal?(refund.amount, Money.new(:USD, 70))

    assert refund.external_refund_id ==
             "re_test_admin_membership_refund_#{payment.id}_7000"
  end

  test "keeps the subscription cancelled when the refund fails, and records nothing" do
    user = user_fixture()
    sub = subscription_for(user)
    # An invoice id the test Stripe client cannot resolve to a payment intent.
    payment = membership_payment(user, sub, "in_cancelrefund_unresolvable")

    assert {:error, {:refund_failed, cancelled, reason}} =
             CancelAndRefund.run(sub)

    assert reason == "Failed to resolve payment intent for invoice"
    assert cancelled.stripe_status == "cancelled"
    assert Repo.get!(Subscription, sub.id).stripe_status == "cancelled"
    assert refunds_for(payment) == []
  end

  test "leaves the subscription and the payment untouched when Stripe will not cancel" do
    user = user_fixture()
    sub = subscription_for(user)
    payment = membership_payment(user, sub, "pi_cancelrefund_nocancel")

    expect(Stripe.SubscriptionMock, :cancel, fn _id ->
      {:error,
       %Stripe.Error{message: "boom", source: :stripe, code: :api_error}}
    end)

    assert {:error,
            {:cancel_failed,
             "Failed to cancel subscription immediately in Stripe"}} =
             CancelAndRefund.run(sub)

    assert Repo.get!(Subscription, sub.id).stripe_status == "active"
    assert refunds_for(payment) == []
  end
end
