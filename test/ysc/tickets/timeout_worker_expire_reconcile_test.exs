defmodule Ysc.Tickets.TimeoutWorkerExpireReconcileTest do
  @moduledoc """
  TimeoutWorker is the production 15-minute checkout timeout path.

  #1202 made `expire_ticket_order/1` cancel the PaymentIntent *before*
  releasing inventory, and fulfill when Stripe reveals the charge already
  succeeded. Existing TimeoutWorker tests never set `payment_intent_id`, so
  they never exercised that reconcile.
  """
  use Ysc.DataCase, async: false

  import Ecto.Query
  import Mox
  import Ysc.TicketsFixtures

  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Tickets.TimeoutWorker

  setup :verify_on_exit!

  setup do
    Ysc.Ledgers.ensure_basic_accounts()

    original_stripe_client = Application.get_env(:ysc, :stripe_client)
    original_quickbooks_client = Application.get_env(:ysc, :quickbooks_client)
    original_oban_config = Application.get_env(:ysc, Oban, [])

    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)
    Ysc.TestHelpers.setup_quickbooks_mocks()

    Application.put_env(
      :ysc,
      Oban,
      Keyword.put(original_oban_config, :testing, :manual)
    )

    on_exit(fn ->
      Application.put_env(:ysc, :stripe_client, original_stripe_client)
      Application.put_env(:ysc, :quickbooks_client, original_quickbooks_client)
      Application.put_env(:ysc, Oban, original_oban_config)
    end)

    :ok
  end

  defp payment_intent(status, id) do
    %Stripe.PaymentIntent{id: id, status: status, amount: 2500}
  end

  defp stripe_unexpected_state_error do
    %Stripe.Error{
      source: :stripe,
      code: :payment_intent_unexpected_state,
      message: "cannot cancel",
      extra: %{}
    }
  end

  defp past_due_order(order) do
    order
    |> Ecto.Changeset.change(%{
      expires_at:
        DateTime.utc_now()
        |> DateTime.add(-60, :second)
        |> DateTime.truncate(:second)
    })
    |> Ysc.Repo.update!()
  end

  defp attach_succeeded_payment_intent(order) do
    payment_intent_id = "pi_signal_#{order.id}"

    assert {:ok, order} =
             Tickets.update_payment_intent(order, payment_intent_id)

    payment_intent =
      struct(Stripe.PaymentIntent, %{
        id: payment_intent_id,
        status: "succeeded",
        amount: Ysc.MoneyHelper.money_to_cents(order.total_amount),
        metadata: %{"ticket_order_id" => order.id, "user_id" => order.user_id}
      })

    {order, payment_intent}
  end

  defp availability_signals(event_id, count \\ 0) do
    receive do
      {Tickets,
       %Ysc.MessagePassingEvents.TicketAvailabilityUpdated{event_id: ^event_id}} ->
        availability_signals(event_id, count + 1)
    after
      0 -> count
    end
  end

  defp expect_expire_cancel_reveals_succeeded(
         payment_intent_id,
         succeeded_payment_intent
       ) do
    # Legacy path: pre-check retrieve saw a cancelable status, then cancel
    # discovered the charge had already succeeded. Kept for coverage of the
    # cancel→retrieve reconcile; the already-succeeded-at-timeout case below
    # is the recovery path when the webhook swallowed a fulfill error.
    expect(Ysc.StripeMock, :cancel_payment_intent, fn ^payment_intent_id,
                                                      _opts ->
      {:error, stripe_unexpected_state_error()}
    end)

    expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                        _opts ->
      {:ok, succeeded_payment_intent}
    end)
  end

  defp fully_refunded_payment_intent(payment_intent_id, order, amount_cents) do
    %Stripe.PaymentIntent{
      id: payment_intent_id,
      status: "succeeded",
      amount: amount_cents,
      latest_charge: %Stripe.Charge{
        id: "ch_#{payment_intent_id}",
        amount: amount_cents,
        amount_refunded: amount_cents,
        refunded: true
      },
      metadata: %{
        "ticket_order_id" => order.id,
        "user_id" => order.user_id
      }
    }
  end

  # PI is already succeeded when TimeoutWorker runs (webhook fulfill failed
  # but acked; member never hit payment-success). expire must fulfill — the
  # old pending_order_safe_to_cancel? pre-check skipped these forever.
  defp expect_expire_pi_already_succeeded(
         payment_intent_id,
         succeeded_payment_intent
       ) do
    expect(Ysc.StripeMock, :cancel_payment_intent, fn ^payment_intent_id,
                                                      _opts ->
      {:error, stripe_unexpected_state_error()}
    end)

    expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                        _opts ->
      {:ok, succeeded_payment_intent}
    end)
  end

  describe "payment_intent.succeeded webhook" do
    test "signals availability again once the fulfillment has committed" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        order = ticket_order_fixture()
        {order, payment_intent} = attach_succeeded_payment_intent(order)

        stub(Ysc.StripeMock, :retrieve_payment_intent, fn _id, _opts ->
          {:ok, payment_intent}
        end)

        Tickets.subscribe_event(order.event_id)

        assert :ok =
                 Ysc.Stripe.WebhookHandler.handle_event(%Stripe.Event{
                   id: "evt_#{order.id}",
                   type: "payment_intent.succeeded",
                   created: DateTime.to_unix(DateTime.utc_now()),
                   data: %{
                     object: %{
                       id: payment_intent.id,
                       metadata: payment_intent.metadata
                     }
                   }
                 })

        assert Tickets.get_ticket_order(order.id).status == :completed
        assert availability_signals(order.event_id) == 2
      end)
    end
  end

  describe "expire_specific_order/1 payment reconcile" do
    test "fulfills instead of expiring when Stripe cancel reveals the payment already succeeded" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        order = ticket_order_fixture() |> past_due_order()
        payment_intent_id = "pi_timeout_already_succeeded_#{order.id}"

        assert {:ok, order} =
                 Tickets.update_payment_intent(order, payment_intent_id)

        amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

        succeeded_payment_intent =
          struct(Stripe.PaymentIntent, %{
            id: payment_intent_id,
            status: "succeeded",
            amount: amount_cents,
            metadata: %{
              "ticket_order_id" => order.id,
              "user_id" => order.user_id
            }
          })

        expect_expire_cancel_reveals_succeeded(
          payment_intent_id,
          succeeded_payment_intent
        )

        assert {:ok, "Expired specific ticket order"} =
                 TimeoutWorker.perform(%Oban.Job{
                   args: %{"ticket_order_id" => order.id}
                 })

        reloaded = Tickets.get_ticket_order(order.id)
        assert reloaded.status == :completed
        assert reloaded.payment_id

        tickets =
          Ysc.Repo.all(
            from t in Ysc.Events.Ticket,
              where: t.ticket_order_id == ^order.id
          )

        assert tickets != []
        assert Enum.all?(tickets, &(&1.status == :confirmed))
      end)
    end

    test "fulfills when PaymentIntent is already succeeded at timeout (webhook fulfill missed)" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        order = ticket_order_fixture() |> past_due_order()
        payment_intent_id = "pi_timeout_pre_succeeded_#{order.id}"

        assert {:ok, order} =
                 Tickets.update_payment_intent(order, payment_intent_id)

        amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

        succeeded_payment_intent =
          struct(Stripe.PaymentIntent, %{
            id: payment_intent_id,
            status: "succeeded",
            amount: amount_cents,
            metadata: %{
              "ticket_order_id" => order.id,
              "user_id" => order.user_id
            }
          })

        expect_expire_pi_already_succeeded(
          payment_intent_id,
          succeeded_payment_intent
        )

        assert {:ok, "Expired specific ticket order"} =
                 TimeoutWorker.perform(%Oban.Job{
                   args: %{"ticket_order_id" => order.id}
                 })

        reloaded = Tickets.get_ticket_order(order.id)
        assert reloaded.status == :completed
        assert reloaded.payment_id

        tickets =
          Ysc.Repo.all(
            from t in Ysc.Events.Ticket,
              where: t.ticket_order_id == ^order.id
          )

        assert tickets != []
        assert Enum.all?(tickets, &(&1.status == :confirmed))
      end)
    end

    test "signals availability again once the fulfillment has committed" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        order = ticket_order_fixture() |> past_due_order()
        {order, payment_intent} = attach_succeeded_payment_intent(order)

        expect_expire_pi_already_succeeded(payment_intent.id, payment_intent)
        Tickets.subscribe_event(order.event_id)

        assert :ok = TimeoutWorker.expire_specific_order(order.id)

        # One from confirming the tickets, inside the transaction, and one
        # after it commits.
        assert availability_signals(order.event_id) == 2
      end)
    end

    test "releases the order after refunding a succeeded amount-mismatched payment" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_timeout_fulfillment_fail_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      succeeded_payment_intent =
        struct(Stripe.PaymentIntent, %{
          id: payment_intent_id,
          status: "succeeded",
          amount: 1,
          latest_charge: "ch_timeout_fulfillment_fail_#{order.id}",
          metadata: %{
            "ticket_order_id" => order.id,
            "user_id" => order.user_id
          }
        })

      expect_expire_cancel_reveals_succeeded(
        payment_intent_id,
        succeeded_payment_intent
      )

      # Auto-refund on amount_mismatch retrieves the PI again for the charge id.
      expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                          _opts ->
        {:ok, succeeded_payment_intent}
      end)

      assert {:ok, "Expired specific ticket order"} =
               TimeoutWorker.perform(%Oban.Job{
                 args: %{"ticket_order_id" => order.id}
               })

      released = Ysc.Repo.get!(TicketOrder, order.id)
      assert released.status == :cancelled
      assert released.cancellation_reason == "Payment amount mismatch"
    end

    test "leaves the order pending when Stripe cancel is refused because payment is still processing" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_timeout_processing_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      expect(Ysc.StripeMock, :cancel_payment_intent, fn ^payment_intent_id,
                                                        _opts ->
        {:error, stripe_unexpected_state_error()}
      end)

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                          _opts ->
        {:ok, payment_intent("processing", payment_intent_id)}
      end)

      assert {:ok, "Expired specific ticket order"} =
               TimeoutWorker.perform(%Oban.Job{
                 args: %{"ticket_order_id" => order.id}
               })

      assert Ysc.Repo.get!(TicketOrder, order.id).status == :pending
    end

    test "expires instead of fulfilling when the succeeded PaymentIntent is fully refunded" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_timeout_fully_refunded_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

      expect_expire_pi_already_succeeded(
        payment_intent_id,
        fully_refunded_payment_intent(payment_intent_id, order, amount_cents)
      )

      assert {:ok, "Expired specific ticket order"} =
               TimeoutWorker.perform(%Oban.Job{
                 args: %{"ticket_order_id" => order.id}
               })

      reloaded = Tickets.get_ticket_order(order.id)
      assert reloaded.status == :expired
      assert reloaded.cancellation_reason == "Payment timeout"
      refute reloaded.payment_id
      refute Ysc.Ledgers.get_payment_by_external_id(payment_intent_id)

      tickets =
        Ysc.Repo.all(
          from t in Ysc.Events.Ticket,
            where: t.ticket_order_id == ^order.id
        )

      assert tickets != []
      assert Enum.all?(tickets, &(&1.status == :expired))
    end
  end

  # Oban.Cron runs TimeoutWorker with empty args every 5 minutes. That batch
  # path also calls expire_ticket_order/1, but unlike expire_specific_order/1
  # it does not rollback-and-retry on fulfillment failure.
  describe "perform/1 cron batch payment reconcile" do
    test "fulfills instead of expiring when Stripe cancel reveals the payment already succeeded" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        order = ticket_order_fixture() |> past_due_order()
        payment_intent_id = "pi_cron_already_succeeded_#{order.id}"

        assert {:ok, order} =
                 Tickets.update_payment_intent(order, payment_intent_id)

        amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

        succeeded_payment_intent =
          struct(Stripe.PaymentIntent, %{
            id: payment_intent_id,
            status: "succeeded",
            amount: amount_cents,
            metadata: %{
              "ticket_order_id" => order.id,
              "user_id" => order.user_id
            }
          })

        expect_expire_cancel_reveals_succeeded(
          payment_intent_id,
          succeeded_payment_intent
        )

        assert {:ok, message} = TimeoutWorker.perform(%Oban.Job{args: %{}})
        assert message =~ "timed out ticket orders"

        reloaded = Tickets.get_ticket_order(order.id)
        assert reloaded.status == :completed
        assert reloaded.payment_id

        tickets =
          Ysc.Repo.all(
            from t in Ysc.Events.Ticket,
              where: t.ticket_order_id == ^order.id
          )

        assert tickets != []
        assert Enum.all?(tickets, &(&1.status == :confirmed))
      end)
    end

    test "releases a succeeded amount-mismatched payment and counts it as expired" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_cron_fulfillment_fail_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      succeeded_payment_intent =
        struct(Stripe.PaymentIntent, %{
          id: payment_intent_id,
          status: "succeeded",
          amount: 1,
          latest_charge: "ch_cron_fulfillment_fail_#{order.id}",
          metadata: %{
            "ticket_order_id" => order.id,
            "user_id" => order.user_id
          }
        })

      expect_expire_cancel_reveals_succeeded(
        payment_intent_id,
        succeeded_payment_intent
      )

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                          _opts ->
        {:ok, succeeded_payment_intent}
      end)

      assert {:ok, "Expired 1 timed out ticket orders (0 failed)"} =
               TimeoutWorker.perform(%Oban.Job{args: %{}})

      released = Ysc.Repo.get!(TicketOrder, order.id)
      assert released.status == :cancelled
      assert released.cancellation_reason == "Payment amount mismatch"
    end

    test "leaves the order pending when Stripe cancel is refused because payment is still processing" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_cron_processing_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      expect(Ysc.StripeMock, :cancel_payment_intent, fn ^payment_intent_id,
                                                        _opts ->
        {:error, stripe_unexpected_state_error()}
      end)

      expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id,
                                                          _opts ->
        {:ok, payment_intent("processing", payment_intent_id)}
      end)

      assert {:ok, message} = TimeoutWorker.perform(%Oban.Job{args: %{}})
      assert message =~ "timed out ticket orders"

      assert Ysc.Repo.get!(TicketOrder, order.id).status == :pending
    end

    test "expires a succeeded fully-refunded payment and counts it as timed out" do
      order = ticket_order_fixture() |> past_due_order()
      payment_intent_id = "pi_cron_fully_refunded_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

      expect_expire_cancel_reveals_succeeded(
        payment_intent_id,
        fully_refunded_payment_intent(payment_intent_id, order, amount_cents)
      )

      assert {:ok, "Expired 1 timed out ticket orders (0 failed)"} =
               TimeoutWorker.perform(%Oban.Job{args: %{}})

      released = Ysc.Repo.get!(TicketOrder, order.id)
      assert released.status == :expired
      assert released.cancellation_reason == "Payment timeout"
      refute released.payment_id
      refute Ysc.Ledgers.get_payment_by_external_id(payment_intent_id)
    end
  end
end
