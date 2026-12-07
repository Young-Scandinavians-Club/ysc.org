defmodule Ysc.Quickbooks.Sync do
  @moduledoc """
  Handles syncing Payment, Refund, and Payout records to QuickBooks.

  This module provides functions to sync ledger records to QuickBooks Online,
  mapping entity types to the appropriate QuickBooks accounts and classes.
  """

  require Ysc.Logging
  alias Ysc.Repo
  alias Ysc.Ledgers.{Payment, Refund, Payout, LedgerEntry}
  alias Ysc.Quickbooks
  alias Ysc.MoneyHelper
  alias Ysc.Accounts.User
  alias Ysc.Bookings
  alias Ysc.Subscriptions
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Alerts.Discord
  alias YscWeb.Workers.QuickbooksSyncPayoutWorker
  import Ecto.Query

  # How long after a Deposit is created/last-updated we'll keep automatically
  # correcting it when a newly-linked payment/refund shows up. Past this, a
  # human has likely already bank-reconciled it in QuickBooks, so we alert
  # instead of silently rewriting it. Matches the window
  # Ysc.Ledgers.ReconciliationWorker uses for retrying local payout linking.
  @payout_deposit_autoupdate_window_days 30

  # Parent of every income account created for a Stripe donation Payment Link.
  @payment_link_donation_parent_account "Special Project Fundraising"

  # Helper to get the configured QuickBooks client module (for testing with mocks)
  defp client_module do
    Application.get_env(:ysc, :quickbooks_client, Ysc.Quickbooks.Client)
  end

  # Idempotency keys for QuickBooks API (requestid, max 255 chars).
  # Same entity always uses the same key so retries/duplicate jobs do not create duplicates.
  @qb_request_id_max_length 255

  defp qb_idempotency_key(prefix, struct) do
    key = build_qb_idempotency_key(prefix, struct)
    String.slice(key, 0, @qb_request_id_max_length)
  end

  defp build_qb_idempotency_key("sr_pay", %Payment{id: id}), do: "sr_pay_#{id}"
  defp build_qb_idempotency_key("rr_ref", %Refund{id: id}), do: "rr_ref_#{id}"

  defp build_qb_idempotency_key("dep_payout", %Payout{id: id}),
    do: "dep_payout_#{id}"

  defp build_qb_idempotency_key("je_payout", %Payout{id: id}),
    do: "je_payout_#{id}"

  # Varies with *which* lines are being added so a genuine retry of the same
  # attempt (e.g. a network blip) reuses the key, but a later attempt with a
  # different missing set (a different payment showed up) gets a new one -
  # reusing "dep_payout_<id>" here would risk QuickBooks returning the
  # cached *create* response instead of processing the update.
  defp build_qb_idempotency_key({"dep_payout_update", missing_lines}, %Payout{
         id: id
       }) do
    fingerprint =
      missing_lines
      |> Enum.map(&missing_line_txn_id/1)
      |> Enum.sort()
      |> Enum.join(",")
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)
      |> String.slice(0, 16)

    "dep_payout_update_#{id}_#{fingerprint}"
  end

  defp missing_line_txn_id(%{linked_txn: [%{txn_id: txn_id} | _]}), do: txn_id
  defp missing_line_txn_id(_), do: "unknown"

  # QuickBooks Account and Class mappings
  # Account names match production chart of accounts (leaf Name or FullyQualifiedName).
  @account_class_mapping %{
    # Event tickets
    event: %{account: "Events Inc", class: "Events"},
    # Donations bundled with event tickets
    donation: %{
      account: "Special Project Fundraising",
      class: "Administration"
    },
    # Merch shop sales. If the account is missing, the item falls back to
    # General Revenue (see query_income_account/1).
    merch: %{account: "Merch Sales", class: "Administration"},
    # Clear Lake bookings
    clear_lake_booking: %{account: "Clear Lake Inc", class: "Clear Lake"},
    # Tahoe bookings
    tahoe_booking: %{account: "Tahoe Income", class: "Tahoe"},
    # Family membership
    family_membership: %{
      account: "Administration Inc:Membership Dues:Family",
      class: "Administration"
    },
    # Single membership
    single_membership: %{
      account: "Administration Inc:Membership Dues:Single",
      class: "Administration"
    },
    # Generic / other membership
    membership_inc: %{
      account: "Administration Inc:Membership Dues",
      class: "Administration"
    },
    # Stripe fees (expense). Prefer QUICKBOOKS_STRIPE_FEES_ACCOUNT_ID in config.
    stripe_fee: %{
      account: "Administration:Bank Service Charges:Stripe",
      class: "Administration"
    },
    # Ticket discounts (contra-revenue). Prefer QUICKBOOKS_TICKET_DISCOUNTS_ACCOUNT_ID.
    ticket_discount: %{account: "Ticket Discounts", class: "Events"}
  }

  @doc """
  Syncs a payment to QuickBooks as a SalesReceipt.

  Returns {:ok, sales_receipt} on success, {:error, reason} on failure.
  """
  @spec sync_payment(Payment.t()) ::
          {:ok, map()} | {:error, atom() | String.t()}
  def sync_payment(%Payment{} = payment) do
    Ysc.Logging.debug("[QB Sync] Starting sync_payment",
      payment_id: payment.id,
      reference_id: payment.reference_id,
      amount: inspect(payment.amount),
      sync_status: payment.quickbooks_sync_status,
      sales_receipt_id: payment.quickbooks_sales_receipt_id,
      user_id: payment.user_id
    )

    # Check if already synced
    if payment.quickbooks_sync_status == "synced" &&
         payment.quickbooks_sales_receipt_id do
      Ysc.Logging.info("[QB Sync] Payment already synced to QuickBooks",
        payment_id: payment.id,
        sales_receipt_id: payment.quickbooks_sales_receipt_id
      )

      # Even if already synced, check if any payouts are now ready to sync
      Ysc.Logging.debug("[QB Sync] Checking for payouts to sync after payment",
        payment_id: payment.id
      )

      check_and_enqueue_payout_syncs_for_payment(payment)

      {:ok, %{"Id" => payment.quickbooks_sales_receipt_id}}
    else
      # Payout payments (virtual payment representing the Stripe payout) must NOT be synced
      # as Sales Receipts. The Payout is synced as a Deposit that links to customer payments.
      if payout_payment?(payment) do
        Ysc.Logging.info(
          "[QB Sync] Skipping payout payment - synced via Payout Deposit",
          payment_id: payment.id,
          reference_id: payment.reference_id
        )

        mark_payment_skipped_for_quickbooks(payment)
        {:ok, %{}}
      else
        Ysc.Logging.debug(
          "[QB Sync] Payment not yet synced, proceeding with sync",
          payment_id: payment.id,
          current_status: payment.quickbooks_sync_status
        )

        do_sync_payment(payment)
      end
    end
  end

  @doc """
  Syncs a refund to QuickBooks as a SalesReceipt (negative amount).

  Returns {:ok, sales_receipt} on success, {:error, reason} on failure.
  """
  @spec sync_refund(Refund.t()) :: {:ok, map()} | {:error, atom() | String.t()}
  def sync_refund(%Refund{} = refund) do
    Ysc.Logging.debug("[QB Sync] Starting sync_refund",
      refund_id: refund.id,
      reference_id: refund.reference_id,
      amount: inspect(refund.amount),
      sync_status: refund.quickbooks_sync_status,
      sales_receipt_id: refund.quickbooks_sales_receipt_id,
      payment_id: refund.payment_id
    )

    # Check if already synced
    if refund.quickbooks_sync_status == "synced" &&
         refund.quickbooks_sales_receipt_id do
      Ysc.Logging.info("[QB Sync] Refund already synced to QuickBooks",
        refund_id: refund.id,
        sales_receipt_id: refund.quickbooks_sales_receipt_id
      )

      # Even if already synced, check if any payouts are now ready to sync
      Ysc.Logging.debug("[QB Sync] Checking for payouts to sync after refund",
        refund_id: refund.id
      )

      check_and_enqueue_payout_syncs_for_refund(refund)

      {:ok, %{"Id" => refund.quickbooks_sales_receipt_id}}
    else
      Ysc.Logging.debug("[QB Sync] Refund not yet synced, proceeding with sync",
        refund_id: refund.id,
        current_status: refund.quickbooks_sync_status
      )

      do_sync_refund(refund)
    end
  end

  @doc """
  Syncs a payout to QuickBooks as a Deposit.

  Returns {:ok, deposit} on success, {:error, reason} on failure.

  Deposit entity API:
  https://developer.intuit.com/app/developer/qbo/docs/api/accounting/all-entities/deposit
  """
  @spec sync_payout(Payout.t()) :: {:ok, map()} | {:error, atom() | String.t()}
  def sync_payout(%Payout{} = payout) do
    Ysc.Logging.debug("[QB Sync] Starting sync_payout",
      payout_id: payout.id,
      stripe_payout_id: payout.stripe_payout_id,
      amount: inspect(payout.amount),
      sync_status: payout.quickbooks_sync_status,
      deposit_id: payout.quickbooks_deposit_id,
      arrival_date: payout.arrival_date
    )

    # Deposit presence, not quickbooks_sync_status, decides create vs. update:
    # a payout can be "synced" with a deposit that's since drifted (a payment
    # linked after the deposit was created), and status alone can't tell us
    # that - only asking QuickBooks what the Deposit actually contains can.
    cond do
      is_nil(payout.quickbooks_deposit_id) ->
        Ysc.Logging.debug(
          "[QB Sync] Payout not yet synced, proceeding with sync",
          payout_id: payout.id,
          current_status: payout.quickbooks_sync_status
        )

        do_sync_payout(payout)

      payout.quickbooks_transaction_type == "journal_entry" ->
        # A JournalEntry has no LinkedTxn, so there's nothing to diff it
        # against - unlike a Deposit, it can't drift when a payment/refund
        # links to this payout later. Leave it alone.
        Ysc.Logging.debug(
          "[QB Sync] Payout already synced as a JournalEntry, nothing to reconcile",
          payout_id: payout.id,
          quickbooks_deposit_id: payout.quickbooks_deposit_id
        )

        {:ok, %{"Id" => payout.quickbooks_deposit_id}}

      true ->
        reconcile_payout_deposit(payout)
    end
  end

  # Diffs the payout's currently-linked payments/refunds against what the
  # QuickBooks Deposit actually contains, and either leaves it alone (nothing
  # missing), sparse-updates it (missing + recent enough), or alerts a human
  # (missing + too old to safely auto-correct).
  defp reconcile_payout_deposit(%Payout{} = payout) do
    payout = Repo.get!(Payout, payout.id) |> Repo.preload([:payments, :refunds])

    case missing_payout_deposit_lines(payout) do
      {:ok, [], _existing_lines} ->
        Ysc.Logging.debug(
          "[QB Sync] Payout deposit already reflects all linked transactions",
          payout_id: payout.id,
          quickbooks_deposit_id: payout.quickbooks_deposit_id
        )

        # A caller (e.g. enqueue_quickbooks_sync_payout_if_ready/1) may have
        # already flipped sync_status to "pending" before enqueueing this
        # check. Since there's nothing to fix, the payout IS accurately
        # synced - say so, rather than leaving it stuck at "pending" with a
        # perfectly good deposit. Uses update_sync_status_payout/4 (not
        # update_sync_success_payout/3) specifically because it leaves
        # quickbooks_synced_at untouched - that field is what
        # payout_deposit_fresh_enough_to_autoupdate?/1 keys off, and bumping
        # it here would make an old, already-reconciled Deposit look "fresh"
        # again the next time a payment happens to link, letting a much
        # later auto-update slip past the safety window it's meant to
        # enforce.
        if payout.quickbooks_sync_status != "synced" do
          update_sync_status_payout(
            payout,
            "synced",
            nil,
            payout.quickbooks_response
          )
        end

        {:ok, %{"Id" => payout.quickbooks_deposit_id}}

      {:ok, missing_lines, existing_lines} ->
        # Freshness is checked first so a stale Deposit always reaches the
        # drift alert, even if the adjustment lookup below would fail.
        if payout_deposit_fresh_enough_to_autoupdate?(payout) do
          update_payout_deposit_with_adjustments(
            payout,
            missing_lines,
            existing_lines
          )
        else
          alert_stale_payout_deposit_drift(payout, missing_lines)
          {:ok, %{"Id" => payout.quickbooks_deposit_id}}
        end

      {:error, reason} ->
        Ysc.Logging.warning(
          "[QB Sync] Could not check payout deposit for drift, leaving it alone",
          payout_id: payout.id,
          quickbooks_deposit_id: payout.quickbooks_deposit_id,
          error: inspect(reason)
        )

        {:error, reason}
    end
  end

  # Returns the currently-linked-but-not-yet-in-QuickBooks line items for this
  # payout's Deposit, by comparing the Deposit's actual LinkedTxn references
  # against build_payout_line_items/1 (which already only includes
  # payments/refunds whose own Sales/Refund Receipt has synced), along with
  # the Deposit's existing lines.
  defp missing_payout_deposit_lines(
         %Payout{quickbooks_deposit_id: deposit_id} = payout
       ) do
    with {:ok, deposit} <- client_module().get_deposit_by_id(deposit_id) do
      existing_lines = deposit["Line"] || []

      existing_txn_ids =
        existing_lines
        |> Enum.flat_map(&(&1["LinkedTxn"] || []))
        |> MapSet.new(& &1["TxnId"])

      missing =
        payout
        |> build_payout_line_items()
        |> Enum.reject(fn line ->
          MapSet.member?(existing_txn_ids, missing_line_txn_id(line))
        end)

      {:ok, missing, existing_lines}
    end
  end

  defp update_payout_deposit_with_adjustments(
         %Payout{} = payout,
         missing_lines,
         existing_lines
       ) do
    case unlinked_payout_line_adjustments(existing_lines, missing_lines) do
      {:ok, adjustments} ->
        do_update_payout_deposit(payout, missing_lines, adjustments)

      {:error, reason} ->
        Ysc.Logging.warning(
          "[QB Sync] Could not resolve Undeposited Funds to adjust payout deposit, leaving it alone",
          payout_id: payout.id,
          quickbooks_deposit_id: payout.quickbooks_deposit_id,
          error: inspect(reason)
        )

        {:error, reason}
    end
  end

  # A payout first synced with nothing linked (e.g. its charge was a
  # late-settling ACH payment with no local payment yet) gets a Deposit whose
  # money sits on one unlinked Undeposited Funds line covering the whole
  # payout. When receipts later link, appending them beside that line would
  # count the same money twice, so shrink the unlinked line by what's being
  # linked (QuickBooks drops it once it reaches zero). Deposits built from
  # linked receipts have no such line and get no adjustment.
  defp unlinked_payout_line_adjustments(_existing_lines, []), do: {:ok, %{}}

  defp unlinked_payout_line_adjustments(existing_lines, missing_lines) do
    with {:ok, %{value: undeposited_funds_id}} <-
           get_undeposited_funds_account_ref() do
      unlinked_line =
        Enum.find(existing_lines, fn line ->
          (line["LinkedTxn"] || []) == [] and
            get_in(line, ["DepositLineDetail", "AccountRef", "value"]) ==
              undeposited_funds_id
        end)

      case unlinked_line do
        %{"Id" => line_id} ->
          linked_total =
            Enum.reduce(missing_lines, Decimal.new(0), fn line, acc ->
              Decimal.add(acc, line.amount)
            end)

          {:ok, %{line_id => Decimal.negate(linked_total)}}

        _ ->
          {:ok, %{}}
      end
    end
  end

  defp payout_deposit_fresh_enough_to_autoupdate?(%Payout{
         quickbooks_synced_at: nil
       }),
       do: true

  defp payout_deposit_fresh_enough_to_autoupdate?(%Payout{
         quickbooks_synced_at: synced_at
       }) do
    cutoff =
      DateTime.add(
        DateTime.utc_now(),
        -@payout_deposit_autoupdate_window_days,
        :day
      )

    DateTime.compare(synced_at, cutoff) != :lt
  end

  defp do_update_payout_deposit(%Payout{} = payout, missing_lines, adjustments) do
    idempotency_key =
      qb_idempotency_key({"dep_payout_update", missing_lines}, payout)

    # Adjustments follow from missing_lines, so the key above still covers them.
    opts =
      if adjustments == %{},
        do: [idempotency_key: idempotency_key],
        else: [
          idempotency_key: idempotency_key,
          line_amount_adjustments: adjustments
        ]

    case client_module().update_deposit(
           payout.quickbooks_deposit_id,
           missing_lines,
           opts
         ) do
      {:ok, deposit} ->
        deposit_id = Map.get(deposit, "Id") || payout.quickbooks_deposit_id
        update_sync_success_payout(payout, deposit_id, deposit)

        Ysc.Logging.info(
          "[QB Sync] Updated payout deposit with newly-linked transactions",
          payout_id: payout.id,
          quickbooks_deposit_id: deposit_id,
          added_lines: length(missing_lines)
        )

        {:ok, deposit}

      {:error, :stale_object} = error ->
        alert_stale_payout_deposit_sync_conflict(payout, missing_lines)
        error

      {:error, reason} = error ->
        Ysc.Logging.warning("[QB Sync] Failed to update payout deposit",
          payout_id: payout.id,
          quickbooks_deposit_id: payout.quickbooks_deposit_id,
          error: inspect(reason)
        )

        error
    end
  end

  defp alert_stale_payout_deposit_drift(%Payout{} = payout, missing_lines) do
    message =
      "QuickBooks Deposit #{payout.quickbooks_deposit_id} for payout " <>
        "#{payout.stripe_payout_id} is missing #{length(missing_lines)} " <>
        "linked transaction(s), but it's older than " <>
        "#{@payout_deposit_autoupdate_window_days} days so it was left " <>
        "alone instead of being auto-corrected (likely already " <>
        "bank-reconciled). Correct it manually in QuickBooks."

    Ysc.Logging.warning(message,
      payout_id: payout.id,
      quickbooks_deposit_id: payout.quickbooks_deposit_id,
      missing_line_descriptions: Enum.map(missing_lines, & &1.description)
    )

    Discord.send_warning(message,
      fields: [
        %{name: "Payout", value: payout.stripe_payout_id},
        %{name: "Deposit ID", value: payout.quickbooks_deposit_id},
        %{name: "Missing lines", value: to_string(length(missing_lines))}
      ]
    )
  end

  defp alert_stale_payout_deposit_sync_conflict(
         %Payout{} = payout,
         missing_lines
       ) do
    message =
      "QuickBooks Deposit #{payout.quickbooks_deposit_id} for payout " <>
        "#{payout.stripe_payout_id} was edited elsewhere (stale SyncToken) " <>
        "while trying to add #{length(missing_lines)} missing linked " <>
        "transaction(s) - not overwriting it. Check the Deposit in " <>
        "QuickBooks and reconcile manually if needed."

    Ysc.Logging.warning(message,
      payout_id: payout.id,
      quickbooks_deposit_id: payout.quickbooks_deposit_id
    )

    Discord.send_warning(message,
      fields: [
        %{name: "Payout", value: payout.stripe_payout_id},
        %{name: "Deposit ID", value: payout.quickbooks_deposit_id},
        %{name: "Missing lines", value: to_string(length(missing_lines))}
      ]
    )
  end

  # Private functions

  defp do_sync_payment(%Payment{} = payment) do
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payment: Starting payment sync process",
      payment_id: payment.id
    )

    # Reload payment to ensure we have the latest state
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payment: Reloading payment from database",
      payment_id: payment.id
    )

    payment = Repo.reload!(payment)

    # Mark as attempting sync
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payment: Marking payment as pending sync",
      payment_id: payment.id
    )

    update_sync_status(payment, "pending", nil, nil)

    # Reload again after status update to ensure we have the updated payment
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payment: Reloading payment after status update",
      payment_id: payment.id
    )

    payment = Repo.reload!(payment)

    Ysc.Logging.debug("[QB Sync] do_sync_payment: Starting sync pipeline",
      payment_id: payment.id,
      user_id: payment.user_id
    )

    with {:ok, customer_id} <- get_customer_id_for_payment(payment),
         {:ok, entity_info} <- get_payment_entity_info(payment),
         {:ok, item_id} <- get_item_id_for_entity(entity_info),
         {:ok, sales_receipt} <-
           create_payment_sales_receipt(
             payment,
             customer_id,
             item_id,
             entity_info
           ) do
      sales_receipt_id = Map.get(sales_receipt, "Id")

      Ysc.Logging.debug(
        "[QB Sync] do_sync_payment: Sales receipt created successfully",
        payment_id: payment.id,
        sales_receipt_id: sales_receipt_id,
        sales_receipt: inspect(sales_receipt, limit: :infinity)
      )

      # Update payment with sync success
      Ysc.Logging.debug(
        "[QB Sync] do_sync_payment: Updating payment with sync success",
        payment_id: payment.id,
        sales_receipt_id: sales_receipt_id
      )

      update_sync_success(payment, sales_receipt_id, sales_receipt)

      Ysc.Logging.info("[QB Sync] Successfully synced payment to QuickBooks",
        payment_id: payment.id,
        sales_receipt_id: sales_receipt_id
      )

      # Check if any payouts are now ready to sync
      Ysc.Logging.debug(
        "[QB Sync] do_sync_payment: Checking for payouts to sync",
        payment_id: payment.id
      )

      check_and_enqueue_payout_syncs_for_payment(payment)

      {:ok, sales_receipt}
    else
      {:error, :rate_limited} = error ->
        # Rate limit is expected and not an error - log as warning
        Ysc.Logging.warning(
          "[QB Sync] do_sync_payment: QuickBooks rate limit exceeded, will retry",
          payment_id: payment.id,
          payment_reference_id: payment.reference_id
        )

        # Update payment with sync failure but mark as retriable
        update_sync_failure(payment, :rate_limited)
        error

      {:error, reason} = error ->
        log_qb_sync_failure(
          "[QB Sync] do_sync_payment: Sync failed in pipeline - Error: #{inspect(reason)}, Payment ID: #{payment.id}, Reference ID: #{payment.reference_id}, User ID: #{payment.user_id}",
          payment_id: payment.id,
          payment_reference_id: payment.reference_id,
          error_reason: reason,
          error_type: inspect(reason),
          full_error: inspect(error),
          user_id: payment.user_id,
          extra: %{
            payment_id: payment.id,
            payment_reference_id: payment.reference_id,
            user_id: payment.user_id,
            amount: Money.to_string!(payment.amount),
            error: inspect(reason)
          },
          tags: %{
            quickbooks_operation: "sync_payment",
            error_type: inspect(reason)
          }
        )

        # Update payment with sync failure
        update_sync_failure(payment, reason)
        error
    end
  end

  defp do_sync_refund(%Refund{} = refund) do
    Ysc.Logging.debug("[QB Sync] do_sync_refund: Starting refund sync process",
      refund_id: refund.id,
      payment_id: refund.payment_id
    )

    # Mark as attempting sync
    Ysc.Logging.debug(
      "[QB Sync] do_sync_refund: Marking refund as pending sync",
      refund_id: refund.id
    )

    update_sync_status_refund(refund, "pending", nil, nil)

    Ysc.Logging.debug("[QB Sync] do_sync_refund: Starting sync pipeline",
      refund_id: refund.id,
      payment_id: refund.payment_id
    )

    with {:ok, payment} <- get_payment(refund.payment_id),
         {:ok, customer_id} <- get_customer_id_for_payment(payment),
         {:ok, entity_info} <- get_payment_entity_info(payment),
         {:ok, item_id} <- get_item_id_for_entity(entity_info),
         {:ok, refund_receipt} <-
           create_refund_sales_receipt(
             refund,
             customer_id,
             item_id,
             entity_info
           ) do
      refund_receipt_id = Map.get(refund_receipt, "Id")

      Ysc.Logging.debug(
        "[QB Sync] do_sync_refund: Refund receipt created successfully",
        refund_id: refund.id,
        refund_receipt_id: refund_receipt_id,
        refund_receipt: inspect(refund_receipt, limit: :infinity)
      )

      # Update refund with sync success
      Ysc.Logging.debug(
        "[QB Sync] do_sync_refund: Updating refund with sync success",
        refund_id: refund.id,
        refund_receipt_id: refund_receipt_id
      )

      update_sync_success_refund(refund, refund_receipt_id, refund_receipt)

      Ysc.Logging.info("[QB Sync] Successfully synced refund to QuickBooks",
        refund_id: refund.id,
        refund_receipt_id: refund_receipt_id
      )

      # Check if any payouts are now ready to sync
      Ysc.Logging.debug(
        "[QB Sync] do_sync_refund: Checking for payouts to sync",
        refund_id: refund.id
      )

      check_and_enqueue_payout_syncs_for_refund(refund)

      {:ok, refund_receipt}
    else
      {:error, :rate_limited} = error ->
        # Rate limit is expected and not an error - log as warning
        Ysc.Logging.warning(
          "[QB Sync] do_sync_refund: QuickBooks rate limit exceeded, will retry",
          refund_id: refund.id,
          refund_reference_id: refund.reference_id
        )

        # Update refund with sync failure but mark as retriable
        update_sync_failure_refund(refund, :rate_limited)
        error

      {:error, reason} = error ->
        log_qb_sync_failure(
          "[QB Sync] do_sync_refund: Sync failed in pipeline - Error: #{inspect(reason)}, Refund ID: #{refund.id}, Reference ID: #{refund.reference_id}, Payment ID: #{refund.payment_id}",
          refund_id: refund.id,
          refund_reference_id: refund.reference_id,
          error_reason: reason,
          error_type: inspect(reason),
          full_error: inspect(error),
          payment_id: refund.payment_id,
          extra: %{
            refund_id: refund.id,
            refund_reference_id: refund.reference_id,
            payment_id: refund.payment_id,
            amount: Money.to_string!(refund.amount),
            error: inspect(reason)
          },
          tags: %{
            quickbooks_operation: "sync_refund",
            error_type: inspect(reason)
          }
        )

        # Update refund with sync failure
        update_sync_failure_refund(refund, reason)
        error
    end
  end

  defp do_sync_payout(%Payout{} = payout) do
    Ysc.Logging.debug("[QB Sync] do_sync_payout: Starting payout sync process",
      payout_id: payout.id
    )

    # Mark as attempting sync
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payout: Marking payout as pending sync",
      payout_id: payout.id
    )

    update_sync_status_payout(payout, "pending", nil, nil)

    # Load payout with payments and refunds
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payout: Loading payout with payments and refunds",
      payout_id: payout.id
    )

    # Reload payout fresh from database first, then preload associations
    # This ensures we don't have stale struct with empty associations
    payout = Repo.get!(Payout, payout.id)
    payout = Repo.preload(payout, [:payments, :refunds])

    Ysc.Logging.info("[QB Sync] do_sync_payout: Loaded payout data",
      payout_id: payout.id,
      stripe_payout_id: payout.stripe_payout_id,
      payout_amount: Money.to_string!(payout.amount),
      fee_total:
        if(payout.fee_total, do: Money.to_string!(payout.fee_total), else: nil),
      payments_count: length(payout.payments),
      refunds_count: length(payout.refunds),
      payment_ids: Enum.map(payout.payments, & &1.id),
      payment_reference_ids: Enum.map(payout.payments, & &1.reference_id),
      refund_ids: Enum.map(payout.refunds, & &1.id),
      refund_reference_ids: Enum.map(payout.refunds, & &1.reference_id),
      quickbooks_sync_status: payout.quickbooks_sync_status
    )

    # Verify all linked payments and refunds are synced before proceeding
    Ysc.Logging.debug(
      "[QB Sync] do_sync_payout: Verifying all transactions are synced",
      payout_id: payout.id
    )

    with :ok <- verify_all_transactions_synced(payout),
         {:ok, transaction, transaction_type} <-
           create_payout_transaction(payout) do
      transaction_id = Map.get(transaction, "Id")

      Ysc.Logging.debug(
        "[QB Sync] do_sync_payout: #{transaction_type} created successfully",
        payout_id: payout.id,
        transaction_id: transaction_id,
        transaction_type: transaction_type,
        transaction: inspect(transaction, limit: :infinity)
      )

      # Update payout with sync success
      Ysc.Logging.debug(
        "[QB Sync] do_sync_payout: Updating payout with sync success",
        payout_id: payout.id,
        transaction_id: transaction_id
      )

      update_sync_success_payout(
        payout,
        transaction_id,
        transaction,
        transaction_type
      )

      Ysc.Logging.info("[QB Sync] Successfully synced payout to QuickBooks",
        payout_id: payout.id,
        transaction_id: transaction_id,
        transaction_type: transaction_type,
        payments_count: length(payout.payments),
        refunds_count: length(payout.refunds)
      )

      {:ok, transaction}
    else
      {:error, :rate_limited} = error ->
        # Rate limit is expected and not an error - log as warning
        Ysc.Logging.warning(
          "[QB Sync] do_sync_payout: QuickBooks rate limit exceeded, will retry",
          payout_id: payout.id,
          stripe_payout_id: payout.stripe_payout_id
        )

        # Update payout with sync failure but mark as retriable
        update_sync_failure_payout(payout, :rate_limited)
        error

      {:error, reason} = error ->
        qb_bank_account_id =
          Application.get_env(:ysc, :quickbooks)[:bank_account_id]

        log_qb_sync_failure(
          "[QB Sync] do_sync_payout: Sync failed in pipeline - Error: #{inspect(reason)}, Payout ID: #{payout.id}, Stripe Payout ID: #{inspect(payout.stripe_payout_id)}, Payments: #{length(payout.payments)}, Refunds: #{length(payout.refunds)}",
          payout_id: payout.id,
          stripe_payout_id: payout.stripe_payout_id,
          error_reason: reason,
          error_type: inspect(reason),
          full_error: inspect(error),
          payments_count: length(payout.payments),
          refunds_count: length(payout.refunds),
          quickbooks_bank_account_id: qb_bank_account_id,
          extra: %{
            payout_id: payout.id,
            stripe_payout_id: payout.stripe_payout_id,
            amount: Money.to_string!(payout.amount),
            payments_count: length(payout.payments),
            refunds_count: length(payout.refunds),
            error: inspect(reason),
            quickbooks_bank_account_id: qb_bank_account_id
          },
          tags: %{
            quickbooks_operation: "sync_payout",
            error_type: inspect(reason)
          }
        )

        # Update payout with sync failure
        update_sync_failure_payout(payout, reason)
        error
    end
  end

  # Resolves QuickBooks customer_id for a payment. Uses the payment's user when present;
  # when user_id is nil or user not found, uses config :system_customer_id if set so
  # system/anonymous payments can still export (e.g. for payouts).
  #
  # Guest ticket sales take the fallback on purpose. A guest's name and email are
  # unverified input from a public form, so they never create or select a
  # QuickBooks customer; see with_guest_buyer/2 for how the receipt names them.
  @dialyzer {:nowarn_function, get_customer_id_for_payment: 1}
  defp get_customer_id_for_payment(%Payment{user_id: user_id} = payment) do
    case get_user(user_id) do
      {:ok, user} ->
        get_or_create_customer(user)

      {:error, :user_not_found} ->
        system_customer_id =
          Application.get_env(:ysc, :quickbooks, [])[:system_customer_id]

        if system_customer_id && system_customer_id != "" do
          Ysc.Logging.info(
            "[QB Sync] Using system_customer_id for payment with no user",
            payment_id: payment.id,
            payment_reference_id: payment.reference_id
          )

          {:ok, system_customer_id}
        else
          Ysc.Logging.warning(
            "[QB Sync] Payment has no user and quickbooks system_customer_id is not configured",
            payment_id: payment.id,
            payment_reference_id: payment.reference_id
          )

          {:error, :user_not_found}
        end
    end
  end

  defp get_user(nil) do
    Ysc.Logging.debug("[QB Sync] get_user: user_id is nil")
    {:error, :user_not_found}
  end

  defp get_user(user_id) do
    Ysc.Logging.debug("[QB Sync] get_user: Fetching user",
      user_id: user_id
    )

    case Repo.get(User, user_id) do
      nil ->
        Ysc.Logging.warning("[QB Sync] get_user: User not found",
          user_id: user_id
        )

        {:error, :user_not_found}

      user ->
        Ysc.Logging.debug("[QB Sync] get_user: User found",
          user_id: user_id,
          user_email: user.email
        )

        {:ok, user}
    end
  end

  defp get_payment(payment_id) do
    Ysc.Logging.debug("[QB Sync] get_payment: Fetching payment",
      payment_id: payment_id
    )

    case Repo.get(Payment, payment_id) do
      nil ->
        Ysc.Logging.warning("[QB Sync] get_payment: Payment not found",
          payment_id: payment_id
        )

        {:error, :payment_not_found}

      payment ->
        Ysc.Logging.debug("[QB Sync] get_payment: Payment found",
          payment_id: payment_id,
          reference_id: payment.reference_id,
          amount: inspect(payment.amount)
        )

        {:ok, payment}
    end
  end

  defp get_or_create_customer(user) do
    Ysc.Logging.debug(
      "[QB Sync] get_or_create_customer: Getting or creating QuickBooks customer",
      user_id: user.id,
      user_email: user.email,
      existing_quickbooks_customer_id: user.quickbooks_customer_id
    )

    case Quickbooks.get_or_create_customer(user) do
      {:ok, customer_id} ->
        Ysc.Logging.debug(
          "[QB Sync] get_or_create_customer: Customer ID obtained",
          user_id: user.id,
          customer_id: customer_id
        )

        {:ok, customer_id}

      {:error, reason} = error ->
        log_qb_sync_failure(
          "[QB Sync] get_or_create_customer: Failed to get or create customer - Error: #{inspect(reason)}, User ID: #{user.id}, Email: #{user.email}, Existing QB Customer ID: #{inspect(user.quickbooks_customer_id)}",
          user_id: user.id,
          user_email: user.email,
          existing_quickbooks_customer_id: user.quickbooks_customer_id,
          error_reason: reason,
          error_type: inspect(reason),
          full_error: inspect(error),
          extra: %{
            user_id: user.id,
            user_email: user.email,
            existing_quickbooks_customer_id: user.quickbooks_customer_id,
            error: inspect(reason)
          },
          tags: %{
            quickbooks_operation: "get_or_create_customer",
            error_type: inspect(reason)
          }
        )

        error
    end
  end

  # Guest ticket sales share the system customer, so the receipt's private note
  # (internal to QuickBooks) is where the books say who bought the tickets.
  defp with_guest_buyer(private_note, %Payment{user_id: nil} = payment) do
    query = payment_ticket_order_query(payment.id, payment.external_payment_id)
    order = Repo.one(query)

    if TicketOrder.guest?(order) do
      Enum.join(
        [
          private_note,
          "Guest buyer: #{TicketOrder.buyer_name(order)} <#{TicketOrder.buyer_email(order)}>",
          "Ticket order: #{order.reference_id}"
        ],
        "\n"
      )
    else
      private_note
    end
  end

  defp with_guest_buyer(private_note, _payment), do: private_note

  # Matches on payment_intent_id as well as payment_id: the sync job is enqueued
  # when the ledger payment is recorded, before the order's payment_id is set.
  # Filters on those two indexed columns only, so the planner does not walk
  # every guest order through the user_id index.
  defp payment_ticket_order_query(payment_id, external_payment_id) do
    # No order has an empty intent id, and Ecto rejects comparing with nil.
    payment_intent_id = external_payment_id || ""

    from(o in TicketOrder,
      where:
        o.payment_id == ^payment_id or
          o.payment_intent_id == ^payment_intent_id,
      select:
        struct(o, [
          :reference_id,
          :user_id,
          :guest_email,
          :guest_first_name,
          :guest_last_name
        ]),
      limit: 1
    )
  end

  @dialyzer {:nowarn_function, get_payment_entity_info: 1}
  defp get_payment_entity_info(%Payment{} = payment) do
    Ysc.Logging.debug(
      "[QB Sync] get_payment_entity_info: Fetching entity info for payment",
      payment_id: payment.id
    )

    # Get all revenue entries for this payment to detect mixed event/donation payments
    entries =
      from(e in LedgerEntry,
        join: a in assoc(e, :account),
        where: e.payment_id == ^payment.id,
        where: e.debit_credit == "credit",
        where:
          e.related_entity_type in ^[
            "event",
            "booking",
            "donation",
            "membership",
            "merch"
          ],
        where: a.account_type == "revenue",
        order_by: [desc: e.inserted_at],
        preload: [:account]
      )
      |> Repo.all()

    Ysc.Logging.debug(
      "[QB Sync] get_payment_entity_info: Found revenue entries",
      payment_id: payment.id,
      entries_count: length(entries),
      entry_types: Enum.map(entries, fn e -> e.related_entity_type end)
    )

    # Check if we have both event and donation entries (mixed payment)
    event_entry =
      Enum.find(entries, fn e -> e.related_entity_type in [:event, "event"] end)

    donation_entry =
      Enum.find(entries, fn e ->
        e.related_entity_type in [:donation, "donation"]
      end)

    Ysc.Logging.debug("[QB Sync] get_payment_entity_info: Entry analysis",
      payment_id: payment.id,
      has_event_entry: !is_nil(event_entry),
      has_donation_entry: !is_nil(donation_entry)
    )

    result =
      cond do
        # Mixed event/donation payment
        event_entry && donation_entry ->
          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Detected mixed event/donation payment",
            payment_id: payment.id,
            event_amount: inspect(event_entry.amount),
            donation_amount: inspect(donation_entry.amount)
          )

          {:ok,
           %{
             entity_type: :mixed_event_donation,
             property: nil,
             event_entry: event_entry,
             donation_entry: donation_entry,
             entries: entries
           }}

        # Single entity type payment
        event_entry ->
          entity_type =
            case event_entry.related_entity_type do
              atom when is_atom(atom) -> atom
              string when is_binary(string) -> String.to_existing_atom(string)
            end

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Detected event entry",
            payment_id: payment.id,
            entity_type: entity_type
          )

          property =
            if entity_type == :booking do
              Ysc.Logging.debug(
                "[QB Sync] get_payment_entity_info: Determining booking property",
                payment_id: payment.id
              )

              determine_booking_property(payment)
            else
              nil
            end

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Event entity info determined",
            payment_id: payment.id,
            entity_type: entity_type,
            property: property
          )

          {:ok,
           %{entity_type: entity_type, property: property, entry: event_entry}}

        donation_entry ->
          fund = Ysc.Stripe.DonationPaymentLink.payment_link_fund(payment)

          entity_type =
            if fund do
              :payment_link_donation
            else
              case donation_entry.related_entity_type do
                atom when is_atom(atom) -> atom
                string when is_binary(string) -> String.to_existing_atom(string)
              end
            end

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Detected donation entry",
            payment_id: payment.id,
            entity_type: entity_type,
            quickbooks_account: fund && fund.account
          )

          {:ok,
           %{
             entity_type: entity_type,
             property: nil,
             entry: donation_entry,
             account: fund && fund.account,
             class: fund && fund.class
           }}

        # Check for membership entry (must be before the generic fallback
        # so we can determine the membership type: single vs family)
        membership_entry =
            Enum.find(entries, fn e ->
              e.related_entity_type in [:membership, "membership"]
            end) ->
          entity_type =
            case membership_entry.related_entity_type do
              atom when is_atom(atom) -> atom
              string when is_binary(string) -> String.to_existing_atom(string)
            end

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Detected membership entry",
            payment_id: payment.id,
            entity_type: entity_type,
            entity_id: membership_entry.related_entity_id
          )

          # Get membership type (single vs family) from subscription
          membership_type =
            get_membership_type_from_entity_id(
              membership_entry.related_entity_id
            )

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Membership type determined",
            payment_id: payment.id,
            membership_type: membership_type
          )

          {:ok,
           %{
             entity_type: entity_type,
             property: membership_type,
             entry: membership_entry
           }}

        # Try to find any other revenue entry (booking, etc.)
        entry = List.first(entries) ->
          entity_type =
            case entry.related_entity_type do
              atom when is_atom(atom) -> atom
              string when is_binary(string) -> String.to_existing_atom(string)
            end

          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: Using first revenue entry",
            payment_id: payment.id,
            entity_type: entity_type
          )

          property =
            if entity_type == :booking do
              Ysc.Logging.debug(
                "[QB Sync] get_payment_entity_info: Determining booking property",
                payment_id: payment.id
              )

              determine_booking_property(payment)
            else
              nil
            end

          info = %{entity_type: entity_type, property: property, entry: entry}

          # A merch payment books shipping to its own revenue account.
          info =
            if entity_type == :merch,
              do:
                Map.put(info, :shipping_amount, merch_shipping_amount(entries)),
              else: info

          {:ok, info}

        # Default to membership if no entity type found
        true ->
          Ysc.Logging.debug(
            "[QB Sync] get_payment_entity_info: No entity type found, defaulting to Membership Dues",
            payment_id: payment.id
          )

          {:ok, %{entity_type: :membership, property: nil, entry: nil}}
      end

    Ysc.Logging.debug("[QB Sync] get_payment_entity_info: Final result",
      payment_id: payment.id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  # The shipping part of a merch payment's revenue entries, or nil if it was
  # booked as a single amount (every payment before shipping was split out).
  defp merch_shipping_amount(entries) do
    case Enum.find(entries, &(&1.account.name == "merch_shipping_revenue")) do
      nil -> nil
      entry -> entry.amount
    end
  end

  defp get_membership_type_from_entity_id(nil), do: nil

  defp get_membership_type_from_entity_id(subscription_id) do
    Ysc.Logging.debug(
      "[QB Sync] get_membership_type_from_entity_id: Getting membership type",
      subscription_id: subscription_id
    )

    case Subscriptions.get_subscription(subscription_id) do
      %{} = subscription ->
        subscription = Repo.preload(subscription, :subscription_items)

        membership_type =
          case subscription.subscription_items do
            [item | _] ->
              membership_plans =
                Application.get_env(:ysc, :membership_plans, [])

              case Enum.find(
                     membership_plans,
                     &(&1.stripe_price_id == item.stripe_price_id)
                   ) do
                %{id: plan_id} when plan_id in [:family, "family"] -> :family
                %{id: plan_id} when plan_id in [:single, "single"] -> :single
                _ -> nil
              end

            _ ->
              nil
          end

        Ysc.Logging.debug(
          "[QB Sync] get_membership_type_from_entity_id: Membership type determined",
          subscription_id: subscription_id,
          membership_type: membership_type
        )

        membership_type

      nil ->
        Ysc.Logging.debug(
          "[QB Sync] get_membership_type_from_entity_id: Subscription not found, defaulting to Membership Dues",
          subscription_id: subscription_id
        )

        nil
    end
  end

  defp determine_booking_property(%Payment{} = payment) do
    Ysc.Logging.debug(
      "[QB Sync] determine_booking_property: Determining property for booking",
      payment_id: payment.id
    )

    # First, try to get the booking from ledger entries
    booking_entry =
      from(e in LedgerEntry,
        where: e.payment_id == ^payment.id,
        where: e.related_entity_type == :booking,
        limit: 1
      )
      |> Repo.one()

    result =
      if booking_entry && booking_entry.related_entity_id do
        Ysc.Logging.debug(
          "[QB Sync] determine_booking_property: Found booking entry, fetching booking",
          payment_id: payment.id,
          booking_id: booking_entry.related_entity_id
        )

        try do
          booking = Bookings.get_booking!(booking_entry.related_entity_id)

          Ysc.Logging.debug(
            "[QB Sync] determine_booking_property: Got booking, using property field",
            payment_id: payment.id,
            booking_id: booking.id,
            property: booking.property
          )

          # Convert atom property to our expected format
          case booking.property do
            :tahoe ->
              :tahoe

            :clear_lake ->
              :clear_lake

            _ ->
              Ysc.Logging.warning(
                "[QB Sync] determine_booking_property: Unknown booking property, falling back to account check",
                payment_id: payment.id,
                booking_property: booking.property
              )

              nil
          end
        rescue
          Ecto.NoResultsError ->
            Ysc.Logging.warning(
              "[QB Sync] determine_booking_property: Booking not found, falling back to account check",
              payment_id: payment.id,
              booking_id: booking_entry.related_entity_id
            )

            nil
        end
      else
        Ysc.Logging.debug(
          "[QB Sync] determine_booking_property: No booking entry found, checking account names",
          payment_id: payment.id
        )

        nil
      end

    # If we couldn't determine from booking, check account names
    result =
      if is_nil(result) do
        Ysc.Logging.debug(
          "[QB Sync] determine_booking_property: Checking ledger account names",
          payment_id: payment.id
        )

        entries =
          from(e in LedgerEntry,
            join: a in assoc(e, :account),
            where: e.payment_id == ^payment.id,
            where:
              a.name in ["tahoe_booking_revenue", "clear_lake_booking_revenue"],
            preload: [account: a]
          )
          |> Repo.all()

        Ysc.Logging.debug(
          "[QB Sync] determine_booking_property: Found entries with account names",
          payment_id: payment.id,
          entries_count: length(entries),
          account_names: Enum.map(entries, fn e -> e.account.name end)
        )

        case entries do
          [%{account: %{name: "tahoe_booking_revenue"}} | _] ->
            Ysc.Logging.debug(
              "[QB Sync] determine_booking_property: Determined as Tahoe from account name",
              payment_id: payment.id
            )

            :tahoe

          [%{account: %{name: "clear_lake_booking_revenue"}} | _] ->
            Ysc.Logging.debug(
              "[QB Sync] determine_booking_property: Determined as Clear Lake from account name",
              payment_id: payment.id
            )

            :clear_lake

          _ ->
            Ysc.Logging.warning(
              "[QB Sync] determine_booking_property: Could not determine property",
              payment_id: payment.id
            )

            nil
        end
      else
        result
      end

    Ysc.Logging.debug("[QB Sync] determine_booking_property: Final result",
      payment_id: payment.id,
      property: result
    )

    result
  end

  defp get_item_id_for_entity(%{entity_type: :mixed_event_donation}) do
    Ysc.Logging.debug(
      "[QB Sync] get_item_id_for_entity: Mixed event/donation payment, item_id not needed"
    )

    # Mixed receipts pick an item per line (create_mixed_payment_sales_receipt
    # and put_mixed_refund_lines)
    {:ok, nil}
  end

  defp get_item_id_for_entity(entity_info) do
    Ysc.Logging.debug(
      "[QB Sync] get_item_id_for_entity: Getting item ID for entity",
      entity_type: entity_info.entity_type,
      property: entity_info.property
    )

    get_quickbooks_item_id(entity_info)
  end

  # Payment-link donations must post to their own income account. Never reuse
  # the event-donation item, and never fall through to Special Project Fundraising
  # when that account is missing.
  defp get_quickbooks_item_id(%{
         entity_type: :payment_link_donation,
         account: account
       })
       when is_binary(account) and account != "" do
    case income_account_ref_named(account) do
      {:error, reason} when reason in [:rate_limited, :request_failed] ->
        {:error, reason}

      nil ->
        Ysc.Logging.error(
          "[QB Sync] get_quickbooks_item_id: Payment link donation income account was not found. Create that account in QuickBooks. Event donation accounts are not used for this payment.",
          account_name: account
        )

        {:error, :no_income_account_for_item}

      account_ref ->
        with {:ok, item_id} <-
               resolve_payment_link_donation_item_id(account, account_ref) do
          ensure_payment_link_donation_item_account(item_id, account_ref)
        end
    end
  end

  defp get_quickbooks_item_id(%{entity_type: :payment_link_donation}) do
    Ysc.Logging.error(
      "[QB Sync] get_quickbooks_item_id: Payment link donation has no fund account"
    )

    {:error, :no_income_account_for_item}
  end

  defp get_quickbooks_item_id(%{entity_type: entity_type, property: property}) do
    Ysc.Logging.debug(
      "[QB Sync] get_quickbooks_item_id: Getting or creating item",
      entity_type: entity_type,
      property: property
    )

    item_name = determine_item_name(entity_type, property)

    Ysc.Logging.debug("[QB Sync] get_quickbooks_item_id: Item name determined",
      entity_type: entity_type,
      property: property,
      item_name: item_name
    )

    config_key = determine_config_key(entity_type, property)

    case Application.get_env(:ysc, :quickbooks, [])[config_key] do
      nil ->
        get_or_create_item_via_api(item_name, entity_type, property)

      configured_item_id ->
        Ysc.Logging.debug(
          "[QB Sync] get_quickbooks_item_id: Using configured item ID override",
          item_name: item_name,
          item_id: configured_item_id
        )

        ensure_item_has_income_account(
          configured_item_id,
          entity_type,
          property
        )
    end
  end

  @doc """
  Finds the QuickBooks income account with this name, creating it if missing.
  """
  def ensure_income_account(name) when is_binary(name) do
    case income_account_ref_named(name) do
      %{} = ref -> {:ok, ref}
      {:error, _reason} = error -> error
      nil -> {:error, :income_account_unavailable}
    end
  end

  defp income_account_ref_named(name) when is_binary(name) do
    case client_module().query_account_by_name(name) do
      {:ok, account_id} when is_binary(account_id) and account_id != "" ->
        %{value: account_id, name: name}

      {:error, reason} when reason in [:rate_limited, :request_failed] ->
        {:error, reason}

      {:error, :not_found} ->
        Ysc.Logging.info(
          "[QB Sync] QuickBooks income account not found, creating it",
          account: name
        )

        create_result =
          with {:ok, parent_account_id} <- payment_link_parent_account_id() do
            client_module().create_account(name,
              account_type: "Income",
              account_sub_type: "NonProfitIncome",
              parent_account_id: parent_account_id
            )
          end

        case create_result do
          {:ok, account_id} when is_binary(account_id) and account_id != "" ->
            %{value: account_id, name: name}

          error ->
            Ysc.Logging.error(
              "[QB Sync] Failed to create QuickBooks income account",
              account: name,
              error: inspect(error)
            )

            case error do
              {:error, reason}
              when reason in [:rate_limited, :request_failed] ->
                error

              _ ->
                nil
            end
        end

      _ ->
        nil
    end
  end

  # Payment-link donation funds are sub-accounts of Special Project Fundraising.
  # If that parent is missing the fund is created at the top level instead of
  # blocking the donation.
  defp payment_link_parent_account_id do
    case client_module().query_account_by_name(
           @payment_link_donation_parent_account
         ) do
      {:ok, id} when is_binary(id) and id != "" ->
        {:ok, id}

      {:error, reason} when reason in [:rate_limited, :request_failed] ->
        {:error, reason}

      _ ->
        Ysc.Logging.warning(
          "[QB Sync] Parent account for payment link donations not found; creating the fund at the top level",
          parent_account: @payment_link_donation_parent_account
        )

        {:ok, nil}
    end
  end

  defp resolve_payment_link_donation_item_id(account_name, account_ref) do
    client_module().get_or_create_item(account_name,
      income_account_ref: account_ref
    )
  end

  defp ensure_payment_link_donation_item_account(
         item_id,
         %{value: account_id} = account_ref
       ) do
    donation_item_id =
      present_config_string(
        Application.get_env(:ysc, :quickbooks, [])[:donation_item_id]
      )

    if donation_item_id == item_id do
      Ysc.Logging.error(
        "[QB Sync] Payment link donation item is the event donation item, so the receipt would post to Special Project Fundraising.",
        item_id: item_id
      )

      {:error, :payment_link_donation_uses_donation_item}
    else
      case client_module().get_item_by_id(item_id) do
        {:ok, item} ->
          current = income_account_id(item)

          if current == account_id do
            {:ok, item_id}
          else
            if is_binary(current) and current != "" do
              Ysc.Logging.error(
                "[QB Sync] Payment link donation item already posts to a different income account",
                item_id: item_id,
                current_account_id: current,
                account_id: account_id
              )

              {:error, :payment_link_item_income_account_mismatch}
            else
              Ysc.Logging.info(
                "[QB Sync] Setting payment link donation item income account",
                item_id: item_id,
                account_id: account_id
              )

              case client_module().update_item_income_account(
                     item_id,
                     account_ref
                   ) do
                {:ok, _} -> {:ok, item_id}
                error -> error
              end
            end
          end

        {:error, reason} = error ->
          Ysc.Logging.error(
            "[QB Sync] Could not verify payment link donation item income account",
            item_id: item_id,
            error: inspect(reason)
          )

          error
      end
    end
  end

  defp income_account_id(item) when is_map(item) do
    ref = item["IncomeAccountRef"] || item[:IncomeAccountRef]

    case ref do
      %{"value" => value} when is_binary(value) -> value
      %{value: value} when is_binary(value) -> value
      _ -> nil
    end
  end

  defp ensure_item_has_income_account(item_id, entity_type, property) do
    case client_module().get_item_by_id(item_id) do
      {:ok, item} ->
        income_account_ref = item["IncomeAccountRef"]
        has_income_account = income_account_ref && income_account_ref["value"]

        if has_income_account do
          Ysc.Logging.debug(
            "[QB Sync] ensure_item_has_income_account: Item already has income account",
            item_id: item_id
          )

          {:ok, item_id}
        else
          income_account_name =
            determine_income_account_name(entity_type, property)

          income_account_ref = query_income_account(income_account_name)

          if is_nil(income_account_ref) do
            Ysc.Logging.error(
              "[QB Sync] ensure_item_has_income_account: Configured item missing income account and no revenue account found. Create a revenue-type account (e.g. General Revenue) in QuickBooks, or fix the item manually (Settings > Products and Services)."
            )

            {:error, :no_income_account_for_item}
          else
            Ysc.Logging.info(
              "[QB Sync] ensure_item_has_income_account: Updating item with income account (fixes error 2390)",
              item_id: item_id,
              item_name: Map.get(item, "Name")
            )

            case client_module().update_item_income_account(
                   item_id,
                   income_account_ref
                 ) do
              {:ok, _updated} ->
                {:ok, item_id}

              error ->
                Ysc.Logging.warning(
                  "[QB Sync] ensure_item_has_income_account: Failed to update item, sync may fail with error 2390",
                  item_id: item_id,
                  error: inspect(error)
                )

                # Still return the item_id - the sync will be retried and user can fix manually
                {:ok, item_id}
            end
          end
        end

      error ->
        Ysc.Logging.warning(
          "[QB Sync] ensure_item_has_income_account: Could not fetch item, using configured ID anyway",
          item_id: item_id,
          error: inspect(error)
        )

        {:ok, item_id}
    end
  end

  defp determine_item_name(entity_type, property) do
    case {entity_type, property} do
      {:event, _} -> "Event Tickets"
      {:donation, _} -> "Donations"
      {:merch, _} -> "Merch Sales"
      {:booking, :tahoe} -> "Tahoe Bookings"
      {:booking, :clear_lake} -> "Clear Lake Bookings"
      {:membership, :family} -> "Family Membership"
      {:membership, :single} -> "Single Membership"
      {:membership, _} -> "Memberships"
      _ -> "General Revenue"
    end
  end

  defp determine_config_key(entity_type, property) do
    case {entity_type, property} do
      {:event, _} -> :event_item_id
      {:donation, _} -> :donation_item_id
      {:merch, _} -> :merch_item_id
      {:booking, :tahoe} -> :tahoe_booking_item_id
      {:booking, :clear_lake} -> :clear_lake_booking_item_id
      {:membership, :family} -> :family_membership_item_id
      {:membership, :single} -> :single_membership_item_id
      {:membership, _} -> :membership_item_id
      _ -> :default_item_id
    end
  end

  defp get_or_create_item_via_api(item_name, entity_type, property) do
    Ysc.Logging.debug(
      "[QB Sync] get_quickbooks_item_id: No config override, getting/creating via API",
      item_name: item_name
    )

    income_account_name = determine_income_account_name(entity_type, property)

    Ysc.Logging.debug(
      "[QB Sync] get_quickbooks_item_id: Getting income account",
      income_account_name: income_account_name
    )

    income_account_ref = query_income_account(income_account_name)

    if is_nil(income_account_ref) do
      Ysc.Logging.warning(
        "[QB Sync] get_quickbooks_item_id: Cannot create item - no revenue account found in QuickBooks. Create a revenue-type account (e.g. General Revenue) to fix error 2390."
      )

      {:error, :no_income_account_for_item}
    else
      case client_module().get_or_create_item(item_name,
             income_account_ref: income_account_ref
           ) do
        {:ok, item_id} ->
          Ysc.Logging.debug(
            "[QB Sync] get_quickbooks_item_id: Item ID obtained via API",
            item_name: item_name,
            item_id: item_id
          )

          {:ok, item_id}

        error ->
          Ysc.Logging.warning(
            "[QB Sync] get_quickbooks_item_id: Failed to get or create item",
            item_name: item_name,
            error: inspect(error)
          )

          error
      end
    end
  end

  defp determine_income_account_name(entity_type, property) do
    case {entity_type, property} do
      {:event, _} ->
        @account_class_mapping[:event].account

      {:donation, _} ->
        @account_class_mapping[:donation].account

      {:merch, _} ->
        @account_class_mapping[:merch].account

      {:booking, :tahoe} ->
        @account_class_mapping[:tahoe_booking].account

      {:booking, :clear_lake} ->
        @account_class_mapping[:clear_lake_booking].account

      {:membership, :family} ->
        @account_class_mapping[:family_membership].account

      {:membership, :single} ->
        @account_class_mapping[:single_membership].account

      {:membership, _} ->
        @account_class_mapping[:membership_inc].account

      _ ->
        "General Revenue"
    end
  end

  defp query_income_account(income_account_name) do
    # Try primary account first, then fallbacks (QB error 2390 if item has no income account)
    fallback_names = [
      income_account_name,
      "Special Project Fundraising",
      "General Revenue",
      "Other Income",
      "Services",
      "Events Inc"
    ]

    result =
      Enum.find_value(fallback_names, fn name ->
        case client_module().query_account_by_name(name) do
          {:ok, account_id} ->
            if name != income_account_name do
              Ysc.Logging.info(
                "[QB Sync] get_quickbooks_item_id: Using fallback income account",
                primary: income_account_name,
                fallback: name,
                account_id: account_id
              )
            end

            %{value: account_id}

          _ ->
            nil
        end
      end)

    if result do
      result
    else
      Ysc.Logging.warning(
        "[QB Sync] get_quickbooks_item_id: No revenue account found (tried #{inspect(fallback_names)}). Item creation may fail with error 2390."
      )

      nil
    end
  end

  defp get_account_and_class(%{
         entity_type: :payment_link_donation,
         account: account
       })
       when is_binary(account) do
    %{account: account, class: "Administration"}
  end

  defp get_account_and_class(%{entity_type: entity_type, property: property}) do
    Ysc.Logging.debug(
      "[QB Sync] get_account_and_class: Getting account and class",
      entity_type: entity_type,
      property: property
    )

    result =
      case {entity_type, property} do
        {:event, _} ->
          @account_class_mapping[:event]

        {:donation, _} ->
          @account_class_mapping[:donation]

        {:booking, :tahoe} ->
          @account_class_mapping[:tahoe_booking]

        {:booking, :clear_lake} ->
          @account_class_mapping[:clear_lake_booking]

        {:membership, :family} ->
          @account_class_mapping[:family_membership]

        {:membership, :single} ->
          @account_class_mapping[:single_membership]

        {:membership, _} ->
          @account_class_mapping[:membership_inc]

        _ ->
          %{account: nil, class: "Administration"}
      end

    Ysc.Logging.debug("[QB Sync] get_account_and_class: Result",
      entity_type: entity_type,
      property: property,
      account: result && result.account,
      class: result && result.class
    )

    result
  end

  # A merch order that charged shipping is two lines: the items on the Merch
  # Sales item and the shipping on its own item (and income account).
  defp create_payment_sales_receipt(
         payment,
         customer_id,
         item_id,
         %{entity_type: :merch, shipping_amount: %Money{} = shipping} =
           entity_info
       ) do
    if Money.positive?(shipping) do
      create_merch_payment_sales_receipt(
        payment,
        customer_id,
        item_id,
        shipping
      )
    else
      create_payment_sales_receipt(
        payment,
        customer_id,
        item_id,
        Map.delete(entity_info, :shipping_amount)
      )
    end
  end

  defp create_payment_sales_receipt(payment, customer_id, item_id, entity_info) do
    Ysc.Logging.debug(
      "[QB Sync] create_payment_sales_receipt: Creating sales receipt",
      payment_id: payment.id,
      customer_id: customer_id,
      item_id: item_id,
      entity_type: entity_info.entity_type
    )

    # Handle mixed event/donation payments with separate line items
    if entity_info.entity_type == :mixed_event_donation do
      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Creating mixed payment sales receipt",
        payment_id: payment.id
      )

      create_mixed_payment_sales_receipt(payment, customer_id, entity_info)
    else
      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Creating single entity payment sales receipt",
        payment_id: payment.id,
        entity_type: entity_info.entity_type
      )

      # Single entity type payment - use existing logic
      # Money.to_decimal returns dollars (database stores amounts in dollars)
      amount =
        Money.to_decimal(payment.amount)
        |> Decimal.round(2)

      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Calculated amount",
        payment_id: payment.id,
        amount_cents: inspect(payment.amount),
        amount_dollars: Decimal.to_string(amount)
      )

      account_class = get_account_and_class(entity_info)

      # Get or create "Undeposited Funds" account for deposit
      deposit_account_ref =
        case client_module().query_account_by_name("Undeposited Funds") do
          {:ok, account_id} ->
            Ysc.Logging.debug(
              "[QB Sync] create_payment_sales_receipt: Found Undeposited Funds account",
              payment_id: payment.id,
              account_id: account_id
            )

            %{value: account_id, name: "Undeposited Funds"}

          {:error, :not_found} ->
            Ysc.Logging.warning(
              "[QB Sync] create_payment_sales_receipt: Undeposited Funds account not found, sales receipt may fail",
              payment_id: payment.id
            )

            nil

          error ->
            Ysc.Logging.warning(
              "[QB Sync] create_payment_sales_receipt: Failed to query Undeposited Funds account",
              payment_id: payment.id,
              error: inspect(error)
            )

            nil
        end

      params = %{
        customer_id: customer_id,
        item_id: item_id,
        quantity: 1,
        unit_price: amount,
        txn_date: payment.payment_date || payment.inserted_at,
        description: sales_receipt_description(payment, entity_info),
        memo: "Payment: #{payment.reference_id}",
        private_note:
          with_guest_buyer(
            "External Payment ID: #{payment.external_payment_id}",
            payment
          ),
        deposit_to_account_id: deposit_account_ref && deposit_account_ref.value,
        deposit_to_account_name: deposit_account_ref && deposit_account_ref.name
      }

      # Always set a class - get_account_and_class now always returns a class (defaults to "Administration")
      # Query QuickBooks to get the class ID (not just the name)
      class_name = account_class.class

      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Querying for class ID",
        payment_id: payment.id,
        class_name: class_name
      )

      class_ref =
        case client_module().query_class_by_name(class_name) do
          {:ok, class_id} ->
            Ysc.Logging.debug(
              "[QB Sync] create_payment_sales_receipt: Found class ID",
              payment_id: payment.id,
              class_name: class_name,
              class_id: class_id
            )

            %{value: class_id, name: class_name}

          {:error, :not_found} ->
            Ysc.Logging.warning(
              "[QB Sync] create_payment_sales_receipt: Class '#{class_name}' not found, falling back to Administration",
              payment_id: payment.id,
              class_name: class_name
            )

            # Fallback to Administration - ALL exports must have a class
            get_administration_class_ref()

          error ->
            Ysc.Logging.warning(
              "[QB Sync] create_payment_sales_receipt: Failed to query class, falling back to Administration",
              payment_id: payment.id,
              class_name: class_name,
              error: inspect(error)
            )

            # Fallback to Administration - ALL exports must have a class
            get_administration_class_ref()
        end

      # ALWAYS include class_ref - it's required for all QuickBooks exports
      params = Map.put(params, :class_ref, class_ref)

      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Calling Quickbooks.create_purchase_sales_receipt",
        payment_id: payment.id,
        params: inspect(params, limit: :infinity)
      )

      result =
        Quickbooks.create_purchase_sales_receipt(params,
          idempotency_key: qb_idempotency_key("sr_pay", payment)
        )

      Ysc.Logging.debug(
        "[QB Sync] create_payment_sales_receipt: Quickbooks.create_purchase_sales_receipt result",
        payment_id: payment.id,
        result: inspect(result, limit: :infinity)
      )

      result
    end
  end

  # Standalone donations, including Stripe Payment Links, keep the donor and
  # fund on the sales receipt line. Other payments stay on the reference id.
  defp sales_receipt_description(_payment, %{
         entity_type: entity_type,
         entry: %{description: description}
       })
       when entity_type in [:donation, :payment_link_donation] and
              is_binary(description) and description != "" do
    description
  end

  defp sales_receipt_description(payment, _entity_info) do
    "Payment #{payment.reference_id}"
  end

  defp create_merch_payment_sales_receipt(
         payment,
         customer_id,
         item_id,
         shipping
       ) do
    with {:ok, shipping_item_id} <- get_merch_shipping_item_id() do
      {:ok, sales_amount} = Money.sub(payment.amount, shipping)
      class = @account_class_mapping[:merch].class

      line_items = [
        build_sales_line_item(
          item_id,
          money_dollars(sales_amount),
          "Merch - Order #{payment.reference_id}",
          class
        ),
        build_sales_line_item(
          shipping_item_id,
          money_dollars(shipping),
          "Shipping - Order #{payment.reference_id}",
          class
        )
      ]

      params = %{
        customer_ref: %{value: customer_id},
        line: line_items,
        total_amt: money_dollars(payment.amount),
        txn_date:
          format_payment_date(payment.payment_date || payment.inserted_at),
        memo: "Payment: #{payment.reference_id}",
        private_note: "External Payment ID: #{payment.external_payment_id}"
      }

      client_module().create_sales_receipt(params,
        idempotency_key: qb_idempotency_key("sr_pay", payment)
      )
    end
  end

  # The QuickBooks product that shipping charged to members is sold under.
  defp get_merch_shipping_item_id do
    if Application.get_env(:ysc, :quickbooks, [])[:merch_shipping_item_id] do
      get_or_create_item_with_fallback(
        "Merch Shipping",
        :merch_shipping_item_id,
        nil
      )
    else
      get_or_create_item_with_fallback(
        "Merch Shipping",
        :merch_shipping_item_id,
        merch_shipping_income_account_name()
      )
    end
  end

  # The first of these income accounts that exists in QuickBooks, so a new item
  # always has somewhere to post. Falls back to Merch Sales, as before shipping
  # had its own account.
  defp merch_shipping_income_account_name do
    names = [
      "Merch Shipping Income",
      "Shipping Income",
      "Shipping and delivery income"
    ]

    Enum.find(names, fn name ->
      match?({:ok, _}, client_module().query_account_by_name(name))
    end) || @account_class_mapping[:merch].account
  end

  # A refund of a merch order that charged shipping gives the shipping part
  # back on its own line. The split is the one the ledger recorded for this
  # refund (see Ledgers.create_refund_entries/1).
  defp add_merch_shipping_refund_line(
         params,
         refund,
         %{entity_type: :merch, shipping_amount: %Money{}}
       ) do
    shipping = refund_shipping_amount(refund)

    if shipping && Money.positive?(shipping) do
      with {:ok, shipping_item_id} <- get_merch_shipping_item_id() do
        shipping_dollars = money_dollars(shipping)

        {:ok,
         params
         |> Map.update!(:unit_price, &Decimal.sub(&1, shipping_dollars))
         |> Map.put(:extra_lines, [
           %{
             item_id: shipping_item_id,
             amount: shipping_dollars,
             description: "Shipping refund #{refund.reference_id}"
           }
         ])}
      end
    else
      {:ok, params}
    end
  end

  defp add_merch_shipping_refund_line(params, _refund, _entity_info),
    do: {:ok, params}

  defp refund_shipping_amount(%Refund{id: refund_id}) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.refund_id == ^refund_id,
      where: a.name == "merch_shipping_revenue",
      where: e.debit_credit == "debit",
      select: e.amount,
      limit: 1
    )
    |> Repo.one()
  end

  defp money_dollars(%Money{} = money),
    do: money |> Money.to_decimal() |> Decimal.round(2)

  # The items the two parts of a mixed event/donation receipt are sold under.
  defp mixed_item_id(:event) do
    get_or_create_item_with_fallback(
      "Event Tickets",
      :event_item_id,
      "Events Inc"
    )
  end

  defp mixed_item_id(:donation) do
    get_or_create_item_with_fallback(
      "Donations",
      :donation_item_id,
      "Special Project Fundraising"
    )
  end

  # A refund of a mixed event/donation payment gives each part back on its own
  # item and class. The split is the one the ledger recorded for this refund
  # (see Ledgers.create_refund_entries/1), so the two always agree.
  defp put_mixed_refund_lines(params, refund, %{
         entity_type: :mixed_event_donation
       }) do
    parts = refund_revenue_parts(refund)

    with :ok <- verify_refund_revenue_parts(parts, params.unit_price),
         {:ok, [first | rest]} <- build_mixed_refund_lines(parts, refund) do
      {:ok,
       params
       |> Map.merge(%{
         item_id: first.item_id,
         unit_price: first.amount,
         class_ref: first.class_ref,
         description: first.description
       })
       |> Map.put(:extra_lines, rest)}
    end
  end

  defp put_mixed_refund_lines(params, _refund, _entity_info), do: {:ok, params}

  # [{:event | :donation, dollars}], event first, from the refund's ledger debits.
  defp refund_revenue_parts(%Refund{id: refund_id}) do
    amounts =
      refund_id
      |> refund_revenue_debits_query()
      |> Repo.all()

    Enum.flat_map(
      [event: "event_revenue", donation: "donation_revenue"],
      fn {part, account_name} ->
        case for {^account_name, amount} <- amounts, do: money_dollars(amount) do
          [] -> []
          found -> [{part, Enum.reduce(found, &Decimal.add/2)}]
        end
      end
    )
  end

  defp refund_revenue_debits_query(refund_id) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.refund_id == ^refund_id,
      where: a.account_type == "revenue",
      where: e.debit_credit == "debit",
      select: {a.name, e.amount}
    )
  end

  # Never guess a split: a receipt whose lines don't add up to the refund would
  # book income to the wrong place.
  defp verify_refund_revenue_parts(parts, refund_total) do
    parts_total =
      Enum.reduce(parts, Decimal.new(0), fn {_part, amount}, total ->
        Decimal.add(total, amount)
      end)

    # Each part is rounded to cents, so they can be a cent off the rounded total.
    difference = parts_total |> Decimal.sub(refund_total) |> Decimal.abs()

    if parts != [] and Decimal.compare(difference, Decimal.new("0.01")) != :gt,
      do: :ok,
      else: {:error, :refund_ledger_split_mismatch}
  end

  # The last line takes whatever is left of the refund total.
  defp build_mixed_refund_lines(parts, refund) do
    total = money_dollars(refund.amount)
    last = length(parts) - 1

    parts
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], total}, fn {{part, amount}, index},
                                              {:ok, lines, left} ->
      amount = if index == last, do: left, else: amount

      case mixed_item_id(part) do
        {:ok, item_id} ->
          line = %{
            item_id: item_id,
            amount: amount,
            class_ref: mixed_refund_class_ref(part),
            description: mixed_refund_description(part, refund)
          }

          {:cont, {:ok, [line | lines], Decimal.sub(left, amount)}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, lines, _left} -> {:ok, Enum.reverse(lines)}
      error -> error
    end
  end

  defp mixed_refund_class_ref(part) do
    class_name = @account_class_mapping[part].class

    case client_module().query_class_by_name(class_name) do
      {:ok, class_id} -> %{value: class_id, name: class_name}
      _ -> get_administration_class_ref()
    end
  end

  defp mixed_refund_description(:event, refund),
    do: "Event ticket refund #{refund.reference_id}"

  defp mixed_refund_description(:donation, refund),
    do: "Donation refund #{refund.reference_id}"

  defp create_mixed_payment_sales_receipt(payment, customer_id, entity_info) do
    Ysc.Logging.debug(
      "[QB Sync] create_mixed_payment_sales_receipt: Creating mixed payment sales receipt",
      payment_id: payment.id,
      customer_id: customer_id
    )

    # Get or create item IDs for event and donation
    Ysc.Logging.debug(
      "[QB Sync] create_mixed_payment_sales_receipt: Getting or creating item IDs",
      payment_id: payment.id
    )

    with {:ok, event_item_id} <- mixed_item_id(:event),
         {:ok, donation_item_id} <- mixed_item_id(:donation) do
      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Item IDs obtained",
        payment_id: payment.id,
        event_item_id: event_item_id,
        donation_item_id: donation_item_id
      )

      # Build line items - only include non-zero amounts
      line_items = []

      # Add event line item if event entry exists and has positive amount
      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Checking event entry",
        payment_id: payment.id,
        has_event_entry: !is_nil(entity_info.event_entry),
        event_amount:
          if(entity_info.event_entry,
            do: inspect(entity_info.event_entry.amount),
            else: nil
          )
      )

      line_items =
        if entity_info.event_entry &&
             Money.positive?(entity_info.event_entry.amount) do
          # Money.to_decimal returns dollars (database stores amounts in dollars)
          event_amount =
            Money.to_decimal(entity_info.event_entry.amount)
            |> Decimal.round(2)

          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Building event line item",
            payment_id: payment.id,
            event_amount: Decimal.to_string(event_amount)
          )

          event_line_item =
            build_sales_line_item(
              event_item_id,
              event_amount,
              "Event tickets - Order #{payment.reference_id}",
              @account_class_mapping[:event].class
            )

          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Event line item built",
            payment_id: payment.id,
            line_item: inspect(event_line_item, limit: :infinity)
          )

          [event_line_item | line_items]
        else
          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Skipping event line item",
            payment_id: payment.id
          )

          line_items
        end

      # Add discount line item if payment has discount (from discount_expense ledger entries)
      line_items =
        case get_payment_discount_amount(payment) do
          discount_amount when not is_nil(discount_amount) ->
            if Money.positive?(discount_amount) do
              discount_amount_decimal =
                Money.to_decimal(discount_amount)
                |> Decimal.round(2)

              case get_ticket_discounts_account_ref() do
                {:ok, discount_account_ref} ->
                  discount_line_item =
                    build_discount_line_item(
                      discount_amount_decimal,
                      "Reserved ticket discount - Order #{payment.reference_id}",
                      discount_account_ref
                    )

                  Ysc.Logging.debug(
                    "[QB Sync] create_mixed_payment_sales_receipt: Added discount line item",
                    payment_id: payment.id,
                    discount_amount: Decimal.to_string(discount_amount_decimal)
                  )

                  [discount_line_item | line_items]

                {:error, _} ->
                  Ysc.Logging.warning(
                    "[QB Sync] create_mixed_payment_sales_receipt: Ticket Discounts account not found in QuickBooks, skipping discount line",
                    payment_id: payment.id
                  )

                  line_items
              end
            else
              line_items
            end

          _ ->
            line_items
        end

      # Add donation line item if donation entry exists and has positive amount
      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Checking donation entry",
        payment_id: payment.id,
        has_donation_entry: !is_nil(entity_info.donation_entry),
        donation_amount:
          if(entity_info.donation_entry,
            do: inspect(entity_info.donation_entry.amount),
            else: nil
          )
      )

      line_items =
        if entity_info.donation_entry &&
             Money.positive?(entity_info.donation_entry.amount) do
          # Money.to_decimal returns dollars (database stores amounts in dollars)
          donation_amount =
            Money.to_decimal(entity_info.donation_entry.amount)
            |> Decimal.round(2)

          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Building donation line item",
            payment_id: payment.id,
            donation_amount: Decimal.to_string(donation_amount)
          )

          donation_line_item =
            build_sales_line_item(
              donation_item_id,
              donation_amount,
              "Donation - Order #{payment.reference_id}",
              @account_class_mapping[:donation].class
            )

          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Donation line item built",
            payment_id: payment.id,
            line_item: inspect(donation_line_item, limit: :infinity)
          )

          [donation_line_item | line_items]
        else
          Ysc.Logging.debug(
            "[QB Sync] create_mixed_payment_sales_receipt: Skipping donation line item",
            payment_id: payment.id
          )

          line_items
        end

      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Line items built",
        payment_id: payment.id,
        line_items_count: length(line_items),
        line_items: inspect(line_items, limit: :infinity)
      )

      # Calculate total from line items (discount reduces total)
      total_amount =
        Enum.reduce(line_items, Decimal.new(0), fn item, acc ->
          amount =
            case item do
              %{detail_type: "DiscountLineDetail", amount: amt} ->
                Decimal.negate(Decimal.new(amt))

              %{amount: amt} ->
                Decimal.new(amt)
            end

          Decimal.add(acc, amount)
        end)

      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Total calculated",
        payment_id: payment.id,
        total_amount: Decimal.to_string(total_amount)
      )

      # Build sales receipt params
      sales_receipt_params = %{
        customer_ref: %{value: customer_id},
        line: Enum.reverse(line_items),
        total_amt: total_amount,
        txn_date:
          format_payment_date(payment.payment_date || payment.inserted_at),
        memo: "Payment: #{payment.reference_id}",
        private_note:
          with_guest_buyer(
            "External Payment ID: #{payment.external_payment_id}",
            payment
          )
      }

      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Sales receipt params built",
        payment_id: payment.id,
        params: inspect(sales_receipt_params, limit: :infinity)
      )

      # Use client directly to create sales receipt with multiple line items
      client_module =
        Application.get_env(:ysc, :quickbooks_client, Ysc.Quickbooks.Client)

      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Calling client.create_sales_receipt",
        payment_id: payment.id,
        client_module: inspect(client_module)
      )

      result =
        client_module.create_sales_receipt(sales_receipt_params,
          idempotency_key: qb_idempotency_key("sr_pay", payment)
        )

      Ysc.Logging.debug(
        "[QB Sync] create_mixed_payment_sales_receipt: Client.create_sales_receipt result",
        payment_id: payment.id,
        result: inspect(result, limit: :infinity)
      )

      result
    else
      error ->
        Ysc.Logging.warning(
          "[QB Sync] create_mixed_payment_sales_receipt: Failed to get or create item IDs",
          payment_id: payment.id,
          error: inspect(error)
        )

        error
    end
  end

  @dialyzer {:nowarn_function, get_or_create_item_with_fallback: 3}
  defp get_or_create_item_with_fallback(
         item_name,
         config_key,
         income_account_name
       ) do
    # First check if there's a configured override
    case Application.get_env(:ysc, :quickbooks, [])[config_key] do
      nil ->
        # No override, get or create via API
        # Get income account if provided
        income_account_ref =
          case client_module().query_account_by_name(income_account_name) do
            {:ok, account_id} ->
              Ysc.Logging.debug(
                "[QB Sync] get_or_create_item_with_fallback: Found income account",
                account_name: income_account_name,
                account_id: account_id
              )

              %{value: account_id}

            _ ->
              nil
          end

        client_module().get_or_create_item(item_name,
          income_account_ref: income_account_ref
        )

      configured_item_id ->
        # Use configured override
        {:ok, configured_item_id}
    end
  end

  # Helper function to get the Administration class ID (used as default/fallback)
  defp get_administration_class_ref do
    case client_module().query_class_by_name("Administration") do
      {:ok, class_id} ->
        %{value: class_id, name: "Administration"}

      _ ->
        Ysc.Logging.error(
          "[QB Sync] get_administration_class_ref: CRITICAL - Administration class not found! Using hardcoded fallback (this may fail)",
          tags: %{quickbooks_operation: "get_administration_class_ref"}
        )

        # Last resort fallback - this may fail, but we must provide a class
        %{value: "Administration", name: "Administration"}
    end
  end

  defp get_events_class_ref do
    case client_module().query_class_by_name("Events") do
      {:ok, class_id} ->
        %{value: class_id, name: "Events"}

      _ ->
        get_administration_class_ref()
    end
  end

  defp get_payment_discount_amount(%Payment{id: payment_id}) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.payment_id == ^payment_id,
      where: a.name == "discount_expense",
      where: e.debit_credit == "credit",
      select: sum(fragment("(?.amount).amount", e))
    )
    |> Repo.one()
    |> case do
      nil -> nil
      %Decimal{} = amount -> Money.new(amount, :USD)
      amount when is_integer(amount) -> Money.new(amount, :USD)
      _ -> nil
    end
  end

  defp get_ticket_discounts_account_ref do
    qb = Application.get_env(:ysc, :quickbooks, [])

    cond do
      id = present_config_string(qb[:ticket_discounts_account_id]) ->
        {:ok, %{value: id}}

      true ->
        name =
          present_config_string(qb[:ticket_discounts_account_name]) ||
            @account_class_mapping[:ticket_discount].account

        case client_module().query_account_by_name(name) do
          {:ok, account_id} -> {:ok, %{value: account_id}}
          error -> error
        end
    end
  end

  defp build_discount_line_item(amount, description, discount_account_ref) do
    class_ref = get_events_class_ref()

    %{
      amount: amount,
      detail_type: "DiscountLineDetail",
      discount_line_detail: %{
        discount_account_ref: discount_account_ref,
        class_ref: class_ref
      },
      description: description
    }
  end

  defp build_sales_line_item(item_id, amount, description, class_ref) do
    # class_ref should be a map with {value: class_id, name: class_name} or nil
    # If it's a string (class name), we need to query for the ID
    # CRITICAL: ALL QuickBooks exports MUST include a class reference
    class_ref_map =
      case class_ref do
        %{value: _} = ref ->
          # Already a proper ref map
          ref

        class_name when is_binary(class_name) ->
          # Query for class ID
          case client_module().query_class_by_name(class_name) do
            {:ok, class_id} ->
              Ysc.Logging.debug(
                "[QB Sync] build_sales_line_item: Found class ID",
                class_name: class_name,
                class_id: class_id
              )

              %{value: class_id, name: class_name}

            _ ->
              Ysc.Logging.warning(
                "[QB Sync] build_sales_line_item: Class '#{class_name}' not found, falling back to Administration",
                class_name: class_name
              )

              # Fallback to Administration if the requested class is not found
              get_administration_class_ref()
          end

        _ ->
          # Default to "Administration" if not provided
          Ysc.Logging.debug(
            "[QB Sync] build_sales_line_item: Using default Administration class"
          )

          get_administration_class_ref()
      end

    Ysc.Logging.debug(
      "[QB Sync] build_sales_line_item: Building line item with class",
      item_id: item_id,
      class_ref: inspect(class_ref_map),
      was_provided: not is_nil(class_ref)
    )

    # ALWAYS include class_ref - it's required for all QuickBooks exports
    sales_item_detail = %{
      item_ref: %{value: item_id},
      quantity: Decimal.new(1),
      unit_price: amount,
      class_ref: class_ref_map
    }

    %{
      amount: amount,
      detail_type: "SalesItemLineDetail",
      sales_item_line_detail: sales_item_detail,
      description: description
    }
  end

  defp format_payment_date(%DateTime{} = datetime) do
    datetime
    |> DateTime.to_date()
    |> Date.to_iso8601()
  end

  defp format_payment_date(nil), do: nil

  defp create_refund_sales_receipt(refund, customer_id, item_id, entity_info) do
    # Best Practice: Use the same ItemRef as the original sale for correct revenue reversal
    # We get entity_info from the original payment, ensuring we use the same item
    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Creating refund receipt",
      refund_id: refund.id,
      customer_id: customer_id,
      item_id: item_id,
      entity_type: entity_info.entity_type,
      note: "Using same ItemRef as original sale for correct revenue reversal"
    )

    # Money.to_decimal returns dollars (database stores amounts in dollars)
    # RefundReceipts use positive amounts - the transaction type determines direction
    amount =
      Money.to_decimal(refund.amount)
      |> Decimal.round(2)

    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Calculated amount",
      refund_id: refund.id,
      amount_cents: inspect(refund.amount),
      amount_dollars: Decimal.to_string(amount)
    )

    account_class = get_account_and_class(entity_info)

    # Best Practice: Set DepositToAccountRef (QuickBooks API field name) to the correct settlement account
    # For Stripe, we use "Undeposited Funds" since funds take time to land
    # This ensures proper accounting for money going back to the customer
    # Note: QuickBooks uses "DepositToAccountRef" for RefundReceipts (same as SalesReceipts)
    refund_from_account_ref =
      case client_module().query_account_by_name("Undeposited Funds") do
        {:ok, account_id} ->
          Ysc.Logging.debug(
            "[QB Sync] create_refund_sales_receipt: Found Undeposited Funds account",
            refund_id: refund.id,
            account_id: account_id
          )

          %{value: account_id, name: "Undeposited Funds"}

        {:error, :not_found} ->
          Ysc.Logging.warning(
            "[QB Sync] create_refund_sales_receipt: Undeposited Funds account not found, refund receipt may fail",
            refund_id: refund.id
          )

          nil

        error ->
          Ysc.Logging.warning(
            "[QB Sync] create_refund_sales_receipt: Failed to query Undeposited Funds account",
            refund_id: refund.id,
            error: inspect(error)
          )

          nil
      end

    # Best Practice: Add traceability via PrivateNote
    # QuickBooks doesn't support direct linking of RefundReceipt to SalesReceipt,
    # so we include the original transaction ID in PrivateNote for audit trail
    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Getting original payment",
      refund_id: refund.id,
      payment_id: refund.payment_id
    )

    original_payment = get_payment(refund.payment_id)

    private_note =
      case original_payment do
        {:ok, payment}
        when not is_nil(payment.quickbooks_sales_receipt_id) and
               payment.quickbooks_sales_receipt_id != "" and
               payment.quickbooks_sales_receipt_id != "qb_sr_default" and
               payment.quickbooks_sync_status == "synced" ->
          Ysc.Logging.debug(
            "[QB Sync] create_refund_sales_receipt: Found original payment sales receipt",
            refund_id: refund.id,
            payment_sales_receipt_id: payment.quickbooks_sales_receipt_id
          )

          "External Refund ID: #{refund.external_refund_id}\nOriginal Payment SalesReceipt: #{payment.quickbooks_sales_receipt_id}"

        _ ->
          Ysc.Logging.debug(
            "[QB Sync] create_refund_sales_receipt: No original payment sales receipt found",
            refund_id: refund.id
          )

          "External Refund ID: #{refund.external_refund_id}"
      end

    private_note =
      case original_payment do
        {:ok, payment} -> with_guest_buyer(private_note, payment)
        _ -> private_note
      end

    params = %{
      customer_id: customer_id,
      item_id: item_id,
      quantity: 1,
      unit_price: amount,
      txn_date: refund.inserted_at,
      description: "Refund #{refund.reference_id}",
      memo: "Refund: #{refund.reference_id}",
      private_note: private_note
    }

    # CRITICAL: refund_from_account_id is required for create_refund_receipt
    # Always set it, even if we have to use a fallback
    params =
      if refund_from_account_ref do
        Map.merge(params, %{
          refund_from_account_id: refund_from_account_ref.value,
          refund_from_account_name: refund_from_account_ref.name
        })
      else
        # Fallback: try to get "Undeposited Funds" account ID directly
        # If that fails, we'll use a hardcoded value (this should not happen in production)
        Ysc.Logging.warning(
          "[QB Sync] create_refund_sales_receipt: refund_from_account_ref is nil, attempting fallback",
          refund_id: refund.id
        )

        case client_module().query_account_by_name("Undeposited Funds") do
          {:ok, account_id} ->
            Ysc.Logging.debug(
              "[QB Sync] create_refund_sales_receipt: Found Undeposited Funds account via fallback",
              refund_id: refund.id,
              account_id: account_id
            )

            Map.merge(params, %{
              refund_from_account_id: account_id,
              refund_from_account_name: "Undeposited Funds"
            })

          _ ->
            Ysc.Logging.error(
              "[QB Sync] create_refund_sales_receipt: CRITICAL - Cannot find Undeposited Funds account, refund receipt will fail",
              refund_id: refund.id,
              extra: %{refund_id: refund.id},
              tags: %{quickbooks_operation: "create_refund_sales_receipt"}
            )

            # This will likely fail, but we must provide something
            Map.merge(params, %{
              refund_from_account_id: "undeposited_funds_account_default",
              refund_from_account_name: "Undeposited Funds"
            })
        end
      end

    # Always set a class - get_account_and_class now always returns a class (defaults to "Administration")
    # Query QuickBooks to get the class ID (not just the name)
    class_name = account_class.class

    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Querying for class ID",
      refund_id: refund.id,
      class_name: class_name
    )

    class_ref =
      case client_module().query_class_by_name(class_name) do
        {:ok, class_id} ->
          Ysc.Logging.debug(
            "[QB Sync] create_refund_sales_receipt: Found class ID",
            refund_id: refund.id,
            class_name: class_name,
            class_id: class_id
          )

          %{value: class_id, name: class_name}

        {:error, :not_found} ->
          Ysc.Logging.warning(
            "[QB Sync] create_refund_sales_receipt: Class '#{class_name}' not found, falling back to Administration",
            refund_id: refund.id,
            class_name: class_name
          )

          # Fallback to Administration - ALL exports must have a class
          get_administration_class_ref()

        error ->
          Ysc.Logging.warning(
            "[QB Sync] create_refund_sales_receipt: Failed to query class, falling back to Administration",
            refund_id: refund.id,
            class_name: class_name,
            error: inspect(error)
          )

          # Fallback to Administration - ALL exports must have a class
          get_administration_class_ref()
      end

    # ALWAYS include class_ref - it's required for all QuickBooks exports
    params = Map.put(params, :class_ref, class_ref)

    # CRITICAL: Ensure refund_from_account_id is always present (create_refund_receipt requires it)
    # The code above (lines 1599-1638) should have already set refund_from_account_id,
    # but we also handle the case where refund_from_account_ref might be in params
    # (though this shouldn't happen in normal flow)
    params = Map.delete(params, :refund_from_account_ref)

    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Calling Quickbooks.create_refund_receipt",
      refund_id: refund.id,
      params: inspect(params, limit: :infinity)
    )

    result =
      with {:ok, params} <-
             add_merch_shipping_refund_line(params, refund, entity_info),
           {:ok, params} <- put_mixed_refund_lines(params, refund, entity_info) do
        Quickbooks.create_refund_receipt(params,
          idempotency_key: qb_idempotency_key("rr_ref", refund)
        )
      end

    Ysc.Logging.debug(
      "[QB Sync] create_refund_sales_receipt: Quickbooks.create_refund_receipt result",
      refund_id: refund.id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  # Creates a QuickBooks Deposit that LINKS to existing Sales Receipts and Refund Receipts.
  # Does NOT create new Sales Receipts - payments/refunds are already recorded when they happen.
  # The Deposit moves money from Undeposited Funds (where Sales Receipts deposited) to the Bank,
  # and includes a line for Stripe fees (expense).
  @dialyzer {:nowarn_function, create_payout_deposit: 1}
  defp create_payout_deposit(%Payout{} = payout) do
    Ysc.Logging.debug(
      "[QB Sync] create_payout_deposit: Creating payout deposit (linking to existing Sales Receipts)",
      payout_id: payout.id
    )

    # Bank account is required for QuickBooks Deposit (error 6000). Treat empty string as missing.
    raw_bank_id = Application.get_env(:ysc, :quickbooks)[:bank_account_id]

    bank_account_id =
      if raw_bank_id && to_string(raw_bank_id) |> String.trim() != "",
        do: to_string(raw_bank_id),
        else: nil

    undeposited_funds_ref =
      case get_undeposited_funds_account_ref() do
        {:ok, ref} -> ref
        _error -> nil
      end

    Ysc.Logging.debug("[QB Sync] create_payout_deposit: Account IDs",
      payout_id: payout.id,
      bank_account_id: bank_account_id,
      undeposited_funds_ref: inspect(undeposited_funds_ref)
    )

    if bank_account_id do
      # Check if payout has any linked payments or refunds
      payments_count = length(payout.payments || [])
      refunds_count = length(payout.refunds || [])

      Ysc.Logging.info(
        "[QB Sync] create_payout_deposit: Payout transaction counts",
        payout_id: payout.id,
        stripe_payout_id: payout.stripe_payout_id,
        payments_count: payments_count,
        refunds_count: refunds_count,
        total_transactions: payments_count + refunds_count,
        payout_amount: Money.to_string!(payout.amount),
        fee_total:
          if(payout.fee_total,
            do: Money.to_string!(payout.fee_total),
            else: nil
          )
      )

      if payments_count == 0 && refunds_count == 0 do
        Ysc.Logging.warning(
          "[QB Sync] create_payout_deposit: Payout has no linked payments or refunds - creating simple deposit",
          payout_id: payout.id,
          stripe_payout_id: payout.stripe_payout_id,
          payout_amount: Money.to_string!(payout.amount)
        )

        # Create a simple deposit without linked transactions.
        # Break the deposit into a gross source line, optional negative fee
        # line, and optional reserve line so QuickBooks captures processing
        # cost and Stripe minimum-balance reserve movement. Bank total is
        # gross - fees + reserve_adjustment (negative reserve = withheld).
        administration_class_ref = get_administration_class_ref()

        net_amount =
          Money.to_decimal(payout.amount)
          |> Decimal.round(2)

        reserve_for_gross =
          payout_reserve_adjustment_decimal(payout) || Decimal.new(0)

        stripe_fees =
          if payout.fee_total && Money.positive?(payout.fee_total) do
            payout.fee_total
          else
            nil
          end

        line_items =
          if stripe_fees do
            fee_decimal =
              Money.to_decimal(stripe_fees) |> Decimal.round(2)

            gross_amount =
              net_amount
              |> Decimal.add(fee_decimal)
              |> Decimal.sub(reserve_for_gross)

            gross_line = %{
              amount: gross_amount,
              detail_type: "DepositLineDetail",
              deposit_line_detail: %{
                account_ref: undeposited_funds_ref,
                class_ref: administration_class_ref
              },
              description: "Stripe Payout: #{payout.stripe_payout_id}"
            }

            case get_stripe_fees_account_ref() do
              {:ok, stripe_fees_account_ref} ->
                fee_line = %{
                  amount: Decimal.negate(fee_decimal),
                  detail_type: "DepositLineDetail",
                  deposit_line_detail: %{
                    account_ref: stripe_fees_account_ref,
                    class_ref: administration_class_ref
                  },
                  description:
                    "Stripe processing fees for payout #{payout.stripe_payout_id}"
                }

                [gross_line, fee_line]

              _error ->
                Ysc.Logging.warning(
                  "[QB Sync] create_payout_deposit: Stripe Fees account not found, simple deposit without fee line",
                  payout_id: payout.id
                )

                [gross_line]
            end
          else
            source_amount = Decimal.sub(net_amount, reserve_for_gross)

            [
              %{
                amount: source_amount,
                detail_type: "DepositLineDetail",
                deposit_line_detail: %{
                  account_ref: undeposited_funds_ref,
                  class_ref: administration_class_ref
                },
                description: "Stripe Payout: #{payout.stripe_payout_id}"
              }
            ]
          end

        case add_payout_reserve_line(
               line_items,
               payout,
               administration_class_ref
             ) do
          {:ok, line_items} ->
            total_amt =
              Enum.reduce(line_items, Decimal.new(0), fn item, acc ->
                Decimal.add(acc, item.amount)
              end)

            params = %{
              bank_account_id: bank_account_id,
              deposit_to_account_ref: %{value: bank_account_id},
              line: line_items,
              total_amt: total_amt,
              txn_date:
                format_payout_date(payout.arrival_date || payout.inserted_at),
              private_note:
                "Stripe Payout: #{payout.stripe_payout_id} — no linked transactions"
            }

            Ysc.Logging.debug(
              "[QB Sync] create_payout_deposit: Simple deposit params",
              payout_id: payout.id,
              params: inspect(params, limit: :infinity)
            )

            client_module().create_deposit(params,
              idempotency_key: qb_idempotency_key("dep_payout", payout)
            )

          {:error, reason} ->
            log_qb_sync_failure(
              "[QB Sync] create_payout_deposit: cannot resolve Stripe reserve account for non-zero reserve adjustment on payout #{payout.stripe_payout_id}",
              payout_id: payout.id,
              stripe_payout_id: payout.stripe_payout_id,
              error_reason: reason,
              error_type: inspect(reason),
              extra: %{
                payout_id: payout.id,
                reserve_adjustment:
                  Money.to_string!(
                    payout.reserve_adjustment || Money.new(0, :USD)
                  )
              },
              tags: %{
                quickbooks_operation: "sync_payout",
                error_type: inspect(reason)
              }
            )

            {:error, reason}
        end
      else
        # Build line items for each payment and refund
        Ysc.Logging.debug(
          "[QB Sync] create_payout_deposit: Building line items",
          payout_id: payout.id
        )

        line_items = build_payout_line_items(payout)

        Ysc.Logging.debug("[QB Sync] create_payout_deposit: Line items built",
          payout_id: payout.id,
          line_items_count: length(line_items),
          line_items: inspect(line_items, limit: :infinity)
        )

        if Enum.empty?(line_items) do
          Ysc.Logging.warning(
            "[QB Sync] No synced payments or refunds found for payout, creating single line item",
            payout_id: payout.id
          )

          # Fallback: create single line item with total amount
          # Money.to_decimal returns dollars (database stores amounts in dollars)
          amount =
            Money.to_decimal(payout.amount)
            |> Decimal.round(2)

          Ysc.Logging.debug(
            "[QB Sync] create_payout_deposit: Using fallback single line item",
            payout_id: payout.id,
            amount: Decimal.to_string(amount)
          )

          # Get Administration class for fallback line item
          administration_class_ref = get_administration_class_ref()

          params = %{
            bank_account_id: bank_account_id,
            undeposited_funds_account_id:
              undeposited_funds_ref && undeposited_funds_ref[:value],
            amount: amount,
            txn_date: payout.arrival_date || payout.inserted_at,
            private_note: "Stripe Payout: #{payout.stripe_payout_id}",
            description: payout.description || "Stripe payout",
            class_ref: administration_class_ref
          }

          Ysc.Logging.debug(
            "[QB Sync] create_payout_deposit: Calling Quickbooks.create_stripe_payout_deposit",
            payout_id: payout.id,
            params: inspect(params, limit: :infinity)
          )

          result =
            Quickbooks.create_stripe_payout_deposit(params,
              idempotency_key: qb_idempotency_key("dep_payout", payout)
            )

          Ysc.Logging.debug(
            "[QB Sync] create_payout_deposit: Quickbooks.create_stripe_payout_deposit result",
            payout_id: payout.id,
            result: inspect(result, limit: :infinity)
          )

          result
        else
          # Use cached fee_total from payout (set by webhook handler)
          # Fall back to calculating from ledger entries if fee_total is not available (for old payouts)
          stripe_fees =
            if payout.fee_total do
              Ysc.Logging.debug(
                "[QB Sync] create_payout_deposit: Using cached fee_total from payout",
                payout_id: payout.id,
                fee_total: Money.to_string!(payout.fee_total)
              )

              payout.fee_total
            else
              Ysc.Logging.debug(
                "[QB Sync] create_payout_deposit: fee_total not available, calculating from ledger entries",
                payout_id: payout.id
              )

              calculate_payout_stripe_fees(payout, payout.payments)
            end

          Ysc.Logging.debug(
            "[QB Sync] create_payout_deposit: Stripe fees determined",
            payout_id: payout.id,
            stripe_fees: inspect(stripe_fees),
            using_cached: not is_nil(payout.fee_total)
          )

          # Add Stripe fees line item if there are fees
          # QuickBooks Deposit only supports DepositLineDetail (not SalesItemLineDetail).
          # Use DepositLineDetail with AccountRef to Stripe Fees expense account.
          administration_class_ref = get_administration_class_ref()

          line_items =
            if stripe_fees && Money.positive?(stripe_fees) do
              case get_stripe_fees_account_ref() do
                {:ok, stripe_fees_account_ref} ->
                  # Fees are expenses, so they should be negative in the deposit
                  # Money.to_decimal returns dollars (database stores amounts in dollars)
                  fee_amount =
                    Money.to_decimal(stripe_fees)
                    |> Decimal.round(2)
                    |> Decimal.negate()

                  fee_line_item = %{
                    amount: fee_amount,
                    detail_type: "DepositLineDetail",
                    deposit_line_detail: %{
                      account_ref: stripe_fees_account_ref,
                      class_ref: administration_class_ref
                    },
                    description:
                      "Stripe processing fees for payout #{payout.stripe_payout_id}"
                  }

                  Ysc.Logging.debug(
                    "[QB Sync] create_payout_deposit: Added Stripe fees line item",
                    payout_id: payout.id,
                    fee_amount: Decimal.to_string(fee_amount)
                  )

                  [fee_line_item | line_items]

                error ->
                  Ysc.Logging.warning(
                    "[QB Sync] create_payout_deposit: Stripe Fees account not found, continuing without fee line item",
                    payout_id: payout.id,
                    error: inspect(error)
                  )

                  line_items
              end
            else
              Ysc.Logging.debug(
                "[QB Sync] create_payout_deposit: No Stripe fees to include",
                payout_id: payout.id
              )

              line_items
            end

          # Add a Stripe minimum-balance reserve line so the Deposit total
          # equals what actually lands in the bank feed (gross - fees minus a
          # reserve Stripe withheld this cycle, or plus one it released).
          case add_payout_reserve_line(
                 line_items,
                 payout,
                 administration_class_ref
               ) do
            {:ok, line_items} ->
              # Calculate total from line items (fees + reserve included)
              total_amount =
                Enum.reduce(line_items, Decimal.new(0), fn item, acc ->
                  Decimal.add(acc, item.amount)
                end)

              Ysc.Logging.debug(
                "[QB Sync] create_payout_deposit: Total calculated",
                payout_id: payout.id,
                total_amount: Decimal.to_string(total_amount),
                line_items_count: length(line_items)
              )

              # Create deposit with multiple line items
              create_payout_deposit_with_lines(
                payout,
                bank_account_id,
                line_items,
                total_amount
              )

            {:error, reason} ->
              log_qb_sync_failure(
                "[QB Sync] create_payout_deposit: cannot resolve Stripe reserve account for non-zero reserve adjustment on payout #{payout.stripe_payout_id}",
                payout_id: payout.id,
                stripe_payout_id: payout.stripe_payout_id,
                error_reason: reason,
                error_type: inspect(reason),
                extra: %{
                  payout_id: payout.id,
                  reserve_adjustment:
                    Money.to_string!(
                      payout.reserve_adjustment || Money.new(0, :USD)
                    )
                },
                tags: %{
                  quickbooks_operation: "sync_payout",
                  error_type: inspect(reason)
                }
              )

              {:error, reason}
          end
        end
      end
    else
      Ysc.Logging.warning(
        "[QB Sync] create_payout_deposit: QuickBooks bank account not configured",
        payout_id: payout.id,
        bank_account_id: bank_account_id
      )

      {:error, :quickbooks_accounts_not_configured}
    end
  end

  # Builds Deposit line items that LINK to existing Sales Receipts/Refund Receipts.
  # Each line references an already-synced payment/refund via LinkedTxn - we do NOT create new Sales Receipts.
  defp build_payout_line_items(%Payout{payments: payments, refunds: refunds}) do
    Ysc.Logging.debug(
      "[QB Sync] build_payout_line_items: Building line items (linking to existing QB transactions)",
      payments_count: length(payments),
      refunds_count: length(refunds)
    )

    administration_class_ref = get_administration_class_ref()

    # QuickBooks requires AccountRef in DepositLineDetail even for lines with LinkedTxn.
    # The correct source account is "Undeposited Funds" since that's where SalesReceipts/RefundReceipts settle.
    undeposited_funds_ref =
      case get_undeposited_funds_account_ref() do
        {:ok, ref} ->
          ref

        _error ->
          Ysc.Logging.warning(
            "[QB Sync] build_payout_line_items: Undeposited Funds account not found, deposit may fail"
          )

          nil
      end

    # Build line items for payments (positive amounts) - each links to existing Sales Receipt
    Ysc.Logging.debug("[QB Sync] build_payout_line_items: Processing payments",
      payments_count: length(payments)
    )

    payment_lines =
      Enum.map(payments, fn payment ->
        Ysc.Logging.debug(
          "[QB Sync] build_payout_line_items: Processing payment",
          payment_id: payment.id,
          sync_status: payment.quickbooks_sync_status,
          sales_receipt_id: payment.quickbooks_sales_receipt_id
        )

        # Only include payments that have been synced to QuickBooks (Sales Receipts already exist)
        if payment.quickbooks_sync_status == "synced" &&
             payment.quickbooks_sales_receipt_id do
          # Money.to_decimal returns dollars (database stores amounts in dollars)
          amount =
            Money.to_decimal(payment.amount)
            |> Decimal.round(2)

          Ysc.Logging.debug(
            "[QB Sync] build_payout_line_items: Payment line item created (linking to existing SR)",
            payment_id: payment.id,
            amount: Decimal.to_string(amount),
            sales_receipt_id: payment.quickbooks_sales_receipt_id
          )

          detail =
            %{class_ref: administration_class_ref}
            |> then(fn d ->
              if undeposited_funds_ref,
                do: Map.put(d, :account_ref, undeposited_funds_ref),
                else: d
            end)

          %{
            amount: amount,
            detail_type: "DepositLineDetail",
            deposit_line_detail: detail,
            linked_txn: [
              %{
                txn_id: payment.quickbooks_sales_receipt_id,
                txn_type: "SalesReceipt"
              }
            ],
            description: "Payment #{payment.reference_id}"
          }
        else
          Ysc.Logging.debug(
            "[QB Sync] build_payout_line_items: Skipping unsynced payment",
            payment_id: payment.id,
            sync_status: payment.quickbooks_sync_status,
            sales_receipt_id: payment.quickbooks_sales_receipt_id
          )

          nil
        end
      end)
      |> Enum.filter(&(&1 != nil))

    Ysc.Logging.info(
      "[QB Sync] build_payout_line_items: Payment line items built",
      payment_lines_count: length(payment_lines),
      payment_line_details:
        Enum.map(payment_lines, fn line ->
          %{
            amount: Decimal.to_string(line.amount),
            description: line.description,
            linked_txn_id: List.first(line.linked_txn).txn_id
          }
        end)
    )

    # Build line items for refunds (negative amounts)
    Ysc.Logging.debug("[QB Sync] build_payout_line_items: Processing refunds",
      refunds_count: length(refunds)
    )

    refund_lines =
      Enum.map(refunds, fn refund ->
        Ysc.Logging.debug(
          "[QB Sync] build_payout_line_items: Processing refund",
          refund_id: refund.id,
          sync_status: refund.quickbooks_sync_status,
          sales_receipt_id: refund.quickbooks_sales_receipt_id
        )

        # Only include refunds that have been synced to QuickBooks
        if refund.quickbooks_sync_status == "synced" &&
             refund.quickbooks_sales_receipt_id do
          # Money.to_decimal returns dollars (database stores amounts in dollars)
          # Negate for refunds (negative amounts)
          amount =
            Money.to_decimal(refund.amount)
            |> Decimal.round(2)
            |> Decimal.negate()

          Ysc.Logging.debug(
            "[QB Sync] build_payout_line_items: Refund line item created (linking to existing RR)",
            refund_id: refund.id,
            amount: Decimal.to_string(amount),
            sales_receipt_id: refund.quickbooks_sales_receipt_id
          )

          detail =
            %{class_ref: administration_class_ref}
            |> then(fn d ->
              if undeposited_funds_ref,
                do: Map.put(d, :account_ref, undeposited_funds_ref),
                else: d
            end)

          %{
            amount: amount,
            detail_type: "DepositLineDetail",
            deposit_line_detail: detail,
            linked_txn: [
              %{
                txn_id: refund.quickbooks_sales_receipt_id,
                txn_type: "RefundReceipt"
              }
            ],
            description: "Refund #{refund.reference_id}"
          }
        else
          Ysc.Logging.debug(
            "[QB Sync] build_payout_line_items: Skipping unsynced refund",
            refund_id: refund.id,
            sync_status: refund.quickbooks_sync_status,
            sales_receipt_id: refund.quickbooks_sales_receipt_id
          )

          nil
        end
      end)
      |> Enum.filter(&(&1 != nil))

    Ysc.Logging.info(
      "[QB Sync] build_payout_line_items: Refund line items built",
      refund_lines_count: length(refund_lines),
      refund_line_details:
        Enum.map(refund_lines, fn line ->
          %{
            amount: Decimal.to_string(line.amount),
            description: line.description,
            linked_txn_id: List.first(line.linked_txn).txn_id
          }
        end)
    )

    all_lines = payment_lines ++ refund_lines

    Ysc.Logging.info("[QB Sync] build_payout_line_items: All line items built",
      total_lines_count: length(all_lines),
      total_amount:
        Enum.reduce(all_lines, Decimal.new(0), fn line, acc ->
          Decimal.add(acc, line.amount)
        end)
        |> Decimal.to_string()
    )

    all_lines
  end

  defp calculate_payout_stripe_fees(%Payout{} = payout, payments) do
    Ysc.Logging.debug(
      "[QB Sync] calculate_payout_stripe_fees: Calculating total Stripe fees",
      payout_id: payout.id,
      payments_count: length(payments),
      payment_ids: Enum.map(payments, & &1.id)
    )

    # Get all Stripe fee entries for payments in this payout
    payment_ids = Enum.map(payments, & &1.id)

    if Enum.empty?(payment_ids) do
      Ysc.Logging.debug(
        "[QB Sync] calculate_payout_stripe_fees: No payments, returning zero",
        payout_id: payout.id
      )

      Money.new(0, :USD)
    else
      fees =
        from(e in LedgerEntry,
          join: a in assoc(e, :account),
          where: e.payment_id in ^payment_ids,
          where: a.name == "stripe_fees",
          where: e.debit_credit == "debit",
          select: sum(fragment("(?.amount).amount", e))
        )
        |> Repo.one()

      total_fees =
        fees
        |> Ysc.MoneyHelper.usd_from_db_sum()

      Ysc.Logging.debug(
        "[QB Sync] calculate_payout_stripe_fees: Total fees calculated",
        payout_id: payout.id,
        total_fees: inspect(total_fees),
        fees_cents: MoneyHelper.money_to_cents(total_fees)
      )

      total_fees
    end
  end

  defp get_stripe_fees_account_ref do
    qb = Application.get_env(:ysc, :quickbooks, [])

    cond do
      id = present_config_string(qb[:stripe_fees_account_id]) ->
        {:ok, %{value: id}}

      true ->
        name =
          present_config_string(qb[:stripe_fees_account_name]) ||
            @account_class_mapping[:stripe_fee].account

        case client_module().query_account_by_name(name) do
          {:ok, account_id} ->
            {:ok, %{value: account_id}}

          {:error, :not_found} ->
            {:error, :stripe_fees_account_not_found}

          # Transient failures (rate limited, a bad response, etc.) are not
          # "not configured" - preserve the real reason so callers (e.g. the
          # payout worker's non-retriable error list) don't treat a blip as
          # a permanent, unretriable config problem.
          {:error, _other} = error ->
            error
        end
    end
  end

  defp present_config_string(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present_config_string(_), do: nil

  defp get_undeposited_funds_account_ref do
    case client_module().query_account_by_name("Undeposited Funds") do
      {:ok, account_id} ->
        {:ok, %{value: account_id, name: "Undeposited Funds"}}

      _ ->
        {:error, :undeposited_funds_account_not_found}
    end
  end

  # Balance-sheet account that holds Stripe funds withheld as a minimum-balance
  # reserve. Resolution order: explicit stripe_reserve_account_id, then
  # stripe_reserve_account_name, then the general stripe_account_id (the "Stripe"
  # balance account) since withheld funds are still sitting at Stripe.
  defp get_stripe_reserve_account_ref do
    qb = Application.get_env(:ysc, :quickbooks, [])

    cond do
      id = present_config_string(qb[:stripe_reserve_account_id]) ->
        {:ok, %{value: id}}

      name = present_config_string(qb[:stripe_reserve_account_name]) ->
        case client_module().query_account_by_name(name) do
          {:ok, account_id} -> {:ok, %{value: account_id}}
          {:error, :not_found} -> {:error, :stripe_reserve_account_not_found}
          {:error, _other} = error -> error
        end

      id = present_config_string(qb[:stripe_account_id]) ->
        {:ok, %{value: id}}

      true ->
        {:error, :stripe_reserve_account_not_configured}
    end
  end

  # `payout.reserve_adjustment` as a signed 2dp Decimal, or nil when it is
  # unset or zero. Negative = Stripe withheld a reserve this cycle, positive =
  # Stripe released a previously withheld reserve.
  defp payout_reserve_adjustment_decimal(%Payout{reserve_adjustment: nil}),
    do: nil

  defp payout_reserve_adjustment_decimal(%Payout{reserve_adjustment: amount}) do
    decimal = Money.to_decimal(amount) |> Decimal.round(2)

    if Decimal.equal?(decimal, Decimal.new(0)), do: nil, else: decimal
  end

  # Prepends a signed reserve DepositLineDetail line to `line_items` when the
  # payout carries a non-zero reserve adjustment. The line amount matches the
  # sign of `reserve_adjustment`, so summing the lines yields the true bank
  # deposit (payments - refunds - fees + reserve_adjustment == payout.amount).
  defp add_payout_reserve_line(line_items, %Payout{} = payout, class_ref) do
    case payout_reserve_adjustment_decimal(payout) do
      nil ->
        {:ok, line_items}

      reserve_decimal ->
        case get_stripe_reserve_account_ref() do
          {:ok, reserve_ref} ->
            direction =
              if Decimal.negative?(reserve_decimal),
                do: "held",
                else: "released"

            line = %{
              amount: reserve_decimal,
              detail_type: "DepositLineDetail",
              deposit_line_detail: %{
                account_ref: reserve_ref,
                class_ref: class_ref
              },
              description:
                "Stripe minimum-balance reserve #{direction} for payout #{payout.stripe_payout_id}"
            }

            {:ok, [line | line_items]}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  @dialyzer {:nowarn_function, create_payout_deposit_with_lines: 4}
  defp create_payout_deposit_with_lines(
         payout,
         bank_account_id,
         line_items,
         total_amount
       ) do
    Ysc.Logging.debug(
      "[QB Sync] create_payout_deposit_with_lines: Creating deposit with line items",
      payout_id: payout.id,
      bank_account_id: bank_account_id,
      line_items_count: length(line_items),
      total_amount: Decimal.to_string(total_amount)
    )

    # Build deposit params with line items in the format expected by Client.create_deposit
    deposit_params = %{
      deposit_to_account_ref: %{value: bank_account_id},
      line: line_items,
      total_amt: total_amount,
      txn_date: format_payout_date(payout.arrival_date || payout.inserted_at),
      private_note:
        "Stripe Payout: #{payout.stripe_payout_id} — #{length(payout.payments)} payments and #{length(payout.refunds)} refunds"
    }

    Ysc.Logging.debug(
      "[QB Sync] create_payout_deposit_with_lines: Deposit params built",
      payout_id: payout.id,
      params: inspect(deposit_params, limit: :infinity)
    )

    # Use the client directly to create deposit with custom line items
    client_module =
      Application.get_env(:ysc, :quickbooks_client, Ysc.Quickbooks.Client)

    Ysc.Logging.debug(
      "[QB Sync] create_payout_deposit_with_lines: Calling client.create_deposit",
      payout_id: payout.id,
      client_module: inspect(client_module)
    )

    result =
      client_module.create_deposit(deposit_params,
        idempotency_key: qb_idempotency_key("dep_payout", payout)
      )

    Ysc.Logging.debug(
      "[QB Sync] create_payout_deposit_with_lines: Client.create_deposit result",
      payout_id: payout.id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp format_payout_date(%DateTime{} = datetime) do
    datetime
    |> DateTime.to_date()
    |> Date.to_iso8601()
  end

  defp format_payout_date(nil), do: nil

  @doc false
  def check_and_enqueue_payout_syncs_for_payment(%Payment{} = payment) do
    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_payment: Finding payouts for payment",
      payment_id: payment.id
    )

    # Find all payouts that contain this payment
    # Convert ULID to binary for comparison with join table's binary_id column
    payment_id_binary =
      case Ecto.ULID.dump(payment.id) do
        {:ok, binary} -> binary
        _ -> payment.id
      end

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_payment: Payment ID binary",
      payment_id: payment.id,
      payment_id_binary: inspect(payment_id_binary)
    )

    payouts =
      from(p in Payout,
        join: pp in "payout_payments",
        on: pp.payout_id == p.id,
        where: pp.payment_id == ^payment_id_binary,
        where: p.quickbooks_sync_status != "synced"
      )
      |> Repo.all()

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_payment: Found payouts",
      payment_id: payment.id,
      payouts_count: length(payouts),
      payout_ids: Enum.map(payouts, & &1.id)
    )

    Enum.each(payouts, fn payout ->
      Ysc.Logging.debug(
        "[QB Sync] check_and_enqueue_payout_syncs_for_payment: Checking payout",
        payment_id: payment.id,
        payout_id: payout.id
      )

      check_and_enqueue_payout_sync(payout)
    end)
  end

  defp check_and_enqueue_payout_syncs_for_refund(%Refund{} = refund) do
    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_refund: Finding payouts for refund",
      refund_id: refund.id
    )

    # Find all payouts that contain this refund
    # Convert ULID to binary for comparison with join table's binary_id column
    refund_id_binary =
      case Ecto.ULID.dump(refund.id) do
        {:ok, binary} -> binary
        _ -> refund.id
      end

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_refund: Refund ID binary",
      refund_id: refund.id,
      refund_id_binary: inspect(refund_id_binary)
    )

    payouts =
      from(p in Payout,
        join: pr in "payout_refunds",
        on: pr.payout_id == p.id,
        where: pr.refund_id == ^refund_id_binary,
        where: p.quickbooks_sync_status != "synced"
      )
      |> Repo.all()

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_syncs_for_refund: Found payouts",
      refund_id: refund.id,
      payouts_count: length(payouts),
      payout_ids: Enum.map(payouts, & &1.id)
    )

    Enum.each(payouts, fn payout ->
      Ysc.Logging.debug(
        "[QB Sync] check_and_enqueue_payout_syncs_for_refund: Checking payout",
        refund_id: refund.id,
        payout_id: payout.id
      )

      check_and_enqueue_payout_sync(payout)
    end)
  end

  defp check_and_enqueue_payout_sync(%Payout{} = payout) do
    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_sync: Checking if payout can be synced",
      payout_id: payout.id
    )

    # Reload payout with payments and refunds
    payout = Repo.preload(payout, [:payments, :refunds])

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_sync: Loaded payout data",
      payout_id: payout.id,
      payments_count: length(payout.payments),
      refunds_count: length(payout.refunds)
    )

    # Check if all linked payments are synced
    all_payments_synced =
      Enum.all?(payout.payments, fn payment ->
        payment.quickbooks_sync_status == "synced" &&
          payment.quickbooks_sales_receipt_id != nil
      end)

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_sync: Payment sync status",
      payout_id: payout.id,
      all_payments_synced: all_payments_synced,
      payment_statuses:
        Enum.map(payout.payments, fn p ->
          %{
            id: p.id,
            sync_status: p.quickbooks_sync_status,
            sales_receipt_id: p.quickbooks_sales_receipt_id
          }
        end)
    )

    # Check if all linked refunds are synced
    all_refunds_synced =
      Enum.all?(payout.refunds, fn refund ->
        refund.quickbooks_sync_status == "synced" &&
          refund.quickbooks_sales_receipt_id != nil
      end)

    Ysc.Logging.debug(
      "[QB Sync] check_and_enqueue_payout_sync: Refund sync status",
      payout_id: payout.id,
      all_refunds_synced: all_refunds_synced,
      refund_statuses:
        Enum.map(payout.refunds, fn r ->
          %{
            id: r.id,
            sync_status: r.quickbooks_sync_status,
            sales_receipt_id: r.quickbooks_sales_receipt_id
          }
        end)
    )

    # Only enqueue if we have transactions and they're all synced
    if all_payments_synced && all_refunds_synced &&
         (payout.payments != [] || payout.refunds != []) do
      Ysc.Logging.info(
        "[QB Sync] All payments and refunds synced, enqueueing QuickBooks sync for payout",
        payout_id: payout.id,
        payments_count: length(payout.payments),
        refunds_count: length(payout.refunds)
      )

      # Mark payout as pending sync
      Ysc.Logging.debug(
        "[QB Sync] check_and_enqueue_payout_sync: Marking payout as pending",
        payout_id: payout.id
      )

      payout
      |> Payout.changeset(%{quickbooks_sync_status: "pending"})
      |> Repo.update()

      # Enqueue sync job
      Ysc.Logging.debug(
        "[QB Sync] check_and_enqueue_payout_sync: Enqueueing sync job",
        payout_id: payout.id
      )

      job =
        %{payout_id: to_string(payout.id)}
        |> QuickbooksSyncPayoutWorker.new()
        |> Oban.insert()

      Ysc.Logging.debug("[QB Sync] check_and_enqueue_payout_sync: Job enqueued",
        payout_id: payout.id,
        job: inspect(job, limit: :infinity)
      )
    else
      Ysc.Logging.debug(
        "[QB Sync] check_and_enqueue_payout_sync: Not ready to sync payout",
        payout_id: payout.id,
        all_payments_synced: all_payments_synced,
        all_refunds_synced: all_refunds_synced,
        has_transactions: payout.payments != [] || payout.refunds != []
      )
    end
  end

  defp verify_all_transactions_synced(%Payout{
         payments: payments,
         refunds: refunds
       }) do
    Ysc.Logging.debug(
      "[QB Sync] verify_all_transactions_synced: Verifying all transactions are synced",
      payments_count: length(payments),
      refunds_count: length(refunds)
    )

    # Check all payments are synced
    unsynced_payments =
      Enum.filter(payments, fn payment ->
        payment.quickbooks_sync_status != "synced" ||
          payment.quickbooks_sales_receipt_id == nil
      end)

    Ysc.Logging.info(
      "[QB Sync] verify_all_transactions_synced: Payment sync check",
      total_payments: length(payments),
      unsynced_payments_count: length(unsynced_payments),
      unsynced_payment_ids: Enum.map(unsynced_payments, & &1.id),
      unsynced_payment_details:
        Enum.map(unsynced_payments, fn p ->
          %{
            id: p.id,
            reference_id: p.reference_id,
            sync_status: p.quickbooks_sync_status,
            sales_receipt_id: p.quickbooks_sales_receipt_id
          }
        end)
    )

    # Check all refunds are synced
    unsynced_refunds =
      Enum.filter(refunds, fn refund ->
        refund.quickbooks_sync_status != "synced" ||
          refund.quickbooks_sales_receipt_id == nil
      end)

    Ysc.Logging.info(
      "[QB Sync] verify_all_transactions_synced: Refund sync check",
      total_refunds: length(refunds),
      unsynced_refunds_count: length(unsynced_refunds),
      unsynced_refund_ids: Enum.map(unsynced_refunds, & &1.id),
      unsynced_refund_details:
        Enum.map(unsynced_refunds, fn r ->
          %{
            id: r.id,
            reference_id: r.reference_id,
            sync_status: r.quickbooks_sync_status,
            sales_receipt_id: r.quickbooks_sales_receipt_id
          }
        end)
    )

    if Enum.empty?(unsynced_payments) && Enum.empty?(unsynced_refunds) do
      Ysc.Logging.debug(
        "[QB Sync] verify_all_transactions_synced: All transactions synced",
        payments_count: length(payments),
        refunds_count: length(refunds)
      )

      :ok
    else
      Ysc.Logging.warning(
        "[QB Sync] Cannot sync payout - some payments or refunds are not synced yet",
        unsynced_payments_count: length(unsynced_payments),
        unsynced_refunds_count: length(unsynced_refunds),
        total_payments: length(payments),
        total_refunds: length(refunds)
      )

      {:error, :transactions_not_fully_synced}
    end
  end

  # A QuickBooks Deposit represents money arriving in a bank account and
  # can't have a negative TotalAmt. Stripe sometimes sends payout.paid with a
  # negative amount when it debits our bank account to cover a negative
  # Stripe balance - that's a withdrawal, not a deposit. Route those through
  # a JournalEntry instead, which has no such sign constraint.
  defp create_payout_transaction(%Payout{amount: amount} = payout) do
    if Money.negative?(amount) do
      case create_payout_journal_entry(payout) do
        {:ok, journal_entry} -> {:ok, journal_entry, "journal_entry"}
        {:error, _reason} = error -> error
      end
    else
      case create_payout_deposit(payout) do
        {:ok, deposit} -> {:ok, deposit, "deposit"}
        {:error, _reason} = error -> error
      end
    end
  end

  # Books a negative-amount payout as a balanced JournalEntry:
  #
  #   Debit  Undeposited Funds  |net of the already-synced payment/refund
  #                             |lines that would otherwise have been linked
  #                             |via a Deposit's LinkedTxn - clears their
  #                             |combined contribution back to zero. Flips to
  #                             |a Credit if that net is itself positive
  #                             |(payments outweigh refunds but fees alone
  #                             |still push the payout negative).
  #   Debit  Stripe Fees        |the processing fee expense (only if > 0)
  #   Credit Bank account       |the actual cash Stripe withdrew
  #
  # Unlike a Deposit, JournalEntry lines have no LinkedTxn - QuickBooks won't
  # show these specific Sales/Refund Receipts as "matched" the way a normal
  # payout Deposit would, only the aggregate account balances net out
  # correctly.
  defp create_payout_journal_entry(%Payout{} = payout) do
    line_items = build_payout_line_items(payout)
    net_synced_amount = sum_line_amounts(line_items)
    fee_amount = payout_fee_amount(payout)
    reserve_amount = payout_reserve_adjustment_decimal(payout) || Decimal.new(0)

    bank_amount =
      Money.to_decimal(payout.amount) |> Decimal.round(2) |> Decimal.abs()

    Ysc.Logging.info(
      "[QB Sync] create_payout_journal_entry: Booking negative payout as a JournalEntry",
      payout_id: payout.id,
      stripe_payout_id: payout.stripe_payout_id,
      net_synced_amount: Decimal.to_string(net_synced_amount),
      fee_amount: Decimal.to_string(fee_amount),
      reserve_amount: Decimal.to_string(reserve_amount),
      bank_amount: Decimal.to_string(bank_amount),
      linked_lines_count: length(line_items)
    )

    with :ok <-
           verify_journal_entry_balances(
             net_synced_amount,
             fee_amount,
             reserve_amount,
             bank_amount
           ),
         {:ok, bank_ref} <- get_bank_account_ref(),
         {:ok, uf_ref} <- get_undeposited_funds_account_ref(),
         {:ok, fees_ref} <- maybe_get_stripe_fees_account_ref(fee_amount),
         {:ok, reserve_ref} <-
           maybe_get_stripe_reserve_account_ref(reserve_amount) do
      administration_class_ref = get_administration_class_ref()

      lines =
        build_payout_journal_entry_lines(
          payout,
          net_synced_amount,
          fee_amount,
          reserve_amount,
          bank_amount,
          %{
            uf: uf_ref,
            bank: bank_ref,
            fees: fees_ref,
            reserve: reserve_ref,
            class: administration_class_ref
          }
        )

      params = %{
        line: lines,
        txn_date: format_payout_date(payout.arrival_date || payout.inserted_at),
        private_note:
          "Stripe payout #{payout.stripe_payout_id}: Stripe debited the bank " <>
            "account to cover refunds exceeding payments (net #{Money.to_string!(payout.amount)}). " <>
            "Clears #{length(line_items)} already-synced payment/refund " <>
            "receipt(s) out of Undeposited Funds by net amount - not linked " <>
            "per-transaction like a normal payout Deposit."
      }

      client_module().create_journal_entry(params,
        idempotency_key: qb_idempotency_key("je_payout", payout)
      )
    end
  end

  defp sum_line_amounts(line_items) do
    Enum.reduce(line_items, Decimal.new(0), fn line, acc ->
      Decimal.add(acc, line.amount)
    end)
  end

  # Mirrors create_payout_deposit/1's fee resolution: prefer the cached
  # fee_total (set by the webhook handler), falling back to summing ledger
  # entries for older payouts that predate fee_total being recorded.
  defp payout_fee_amount(%Payout{fee_total: fee_total} = payout) do
    fee_total =
      fee_total || calculate_payout_stripe_fees(payout, payout.payments)

    if fee_total && Money.positive?(fee_total) do
      Money.to_decimal(fee_total) |> Decimal.round(2)
    else
      Decimal.new(0)
    end
  end

  # The JournalEntry's Undeposited Funds line (net_synced_amount, sign
  # flipped) plus its Fees line must exactly equal what it credits out of the
  # bank - otherwise QuickBooks will reject an unbalanced JournalEntry, or
  # worse, silently accept one that doesn't reconcile. Refuse to guess a
  # plug figure; surface the mismatch for manual entry instead.
  defp verify_journal_entry_balances(
         net_synced_amount,
         fee_amount,
         reserve_amount,
         bank_amount
       ) do
    uf_debit = Decimal.negate(net_synced_amount) |> Decimal.round(2)

    # reserve_amount is signed like reserve_adjustment: negative when Stripe
    # withheld funds (an extra debit to the reserve asset), positive when it
    # released them (a credit). Subtracting it mirrors the deposit identity
    # payments - refunds - fees + reserve_adjustment == payout.amount.
    expected_bank_amount =
      uf_debit
      |> Decimal.add(fee_amount)
      |> Decimal.sub(reserve_amount)
      |> Decimal.round(2)

    if Decimal.equal?(expected_bank_amount, bank_amount) do
      :ok
    else
      Ysc.Logging.error(
        "[QB Sync] create_payout_journal_entry: Journal entry would not balance - refusing to sync",
        net_synced_amount: Decimal.to_string(net_synced_amount),
        fee_amount: Decimal.to_string(fee_amount),
        reserve_amount: Decimal.to_string(reserve_amount),
        bank_amount: Decimal.to_string(bank_amount),
        expected_bank_amount: Decimal.to_string(expected_bank_amount)
      )

      {:error, :payout_journal_entry_unbalanced}
    end
  end

  defp maybe_get_stripe_fees_account_ref(fee_amount) do
    if Decimal.positive?(fee_amount) do
      get_stripe_fees_account_ref()
    else
      {:ok, nil}
    end
  end

  defp maybe_get_stripe_reserve_account_ref(reserve_amount) do
    if Decimal.equal?(reserve_amount, Decimal.new(0)) do
      {:ok, nil}
    else
      get_stripe_reserve_account_ref()
    end
  end

  defp get_bank_account_ref do
    raw_bank_id = Application.get_env(:ysc, :quickbooks)[:bank_account_id]

    case present_config_string(raw_bank_id) do
      nil -> {:error, :quickbooks_accounts_not_configured}
      id -> {:ok, %{value: id}}
    end
  end

  defp build_payout_journal_entry_lines(
         payout,
         net_synced_amount,
         fee_amount,
         reserve_amount,
         bank_amount,
         %{
           uf: uf_ref,
           bank: bank_ref,
           fees: fees_ref,
           reserve: reserve_ref,
           class: class_ref
         }
       ) do
    uf_debit = Decimal.negate(net_synced_amount) |> Decimal.round(2)

    uf_line =
      if Decimal.negative?(uf_debit) do
        journal_entry_line(
          Decimal.abs(uf_debit),
          "Credit",
          uf_ref,
          class_ref,
          "Undeposited Funds clearing for payout #{payout.stripe_payout_id}"
        )
      else
        journal_entry_line(
          uf_debit,
          "Debit",
          uf_ref,
          class_ref,
          "Undeposited Funds clearing for payout #{payout.stripe_payout_id}"
        )
      end

    bank_line =
      journal_entry_line(
        bank_amount,
        "Credit",
        bank_ref,
        class_ref,
        "Bank withdrawal for payout #{payout.stripe_payout_id}"
      )

    fee_line =
      if fees_ref do
        [
          journal_entry_line(
            fee_amount,
            "Debit",
            fees_ref,
            class_ref,
            "Stripe processing fees for payout #{payout.stripe_payout_id}"
          )
        ]
      else
        []
      end

    # reserve_amount signed like reserve_adjustment: negative = withheld this
    # cycle (debit the reserve asset), positive = released (credit it).
    reserve_debit = Decimal.negate(reserve_amount) |> Decimal.round(2)

    reserve_line =
      cond do
        is_nil(reserve_ref) or Decimal.equal?(reserve_debit, Decimal.new(0)) ->
          []

        Decimal.negative?(reserve_debit) ->
          [
            journal_entry_line(
              Decimal.abs(reserve_debit),
              "Credit",
              reserve_ref,
              class_ref,
              "Stripe minimum-balance reserve released for payout #{payout.stripe_payout_id}"
            )
          ]

        true ->
          [
            journal_entry_line(
              reserve_debit,
              "Debit",
              reserve_ref,
              class_ref,
              "Stripe minimum-balance reserve held for payout #{payout.stripe_payout_id}"
            )
          ]
      end

    [uf_line] ++ fee_line ++ reserve_line ++ [bank_line]
  end

  defp journal_entry_line(
         amount,
         posting_type,
         account_ref,
         class_ref,
         description
       ) do
    %{
      amount: amount,
      posting_type: posting_type,
      account_ref: account_ref,
      class_ref: class_ref,
      description: description
    }
  end

  # Returns true if payment is the virtual "payout payment" (Payout.payment_id).
  # These must NOT be synced as Sales Receipts - the Payout is synced as a Deposit.
  defp payout_payment?(%Payment{id: payment_id}) do
    payout =
      from(p in Payout, where: p.payment_id == ^payment_id, limit: 1)
      |> Repo.one()

    not is_nil(payout)
  end

  defp mark_payment_skipped_for_quickbooks(%Payment{} = payment) do
    payment
    |> Payment.changeset(%{
      quickbooks_sync_status: "skipped",
      quickbooks_last_sync_attempt_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  # Update functions for Payment
  defp update_sync_status(%Payment{} = payment, status, error, response) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_status: Updating payment sync status",
      payment_id: payment.id,
      status: status
    )

    result =
      payment
      |> Payment.changeset(%{
        quickbooks_sync_status: status,
        quickbooks_sync_error: error,
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug("[QB Sync] update_sync_status: Payment status updated",
      payment_id: payment.id,
      status: status,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_success(%Payment{} = payment, sales_receipt_id, response) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_success: Updating payment with sync success",
      payment_id: payment.id,
      sales_receipt_id: sales_receipt_id
    )

    result =
      payment
      |> Payment.changeset(%{
        quickbooks_sales_receipt_id: sales_receipt_id,
        quickbooks_sync_status: "synced",
        quickbooks_synced_at: DateTime.utc_now(),
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_success: Payment updated with success",
      payment_id: payment.id,
      sales_receipt_id: sales_receipt_id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_failure(%Payment{} = payment, reason) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_failure: Updating payment with sync failure",
      payment_id: payment.id,
      reason: inspect(reason)
    )

    error_map = %{
      error: inspect(reason),
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601()
    }

    # Reload payment to ensure we have the latest state
    payment = Repo.reload!(payment)

    case payment
         |> Payment.changeset(%{
           quickbooks_sync_status: "failed",
           quickbooks_sync_error: error_map,
           quickbooks_last_sync_attempt_at: DateTime.utc_now()
         })
         |> Repo.update() do
      {:ok, _updated_payment} ->
        Ysc.Logging.debug(
          "[QB Sync] update_sync_failure: Payment updated with failure",
          payment_id: payment.id
        )

        :ok

      {:error, changeset} ->
        Ysc.Logging.error("[QB Sync] Failed to update payment sync failure",
          payment_id: payment.id,
          error: inspect(changeset.errors),
          extra: %{
            payment_id: payment.id,
            changeset_errors: inspect(changeset.errors)
          },
          tags: %{
            quickbooks_operation: "update_sync_failure",
            error_type: "changeset_validation"
          }
        )
    end
  end

  # Update functions for Refund
  defp update_sync_status_refund(%Refund{} = refund, status, error, response) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_status_refund: Updating refund sync status",
      refund_id: refund.id,
      status: status
    )

    result =
      refund
      |> Refund.changeset(%{
        quickbooks_sync_status: status,
        quickbooks_sync_error: error,
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_status_refund: Refund status updated",
      refund_id: refund.id,
      status: status,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_success_refund(
         %Refund{} = refund,
         sales_receipt_id,
         response
       ) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_success_refund: Updating refund with sync success",
      refund_id: refund.id,
      sales_receipt_id: sales_receipt_id
    )

    result =
      refund
      |> Refund.changeset(%{
        quickbooks_sales_receipt_id: sales_receipt_id,
        quickbooks_sync_status: "synced",
        quickbooks_sync_error: nil,
        quickbooks_synced_at: DateTime.utc_now(),
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_success_refund: Refund updated with success",
      refund_id: refund.id,
      sales_receipt_id: sales_receipt_id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_failure_refund(%Refund{} = refund, reason) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_failure_refund: Updating refund with sync failure",
      refund_id: refund.id,
      reason: inspect(reason)
    )

    error_map = %{
      error: inspect(reason),
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601()
    }

    result =
      refund
      |> Refund.changeset(%{
        quickbooks_sync_status: "failed",
        quickbooks_sync_error: error_map,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_failure_refund: Refund updated with failure",
      refund_id: refund.id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  # Update functions for Payout
  defp update_sync_status_payout(%Payout{} = payout, status, error, response) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_status_payout: Updating payout sync status",
      payout_id: payout.id,
      status: status
    )

    result =
      payout
      |> Payout.changeset(%{
        quickbooks_sync_status: status,
        quickbooks_sync_error: error,
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_status_payout: Payout status updated",
      payout_id: payout.id,
      status: status,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_success_payout(
         %Payout{} = payout,
         deposit_id,
         response,
         transaction_type \\ "deposit"
       ) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_success_payout: Updating payout with sync success",
      payout_id: payout.id,
      deposit_id: deposit_id,
      transaction_type: transaction_type
    )

    result =
      payout
      |> Payout.changeset(%{
        quickbooks_deposit_id: deposit_id,
        quickbooks_sync_status: "synced",
        quickbooks_synced_at: DateTime.utc_now(),
        quickbooks_response: response,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      # Not cast()-able (see Payout.changeset/2) - it's sync-owned state that
      # must only ever be set here, after QuickBooks has actually confirmed
      # which kind of transaction it created, never from arbitrary attrs.
      |> Ecto.Changeset.change(quickbooks_transaction_type: transaction_type)
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_success_payout: Payout updated with success",
      payout_id: payout.id,
      deposit_id: deposit_id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp update_sync_failure_payout(%Payout{} = payout, reason) do
    Ysc.Logging.debug(
      "[QB Sync] update_sync_failure_payout: Updating payout with sync failure",
      payout_id: payout.id,
      reason: inspect(reason)
    )

    error_map = %{
      error: inspect(reason),
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601()
    }

    result =
      payout
      |> Payout.changeset(%{
        quickbooks_sync_status: "failed",
        quickbooks_sync_error: error_map,
        quickbooks_last_sync_attempt_at: DateTime.utc_now()
      })
      |> Repo.update()

    Ysc.Logging.debug(
      "[QB Sync] update_sync_failure_payout: Payout updated with failure",
      payout_id: payout.id,
      result: inspect(result, limit: :infinity)
    )

    result
  end

  defp log_qb_sync_failure(message, opts) do
    reason = Keyword.get(opts, :error_reason)

    if known_qb_sync_failure?(reason) do
      Ysc.Logging.warning(message, opts)
    else
      Ysc.Logging.error(message, opts)
    end
  end

  defp known_qb_sync_failure?(reason)
       when reason in [
              :no_income_account_for_item,
              :payment_link_donation_uses_donation_item,
              :payment_link_item_income_account_mismatch,
              :item_creation_failed,
              :user_not_found,
              :transactions_not_fully_synced,
              :rate_limited
            ],
       do: true

  defp known_qb_sync_failure?(<<"DUPLICATE_VENDOR_ID:", _::binary>>), do: true

  defp known_qb_sync_failure?(reason) when is_binary(reason) do
    String.contains?(reason, "income account") or
      String.contains?(reason, "2390") or
      String.contains?(reason, "Attachable ID")
  end

  defp known_qb_sync_failure?(_), do: false

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    payment_id = Fixtures.ulid()

    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.payment_id == ^payment_id,
      where: e.debit_credit == "credit",
      where:
        e.related_entity_type in ^[
          "event",
          "booking",
          "donation",
          "membership"
        ],
      where: a.account_type == "revenue",
      order_by: [desc: e.inserted_at],
      preload: [:account]
    )
  end

  @doc false
  def ci_query_explain_refund_revenue_debits_query do
    refund_revenue_debits_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_payment_ticket_order_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    payment_ticket_order_query(Fixtures.ulid(), "pi_ci_query_explain")
  end
end
