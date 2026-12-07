defmodule Ysc.Quickbooks.GuestTicketSyncTest do
  @moduledoc """
  QuickBooks export of ticket sales bought without an account.

  Guest payments have no `user_id`, so they post to the shared
  `system_customer_id` customer, and the receipt's private note says who
  bought the tickets.
  """
  use Ysc.DataCase, async: false

  import Ecto.Query
  import Mox
  import Ysc.AccountsFixtures

  alias Ysc.Events
  alias Ysc.Ledgers
  alias Ysc.Ledgers.Payment
  alias Ysc.MoneyHelper
  alias Ysc.Quickbooks.ClientMock
  alias Ysc.Quickbooks.Sync
  alias Ysc.Repo
  alias Ysc.Tickets.GuestCheckout
  alias Ysc.Tickets.StripeService
  alias Ysc.Tickets.TicketOrder

  setup :verify_on_exit!

  @system_customer_id "system_customer_1"

  @guest %{
    email: "Guest.Buyer@Example.com",
    first_name: "Gus",
    last_name: "Buyer"
  }

  setup do
    Cachex.clear(:ysc_cache)
    Ledgers.ensure_basic_accounts()

    original_qb = Application.get_env(:ysc, :quickbooks)
    original_qb_client = Application.get_env(:ysc, :quickbooks_client)
    original_stripe_client = Application.get_env(:ysc, :stripe_client)

    on_exit(fn ->
      Application.put_env(:ysc, :quickbooks, original_qb)
      Application.put_env(:ysc, :quickbooks_client, original_qb_client)
      Application.put_env(:ysc, :stripe_client, original_stripe_client)
    end)

    Application.put_env(:ysc, :quickbooks_client, ClientMock)
    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)
    put_quickbooks_config(system_customer_id: @system_customer_id)
    stub_quickbooks()

    organizer = user_fixture()
    now = DateTime.truncate(DateTime.utc_now(), :second)

    {:ok, event} =
      Events.create_event(%{
        title: "Open Event",
        description: "Everyone welcome",
        state: :published,
        organizer_id: organizer.id,
        start_date: DateTime.add(now, 30, :day),
        max_attendees: 100,
        published_at: now
      })

    tier = fn name, attrs ->
      {:ok, tier} =
        Events.create_ticket_tier(
          Map.merge(
            %{
              name: name,
              type: :paid,
              price: Money.new(25, :USD),
              quantity: 50,
              event_id: event.id,
              sale_audience: :public
            },
            attrs
          )
        )

      tier
    end

    %{
      event: event,
      paid_tier: tier.("Public", %{}),
      donation_tier:
        tier.("Support us", %{type: :donation, price: nil, quantity: nil})
    }
  end

  describe "guest ticket sale" do
    test "creates a sales receipt on the system customer, naming the guest",
         %{event: event, paid_tier: tier} do
      {order, payment} = buy_as_guest(event, %{tier.id => 2})

      assert TicketOrder.guest?(order)
      assert payment.user_id == nil

      assert {:ok, %{"Id" => "qb_sr"}} = Sync.sync_payment(payment)

      assert_received {:sales_receipt, params}
      assert params.customer_ref == %{value: @system_customer_id}
      assert Decimal.equal?(params.total_amt, Decimal.new(50))

      assert params.private_note ==
               "External Payment ID: #{payment.external_payment_id}\n" <>
                 guest_note(order)

      assert Repo.reload!(payment).quickbooks_sync_status == "synced"
    end

    # The sync job is enqueued by Ledgers.process_payment/1, which runs before
    # the order's payment_id is attached.
    test "names the guest before the order has its payment_id",
         %{event: event, paid_tier: tier} do
      {order, payment} = buy_as_guest(event, %{tier.id => 1})

      Repo.update_all(
        from(o in TicketOrder, where: o.id == ^order.id),
        set: [payment_id: nil]
      )

      assert {:ok, _} = Sync.sync_payment(payment)

      assert_received {:sales_receipt, params}
      assert params.private_note =~ guest_note(order)
    end

    test "names the guest on a ticket sale with a donation",
         %{event: event, paid_tier: tier, donation_tier: donation_tier} do
      {order, payment} =
        buy_as_guest(event, %{tier.id => 1, donation_tier.id => 1_000})

      assert {:ok, _} = Sync.sync_payment(payment)

      assert_received {:sales_receipt, params}
      assert length(params.line) == 2
      assert params.customer_ref == %{value: @system_customer_id}
      assert params.private_note =~ guest_note(order)
    end

    test "never creates a QuickBooks customer from guest details",
         %{event: event, paid_tier: tier} do
      {_order, payment} = buy_as_guest(event, %{tier.id => 1})

      assert {:ok, _} = Sync.sync_payment(payment)
      refute_received :customer_created
    end

    test "fails without a sales receipt when no system customer is configured",
         %{event: event, paid_tier: tier} do
      {_order, payment} = buy_as_guest(event, %{tier.id => 1})
      put_quickbooks_config(system_customer_id: nil)

      assert {:error, :user_not_found} = Sync.sync_payment(payment)

      refute_received {:sales_receipt, _}
      refute_received :customer_created

      payment = Repo.reload!(payment)
      assert payment.quickbooks_sync_status == "failed"
      assert payment.quickbooks_sync_error["error"] == ":user_not_found"
    end

    test "a failed payment syncs once the system customer is configured",
         %{event: event, paid_tier: tier} do
      {order, payment} = buy_as_guest(event, %{tier.id => 1})
      put_quickbooks_config(system_customer_id: nil)
      assert {:error, :user_not_found} = Sync.sync_payment(payment)

      put_quickbooks_config(system_customer_id: @system_customer_id)

      assert :ok =
               Oban.Testing.perform_job(
                 YscWeb.Workers.QuickbooksSyncPaymentWorker,
                 %{payment_id: payment.id},
                 repo: Repo
               )

      assert_received {:sales_receipt, params}
      assert params.private_note =~ guest_note(order)
      assert Repo.reload!(payment).quickbooks_sync_status == "synced"
    end
  end

  describe "guest ticket refund" do
    test "creates a refund receipt on the system customer, naming the guest",
         %{event: event, paid_tier: tier} do
      {order, payment} = buy_as_guest(event, %{tier.id => 2})
      assert {:ok, _} = Sync.sync_payment(payment)
      refund = refund_payment(payment, Money.new(25, :USD))

      assert refund.user_id == nil
      assert {:ok, %{"Id" => "qb_rr"}} = Sync.sync_refund(refund)

      assert_received {:refund_receipt, params}
      assert params.customer_ref == %{value: @system_customer_id}
      assert Decimal.equal?(params.total_amt, Decimal.new(25))

      assert params.private_note ==
               "External Refund ID: #{refund.external_refund_id}\n" <>
                 "Original Payment SalesReceipt: qb_sr\n" <>
                 guest_note(order)

      assert Repo.reload!(refund).quickbooks_sync_status == "synced"
    end

    test "fails without a refund receipt when no system customer is configured",
         %{event: event, paid_tier: tier} do
      {_order, payment} = buy_as_guest(event, %{tier.id => 1})
      refund = refund_payment(payment, payment.amount)
      put_quickbooks_config(system_customer_id: nil)

      assert {:error, :user_not_found} = Sync.sync_refund(refund)

      refute_received {:refund_receipt, _}
      assert Repo.reload!(refund).quickbooks_sync_status == "failed"
    end
  end

  test "a payment with no user and no ticket order gets no guest note" do
    {:ok, {payment, _transaction, _entries}} =
      Oban.Testing.with_testing_mode(:manual, fn ->
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(40, :USD),
          external_payment_id: "pi_no_order",
          entity_type: :event,
          entity_id: Ecto.ULID.generate(),
          stripe_fee: Money.new(1, :USD),
          description: "Event payment with no order",
          property: nil,
          payment_method_id: nil
        })
      end)

    assert {:ok, _} = Sync.sync_payment(payment)

    assert_received {:sales_receipt, params}
    assert params.private_note == "External Payment ID: pi_no_order"
  end

  # Runs the real guest path: order, payment intent, then the Stripe success
  # handling that records the ledger payment. Oban stays in manual mode so each
  # test runs the QuickBooks sync itself.
  defp buy_as_guest(event, selections) do
    Oban.Testing.with_testing_mode(:manual, fn ->
      {:ok, order} = GuestCheckout.create_order(@guest, event.id, selections)

      intent_id = "pi_guest_#{System.unique_integer([:positive])}"
      {:ok, order} = Ysc.Tickets.update_payment_intent(order, intent_id)

      payment_intent =
        struct(Stripe.PaymentIntent, %{
          id: intent_id,
          status: "succeeded",
          amount: MoneyHelper.money_to_cents(order.total_amount),
          metadata: %{
            "ticket_order_id" => order.id,
            "ticket_order_reference" => order.reference_id,
            "event_id" => event.id
          }
        })

      {:ok, completed} =
        StripeService.process_successful_payment(payment_intent)

      {completed, Repo.get!(Payment, completed.payment_id)}
    end)
  end

  defp refund_payment(payment, amount) do
    {:ok, {refund, _transaction, _entries}} =
      Oban.Testing.with_testing_mode(:manual, fn ->
        Ledgers.process_refund(%{
          payment_id: payment.id,
          refund_amount: amount,
          reason: "Cannot attend",
          external_refund_id: "re_guest_#{System.unique_integer([:positive])}",
          send_email: false
        })
      end)

    refund
  end

  defp guest_note(order) do
    "Guest buyer: Gus Buyer <guest.buyer@example.com>\n" <>
      "Ticket order: #{order.reference_id}"
  end

  defp put_quickbooks_config(overrides) do
    Application.put_env(
      :ysc,
      :quickbooks,
      Keyword.merge(
        [
          client_id: "test_client_id",
          client_secret: "test_client_secret",
          company_id: "test_company_id",
          access_token: "test_access_token",
          refresh_token: "test_refresh_token",
          event_item_id: "event_item",
          donation_item_id: "donation_item",
          default_item_id: "default_item"
        ],
        overrides
      )
    )
  end

  defp stub_quickbooks do
    test_pid = self()

    stub(ClientMock, :create_customer, fn _params ->
      send(test_pid, :customer_created)
      {:ok, %{"Id" => "qb_new_customer"}}
    end)

    stub(ClientMock, :query_account_by_name, fn _name ->
      {:ok, "qb_account"}
    end)

    stub(ClientMock, :query_class_by_name, fn _name -> {:ok, "qb_class"} end)

    stub(ClientMock, :get_item_by_id, fn item_id ->
      {:ok, %{"Id" => item_id, "IncomeAccountRef" => %{"value" => "income"}}}
    end)

    stub(ClientMock, :create_sales_receipt, fn params, _opts ->
      send(test_pid, {:sales_receipt, params})
      {:ok, %{"Id" => "qb_sr", "TotalAmt" => "0.00"}}
    end)

    stub(ClientMock, :create_refund_receipt, fn params, _opts ->
      send(test_pid, {:refund_receipt, params})
      {:ok, %{"Id" => "qb_rr", "TotalAmt" => "0.00"}}
    end)
  end
end
