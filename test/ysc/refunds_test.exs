defmodule Ysc.RefundsTest do
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures

  alias Ysc.Ledgers
  alias Ysc.Ledgers.Refund
  alias Ysc.Refunds

  setup do
    previous = Application.get_env(:ysc, :stripe_client)
    Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)
    on_exit(fn -> Application.put_env(:ysc, :stripe_client, previous) end)
    Ledgers.ensure_basic_accounts()
    :ok
  end

  defp payment!(attrs \\ %{}) do
    user = user_fixture()
    n = System.unique_integer([:positive])

    {:ok, payment} =
      Ledgers.create_payment(
        Map.merge(
          %{
            user_id: user.id,
            external_provider: :stripe,
            external_payment_id: "pi_refunds_#{n}",
            amount: Money.new(:USD, 100),
            status: :completed,
            payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
          },
          attrs
        )
      )

    for {account, debit_credit} <- [
          {"stripe_account", :debit},
          {"membership_revenue", :credit}
        ] do
      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: Ledgers.get_account_by_name(account).id,
          payment_id: payment.id,
          related_entity_type: :membership,
          related_entity_id: Ecto.ULID.generate(),
          amount: payment.amount,
          debit_credit: debit_credit
        })
    end

    payment
  end

  defp refunds_for(payment) do
    Repo.all(from(r in Refund, where: r.payment_id == ^payment.id))
  end

  describe "create_stripe_refund/4" do
    test "the test stub id carries the idempotency key" do
      assert {:ok, %Stripe.Refund{id: "re_test_my_key"}} =
               Refunds.create_stripe_refund("pi_x", 5000, "why",
                 idempotency_key: "my_key"
               )
    end

    test "without a key the stub id falls back to the payment intent id" do
      assert {:ok, %Stripe.Refund{id: "re_test_pi_x"}} =
               Refunds.create_stripe_refund("pi_x", 5000, "why")
    end

    test "an invoice id that cannot be resolved is an error" do
      assert {:error, "Failed to resolve payment intent for invoice"} =
               Refunds.create_stripe_refund("in_unresolvable", 5000, "why")
    end

    test "reports a Stripe error retrieving the payment intent" do
      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn "pi_missing", _opts ->
        {:error,
         %Stripe.Error{
           message: "No such payment_intent",
           source: :stripe,
           code: :invalid_request_error
         }}
      end)

      assert {:error,
              "Failed to retrieve payment intent: No such payment_intent"} =
               Refunds.create_stripe_refund("pi_missing", 5000, "why")
    end

    test "reports any other failure retrieving the payment intent" do
      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn "pi_timeout", _opts ->
        {:error, :timeout}
      end)

      assert {:error, "Failed to retrieve payment intent"} =
               Refunds.create_stripe_refund("pi_timeout", 5000, "why")
    end

    test "refuses a payment intent that has no charge" do
      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn "pi_nocharge",
                                                          _opts ->
        {:ok, %Stripe.PaymentIntent{id: "pi_nocharge", latest_charge: nil}}
      end)

      assert {:error, "No charge found for payment intent"} =
               Refunds.create_stripe_refund("pi_nocharge", 5000, "why")
    end

    test "Bookings.create_stripe_refund_for_admin/4 is the same function" do
      assert Refunds.create_stripe_refund("pi_x", 1, "r", idempotency_key: "k") ==
               Ysc.Bookings.create_stripe_refund_for_admin("pi_x", 1, "r",
                 idempotency_key: "k"
               )
    end
  end

  describe "create_stripe_refund/4 against the Stripe API" do
    setup do
      Ysc.TestStripeRefund.use_mock!()
    end

    test "sends the charge, amount, reason and metadata, and returns the refund" do
      expect(Stripe.RefundMock, :create, fn params, opts ->
        assert params.charge == "ch_test_pi_x"
        assert params.amount == 5000
        assert params.reason == "requested_by_customer"
        assert params.metadata.reason == "member cancelled"
        assert params.metadata.payment_intent_id == "pi_x"
        assert params.metadata.note == "from the caller"
        assert opts == [idempotency_key: "my_key"]

        {:ok, %Stripe.Refund{id: "re_live_1"}}
      end)

      assert {:ok, %Stripe.Refund{id: "re_live_1"}} =
               Refunds.create_stripe_refund("pi_x", 5000, "member cancelled",
                 idempotency_key: "my_key",
                 metadata: %{note: "from the caller"}
               )
    end

    test "sends no idempotency key when the caller gives none" do
      expect(Stripe.RefundMock, :create, fn _params, opts ->
        assert opts == []
        {:ok, %Stripe.Refund{id: "re_live_2"}}
      end)

      assert {:ok, %Stripe.Refund{id: "re_live_2"}} =
               Refunds.create_stripe_refund("pi_x", 5000, "why")
    end

    test "shortens an idempotency key that is over Stripe's limit" do
      long_key = String.duplicate("k", 300)

      expect(Stripe.RefundMock, :create, fn _params, opts ->
        assert opts[:idempotency_key] == Ysc.Stripe.Idempotency.key(long_key)
        assert String.length(opts[:idempotency_key]) <= 255
        {:ok, %Stripe.Refund{id: "re_live_3"}}
      end)

      assert {:ok, _} =
               Refunds.create_stripe_refund("pi_x", 5000, "why",
                 idempotency_key: long_key
               )
    end

    test "returns the message when Stripe declines the refund" do
      expect(Stripe.RefundMock, :create, fn _params, _opts ->
        {:error,
         %Stripe.Error{
           message: "Charge already refunded",
           source: :stripe,
           code: :invalid_request_error
         }}
      end)

      assert {:error, "Charge already refunded"} =
               Refunds.create_stripe_refund("pi_x", 5000, "why")
    end

    test "returns a generic message for any other failure" do
      expect(Stripe.RefundMock, :create, fn _params, _opts ->
        {:error, :timeout}
      end)

      assert {:error, "Failed to create refund in Stripe"} =
               Refunds.create_stripe_refund("pi_x", 5000, "why")
    end

    test "issue/4 tags a Stripe decline and records nothing" do
      payment = payment!()

      expect(Stripe.RefundMock, :create, fn _params, _opts ->
        {:error,
         %Stripe.Error{
           message: "Charge already refunded",
           source: :stripe,
           code: :invalid_request_error
         }}
      end)

      assert {:error, {:stripe_error, "Charge already refunded"}} =
               Refunds.issue(payment, Money.new(:USD, 10), "why",
                 idempotency_key: "k"
               )

      assert refunds_for(payment) == []
    end
  end

  describe "issue/4" do
    test "creates the Stripe refund, then records it in the ledger" do
      payment = payment!()

      assert {:ok, {%Refund{} = refund, _transaction, _entries}} =
               Refunds.issue(payment, Money.new(:USD, 40), "Because",
                 idempotency_key: "issue_key_1"
               )

      assert refund.external_refund_id == "re_test_issue_key_1"
      assert Money.equal?(refund.amount, Money.new(:USD, 40))
      assert [%Refund{id: id}] = refunds_for(payment)
      assert id == refund.id
    end

    test "retrying with the same key does not record a second refund" do
      payment = payment!()
      amount = Money.new(:USD, 25)

      assert {:ok, {first, _, _}} =
               Refunds.issue(payment, amount, "Because",
                 idempotency_key: "issue_key_replay"
               )

      assert {:ok, {second, _, _}} =
               Refunds.issue(payment, amount, "Because",
                 idempotency_key: "issue_key_replay"
               )

      assert first.id == second.id
      assert length(refunds_for(payment)) == 1
    end

    test "forwards :ledger_attrs to the ledger" do
      payment = payment!()

      assert {:ok, {%Refund{}, _, _}} =
               Refunds.issue(payment, Money.new(:USD, 10), "Because",
                 idempotency_key: "issue_key_attrs",
                 ledger_attrs: %{send_email: false}
               )
    end

    test "a payment without a Stripe payment id is refused and nothing is recorded" do
      payment = payment!(%{external_payment_id: nil})

      assert {:error, :no_stripe_payment} =
               Refunds.issue(payment, Money.new(:USD, 10), "Because")

      assert refunds_for(payment) == []
    end

    test "a Stripe failure is tagged and leaves the ledger untouched" do
      payment = payment!(%{external_payment_id: "in_unresolvable"})

      assert {:error,
              {:stripe_error, "Failed to resolve payment intent for invoice"}} =
               Refunds.issue(payment, Money.new(:USD, 10), "Because")

      assert refunds_for(payment) == []
    end
  end

  describe "refund cap" do
    test "refundable_amount/1 is the payment less what is already refunded" do
      payment = payment!()

      assert Money.equal?(
               Ledgers.refundable_amount(payment),
               Money.new(:USD, 100)
             )

      {:ok, _} =
        Refunds.issue(payment, Money.new(:USD, 30), "Because",
          idempotency_key: "cap_partial"
        )

      assert Money.equal?(
               Ledgers.refundable_amount(payment),
               Money.new(:USD, 70)
             )
    end

    test "a refund over what is left is refused before Stripe is called and nothing is recorded" do
      payment = payment!()

      {:ok, _} =
        Refunds.issue(payment, Money.new(:USD, 80), "First",
          idempotency_key: "cap_first"
        )

      # No expectations: any call to Stripe now raises and fails the test.
      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      assert {:error, {:exceeds_refundable, remaining}} =
               Refunds.issue(payment, Money.new(:USD, 30), "Too much")

      assert Money.equal?(remaining, Money.new(:USD, 20))
      assert length(refunds_for(payment)) == 1
    end

    test "the exact remainder is allowed" do
      payment = payment!()

      {:ok, _} =
        Refunds.issue(payment, Money.new(:USD, 60), "First",
          idempotency_key: "cap_rem_first"
        )

      assert {:ok, {%Refund{}, _, _}} =
               Refunds.issue(payment, Money.new(:USD, 40), "Rest")

      assert Money.equal?(
               Ledgers.refundable_amount(payment),
               Money.new(:USD, 0)
             )
    end

    test "with an idempotency key the ledger still refuses a new refund over the cap" do
      payment = payment!()

      {:ok, _} =
        Refunds.issue(payment, Money.new(:USD, 90), "First",
          idempotency_key: "cap_keyed_first"
        )

      assert {:error, {:exceeds_refundable, remaining}} =
               Refunds.issue(payment, Money.new(:USD, 20), "Too much",
                 idempotency_key: "cap_keyed_second"
               )

      assert Money.equal?(remaining, Money.new(:USD, 10))
      assert length(refunds_for(payment)) == 1
    end

    test "retrying a keyed refund that used the whole payment still succeeds" do
      payment = payment!()
      amount = Money.new(:USD, 100)

      assert {:ok, {first, _, _}} =
               Refunds.issue(payment, amount, "All",
                 idempotency_key: "cap_replay_full"
               )

      assert {:ok, {second, _, _}} =
               Refunds.issue(payment, amount, "All",
                 idempotency_key: "cap_replay_full"
               )

      assert first.id == second.id
      assert length(refunds_for(payment)) == 1
    end

    test "a refund recorded without the cap (a Stripe webhook) is always recorded" do
      payment = payment!()

      assert {:ok, {%Refund{}, _, _}} =
               Ledgers.process_refund(%{
                 payment_id: payment.id,
                 refund_amount: Money.new(:USD, 100),
                 reason: "Webhook",
                 external_refund_id: "re_hook_1"
               })

      assert {:ok, {%Refund{}, _, _}} =
               Ledgers.process_refund(%{
                 payment_id: payment.id,
                 refund_amount: Money.new(:USD, 10),
                 reason: "Dashboard refund",
                 external_refund_id: "re_hook_2"
               })

      assert length(refunds_for(payment)) == 2

      assert Money.equal?(
               Ledgers.refundable_amount(payment),
               Money.new(:USD, 0)
             )
    end
  end

  describe "refund_captured_payment/4" do
    test "refunds the whole payment intent under a per-kind idempotency key" do
      pi = %Stripe.PaymentIntent{id: "pi_cap_1", amount: 12_345}

      for kind <- ["checkout", "modification", "ticket"] do
        assert {:ok, %Stripe.Refund{id: id}} =
                 Refunds.refund_captured_payment(pi, kind, "some_reason",
                   booking_id: "b1"
                 )

        assert id == "re_test_unfulfilled_#{kind}_pi_cap_1"
      end
    end

    test "returns the Stripe error" do
      pi = %Stripe.PaymentIntent{id: "in_unresolvable", amount: 100}

      assert {:error, "Failed to resolve payment intent for invoice"} =
               Refunds.refund_captured_payment(pi, "ticket", "r",
                 ticket_order_id: "t1"
               )
    end

    test "only the known kinds are accepted" do
      pi = %Stripe.PaymentIntent{id: "pi_cap_2", amount: 100}

      assert_raise FunctionClauseError, fn ->
        Refunds.refund_captured_payment(pi, "other", "r", [])
      end
    end
  end
end
