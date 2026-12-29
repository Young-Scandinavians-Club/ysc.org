defmodule YscWeb.AdminMoneyLiveTest do
  use YscWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.BookingsFixtures
  import Ysc.TicketsFixtures
  import Mox
  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.ExpenseReports
  alias Ysc.ExpenseReports.ExpenseReportItem
  alias Ysc.ExpenseReports.ExpenseReportIncomeItem
  alias Ysc.Ledgers
  alias Ysc.Ledgers.LedgerEntry
  alias Ysc.Ledgers.Refund
  alias Ysc.LedgersFixtures
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Webhooks

  defp create_admin(%{conn: conn}) do
    user = user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), admin: user}
  end

  defp setup_qb_mocks(_context) do
    Application.put_env(:ysc, :quickbooks_client, Ysc.Quickbooks.ClientMock)

    Application.put_env(:ysc, :quickbooks,
      client_id: "test_client_id",
      client_secret: "test_client_secret",
      company_id: "test_company_id",
      access_token: "test_access_token",
      refresh_token: "test_refresh_token",
      event_item_id: "event_item_123",
      donation_item_id: "donation_item_123",
      bank_account_id: "bank_account_123",
      stripe_account_id: "stripe_account_123"
    )

    stub(Ysc.Quickbooks.ClientMock, :create_deposit, fn _params, _opts ->
      {:ok, %{"Id" => "qb_deposit_test", "TotalAmt" => "0.00"}}
    end)

    stub(Ysc.Quickbooks.ClientMock, :create_customer, fn _params ->
      {:ok, %{"Id" => "qb_customer_test"}}
    end)

    stub(Ysc.Quickbooks.ClientMock, :create_sales_receipt, fn _params, _opts ->
      {:ok, %{"Id" => "qb_sr_test", "TotalAmt" => "0.00"}}
    end)

    stub(Ysc.Quickbooks.ClientMock, :query_account_by_name, fn _name ->
      {:ok, "revenue_account_test"}
    end)

    stub(Ysc.Quickbooks.ClientMock, :get_or_create_item, fn _name, _opts ->
      {:ok, "qb_item_test"}
    end)

    stub(Ysc.Quickbooks.ClientMock, :get_item_by_id, fn _id ->
      {:ok,
       %{
         "Id" => "qb_item_test",
         "IncomeAccountRef" => %{"value" => "revenue_account_test"}
       }}
    end)

    stub(Ysc.Quickbooks.ClientMock, :create_refund_receipt, fn _params, _opts ->
      {:ok, %{"Id" => "qb_rr_test", "TotalAmt" => "0.00"}}
    end)

    stub(Ysc.Quickbooks.ClientMock, :query_class_by_name, fn _name ->
      {:ok, "qb_class_test"}
    end)

    stub(Ysc.Quickbooks.ClientMock, :get_or_create_vendor, fn _name, _params ->
      {:ok, "qb_vendor_test"}
    end)

    stub(Ysc.Quickbooks.ClientMock, :create_bill, fn _params, _opts ->
      {:ok, %{"Id" => "qb_bill_test"}}
    end)

    :ok
  end

  defp completed_ticket_order_with_payment!(opts \\ []) do
    quantity = Keyword.get(opts, :quantity, 1)
    user = user_fixture()

    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

    event = event_fixture()
    tier = ticket_tier_fixture(%{event_id: event.id})

    {:ok, order} =
      Tickets.create_ticket_order(user.id, event.id, %{tier.id => quantity})

    {:ok, {payment, _transaction, _entries}} =
      Ledgers.process_event_payment_with_donations(%{
        user_id: user.id,
        total_amount: order.total_amount,
        event_amount: order.total_amount,
        donation_amount: Money.new(0, :USD),
        event_id: event.id,
        external_payment_id:
          "pi_admin_refund_#{System.unique_integer([:positive])}",
        stripe_fee: Money.new(320, :USD),
        description: "Event tickets",
        payment_method_id: nil
      })

    {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

    from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
    |> Repo.update_all(set: [status: :confirmed])

    tickets =
      from(t in Ysc.Events.Ticket,
        where: t.ticket_order_id == ^order.id,
        order_by: t.id
      )
      |> Repo.all()

    %{payment: payment, ticket_order: completed, tickets: tickets}
  end

  defp completed_mixed_paid_and_donation_order! do
    user = user_fixture()

    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

    event = event_fixture()
    paid_tier = ticket_tier_fixture(%{event_id: event.id})

    {:ok, donation_tier} =
      Ysc.Events.create_ticket_tier(%{
        name: "Donation",
        type: :donation,
        price: nil,
        quantity: 50,
        event_id: event.id
      })

    {:ok, order} =
      Tickets.create_ticket_order(user.id, event.id, %{
        paid_tier.id => 1,
        donation_tier.id => 1_000
      })

    {:ok, {payment, _transaction, _entries}} =
      Ledgers.process_event_payment_with_donations(%{
        user_id: user.id,
        total_amount: order.total_amount,
        event_amount: Money.new(50, :USD),
        donation_amount: Money.new(10, :USD),
        event_id: event.id,
        external_payment_id:
          "pi_admin_refund_#{System.unique_integer([:positive])}",
        stripe_fee: Money.new(320, :USD),
        description: "Event tickets",
        payment_method_id: nil
      })

    {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

    from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
    |> Repo.update_all(set: [status: :confirmed])

    tickets =
      from(t in Ysc.Events.Ticket,
        where: t.ticket_order_id == ^order.id,
        order_by: t.id,
        preload: [:ticket_tier]
      )
      |> Repo.all()

    donation_ticket =
      Enum.find(tickets, &(&1.ticket_tier.type == :donation))

    paid_ticket = Enum.find(tickets, &(&1.ticket_tier.type == :paid))

    %{
      payment: payment,
      ticket_order: completed,
      donation_ticket: donation_ticket,
      paid_ticket: paid_ticket
    }
  end

  defp completed_mixed_paid_and_free_order! do
    user = user_fixture()

    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

    event = event_fixture()
    paid_tier = ticket_tier_fixture(%{event_id: event.id})

    {:ok, free_tier} =
      Ysc.Events.create_ticket_tier(%{
        name: "Comp",
        type: :free,
        price: Money.new(0, :USD),
        quantity: 50,
        event_id: event.id
      })

    {:ok, order} =
      Tickets.create_ticket_order(user.id, event.id, %{
        paid_tier.id => 1,
        free_tier.id => 1
      })

    {:ok, {payment, _transaction, _entries}} =
      Ledgers.process_event_payment_with_donations(%{
        user_id: user.id,
        total_amount: order.total_amount,
        event_amount: order.total_amount,
        donation_amount: Money.new(0, :USD),
        event_id: event.id,
        external_payment_id:
          "pi_admin_refund_#{System.unique_integer([:positive])}",
        stripe_fee: Money.new(320, :USD),
        description: "Event tickets",
        payment_method_id: nil
      })

    {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

    from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
    |> Repo.update_all(set: [status: :confirmed])

    tickets =
      from(t in Ysc.Events.Ticket,
        where: t.ticket_order_id == ^order.id,
        order_by: t.id,
        preload: [:ticket_tier]
      )
      |> Repo.all()

    free_ticket = Enum.find(tickets, &(&1.ticket_tier.type == :free))
    paid_ticket = Enum.find(tickets, &(&1.ticket_tier.type == :paid))

    %{
      payment: payment,
      ticket_order: completed,
      free_ticket: free_ticket,
      paid_ticket: paid_ticket
    }
  end

  defp refunds_for_payment(payment_id) do
    from(r in Refund, where: r.payment_id == ^payment_id) |> Repo.all()
  end

  defp expected_stripe_refund_id(payment, amount, opts \\ []) do
    amount_cents = Ysc.MoneyHelper.money_to_cents(amount)

    scope =
      case Keyword.get(opts, :ticket_ids, []) do
        [] ->
          "n0"

        ids ->
          "t" <>
            (ids
             |> Enum.map(&to_string/1)
             |> Enum.sort()
             |> Enum.join("-"))
      end

    key =
      Ysc.Stripe.Idempotency.key(
        "admin_refund_#{payment.id}_#{scope}_#{amount_cents}"
      )

    "re_test_#{key}"
  end

  describe "Admin Money" do
    setup [:create_admin]

    test "renders money management overview", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")
      assert has_element?(view, "#money-date-range-form")
      assert has_element?(view, "#money-tabs")
      assert has_element?(view, "#expense-reports-inbox")
      assert has_element?(view, "#expense-reports-inbox", "All caught up")
      assert has_element?(view, "#kpi-liquidity")
      assert has_element?(view, "#kpi-period-revenue", "merch")
      assert has_element?(view, "#kpi-period-expenses")
      assert has_element?(view, "#recent-payments-section")
      assert has_element?(view, "#recent-payments-section", "Recent Payments")
    end

    test "loads ledger tab on demand", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      refute has_element?(view, "#money-ledger-tab")
      refute has_element?(view, "#money-ledger-tab th", "Debit/Credit")

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=ledger")

      assert has_element?(view, "#money-ledger-tab")
      assert has_element?(view, "#account-balances-grid")
      assert has_element?(view, "#money-ledger-tab", "Ledger Entries")
      assert has_element?(view, "#money-ledger-tab th", "Debit/Credit")
    end

    test "loads webhooks tab on demand", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      refute has_element?(view, "#money-webhooks-tab")

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=webhooks")

      assert has_element?(view, "#money-webhooks-tab")
      assert has_element?(view, "#money-webhooks-tab", "Stripe Webhook Events")
    end

    test "loads expenses tab with all expense reports", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      refute has_element?(view, "#money-expenses-tab")
      assert has_element?(view, "#expense-inbox-view-all")

      view
      |> element("#expense-inbox-view-all")
      |> render_click()

      year = DateTime.now!("America/Los_Angeles").year
      # Match URI.encode_query key order used by money_index_path/2
      expected =
        "/admin/money?end_date=#{year}-12-31&start_date=#{year}-01-01&tab=expenses"

      assert_patch(view, expected)

      assert has_element?(view, "#money-expenses-tab")
      assert has_element?(view, "#money-expenses-tab", "Expense Reports")

      assert has_element?(
               view,
               "#money-expenses-tab",
               "All reports in the selected date range"
             )
    end

    test "expenses tab hides members' in-progress drafts", %{conn: conn} do
      member = user_fixture()

      {:ok, draft} =
        ExpenseReports.save_draft(member, %{
          "purpose" => "Half-typed draft report"
        })

      submitted =
        %Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          purpose: "Filed report for the treasurer",
          reimbursement_method: "bank_transfer",
          status: "submitted",
          certification_accepted: true
        }
        |> Repo.insert!()

      year = DateTime.now!("America/Los_Angeles").year

      {:ok, view, _html} =
        live(
          conn,
          "/admin/money?tab=expenses&start_date=#{year}-01-01&end_date=#{year}-12-31"
        )

      assert has_element?(view, "#expense-report-row-#{submitted.id}")
      refute has_element?(view, "#expense-report-row-#{draft.id}")
    end

    test "links to QuickBooks only once a bill exists", %{conn: conn} do
      member = user_fixture()

      base = %Ysc.ExpenseReports.ExpenseReport{
        user_id: member.id,
        purpose: "QuickBooks link report",
        reimbursement_method: "bank_transfer",
        status: "submitted",
        certification_accepted: true
      }

      unsynced = Repo.insert!(base)
      synced = Repo.insert!(%{base | quickbooks_bill_id: "bill-123"})

      year = DateTime.now!("America/Los_Angeles").year

      {:ok, view, _html} =
        live(
          conn,
          "/admin/money?tab=expenses&start_date=#{year}-01-01&end_date=#{year}-12-31"
        )

      assert has_element?(view, "#expense-report-quickbooks-#{synced.id}")
      refute has_element?(view, "#expense-report-quickbooks-#{unsynced.id}")
    end

    test "switching tabs does not drift the date range", %{conn: conn} do
      {:ok, view, _html} =
        live(
          conn,
          ~p"/admin/money?tab=overview&start_date=2026-01-01&end_date=2026-12-31"
        )

      assert has_element?(view, "#start_date[value='2026-01-01']")
      assert has_element?(view, "#end_date[value='2026-12-31']")

      view
      |> element("#money-tabs a", "Ledger")
      |> render_click()

      assert_patch(
        view,
        ~p"/admin/money?end_date=2026-12-31&start_date=2026-01-01&tab=ledger"
      )

      assert has_element?(view, "#start_date[value='2026-01-01']")
      assert has_element?(view, "#end_date[value='2026-12-31']")

      view
      |> element("#money-tabs a", "Overview")
      |> render_click()

      assert_patch(
        view,
        ~p"/admin/money?end_date=2026-12-31&start_date=2026-01-01&tab=overview"
      )

      assert has_element?(view, "#start_date[value='2026-01-01']")
      assert has_element?(view, "#end_date[value='2026-12-31']")
    end

    test "updates date range via URL patch", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> form("#money-date-range-form", %{
        "date_range" => %{
          "start_date" => "2023-01-01",
          "end_date" => "2023-12-31"
        }
      })
      |> render_submit()

      assert_patch(
        view,
        ~p"/admin/money?end_date=2023-12-31&start_date=2023-01-01&tab=overview"
      )

      assert render(view) =~
               "Showing data from January 01, 2023 to December 31, 2023"
    end

    test "updates date range without loading ledger tab", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      refute has_element?(view, "#money-ledger-tab")

      view
      |> form("#money-date-range-form", %{
        "date_range" => %{
          "start_date" => "2023-01-01",
          "end_date" => "2023-12-31"
        }
      })
      |> render_submit()

      assert render(view) =~
               "Showing data from January 01, 2023 to December 31, 2023"

      refute has_element?(view, "#money-ledger-tab")
      refute has_element?(view, "#money-ledger-tab th", "Debit/Credit")
    end

    test "payment rows use action dropdowns instead of primary buttons", %{
      conn: conn
    } do
      Ledgers.ensure_basic_accounts()
      payment = LedgersFixtures.payment_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      assert has_element?(view, "#payment-actions-#{payment.id}")
      assert has_element?(view, "#payment-view-#{payment.id}", "View")
      assert has_element?(view, "#payment-refund-#{payment.id}", "Refund")
      refute has_element?(view, "button.bg-red-600", "Refund")
      refute has_element?(view, "button.bg-blue-600", "View")
    end

    test "overview payment rows still show reference, amount, status, and event type after slim loads",
         %{conn: conn} do
      Ledgers.ensure_basic_accounts()

      member =
        user_fixture(%{first_name: "ListRow", last_name: "Payer"})

      event = event_fixture(%{title: "List Row Event XYZ"})
      amount = Money.new(87, :USD)

      {:ok, {payment, _transaction, _entries}} =
        Ledgers.process_event_payment_with_donations(%{
          user_id: member.id,
          total_amount: amount,
          event_amount: amount,
          donation_amount: Money.new(0, :USD),
          event_id: event.id,
          external_payment_id:
            "pi_list_row_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(320, :USD),
          description: "Event tickets",
          payment_method_id: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      row = "#payments-#{payment.id}"

      assert has_element?(view, row, payment.reference_id)
      assert has_element?(view, row, "ListRow Payer")
      assert has_element?(view, row, member.email)
      assert has_element?(view, row, "Event")
      assert has_element?(view, row, "List Row Event XYZ")
      assert has_element?(view, row, Money.to_string!(amount))
      assert has_element?(view, row, to_string(payment.status))
    end

    test "ledger tab still shows payment and refund references after slim loads",
         %{conn: conn} do
      Ledgers.ensure_basic_accounts()

      {:ok, {payment, _transaction, _entries}} =
        Ledgers.process_payment(%{
          user_id: user_fixture().id,
          amount: Money.new(64, :USD),
          entity_type: :membership,
          entity_id: Ecto.ULID.generate(),
          external_payment_id:
            "pi_ledger_row_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(320, :USD),
          description: "Membership",
          property: nil,
          payment_method_id: nil
        })

      {:ok, {refund, _tx, _refund_entries}} =
        Ledgers.process_refund(%{
          payment_id: payment.id,
          refund_amount: Money.new(19, :USD),
          reason: "Partial list-row refund",
          external_refund_id:
            "re_ledger_row_#{System.unique_integer([:positive])}"
        })

      payment_entry =
        Repo.one!(
          from(e in LedgerEntry,
            where: e.payment_id == ^payment.id and is_nil(e.refund_id),
            limit: 1
          )
        )

      refund_entry =
        Repo.one!(
          from(e in LedgerEntry, where: e.refund_id == ^refund.id, limit: 1)
        )

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=ledger")

      assert has_element?(
               view,
               "#ledger-entry-#{payment_entry.id}",
               payment.reference_id
             )

      assert has_element?(
               view,
               "#ledger-entry-#{payment_entry.id}",
               Money.to_string!(payment_entry.amount)
             )

      assert has_element?(
               view,
               "#ledger-entry-#{refund_entry.id}",
               refund.reference_id
             )

      assert has_element?(
               view,
               "#ledger-entry-#{refund_entry.id}",
               Money.to_string!(refund_entry.amount)
             )
    end

    test "webhooks tab filters by state", %{conn: conn} do
      create = fn state ->
        Webhooks.create_webhook_event!(%{
          provider: :stripe,
          event_id: "evt_filter_#{state}_#{System.unique_integer([:positive])}",
          event_type: "payment_intent.succeeded",
          payload: %{},
          state: state
        })
      end

      failed = create.(:failed)
      processed = create.(:processed)

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=webhooks")

      assert has_element?(view, "#webhook-row-#{failed.id}")
      assert has_element?(view, "#webhook-row-#{processed.id}")

      view
      |> form("#webhook-filter-form", webhook_filter: %{state: "failed"})
      |> render_change()

      assert_patch(view)
      assert has_element?(view, "#webhook-row-#{failed.id}")
      refute has_element?(view, "#webhook-row-#{processed.id}")

      view
      |> form("#webhook-filter-form", webhook_filter: %{state: ""})
      |> render_change()

      assert has_element?(view, "#webhook-row-#{processed.id}")

      {:ok, view, _html} =
        live(conn, ~p"/admin/money?tab=webhooks&webhook_state=processed")

      assert has_element?(view, "#webhook-row-#{processed.id}")
      refute has_element?(view, "#webhook-row-#{failed.id}")
    end

    test "webhooks tab lists slim rows and the modal still loads payload JSON",
         %{conn: conn} do
      event_id =
        "evt_treasurer_list_#{System.unique_integer([:positive])}_abcdefghijklmnopqrstuvwxyz"

      webhook =
        Webhooks.create_webhook_event!(%{
          provider: :stripe,
          event_id: event_id,
          event_type: "payment_intent.succeeded",
          payload: %{"secret" => "treasurer-webhook-payload-xyz"},
          state: :processed
        })

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=webhooks")

      row = "#webhook-row-#{webhook.id}"
      truncated_event_id = String.slice(event_id, 0..20)

      assert has_element?(view, row, truncated_event_id)
      assert has_element?(view, row, "payment_intent.succeeded")
      assert has_element?(view, row, "processed")
      refute has_element?(view, row, "treasurer-webhook-payload-xyz")

      view
      |> element("#webhook-view-#{webhook.id}")
      |> render_click()

      assert has_element?(view, "#webhook-modal")
      assert has_element?(view, "#webhook-modal", event_id)

      assert has_element?(
               view,
               "#webhook-modal",
               "treasurer-webhook-payload-xyz"
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Payout modal — open, close, reopen
  # ---------------------------------------------------------------------------
  describe "payout modal" do
    setup [:create_admin, :setup_qb_mocks]

    setup do
      Ledgers.ensure_basic_accounts()
      :ok
    end

    test "opens payout modal when navigating directly to payout URL", %{
      conn: conn
    } do
      payout = LedgersFixtures.payout_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert html =~ "Payout Details"
      assert html =~ payout.stripe_payout_id
    end

    test "payout modal shows payout amount and fees", %{conn: conn} do
      payout =
        LedgersFixtures.payout_fixture(
          payout_amount: Money.new(500, :USD),
          fee_total: Money.new(10, :USD)
        )

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert html =~ "Payout Details"
      assert html =~ payout.stripe_payout_id
      assert html =~ "Bank Transfer"
    end

    test "close_payout_modal patches back to index and resets live_action", %{
      conn: conn
    } do
      payout = LedgersFixtures.payout_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert has_element?(view, "#payout-modal")

      view
      |> render_click("close_payout_modal", %{})

      refute has_element?(view, "#payout-modal")
    end

    test "retry_payout_qb_sync discards the failed sync state and re-queues the sync",
         %{conn: conn} do
      payout = LedgersFixtures.payout_fixture()

      payout
      |> Ysc.Ledgers.Payout.changeset(%{
        quickbooks_sync_status: "failed",
        quickbooks_sync_error: %{"error" => "boom"},
        quickbooks_last_sync_attempt_at:
          DateTime.utc_now() |> DateTime.truncate(:second)
      })
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      html = view |> element("#retry-payout-qb-sync-btn") |> render_click()

      assert html =~ "QuickBooks sync job enqueued for payout"
      assert html =~ payout.stripe_payout_id

      # Oban runs inline in tests, so the sync itself may already have run and
      # recorded its own outcome; what must be gone is the old failure.
      reloaded = Repo.reload!(payout)
      refute reloaded.quickbooks_sync_error == %{"error" => "boom"}
    end

    test "show_payout_modal opens the payout recorded by that payment", %{
      conn: conn
    } do
      payout = LedgersFixtures.payout_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      render_click(view, "show_payout_modal", %{
        "payment_id" => payout.payment_id
      })

      assert assert_patch(view) =~ "/payouts/#{payout.id}"
    end

    test "show_payout_modal reports a payment that has no payout", %{
      conn: conn
    } do
      payment = LedgersFixtures.payment_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      assert render_click(view, "show_payout_modal", %{
               "payment_id" => payment.id
             }) =~
               "Payout not found for this payment"
    end

    # This is the key regression test: after closing the modal via the X button
    # (which sends close_payout_modal to the server), opening a different payout
    # must work correctly — the modal must reappear.
    test "can reopen a payout modal after closing", %{conn: conn} do
      payout1 = LedgersFixtures.payout_fixture()
      payout2 = LedgersFixtures.payout_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payouts/#{payout1.id}")

      assert has_element?(view, "#payout-modal")
      assert render(view) =~ payout1.stripe_payout_id

      view |> render_click("close_payout_modal", %{})

      refute has_element?(view, "#payout-modal")

      {:ok, view2, _html2} = live(conn, ~p"/admin/money/payouts/#{payout2.id}")

      assert has_element?(view2, "#payout-modal")
      assert render(view2) =~ payout2.stripe_payout_id
    end

    test "redirects to index with error flash when payout id does not exist", %{
      conn: conn
    } do
      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payouts/00000000000000000000000000")

      html = render(view)

      refute has_element?(view, "#payout-modal")
      assert html =~ "Payout not found"
    end

    test "labels a JournalEntry payout and links to the journal in QuickBooks",
         %{
           conn: conn
         } do
      payout =
        LedgersFixtures.payout_fixture()
        |> Ecto.Changeset.change(%{
          quickbooks_deposit_id: "qb_je_modal_123",
          quickbooks_transaction_type: "journal_entry",
          quickbooks_sync_status: "synced"
        })
        |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert has_element?(view, "#payout-modal")
      assert html =~ "QuickBooks Journal Entry ID"
      refute html =~ "QuickBooks Deposit ID"
      assert html =~ "/app/journal?txnId=qb_je_modal_123"
      refute html =~ "/app/deposit?txnId=qb_je_modal_123"
    end

    test "labels a Deposit payout and links to the deposit in QuickBooks", %{
      conn: conn
    } do
      payout =
        LedgersFixtures.payout_fixture()
        |> Ecto.Changeset.change(%{
          quickbooks_deposit_id: "qb_dep_modal_456",
          quickbooks_transaction_type: "deposit",
          quickbooks_sync_status: "synced"
        })
        |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert has_element?(view, "#payout-modal")
      assert html =~ "QuickBooks Deposit ID"
      refute html =~ "QuickBooks Journal Entry ID"
      assert html =~ "/app/deposit?txnId=qb_dep_modal_456"
      refute html =~ "/app/journal?txnId=qb_dep_modal_456"
    end

    # ---------------------------------------------------------------------------
    # Reconciliation row
    # ---------------------------------------------------------------------------
    test "summary shows mismatch row when no payments are linked", %{conn: conn} do
      payout =
        LedgersFixtures.payout_fixture(
          payout_amount: Money.new(100, :USD),
          fee_total: Money.new(10, :USD)
        )

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      # With no linked payments: 0 - 0 - 10 ≠ 100 → mismatch
      assert html =~ "Mismatch"
      refute html =~ "Reconciled"
    end

    test "summary shows reconciled row when payments + fees balance the payout",
         %{conn: conn} do
      # Payout net $90, fee $10 → gross should be $100.
      payout =
        LedgersFixtures.payout_fixture(
          payout_amount: Money.new(90, :USD),
          fee_total: Money.new(10, :USD)
        )

      # Link a payment with the gross amount ($100)
      payment = LedgersFixtures.payment_fixture(amount: Money.new(100, :USD))
      {:ok, _} = Ledgers.link_payment_to_payout(payout, payment)

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      # $100 (payments) - $0 (refunds) - $10 (fees) = $90 = payout.amount
      assert html =~ "Reconciled"
      refute html =~ "Mismatch"
    end

    test "summary reconciles when amounts are equal but carry different decimal scale",
         %{conn: conn} do
      payout =
        LedgersFixtures.payout_fixture(
          payout_amount: Money.new(:USD, Decimal.new("90.000")),
          fee_total: Money.new(:USD, Decimal.new("10.0"))
        )

      payment = LedgersFixtures.payment_fixture(amount: Money.new(100, :USD))
      {:ok, _} = Ledgers.link_payment_to_payout(payout, payment)

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert html =~ "Reconciled"
      refute html =~ "Mismatch"
    end

    test "associated payment and refund rows still show reference, member, and amount after slim loads",
         %{conn: conn} do
      member =
        user_fixture(%{first_name: "PayoutRow", last_name: "Member"})

      payment =
        LedgersFixtures.payment_fixture(
          user_id: member.id,
          amount: Money.new(64, :USD)
        )

      {:ok, {refund, _transaction, _entries}} =
        Ledgers.process_refund(%{
          payment_id: payment.id,
          refund_amount: Money.new(19, :USD),
          reason: "Payout modal list-row refund",
          external_refund_id:
            "re_payout_modal_row_#{System.unique_integer([:positive])}"
        })

      payout =
        LedgersFixtures.payout_fixture(
          payout_amount: Money.new(45, :USD),
          fee_total: Money.new(0, :USD)
        )

      {:ok, _} = Ledgers.link_payment_to_payout(payout, payment)
      {:ok, _} = Ledgers.link_refund_to_payout(payout, refund)

      {:ok, view, _html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      payment_row = "#payout-modal-payment-#{payment.id}"
      refund_row = "#payout-modal-refund-#{refund.id}"

      assert has_element?(view, payment_row, payment.reference_id)
      assert has_element?(view, payment_row, "PayoutRow Member")
      assert has_element?(view, payment_row, member.email)
      assert has_element?(view, payment_row, Money.to_string!(payment.amount))
      assert has_element?(view, payment_row, "Completed")

      assert has_element?(view, refund_row, refund.reference_id)
      assert has_element?(view, refund_row, "PayoutRow Member")
      assert has_element?(view, refund_row, member.email)
      assert has_element?(view, refund_row, Money.to_string!(refund.amount))
      assert has_element?(view, refund_row, "Payout modal list-row refund")
    end

    test "retry QB sync button is visible when sync status is not synced", %{
      conn: conn
    } do
      payout = LedgersFixtures.payout_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert html =~ "Retry QB Sync"
    end
  end

  # ---------------------------------------------------------------------------
  # Payment modal — close resets live_action
  # ---------------------------------------------------------------------------
  describe "payment modal" do
    setup [:create_admin]

    setup do
      Ledgers.ensure_basic_accounts()
      :ok
    end

    test "opens payment modal when navigating to payment URL", %{conn: conn} do
      payment = LedgersFixtures.payment_fixture()

      {:ok, view, html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert html =~ "Payment Details"
      assert has_element?(view, "#payment-modal")
      assert has_element?(view, "#payment-modal-user")
    end

    test "shows slim related booking without loading booking JSON", %{
      conn: conn
    } do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id, property: :tahoe})

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: user.id,
          amount: Money.new(20_000, :USD),
          entity_type: :booking,
          entity_id: booking.id,
          external_payment_id:
            "pi_modal_booking_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(640, :USD),
          description: "Tahoe booking",
          property: :tahoe,
          payment_method_id: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-related-booking")
      assert has_element?(view, "#payment-modal-user")
    end

    test "shows slim related ticket order event title", %{conn: conn} do
      user = user_fixture()

      event =
        event_fixture(%{
          title: "Modal Slim Gala XYZ",
          raw_details: "<p>toast body that payment modal must not load</p>",
          rendered_details: "<p>toast body that payment modal must not load</p>"
        })

      tier = ticket_tier_fixture(%{event_id: event.id})

      ticket_order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :completed
        })

      {:ok, {payment, _, _}} =
        Ledgers.process_event_payment_with_donations(%{
          user_id: user.id,
          total_amount: Money.new(10_000, :USD),
          event_amount: Money.new(10_000, :USD),
          donation_amount: Money.new(0, :USD),
          event_id: event.id,
          external_payment_id:
            "pi_modal_event_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(320, :USD),
          description: "Event tickets",
          payment_method_id: nil
        })

      ticket_order
      |> Ecto.Changeset.change(%{payment_id: payment.id})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-related-ticket-order")
      assert has_element?(view, "#payment-related-event-title", event.title)
    end

    test "shows the guest buyer for a guest ticket order payment", %{
      conn: conn
    } do
      event = event_fixture(%{title: "Guest Modal Gala"})

      guest_order =
        %TicketOrder{}
        |> TicketOrder.guest_create_changeset(%{
          guest_email: "Guest.Buyer@Example.com",
          guest_first_name: "Gus",
          guest_last_name: "Buyer",
          event_id: event.id,
          total_amount: Money.new(10_000, :USD),
          expires_at:
            DateTime.add(DateTime.utc_now() |> DateTime.truncate(:second), 300)
        })
        |> Repo.insert!()

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(10_000, :USD),
          entity_type: :event,
          entity_id: event.id,
          external_payment_id:
            "pi_modal_guest_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(320, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      guest_order
      |> Ecto.Changeset.change(%{payment_id: payment.id})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-modal-guest-buyer", "Gus Buyer")

      assert has_element?(
               view,
               "#payment-modal-guest-buyer",
               "guest.buyer@example.com"
             )

      refute has_element?(view, "#payment-modal-user", "System")
    end

    test "names the guest buyer in the recent payments and payout tables", %{
      conn: conn
    } do
      event = event_fixture(%{title: "Guest Table Gala"})

      guest_order =
        %TicketOrder{}
        |> TicketOrder.guest_create_changeset(%{
          guest_email: "table.guest@example.com",
          guest_first_name: "Greta",
          guest_last_name: "Guest",
          event_id: event.id,
          total_amount: Money.new(55, :USD),
          expires_at:
            DateTime.add(DateTime.utc_now() |> DateTime.truncate(:second), 300)
        })
        |> Repo.insert!()

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(55, :USD),
          entity_type: :event,
          entity_id: event.id,
          external_payment_id:
            "pi_table_guest_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(2, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      guest_order
      |> Ecto.Changeset.change(%{payment_id: payment.id})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money")
      render_async(view)

      row = "#payment-buyer-#{payment.id}"
      assert has_element?(view, row, "Greta Guest")
      assert has_element?(view, row, "table.guest@example.com")
      assert has_element?(view, row, "Guest checkout (not a member)")

      payout = LedgersFixtures.payout_fixture()
      {:ok, _} = Ledgers.link_payment_to_payout(payout, payment)

      {:ok, view, _html} = live(conn, ~p"/admin/money/payouts/#{payout.id}")

      assert has_element?(
               view,
               "#payout-modal-payment-buyer-#{payment.id}",
               "Greta Guest"
             )

      # A refund can land on a later payout than its payment, and is looked up
      # by `payment_id` rather than its own id.
      {:ok, refund} =
        Ledgers.create_refund(%{
          user_id: nil,
          payment_id: payment.id,
          amount: Money.new(55, :USD),
          external_provider: :stripe,
          external_refund_id:
            "re_table_guest_#{System.unique_integer([:positive])}",
          status: :completed
        })

      refund_payout = LedgersFixtures.payout_fixture()
      {:ok, _} = Ledgers.link_refund_to_payout(refund_payout, refund)

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payouts/#{refund_payout.id}")

      refund_row = "#payout-modal-refund-buyer-#{refund.id}"
      assert has_element?(view, refund_row, "Greta Guest")
      assert has_element?(view, refund_row, "table.guest@example.com")
      assert has_element?(view, refund_row, "Guest checkout (not a member)")
    end

    test "labels payments without any buyer in the recent payments table", %{
      conn: conn
    } do
      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(50, :USD),
          entity_type: :donation,
          entity_id: nil,
          external_payment_id:
            "pi_table_nobuyer_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(2, :USD),
          description: "Donation",
          property: nil,
          payment_method_id: nil
        })

      payout = LedgersFixtures.payout_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money")
      render_async(view)

      assert has_element?(
               view,
               "#payment-buyer-#{payment.id}",
               "No member account"
             )

      assert has_element?(view, "#payment-buyer-#{payout.payment_id}", "Stripe")
      refute render(view) =~ "System Transaction"
    end

    test "says no member account when there is no user and no guest order", %{
      conn: conn
    } do
      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(5_000, :USD),
          entity_type: :event,
          entity_id: Ecto.ULID.generate(),
          external_payment_id:
            "pi_modal_system_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(160, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-modal-user", "No member account")
      refute has_element?(view, "#payment-modal-guest-buyer")
    end

    test "close_payment_modal patches back to index", %{conn: conn} do
      payment = LedgersFixtures.payment_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-modal")

      view |> render_click("close_payment_modal", %{})

      refute has_element?(view, "#payment-modal")
    end

    test "can reopen a payment modal after closing", %{conn: conn} do
      payment1 = LedgersFixtures.payment_fixture()
      payment2 = LedgersFixtures.payment_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment1.id}")

      assert has_element?(view, "#payment-modal")

      view |> render_click("close_payment_modal", %{})

      refute has_element?(view, "#payment-modal")

      {:ok, view2, _html2} =
        live(conn, ~p"/admin/money/payments/#{payment2.id}")

      assert has_element?(view2, "#payment-modal")
    end
  end

  # ---------------------------------------------------------------------------
  # Refund modal — close resets live_action
  # ---------------------------------------------------------------------------
  describe "refund modal" do
    setup [:create_admin]

    setup do
      Ledgers.ensure_basic_accounts()
      :ok
    end

    test "opens refund modal when navigating to refund URL", %{conn: conn} do
      payment = LedgersFixtures.payment_fixture()

      {:ok, _view, html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      assert html =~ "Process Refund"
    end

    test "shows the guest buyer on the refund modal", %{conn: conn} do
      event = event_fixture(%{title: "Guest Refund Gala"})

      guest_order =
        %TicketOrder{}
        |> TicketOrder.guest_create_changeset(%{
          guest_email: "Guest.Buyer@Example.com",
          guest_first_name: "Gus",
          guest_last_name: "Buyer",
          event_id: event.id,
          total_amount: Money.new(10_000, :USD),
          expires_at:
            DateTime.add(DateTime.utc_now() |> DateTime.truncate(:second), 300)
        })
        |> Repo.insert!()

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: nil,
          amount: Money.new(10_000, :USD),
          entity_type: :event,
          entity_id: event.id,
          external_payment_id:
            "pi_refund_guest_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(320, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      guest_order
      |> Ecto.Changeset.change(%{payment_id: payment.id})
      |> Repo.update!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      assert has_element?(view, "#refund-modal-guest-buyer", "Gus Buyer")

      assert has_element?(
               view,
               "#refund-modal-guest-buyer",
               "guest.buyer@example.com"
             )

      refute has_element?(view, "#refund-modal", "System")
    end

    test "close_refund_modal patches back to index", %{conn: conn} do
      payment = LedgersFixtures.payment_fixture()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      assert has_element?(view, "#refund-modal")

      view |> render_click("close_refund_modal", %{})

      refute has_element?(view, "#refund-modal")
    end

    test "can reopen a refund modal after closing the previous one", %{
      conn: conn
    } do
      payment1 = LedgersFixtures.payment_fixture()
      payment2 = LedgersFixtures.payment_fixture()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment1.id}/refund")

      assert has_element?(view, "#refund-modal")

      view |> render_click("close_refund_modal", %{})

      refute has_element?(view, "#refund-modal")

      {:ok, view2, _html2} =
        live(conn, ~p"/admin/money/payments/#{payment2.id}/refund")

      assert has_element?(view2, "#refund-modal")
    end

    test "full refund with release availability cancels completed ticket order",
         %{
           conn: conn
         } do
      %{payment: payment, ticket_order: ticket_order} =
        completed_ticket_order_with_payment!()

      refund_amount =
        payment.amount
        |> Money.to_decimal()
        |> Decimal.to_string(:normal)

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      assert has_element?(view, "#refund-form")

      view
      |> form("#refund-form", %{
        "refund" => %{
          "amount" => refund_amount,
          "reason" => "Customer request",
          "release_availability" => "true"
        }
      })
      |> render_submit()

      updated_order = Repo.get!(TicketOrder, ticket_order.id)
      assert updated_order.status == :cancelled

      tickets =
        Repo.all(
          from(t in Ysc.Events.Ticket,
            where: t.ticket_order_id == ^ticket_order.id
          )
        )

      assert Enum.all?(tickets, &(&1.status == :cancelled))
    end

    test "full refund records the Stripe refund id instead of a fabricated ledger id",
         %{conn: conn} do
      %{payment: payment} = completed_ticket_order_with_payment!()

      refund_amount =
        payment.amount
        |> Money.to_decimal()
        |> Decimal.to_string(:normal)

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      view
      |> form("#refund-form", %{
        "refund" => %{
          "amount" => refund_amount,
          "reason" => "Customer request",
          "release_availability" => "false"
        }
      })
      |> render_submit()

      [refund] = refunds_for_payment(payment.id)
      expected_id = expected_stripe_refund_id(payment, payment.amount)

      assert refund.external_refund_id == expected_id
      assert String.starts_with?(refund.external_refund_id, "re_test_")

      refute refund.external_refund_id =~
               ~r/^admin_refund_[0-9A-HJKMNP-TV-Z]{26}$/

      updated_payment = Ledgers.get_payment(payment.id)
      assert updated_payment.status == :refunded
    end

    test "does not record a ledger refund or cancel tickets when Stripe fails",
         %{conn: conn} do
      previous = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, Ysc.StripeRetrieveFailClient)

      on_exit(fn ->
        Application.put_env(:ysc, :stripe_client, previous)
      end)

      %{payment: payment, ticket_order: ticket_order} =
        completed_ticket_order_with_payment!()

      refund_amount =
        payment.amount
        |> Money.to_decimal()
        |> Decimal.to_string(:normal)

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "amount" => refund_amount,
            "reason" => "Customer request",
            "release_availability" => "true"
          }
        })
        |> render_submit()

      assert html =~ "Stripe declined the refund"
      assert refunds_for_payment(payment.id) == []
      assert Ledgers.get_payment(payment.id).status == :completed
      assert Repo.get!(TicketOrder, ticket_order.id).status == :completed

      tickets =
        Repo.all(
          from(t in Ysc.Events.Ticket,
            where: t.ticket_order_id == ^ticket_order.id
          )
        )

      assert Enum.all?(tickets, &(&1.status == :confirmed))
    end

    test "rejects refunds when the payment has no Stripe payment intent", %{
      conn: conn
    } do
      %{payment: payment, ticket_order: ticket_order} =
        completed_ticket_order_with_payment!()

      {:ok, payment} =
        payment
        |> Ecto.Changeset.change(%{external_payment_id: nil})
        |> Repo.update()

      refund_amount =
        payment.amount
        |> Money.to_decimal()
        |> Decimal.to_string(:normal)

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "amount" => refund_amount,
            "reason" => "Customer request",
            "release_availability" => "true"
          }
        })
        |> render_submit()

      assert html =~ "no Stripe payment found"
      assert refunds_for_payment(payment.id) == []
      assert Ledgers.get_payment(payment.id).status == :completed
      assert Repo.get!(TicketOrder, ticket_order.id).status == :completed
    end

    test "partial ticket refund issues Stripe first then cancels only selected tickets",
         %{conn: conn} do
      %{payment: payment, ticket_order: ticket_order, tickets: tickets} =
        completed_ticket_order_with_payment!(quantity: 2)

      [first | [second]] = tickets

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "ticket_ids" => [first.id],
            "reason" => "One ticket unused"
          }
        })
        |> render_submit()

      assert html =~ "Refunded 1 ticket(s) successfully"

      [refund] = refunds_for_payment(payment.id)
      expected_amount = Money.new(50, :USD)

      assert refund.external_refund_id ==
               expected_stripe_refund_id(payment, expected_amount,
                 ticket_ids: [first.id]
               )

      assert Money.equal?(refund.amount, expected_amount)
      assert Repo.get!(Ysc.Events.Ticket, first.id).status == :cancelled
      assert Repo.get!(Ysc.Events.Ticket, second.id).status == :confirmed
      assert Repo.get!(TicketOrder, ticket_order.id).status == :completed
      assert Ledgers.get_payment(payment.id).status == :completed
    end

    test "partial donation refund charges Stripe the donation remainder not the order total",
         %{conn: conn} do
      %{
        payment: payment,
        ticket_order: ticket_order,
        donation_ticket: donation_ticket,
        paid_ticket: paid_ticket
      } = completed_mixed_paid_and_donation_order!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "ticket_ids" => [donation_ticket.id],
            "reason" => "Donation unused"
          }
        })
        |> render_submit()

      assert html =~ "Refunded 1 ticket(s) successfully"

      [refund] = refunds_for_payment(payment.id)
      expected_amount = Money.new(10, :USD)

      assert refund.external_refund_id ==
               expected_stripe_refund_id(payment, expected_amount,
                 ticket_ids: [donation_ticket.id]
               )

      assert Money.equal?(refund.amount, expected_amount)

      assert Repo.get!(Ysc.Events.Ticket, donation_ticket.id).status ==
               :cancelled

      assert Repo.get!(Ysc.Events.Ticket, paid_ticket.id).status == :confirmed
      assert Repo.get!(TicketOrder, ticket_order.id).status == :completed
    end

    test "free-ticket refund skips Stripe and still cancels the ticket", %{
      conn: conn
    } do
      previous = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, Ysc.StripeRetrieveFailClient)

      on_exit(fn ->
        Application.put_env(:ysc, :stripe_client, previous)
      end)

      %{
        payment: payment,
        ticket_order: ticket_order,
        free_ticket: free_ticket,
        paid_ticket: paid_ticket
      } = completed_mixed_paid_and_free_order!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "ticket_ids" => [free_ticket.id],
            "reason" => "Complimentary ticket unused"
          }
        })
        |> render_submit()

      assert html =~ "Refunded 1 ticket(s) successfully"
      assert refunds_for_payment(payment.id) == []

      assert Repo.get!(Ysc.Events.Ticket, free_ticket.id).status == :cancelled
      assert Repo.get!(Ysc.Events.Ticket, paid_ticket.id).status == :confirmed
      assert Repo.get!(TicketOrder, ticket_order.id).status == :completed
      assert Ledgers.get_payment(payment.id).status == :completed
    end

    test "partial paid refund charges Stripe the net price after discount", %{
      conn: conn
    } do
      %{payment: payment, ticket_order: ticket_order, tickets: [ticket]} =
        completed_ticket_order_with_payment!()

      ticket
      |> Ecto.Changeset.change(discount_amount: Money.new(20, :USD))
      |> Repo.update!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/payments/#{payment.id}/refund")

      html =
        view
        |> form("#refund-form", %{
          "refund" => %{
            "ticket_ids" => [ticket.id],
            "reason" => "Discounted ticket unused"
          }
        })
        |> render_submit()

      assert html =~ "Refunded 1 ticket(s) successfully"

      [refund] = refunds_for_payment(payment.id)
      expected_amount = Money.new(30, :USD)

      assert refund.external_refund_id ==
               expected_stripe_refund_id(payment, expected_amount,
                 ticket_ids: [ticket.id]
               )

      assert Money.equal?(refund.amount, expected_amount)
      assert Repo.get!(Ysc.Events.Ticket, ticket.id).status == :cancelled
      assert Repo.get!(TicketOrder, ticket_order.id).status == :cancelled
    end
  end

  # ---------------------------------------------------------------------------
  # Expense report modal — mileage vs purchase display (#1086 leftover)
  # ---------------------------------------------------------------------------
  describe "expense report mileage details" do
    setup [:create_admin]

    test "shows route, miles, derived amount, and no-receipt copy for mileage items",
         %{conn: conn} do
      member = user_fixture()

      {report, mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      assert has_element?(view, "#expense-inbox-review-#{report.id}")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-report-modal")
      assert has_element?(view, "#expense-report-item-#{mileage.id}")

      assert has_element?(
               view,
               "#expense-report-item-#{mileage.id}-mileage",
               "Home to YSC Cabin"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{mileage.id}-mileage",
               "20 mi"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{mileage.id}-amount",
               "$6.00"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{mileage.id}-receipt",
               "Mileage — no receipt required"
             )

      refute has_element?(
               view,
               "#expense-report-item-#{mileage.id}-receipt",
               "No receipt"
             )

      assert has_element?(view, "#expense-report-item-#{purchase.id}")
      refute has_element?(view, "#expense-report-item-#{purchase.id}-mileage")

      assert has_element?(
               view,
               "#expense-report-item-#{purchase.id}-receipt",
               "No receipt"
             )

      refute has_element?(
               view,
               "#expense-report-item-#{purchase.id}-receipt",
               "Mileage — no receipt required"
             )

      refute has_element?(view, "#expense-report-income-items")
      assert has_element?(view, "#expense-report-approve")
      assert has_element?(view, "#expense-report-reject")
      refute has_element?(view, "#expense-report-mark-paid")

      assert has_element?(
               view,
               "#expense-report-item-#{purchase.id}-flags",
               "Missing receipt"
             )

      refute has_element?(view, "#expense-report-item-#{mileage.id}-flags")

      assert has_element?(
               view,
               "#expense-receipt-viewer",
               "Mileage — no receipt required"
             )
    end
  end

  describe "expense report review viewer" do
    setup [:create_admin]

    test "selects the first attached receipt and navigates between items", %{
      conn: conn
    } do
      member = user_fixture()

      {report, image_item, pdf_item, income_item} =
        submitted_report_with_image_pdf_and_income!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-report-modal")
      assert has_element?(view, "#expense-receipt-viewer img")
      refute has_element?(view, "#expense-receipt-viewer iframe")

      assert has_element?(
               view,
               "#expense-report-item-#{image_item.id}-receipt img"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{pdf_item.id}-receipt .hero-document-text"
             )

      assert has_element?(view, "#expense-report-income-items")
      assert has_element?(view, "#income-report-item-#{income_item.id}")

      view
      |> element("#expense-report-item-#{pdf_item.id}")
      |> render_click()

      assert has_element?(view, "#expense-receipt-viewer iframe")
      refute has_element?(view, "#expense-receipt-viewer img")

      view
      |> element("#expense-receipt-next")
      |> render_click()

      assert has_element?(
               view,
               "#expense-receipt-caption",
               income_item.description
             )

      view
      |> element("#expense-receipt-next")
      |> render_click()

      assert has_element?(view, "#expense-receipt-viewer img")

      view
      |> element("#expense-receipt-prev")
      |> render_click()

      assert has_element?(
               view,
               "#expense-receipt-caption",
               income_item.description
             )
    end

    test "arrow keys move between expense items", %{conn: conn} do
      member = user_fixture()

      {report, _image_item, pdf_item, income_item} =
        submitted_report_with_image_pdf_and_income!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-receipt-viewer img")

      view
      |> element("#expense-receipt-key-down")
      |> render_keydown(%{"key" => "ArrowDown"})

      assert has_element?(view, "#expense-receipt-viewer iframe")

      view
      |> element("#expense-receipt-key-right")
      |> render_keydown(%{"key" => "ArrowRight"})

      assert has_element?(
               view,
               "#expense-receipt-caption",
               income_item.description
             )

      view
      |> element("#expense-receipt-key-up")
      |> render_keydown(%{"key" => "ArrowUp"})

      assert has_element?(
               view,
               "#expense-receipt-caption",
               pdf_item.vendor
             )

      view
      |> element("#expense-receipt-key-left")
      |> render_keydown(%{"key" => "ArrowLeft"})

      assert has_element?(view, "#expense-receipt-viewer img")
    end

    test "shows empty-state copy when a line has no receipt", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      view
      |> element("#expense-report-item-#{purchase.id}")
      |> render_click()

      assert has_element?(
               view,
               "#expense-receipt-viewer",
               "No receipt attached"
             )
    end
  end

  describe "expense report review actions and flags" do
    setup [:create_admin, :setup_qb_mocks]

    test "opening the modal patches the URL so a reload keeps it open", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      year = DateTime.now!("America/Los_Angeles").year

      expected_open_path =
        "/admin/money/expense-reports/#{report.id}?end_date=#{year}-12-31&start_date=#{year}-01-01&tab=overview"

      assert_patch(view, expected_open_path)

      # A fresh mount at the patched URL (simulating a page reload) reopens
      # the modal instead of landing on the plain inbox.
      {:ok, reloaded_view, html} = live(conn, expected_open_path)

      assert html =~ report.purpose
      assert has_element?(reloaded_view, "#expense-report-modal")

      reloaded_view
      |> element("#expense-report-modal button", "Close")
      |> render_click()

      assert_patch(
        reloaded_view,
        "/admin/money?end_date=#{year}-12-31&start_date=#{year}-01-01&tab=overview"
      )

      refute has_element?(reloaded_view, "#expense-report-modal")
    end

    test "approving a submitted report updates its status", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      view
      |> element("#expense-report-approve")
      |> render_click()

      assert Repo.reload!(report).status == "approved"
      refute has_element?(view, "#expense-report-modal")
    end

    test "approving a submitted report syncs it to QuickBooks", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      view
      |> element("#expense-report-approve")
      |> render_click()

      # Oban runs inline in tests, so by the time render_click/1 returns the
      # QuickBooks sync job (enqueued by ExpenseReports.update_expense_report/2
      # on approval) has already run and created the Bill.
      updated = Repo.reload!(report)
      assert updated.quickbooks_bill_id == "qb_bill_test"
      assert updated.quickbooks_sync_status == "synced"
    end

    test "rejecting requires a note, stores it, and closes the modal", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      # A blank note does not reject the report.
      view
      |> form("#expense-report-reject-form", reject: %{rejection_note: "   "})
      |> render_submit()

      assert Repo.reload!(report).status == "submitted"
      assert has_element?(view, "#expense-report-modal")

      Oban.Testing.with_testing_mode(:manual, fn ->
        view
        |> form("#expense-report-reject-form",
          reject: %{rejection_note: "The hotel receipt is missing."}
        )
        |> render_submit()
      end)

      updated = Repo.reload!(report)
      assert updated.status == "rejected"
      assert updated.rejection_note == "The hotel receipt is missing."
      refute has_element?(view, "#expense-report-modal")
    end

    test "shows the rejection note on review and clears it on reopen", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, rejected} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          ExpenseReports.reject_expense_report(report, "Totals do not add up.")
        end)

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=expenses")

      view
      |> element("#expense-report-view-#{rejected.id}")
      |> render_click()

      assert has_element?(
               view,
               "#expense-report-rejection-note",
               "Rejection note sent to the member"
             )

      assert has_element?(view, "#expense-report-rejection-note.bg-red-50")
      assert has_element?(view, "#expense-report-rejection-note.border-red-200")

      assert has_element?(
               view,
               "#expense-report-rejection-note",
               "Totals do not add up."
             )

      view
      |> element("#expense-report-reopen")
      |> render_click()

      reopened = Repo.reload!(report)
      assert reopened.status == "submitted"
      assert reopened.rejection_note == nil
    end

    test "paid reports show no primary action buttons", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      report =
        report
        |> Ecto.Changeset.change(%{status: "paid"})
        |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money?tab=expenses")

      view
      |> element("#expense-report-view-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-report-modal")
      refute has_element?(view, "#expense-report-approve")
      refute has_element?(view, "#expense-report-reject")
      refute has_element?(view, "#expense-report-mark-paid")
    end

    test "flags missing receipts, future dates, and duplicates", %{conn: conn} do
      member = user_fixture()
      report = submitted_flagged_items_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      [clean, missing, future, dup_a, dup_b] =
        report.expense_items
        |> Enum.sort_by(& &1.description)

      refute has_element?(view, "#expense-report-item-#{clean.id}-flags")

      assert has_element?(
               view,
               "#expense-report-item-#{missing.id}-flags",
               "Missing receipt"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{future.id}-flags",
               "Future date"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{dup_a.id}-flags",
               "Possible duplicate"
             )

      assert has_element?(
               view,
               "#expense-report-item-#{dup_b.id}-flags",
               "Possible duplicate"
             )

      assert has_element?(view, "#expense-report-attention")
    end

    test "opens more details when QuickBooks sync error is present", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      report =
        report
        |> Ecto.Changeset.change(%{
          quickbooks_sync_error: "Bill failed to sync"
        })
        |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-report-more-details[open]")

      assert has_element?(
               view,
               "#expense-report-qb-error",
               "Bill failed to sync"
             )
    end

    test "shows a QuickBooks bill link when the report has been exported", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      report =
        report
        |> Ecto.Changeset.change(%{quickbooks_bill_id: "qb-bill-99"})
        |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(
               view,
               "#expense-report-quickbooks-bill",
               "View in QuickBooks"
             )

      assert has_element?(
               view,
               "#expense-report-quickbooks-bill[href*='txnId=qb-bill-99']"
             )

      assert has_element?(
               view,
               "#expense-report-quickbooks-bill-footer",
               "View bill in QuickBooks"
             )

      assert has_element?(
               view,
               "#expense-report-quickbooks-bill-footer[href*='txnId=qb-bill-99']"
             )
    end

    test "footer shows bank last-4 for bank transfer reports", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(
               view,
               "#expense-report-decision",
               "account ending 7890"
             )
    end

    test "footer shows check address for check reports", %{conn: conn} do
      member = user_fixture()
      report = submitted_check_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(view, "#expense-report-decision", "123 Main St")
      assert has_element?(view, "#expense-report-decision", "Oakland")
    end
  end

  describe "expense report review amount editing" do
    setup [:create_admin]

    test "treasurer can correct a purchase item's amount", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert has_element?(
               view,
               "#expense-report-item-#{purchase.id}-amount",
               "$12.50"
             )

      view
      |> element(
        "#expense-report-item-#{purchase.id}-amount button[aria-label='Edit amount for Costco']"
      )
      |> render_click()

      view
      |> form("#expense-report-item-#{purchase.id}-amount-form", %{
        "amount" => "18.75"
      })
      |> render_submit()

      assert Money.to_string!(Repo.reload!(purchase).amount) == "$18.75"

      assert has_element?(
               view,
               "#expense-report-item-#{purchase.id}-amount",
               "$18.75"
             )

      refute has_element?(
               view,
               "#expense-report-item-#{purchase.id}-amount-form"
             )
    end

    test "an invalid amount is rejected and leaves the item unchanged", %{
      conn: conn
    } do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      view
      |> element(
        "#expense-report-item-#{purchase.id}-amount button[aria-label='Edit amount for Costco']"
      )
      |> render_click()

      html =
        view
        |> form("#expense-report-item-#{purchase.id}-amount-form", %{
          "amount" => "not-a-number"
        })
        |> render_submit()

      assert html =~ "Invalid amount"
      assert Money.to_string!(Repo.reload!(purchase).amount) == "$12.50"
    end

    test "mileage item amounts are not editable", %{conn: conn} do
      member = user_fixture()

      {report, mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      refute has_element?(
               view,
               "#expense-report-item-#{mileage.id}-amount button"
             )
    end

    test "amounts are not editable once the report is paid", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      report
      |> Ecto.Changeset.change(%{status: "paid"})
      |> Repo.update!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/expense-reports/#{report.id}")

      refute has_element?(
               view,
               "#expense-report-item-#{purchase.id}-amount button"
             )
    end

    test "a crafted amount-update event is rejected once the report is paid, even though the UI hides it",
         %{conn: conn} do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      # The report becomes paid mid-session (e.g. a QuickBooks webhook)
      # while the treasurer's modal is still open on the stale "submitted"
      # state — the pencil icon is no longer rendered, but a crafted
      # `save_expense_item_amount` event bypassing it must still be refused
      # by the mutation layer itself, not just hidden in the UI.
      report
      |> Ecto.Changeset.change(%{status: "paid"})
      |> Repo.update!()

      render_submit(view, "save_expense_item_amount", %{
        "item_id" => purchase.id,
        "kind" => "expense",
        "amount" => "999.99"
      })

      assert Money.to_string!(Repo.reload!(purchase).amount) == "$12.50"
    end

    test "a crafted amount-update event while QuickBooks export is in flight is rejected without crashing the LiveView",
         %{conn: conn} do
      member = user_fixture()

      {report, _mileage, purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      # The export worker claims the row (approved + processing) while the
      # treasurer's modal is still open. Edit pencils stay visible because
      # the UI only hides them once paid — the mutation must still refuse.
      report
      |> Ecto.Changeset.change(%{
        status: "approved",
        quickbooks_sync_status: "processing"
      })
      |> Repo.update!()

      html =
        render_submit(view, "save_expense_item_amount", %{
          "item_id" => purchase.id,
          "kind" => "expense",
          "amount" => "999.99"
        })

      assert html =~ "being exported to QuickBooks"
      assert Money.to_string!(Repo.reload!(purchase).amount) == "$12.50"
      assert has_element?(view, "#expense-report-modal")
    end
  end

  describe "expense report review event editing" do
    setup [:create_admin]

    test "treasurer can associate an event with the report", %{conn: conn} do
      member = user_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      event = event_fixture(%{title: "Summer Gala"})

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      assert is_nil(report.event_id)

      view
      |> element("#expense-report-event-form")
      |> render_change(%{"event_id" => event.id})

      assert Repo.reload!(report).event_id == event.id

      assert has_element?(
               view,
               "#expense-report-event-select option[selected]",
               "Summer Gala"
             )
    end

    test "treasurer can clear a report's event", %{conn: conn} do
      member = user_fixture()
      event = event_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      report
      |> Ecto.Changeset.change(%{event_id: event.id})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      view
      |> element("#expense-report-event-form")
      |> render_change(%{"event_id" => ""})

      assert is_nil(Repo.reload!(report).event_id)

      assert has_element?(
               view,
               "#expense-report-event-select option[selected]",
               "No event"
             )
    end

    test "the event picker is hidden once the report is paid", %{conn: conn} do
      member = user_fixture()
      event = event_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      report
      |> Ecto.Changeset.change(%{status: "paid", event_id: event.id})
      |> Repo.update!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/money/expense-reports/#{report.id}")

      refute has_element?(view, "#expense-report-event-form")
      assert has_element?(view, "#expense-report-modal", event.title)
    end

    test "a crafted event-association change is rejected once the report is paid, even though the UI hides it",
         %{conn: conn} do
      member = user_fixture()
      event = event_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      report
      |> Ecto.Changeset.change(%{status: "paid"})
      |> Repo.update!()

      render_change(view, "change_expense_report_event", %{
        "event_id" => event.id
      })

      assert is_nil(Repo.reload!(report).event_id)
    end

    test "a crafted event-association change while QuickBooks export is in flight is rejected without crashing the LiveView",
         %{conn: conn} do
      member = user_fixture()
      event = event_fixture()

      {report, _mileage, _purchase} =
        submitted_mileage_and_purchase_report!(member)

      {:ok, view, _html} = live(conn, ~p"/admin/money")

      view
      |> element("#expense-inbox-review-#{report.id}")
      |> render_click()

      report
      |> Ecto.Changeset.change(%{
        status: "approved",
        quickbooks_sync_status: "processing"
      })
      |> Repo.update!()

      html =
        render_change(view, "change_expense_report_event", %{
          "event_id" => event.id
        })

      assert html =~ "being exported to QuickBooks"
      assert is_nil(Repo.reload!(report).event_id)
      assert has_element?(view, "#expense-report-modal")
    end
  end

  defp submitted_mileage_and_purchase_report!(user) do
    {:ok, bank_account} =
      ExpenseReports.create_bank_account(
        %{"routing_number" => "021000021", "account_number" => "1234567890"},
        user
      )

    {:ok, report} =
      ExpenseReports.create_expense_report(
        %{
          "user_id" => user.id,
          "status" => "draft",
          "purpose" => "Board meeting mileage",
          "reimbursement_method" => "bank_transfer",
          "bank_account_id" => bank_account.id
        },
        user
      )

    mileage =
      %ExpenseReportItem{}
      |> ExpenseReportItem.changeset(%{
        expense_report_id: report.id,
        date: Date.utc_today(),
        expense_type: "mileage",
        description: "Board meeting",
        mileage_from_to: "Home to YSC Cabin",
        miles_driven: 20
      })
      |> Repo.insert!()

    purchase =
      %ExpenseReportItem{}
      |> ExpenseReportItem.changeset(%{
        expense_report_id: report.id,
        date: Date.utc_today(),
        vendor: "Costco",
        description: "Snacks",
        amount: "12.50"
      })
      |> Repo.insert!()

    report =
      report
      |> Ecto.Changeset.change(%{
        status: "submitted",
        certification_accepted: true
      })
      |> Repo.update!()

    {report, mileage, purchase}
  end

  defp submitted_report_with_image_pdf_and_income!(user) do
    {:ok, bank_account} =
      ExpenseReports.create_bank_account(
        %{"routing_number" => "021000021", "account_number" => "1234567890"},
        user
      )

    {:ok, report} =
      ExpenseReports.create_expense_report(
        %{
          "user_id" => user.id,
          "status" => "draft",
          "purpose" => "Receipt viewer fixtures",
          "reimbursement_method" => "bank_transfer",
          "bank_account_id" => bank_account.id
        },
        user
      )

    image_item =
      %ExpenseReportItem{}
      |> ExpenseReportItem.changeset(%{
        expense_report_id: report.id,
        date: Date.utc_today(),
        vendor: "Photo Shop",
        description: "Printed photos",
        amount: "15.00",
        receipt_s3_path: "receipts/#{user.id}/1_photo.jpg"
      })
      |> Repo.insert!()

    pdf_item =
      %ExpenseReportItem{}
      |> ExpenseReportItem.changeset(%{
        expense_report_id: report.id,
        date: Date.utc_today(),
        vendor: "Office Supply",
        description: "Paper",
        amount: "8.00",
        receipt_s3_path: "receipts/#{user.id}/1_scan.pdf"
      })
      |> Repo.insert!()

    income_item =
      %ExpenseReportIncomeItem{}
      |> ExpenseReportIncomeItem.changeset(%{
        expense_report_id: report.id,
        date: Date.utc_today(),
        description: "Cash collected",
        amount: "5.00",
        proof_s3_path: "proofs/#{user.id}/1_proof.jpg"
      })
      |> Repo.insert!()

    report =
      report
      |> Ecto.Changeset.change(%{
        status: "submitted",
        certification_accepted: true
      })
      |> Repo.update!()

    {report, image_item, pdf_item, income_item}
  end

  defp submitted_flagged_items_report!(user) do
    {:ok, bank_account} =
      ExpenseReports.create_bank_account(
        %{"routing_number" => "021000021", "account_number" => "1234567890"},
        user
      )

    {:ok, report} =
      ExpenseReports.create_expense_report(
        %{
          "user_id" => user.id,
          "status" => "draft",
          "purpose" => "Flagged items",
          "reimbursement_method" => "bank_transfer",
          "bank_account_id" => bank_account.id
        },
        user
      )

    today = Date.utc_today()

    clean =
      insert_purchase_item!(report.id, %{
        vendor: "Clean Co",
        description: "A clean",
        amount: "11.00",
        date: today,
        receipt_s3_path: "receipts/#{user.id}/clean.jpg"
      })

    missing =
      insert_purchase_item!(report.id, %{
        vendor: "Missing Co",
        description: "B missing",
        amount: "12.00",
        date: today
      })

    future =
      insert_purchase_item!(report.id, %{
        vendor: "Future Co",
        description: "C future",
        amount: "13.00",
        date: Date.add(today, 10),
        receipt_s3_path: "receipts/#{user.id}/future.jpg"
      })

    dup_a =
      insert_purchase_item!(report.id, %{
        vendor: "Dup Co",
        description: "D dup a",
        amount: "14.00",
        date: today,
        receipt_s3_path: "receipts/#{user.id}/dup_a.jpg"
      })

    dup_b =
      insert_purchase_item!(report.id, %{
        vendor: "Dup Co",
        description: "E dup b",
        amount: "14.00",
        date: today,
        receipt_s3_path: "receipts/#{user.id}/dup_b.jpg"
      })

    report =
      report
      |> Ecto.Changeset.change(%{
        status: "submitted",
        certification_accepted: true
      })
      |> Repo.update!()
      |> Map.put(:expense_items, [clean, missing, future, dup_a, dup_b])

    report
  end

  defp insert_purchase_item!(report_id, attrs) do
    %ExpenseReportItem{}
    |> ExpenseReportItem.changeset(
      Map.merge(
        %{
          expense_report_id: report_id,
          expense_type: "purchase"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp submitted_check_report!(user) do
    {:ok, _} =
      Accounts.update_billing_address(user, %{
        "address" => "123 Main St",
        "city" => "Oakland",
        "region" => "CA",
        "postal_code" => "94601",
        "country" => "US"
      })

    {:ok, report} =
      ExpenseReports.create_expense_report(
        %{
          "user_id" => user.id,
          "status" => "draft",
          "purpose" => "Check reimbursement",
          "reimbursement_method" => "check"
        },
        user
      )

    _item =
      insert_purchase_item!(report.id, %{
        vendor: "Hardware",
        description: "Nails",
        amount: "9.00",
        date: Date.utc_today(),
        receipt_s3_path: "receipts/#{user.id}/nails.jpg"
      })

    report
    |> Ecto.Changeset.change(%{
      status: "submitted",
      certification_accepted: true
    })
    |> Repo.update!()
  end

  describe "merch payments" do
    setup [:create_admin]

    setup do
      Ledgers.ensure_basic_accounts()
      member = Ysc.MerchFixtures.member_fixture()
      order = Ysc.MerchFixtures.purchase_order_fixture(member, :submitted)

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: member.id,
          amount: Money.new(:USD, "69.95"),
          entity_type: :merch,
          entity_id: order.id,
          external_payment_id:
            "pi_admin_merch_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(:USD, "2.30"),
          description: "Merch - Order #{order.reference_id}",
          property: nil,
          payment_method_id: nil
        })

      %{order: order, payment: payment}
    end

    test "the payments list names the type and order instead of Unknown", %{
      conn: conn,
      order: order,
      payment: payment
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/money")

      row = "#payments-#{payment.id}"
      assert has_element?(view, row, "Merch")
      assert has_element?(view, row, order.reference_id)
      assert has_element?(view, row, "2 items")
      refute has_element?(view, row, "Unknown")
    end

    test "the payment modal links to the merch order", %{
      conn: conn,
      order: order,
      payment: payment
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/money/payments/#{payment.id}")

      assert has_element?(view, "#payment-related-merch-order")

      assert has_element?(
               view,
               "#payment-related-merch-order-link[href='/admin/merch/orders/#{order.id}']",
               order.reference_id
             )
    end

    test "a merch payment can be refunded from the list", %{
      conn: conn,
      payment: payment
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/money")
      assert has_element?(view, "#payment-refund-#{payment.id}")
    end
  end
end
