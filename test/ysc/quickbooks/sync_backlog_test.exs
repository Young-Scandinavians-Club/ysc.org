defmodule Ysc.Quickbooks.SyncBacklogTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias Ysc.Ledgers
  alias Ysc.Ledgers.Payment
  alias Ysc.Ledgers.Payout
  alias Ysc.Ledgers.Refund
  alias Ysc.Quickbooks.SyncBacklog

  defp payment!(sync_status) do
    user = user_fixture()

    {:ok, payment} =
      Ledgers.create_payment(%{
        user_id: user.id,
        external_provider: :stripe,
        external_payment_id: "pi_backlog_#{System.unique_integer([:positive])}",
        amount: Money.new(:USD, 10),
        status: :completed,
        quickbooks_sync_status: sync_status,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    payment
  end

  test "unsynced_ids/2 returns payments that are nil, pending, failed or processing" do
    ids =
      for status <- [nil, "pending", "failed", "processing"],
          do: payment!(status).id

    synced = payment!("synced")

    result = SyncBacklog.unsynced_ids(Payment)

    assert Enum.sort(ids) -- result == []
    refute synced.id in result
  end

  test "unsynced_ids/2 honours the limit" do
    for _ <- 1..3, do: payment!(nil)

    assert length(SyncBacklog.unsynced_ids(Payment, 2)) == 2
  end

  test "unsynced_ids/2 only accepts the ledger record schemas" do
    assert SyncBacklog.unsynced_ids(Refund) == []
    assert SyncBacklog.unsynced_ids(Payout) == []

    # Built at runtime so the compiler's type check does not flag the call.
    unsupported_schema = Module.concat(Ysc.Accounts, User)

    assert_raise FunctionClauseError, fn ->
      SyncBacklog.unsynced_ids(unsupported_schema)
    end
  end
end
