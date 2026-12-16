defmodule Ysc.Quickbooks.SyncBacklog do
  @moduledoc """
  Ledger records that still need to be synced to QuickBooks.

  A record is in the backlog when its `quickbooks_sync_status` is `nil`, or
  anything other than `"synced"` (`"pending"`, `"failed"`, `"processing"`).
  Used by the nightly retry worker to re-enqueue sync jobs.
  """

  import Ecto.Query

  alias Ysc.Ledgers.Payment
  alias Ysc.Ledgers.Payout
  alias Ysc.Ledgers.Refund
  alias Ysc.Repo

  @default_limit 1000

  @doc """
  Ids of up to `limit` records of `schema` (`Payment`, `Refund` or `Payout`)
  that are not synced.
  """
  def unsynced_ids(schema, limit \\ @default_limit)
      when schema in [Payment, Refund, Payout] do
    schema |> unsynced_ids_query(limit) |> Repo.all()
  end

  defp unsynced_ids_query(schema, limit) do
    from(r in schema,
      where:
        is_nil(r.quickbooks_sync_status) or
          r.quickbooks_sync_status != "synced",
      select: r.id,
      limit: ^limit
    )
  end

  @doc false
  def ci_query_explain_query do
    unsynced_ids_query(Payment, @default_limit)
  end

  @doc false
  def ci_query_explain_unsynced_refund_ids_query do
    unsynced_ids_query(Refund, @default_limit)
  end

  @doc false
  def ci_query_explain_unsynced_payout_ids_query do
    unsynced_ids_query(Payout, @default_limit)
  end
end
