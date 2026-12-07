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
  `YscWeb.Workers.QuickbooksSyncPayoutWorker` waits while this job is
  pending (see `linking_pending?/1`), so a payout never gets a deposit before
  its receipts are linked.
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

  import Ecto.Query, warn: false

  alias Ysc.Ledgers.Payout
  alias Ysc.Repo
  alias Ysc.Stripe.WebhookHandler

  @pending_states ~w(available scheduled executing retryable)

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

  @doc """
  True while a link job for the payout is queued, running or waiting to
  retry. A job that finished, was cancelled or was discarded doesn't count.
  """
  def linking_pending?(payout_id) do
    payout_id |> to_string() |> pending_link_jobs_query() |> Repo.exists?()
  end

  defp pending_link_jobs_query(payout_id) do
    from(j in Oban.Job,
      where: j.worker == ^inspect(__MODULE__),
      where: fragment("?->>'payout_id' = ?", j.args, ^payout_id),
      where: j.state in @pending_states
    )
  end

  @doc false
  def ci_query_explain_query do
    pending_link_jobs_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
