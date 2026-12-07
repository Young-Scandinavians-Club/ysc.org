defmodule YscWeb.Workers.StripePayoutLinkWorker do
  @moduledoc """
  Links a new Stripe payout's payments and refunds, then enqueues its
  QuickBooks sync once they are all synced.

  The `payout.paid` webhook inserts this job in the same transaction that
  records the payout. Linking makes a Stripe call per balance transaction, so
  it runs here rather than inside the webhook transaction, where a large
  payout ran past the 15s connection timeout and rolled back the payout.

  Linking is idempotent. A charge whose payment does not exist yet is skipped
  and picked up by the nightly `Ysc.Ledgers.ReconciliationWorker` relink.
  """

  require Ysc.Logging

  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [
      period: 300,
      fields: [:args, :queue],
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
        _ = WebhookHandler.relink_payout_transactions(payout)
        :ok
    end
  end
end
