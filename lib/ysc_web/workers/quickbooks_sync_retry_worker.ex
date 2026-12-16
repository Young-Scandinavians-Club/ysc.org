defmodule YscWeb.Workers.QuickbooksSyncRetryWorker do
  @moduledoc """
  Oban worker that runs nightly to find and retry syncing any Payment, Refund, or Payout
  records that haven't been successfully synced to QuickBooks.

  This worker:
  1. Finds all payments with sync_status != "synced" or NULL
  2. Finds all refunds with sync_status != "synced" or NULL
  3. Finds all payouts with sync_status != "synced" or NULL
  4. Enqueues sync jobs for each unsynced record

  This ensures that any records that failed to sync initially, or were created
  before the sync system was in place, will eventually be synced.
  """

  require Ysc.Logging

  use Oban.Worker,
    queue: :maintenance,
    unique: [period: 21600, states: :incomplete]

  alias Ysc.Ledgers.{Payment, Refund, Payout}
  alias Ysc.Quickbooks.SyncBacklog

  @impl Oban.Worker
  def perform(%Oban.Job{args: _args}) do
    Ysc.Logging.info("Starting nightly QuickBooks sync retry job")

    payments_count = enqueue_unsynced_payments()
    refunds_count = enqueue_unsynced_refunds()
    payouts_count = enqueue_unsynced_payouts()

    total = payments_count + refunds_count + payouts_count

    Ysc.Logging.info("QuickBooks sync retry job completed",
      payments_enqueued: payments_count,
      refunds_enqueued: refunds_count,
      payouts_enqueued: payouts_count,
      total_enqueued: total
    )

    :ok
  end

  defp enqueue_unsynced_payments do
    # Find payments that are not synced (status is nil, "pending", or "failed")
    unsynced_payments =
      SyncBacklog.unsynced_ids(Payment)

    count = length(unsynced_payments)

    if count > 0 do
      Ysc.Logging.info("Found unsynced payments", count: count)

      Enum.each(unsynced_payments, fn payment_id ->
        %{payment_id: to_string(payment_id)}
        |> YscWeb.Workers.QuickbooksSyncPaymentWorker.new()
        |> Oban.insert()
      end)
    end

    count
  end

  defp enqueue_unsynced_refunds do
    # Find refunds that are not synced (status is nil, "pending", or "failed")
    unsynced_refunds =
      SyncBacklog.unsynced_ids(Refund)

    count = length(unsynced_refunds)

    if count > 0 do
      Ysc.Logging.info("Found unsynced refunds", count: count)

      Enum.each(unsynced_refunds, fn refund_id ->
        %{refund_id: to_string(refund_id)}
        |> YscWeb.Workers.QuickbooksSyncRefundWorker.new()
        |> Oban.insert()
      end)
    end

    count
  end

  defp enqueue_unsynced_payouts do
    # Find payouts that are not synced (status is nil, "pending", or "failed")
    unsynced_payouts =
      SyncBacklog.unsynced_ids(Payout)

    count = length(unsynced_payouts)

    if count > 0 do
      Ysc.Logging.info("Found unsynced payouts", count: count)

      Enum.each(unsynced_payouts, fn payout_id ->
        %{payout_id: to_string(payout_id)}
        |> YscWeb.Workers.QuickbooksSyncPayoutWorker.new()
        |> Oban.insert()
      end)
    end

    count
  end
end
