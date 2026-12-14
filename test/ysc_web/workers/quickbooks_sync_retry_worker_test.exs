defmodule YscWeb.Workers.QuickbooksSyncRetryWorkerTest do
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures

  alias Ysc.Ledgers
  alias YscWeb.Workers.QuickbooksSyncPaymentWorker
  alias YscWeb.Workers.QuickbooksSyncPayoutWorker
  alias YscWeb.Workers.QuickbooksSyncRefundWorker
  alias YscWeb.Workers.QuickbooksSyncRetryWorker

  setup do
    Ledgers.ensure_basic_accounts()
    :ok
  end

  defp payment!(sync_status) do
    user = user_fixture()
    n = System.unique_integer([:positive])

    {:ok, payment} =
      Ledgers.create_payment(%{
        user_id: user.id,
        external_provider: :stripe,
        external_payment_id: "pi_qbretry_#{n}",
        amount: Money.new(:USD, 10),
        status: :completed,
        quickbooks_sync_status: sync_status,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    payment
  end

  defp refund!(payment, sync_status) do
    {:ok, refund} =
      Ledgers.create_refund(%{
        external_provider: :stripe,
        external_refund_id: "re_qbretry_#{System.unique_integer([:positive])}",
        amount: Money.new(:USD, 5),
        status: :completed,
        payment_id: payment.id,
        quickbooks_sync_status: sync_status
      })

    refund
  end

  defp payout!(sync_status) do
    {:ok, payout} =
      Ledgers.create_payout(%{
        stripe_payout_id: "po_qbretry_#{System.unique_integer([:positive])}",
        amount: Money.new(:USD, 100),
        currency: "usd",
        status: "paid",
        quickbooks_sync_status: sync_status
      })

    payout
  end

  # Oban runs inline in the test env; run the retry worker in manual mode so the
  # jobs it enqueues are recorded rather than executed.
  defp perform_manual do
    Oban.Testing.with_testing_mode(:manual, fn ->
      QuickbooksSyncRetryWorker.perform(job())
    end)
  end

  defp job do
    %Oban.Job{
      id: 1,
      args: %{},
      worker: "YscWeb.Workers.QuickbooksSyncRetryWorker",
      queue: "maintenance",
      state: "available",
      attempt: 1
    }
  end

  describe "perform/1" do
    test "completes when there is nothing to retry" do
      assert :ok = perform_manual()
    end

    test "enqueues a sync job for every payment that is not synced" do
      nil_status = payment!(nil)
      pending = payment!("pending")
      failed = payment!("failed")
      synced = payment!("synced")

      assert :ok = perform_manual()

      for p <- [nil_status, pending, failed] do
        assert_enqueued(
          worker: QuickbooksSyncPaymentWorker,
          args: %{payment_id: to_string(p.id)}
        )
      end

      refute_enqueued(
        worker: QuickbooksSyncPaymentWorker,
        args: %{payment_id: to_string(synced.id)}
      )
    end

    test "enqueues a sync job for every refund that is not synced" do
      payment = payment!("synced")
      unsynced = refund!(payment, "failed")
      nil_status = refund!(payment, nil)
      synced = refund!(payment, "synced")

      assert :ok = perform_manual()

      for r <- [unsynced, nil_status] do
        assert_enqueued(
          worker: QuickbooksSyncRefundWorker,
          args: %{refund_id: to_string(r.id)}
        )
      end

      refute_enqueued(
        worker: QuickbooksSyncRefundWorker,
        args: %{refund_id: to_string(synced.id)}
      )
    end

    test "enqueues a sync job for every payout that is not synced" do
      unsynced = payout!("pending")
      nil_status = payout!(nil)
      synced = payout!("synced")

      assert :ok = perform_manual()

      for p <- [unsynced, nil_status] do
        assert_enqueued(
          worker: QuickbooksSyncPayoutWorker,
          args: %{payout_id: to_string(p.id)}
        )
      end

      refute_enqueued(
        worker: QuickbooksSyncPayoutWorker,
        args: %{payout_id: to_string(synced.id)}
      )
    end
  end
end
