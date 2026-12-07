defmodule YscWeb.Workers.StripePayoutLinkWorker do
  @moduledoc """
  Links a new Stripe payout's payments and refunds, then enqueues its
  QuickBooks sync once they are all synced.

  The `payout.paid` webhook inserts this job in the same transaction that
  records the payout. Linking makes a Stripe call per balance transaction, so
  it runs here rather than inside the webhook transaction, where a large
  payout ran past the 15s connection timeout and rolled back the payout.

  When fetching the payout's balance transactions fails, the job fails so
  Oban retries it. Until linking succeeds the payout's `linked_at` stays nil
  and `YscWeb.Workers.QuickbooksSyncPayoutWorker` won't create its deposit.
  A payout still unlinked after the last attempt is relinked by the nightly
  `Ysc.Ledgers.ReconciliationWorker`, which also alerts on it.

  Linking is idempotent. A charge whose payment does not exist yet is skipped
  and picked up by that same nightly relink.
  """

  require Ysc.Logging

  # :worker keeps this job and the QuickbooksSyncPayoutWorker job it enqueues
  # from counting as duplicates: both carry the same payout_id on the same
  # queue.
  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [
      period: 300,
      fields: [:worker, :args, :queue],
      states: :incomplete
    ]

  alias Ysc.Ledgers.Payout
  alias Ysc.Repo
  alias Ysc.Stripe.WebhookHandler

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"payout_id" => payout_id}}) do
    case Repo.get(Payout, payout_id) do
      nil ->
        Ysc.Logging.warning("Payout to link not found", payout_id: payout_id)
        {:cancel, :payout_not_found}

      %Payout{} = payout ->
        case WebhookHandler.link_payout(payout) do
          {:ok, _payout} -> :ok
          {:error, reason, _payout} -> {:error, reason}
        end
    end
  end
end
