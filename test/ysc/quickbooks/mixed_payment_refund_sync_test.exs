defmodule Ysc.Quickbooks.MixedPaymentRefundSyncTest do
  @moduledoc """
  Refunds of ticket payments with both event and donation revenue: the ledger
  and the QuickBooks refund receipt give each part back where it was booked.
  """
  use Ysc.DataCase, async: false

  import Mox
  import Ysc.AccountsFixtures

  alias Ysc.Ledgers
  alias Ysc.Quickbooks.ClientMock
  alias Ysc.Quickbooks.Sync
  alias Ysc.Repo
  alias Ysc.Tickets

  setup :verify_on_exit!

  setup do
    Cachex.clear(:ysc_cache)
    Ledgers.ensure_basic_accounts()

    original_client = Application.get_env(:ysc, :quickbooks_client)
    original_config = Application.get_env(:ysc, :quickbooks)

    on_exit(fn ->
      Application.put_env(:ysc, :quickbooks_client, original_client)
      Application.put_env(:ysc, :quickbooks, original_config)
    end)

    Application.put_env(:ysc, :quickbooks_client, ClientMock)

    # Like production: no :default_item_id.
    Application.put_env(:ysc, :quickbooks,
      client_id: "test_client_id",
      client_secret: "test_client_secret",
      company_id: "test_company_id",
      access_token: "test_access_token",
      refresh_token: "test_refresh_token",
      event_item_id: "event_item",
      donation_item_id: "donation_item",
      bank_account_id: "bank_account_123",
      stripe_account_id: "stripe_account_123"
    )

    stub_quickbooks()

    %{user: user_fixture()}
  end

  describe "full refunds" do
    test "reverses the event and donation lines of the sale", %{user: user} do
      payment = book_mixed_payment(user)

      assert_received {:sales_receipt, sale}

      assert lines(sale) == [
               {"event_item", "events_class", "60.00"},
               {"donation_item", "admin_class", "40.00"}
             ]

      refund = refund!(payment, "100")

      assert_received {:refund_receipt, receipt}
      assert lines(receipt) == lines(sale)
      assert Decimal.equal?(receipt.total_amt, Decimal.new(100))

      assert ledger_debits(refund) == [
               {"donation_revenue", "40.00"},
               {"event_revenue", "60.00"}
             ]
    end

    test "gives back event revenue net of a reserved-ticket discount", %{
      user: user
    } do
      payment = book_mixed_payment(user, gross: "70", discount: "10")

      refund = refund!(payment, "100")

      assert_received {:refund_receipt, receipt}

      assert lines(receipt) == [
               {"event_item", "events_class", "60.00"},
               {"donation_item", "admin_class", "40.00"}
             ]

      assert ledger_debits(refund) == [
               {"donation_revenue", "40.00"},
               {"event_revenue", "60.00"}
             ]
    end
  end

  describe "partial refunds with unknown tickets" do
    test "split in proportion to what is left of each part", %{user: user} do
      payment = book_mixed_payment(user)

      refund!(payment, "33.33")
      assert_received {:refund_receipt, first}

      assert lines(first) == [
               {"event_item", "events_class", "20.00"},
               {"donation_item", "admin_class", "13.33"}
             ]

      assert Decimal.equal?(first.total_amt, Decimal.new("33.33"))

      refund!(payment, "66.67")
      assert_received {:refund_receipt, rest}

      assert lines(rest) == [
               {"event_item", "events_class", "40.00"},
               {"donation_item", "admin_class", "26.67"}
             ]
    end
  end

  test "a refund with nothing left of either part comes out of event revenue",
       %{
         user: user
       } do
    payment = book_mixed_payment(user)

    refund!(payment, "100")
    extra = refund!(payment, "5")

    assert ledger_debits(extra) == [{"event_revenue", "5.00"}]
  end

  # Two refunds at once must not split themselves over the same balances. The
  # sandbox shares one connection, so this checks the lock rather than a race.
  test "locks the payment before reading what is left of it", %{user: user} do
    payment = book_mixed_payment(user)

    queries = capture_queries(fn -> refund!(payment, "50") end)

    lock =
      Enum.find_index(
        queries,
        &(&1 =~ ~r/FROM "payments".*FOR NO KEY UPDATE/s)
      )

    read = Enum.find_index(queries, &(&1 =~ ~r/FROM "ledger_entries"/))

    assert lock && read && lock < read
  end

  describe "partial refunds with a known donation amount" do
    test "of event tickets only leave the donation alone", %{user: user} do
      payment = book_mixed_payment(user)

      refund = refund!(payment, "60", donation_amount: "0")

      assert_received {:refund_receipt, receipt}
      assert lines(receipt) == [{"event_item", "events_class", "60.00"}]
      assert ledger_debits(refund) == [{"event_revenue", "60.00"}]
    end

    test "of the donation only leave event revenue alone", %{user: user} do
      payment = book_mixed_payment(user)

      refund = refund!(payment, "40", donation_amount: "40")

      assert_received {:refund_receipt, receipt}
      assert lines(receipt) == [{"donation_item", "admin_class", "40.00"}]
      assert ledger_debits(refund) == [{"donation_revenue", "40.00"}]
    end

    test "never reverse more of a part than is left of it", %{user: user} do
      payment = book_mixed_payment(user)

      # Proportional: $30 of tickets and $20 of the donation.
      refund!(payment, "50")
      assert_received {:refund_receipt, _first}

      refund = refund!(payment, "40", donation_amount: "40")

      assert_received {:refund_receipt, receipt}

      assert lines(receipt) == [
               {"event_item", "events_class", "20.00"},
               {"donation_item", "admin_class", "20.00"}
             ]

      assert ledger_debits(refund) == [
               {"donation_revenue", "20.00"},
               {"event_revenue", "20.00"}
             ]
    end
  end

  describe "refunds of specific tickets" do
    test "take each ticket's money from the part it was paid into", %{
      user: user
    } do
      %{payment: payment, paid: paid, donation: donation} = order_tickets(user)

      assert {:ok, {paid_refund, _, _}} =
               Tickets.refund_via_stripe(payment, Money.new(:USD, 50), "Paid",
                 ticket_ids: [paid.id],
                 send_email: false
               )

      assert ledger_debits(paid_refund) == [{"event_revenue", "50.00"}]
      assert_received {:refund_receipt, paid_receipt}
      assert lines(paid_receipt) == [{"event_item", "events_class", "50.00"}]

      assert {:ok, {donation_refund, _, _}} =
               Tickets.refund_via_stripe(payment, Money.new(:USD, 10), "Gift",
                 ticket_ids: [to_string(donation.id)],
                 send_email: false
               )

      assert ledger_debits(donation_refund) == [{"donation_revenue", "10.00"}]
      assert_received {:refund_receipt, gift_receipt}
      assert lines(gift_receipt) == [{"donation_item", "admin_class", "10.00"}]
    end

    test "split exactly when both kinds are refunded together", %{user: user} do
      %{payment: payment, paid: paid, donation: donation} = order_tickets(user)

      assert {:ok, {refund, _, _}} =
               Tickets.refund_via_stripe(payment, Money.new(:USD, 60), "All",
                 ticket_ids: [paid.id, donation.id],
                 send_email: false
               )

      assert ledger_debits(refund) == [
               {"donation_revenue", "10.00"},
               {"event_revenue", "50.00"}
             ]
    end
  end

  describe "the Stripe refund webhook" do
    test "uses the donation amount carried on the refund", %{user: user} do
      payment = book_mixed_payment(user)

      deliver_refund_webhook(payment, 4_000, %{
        "donation_amount_cents" => "4000"
      })

      assert_received {:refund_receipt, receipt}
      assert lines(receipt) == [{"donation_item", "admin_class", "40.00"}]
    end

    test "splits in proportion without one", %{user: user} do
      payment = book_mixed_payment(user)

      deliver_refund_webhook(payment, 5_000, %{})

      assert_received {:refund_receipt, receipt}

      assert lines(receipt) == [
               {"event_item", "events_class", "30.00"},
               {"donation_item", "admin_class", "20.00"}
             ]
    end
  end

  test "a refund with no ledger split is not sent to QuickBooks", %{user: user} do
    payment = book_mixed_payment(user)

    {:ok, refund} =
      Ledgers.create_refund(%{
        payment_id: payment.id,
        user_id: user.id,
        amount: Money.new(:USD, 25),
        external_provider: :stripe,
        external_refund_id: "re_unbooked",
        reason: "No ledger entries",
        status: :completed
      })

    assert {:error, :refund_ledger_split_mismatch} = Sync.sync_refund(refund)
    refute_received {:refund_receipt, _}
  end

  # $60 of tickets (less any discount) and a $40 donation: $100 paid.
  defp book_mixed_payment(user, opts \\ []) do
    book_payment(user, %{
      total: "100",
      gross: Keyword.get(opts, :gross, "60"),
      donation: "40",
      discount: Keyword.get(opts, :discount, "0"),
      event_id: Ecto.ULID.generate()
    })
  end

  defp book_payment(user, amounts) do
    {:ok, {payment, _transaction, _entries}} =
      Ledgers.process_event_payment_with_donations_and_discounts(%{
        user_id: user.id,
        total_amount: usd(amounts.total),
        gross_event_amount: usd(amounts.gross),
        event_amount: usd(amounts.gross),
        donation_amount: usd(amounts.donation),
        discount_amount: usd(amounts.discount),
        event_id: amounts.event_id,
        external_payment_id: "pi_mixed_#{System.unique_integer([:positive])}",
        stripe_fee: usd("3.20"),
        description: "Event tickets",
        payment_method_id: nil,
        ticket_order_id: nil
      })

    Repo.reload!(payment)
  end

  # A paid order of one $50 ticket and a $10 donation.
  defp order_tickets(user) do
    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

    event = Ysc.EventsFixtures.event_fixture()

    paid_tier =
      Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})

    donation_tier =
      Ysc.EventsFixtures.ticket_tier_fixture(%{
        event_id: event.id,
        name: "Support",
        type: :donation,
        price: nil
      })

    {:ok, order} =
      Tickets.create_ticket_order(user.id, event.id, %{
        paid_tier.id => 1,
        donation_tier.id => 1_000
      })

    payment =
      book_payment(user, %{
        total: "60",
        gross: "50",
        donation: "10",
        discount: "0",
        event_id: event.id
      })

    order
    |> Ecto.Changeset.change(payment_id: payment.id)
    |> Repo.update!()

    tickets =
      Ysc.Events.Ticket
      |> Repo.all_by(ticket_order_id: order.id)
      |> Map.new(&{&1.ticket_tier_id, &1})

    %{
      payment: payment,
      paid: Map.fetch!(tickets, paid_tier.id),
      donation: Map.fetch!(tickets, donation_tier.id)
    }
  end

  defp refund!(payment, amount, opts \\ []) do
    donation_amount = opts[:donation_amount] && usd(opts[:donation_amount])

    {:ok, {refund, _transaction, _entries}} =
      Ledgers.process_refund(%{
        payment_id: payment.id,
        refund_amount: usd(amount),
        reason: "Cancelled",
        external_refund_id: "re_mixed_#{System.unique_integer([:positive])}",
        donation_amount: donation_amount,
        send_email: false
      })

    refund
  end

  defp deliver_refund_webhook(payment, cents, metadata) do
    Ysc.Stripe.WebhookHandler.handle_webhook_event("refund.created", %{
      id: "re_webhook_#{System.unique_integer([:positive])}",
      payment_intent: payment.external_payment_id,
      charge: nil,
      amount: cents,
      metadata: metadata
    })
  end

  # The SQL this process runs during `fun`, in order.
  defp capture_queries(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:ysc, :repo, :query],
      fn _event, _measurements, %{query: query}, _config ->
        if self() == test_pid, do: send(test_pid, {handler_id, query})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain_queries(handler_id, [])
  end

  defp drain_queries(handler_id, queries) do
    receive do
      {^handler_id, query} -> drain_queries(handler_id, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  defp usd(amount), do: Money.new(:USD, amount)

  # {item, class, amount} for every line of a receipt sent to QuickBooks.
  defp lines(receipt) do
    Enum.map(receipt.line, fn line ->
      detail = line.sales_item_line_detail

      {detail.item_ref.value, detail.class_ref.value, cents(line.amount)}
    end)
  end

  defp ledger_debits(refund) do
    refund.id
    |> Ledgers.get_entries_by_refund()
    |> Enum.filter(&(to_string(&1.debit_credit) == "debit"))
    |> Enum.map(&{&1.account.name, cents(Money.to_decimal(&1.amount))})
    |> Enum.sort()
  end

  defp cents(%Decimal{} = amount),
    do: amount |> Decimal.round(2) |> Decimal.to_string()

  defp stub_quickbooks do
    stub(ClientMock, :create_customer, fn _params ->
      {:ok, %{"Id" => "qb_customer_123", "DisplayName" => "Test User"}}
    end)

    stub(ClientMock, :query_class_by_name, fn
      "Events" -> {:ok, "events_class"}
      "Administration" -> {:ok, "admin_class"}
    end)

    stub(ClientMock, :query_account_by_name, fn
      "Undeposited Funds" -> {:ok, "undeposited_funds"}
      _ -> {:error, :not_found}
    end)

    stub(ClientMock, :create_sales_receipt, fn params, _opts ->
      send(self(), {:sales_receipt, params})
      {:ok, %{"Id" => "sr_mixed", "TotalAmt" => "100.00"}}
    end)

    stub(ClientMock, :create_refund_receipt, fn params, _opts ->
      send(self(), {:refund_receipt, params})
      {:ok, %{"Id" => "rr_mixed", "TotalAmt" => "100.00"}}
    end)
  end
end
