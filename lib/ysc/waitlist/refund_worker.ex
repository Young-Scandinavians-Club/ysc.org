defmodule Ysc.Waitlist.RefundWorker do
  @moduledoc """
  Refunds the original buyer of a ticket sold through the waitlist.

  The Stripe idempotency key is built from the ticket, so running this twice
  refunds once. It retries for about a day, then marks the refund as failed and
  alerts admins.
  """

  use Oban.Worker,
    queue: :tickets,
    max_attempts: 8,
    unique: [period: :infinity, states: :incomplete, keys: [:listing_id]]

  require Ysc.Logging

  alias Ysc.Repo
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Refunds

  def enqueue(listing_id) do
    %{"listing_id" => listing_id} |> new() |> Oban.insert()
  end

  # 1 minute, then roughly 4, 16, 64 minutes and so on.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}),
    do: min(60 * Integer.pow(4, attempt - 1), 6 * 60 * 60)

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"listing_id" => listing_id},
        attempt: attempt,
        max_attempts: max_attempts
      }) do
    listing = Repo.get(Listing, listing_id)

    cond do
      is_nil(listing) or listing.status != "sold" ->
        {:cancel, "Nothing to refund"}

      listing.refund_status == "refunded" ->
        :ok

      true ->
        case Refunds.issue(listing) do
          {:ok, _listing} ->
            :ok

          {:error, reason} ->
            if attempt >= max_attempts, do: Refunds.mark_failed(listing, reason)
            {:error, reason}
        end
    end
  end
end
