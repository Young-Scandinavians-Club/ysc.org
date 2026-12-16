defmodule Ysc.Webhooks.DuplicateWebhookEventError do
  defexception message: "Webhook event already exists"
end

defmodule Ysc.Webhooks do
  @moduledoc """
  Context module for managing webhook events.

  Handles creation, retrieval, and processing of webhook events from external services.
  """
  alias Ysc.Webhooks.WebhookEvent
  alias Ysc.Repo
  import Ecto.Query

  @doc """
  Creates a webhook event, raising an error if a duplicate event exists.
  The error can be caught and handled by the caller.
  """
  def create_webhook_event!(attrs) do
    %WebhookEvent{}
    |> WebhookEvent.changeset(attrs)
    |> Repo.insert!()
  rescue
    _error ->
      exception = %Ysc.Webhooks.DuplicateWebhookEventError{
        message: "Webhook event already exists"
      }

      reraise exception, __STACKTRACE__
  end

  @doc """
  Locks a webhook event for processing. Returns {:ok, webhook_event} if successful,
  {:error, :not_found} if the event doesn't exist, or {:error, :already_processing}
  if the event is already being processed.
  """
  def lock_webhook_event(event_id) do
    # The SELECT ... FOR UPDATE SKIP LOCKED and the state flip to :processing
    # must happen in the same transaction - otherwise the row lock is released
    # (auto-committed) as soon as the SELECT statement finishes, leaving a gap
    # before the UPDATE where a second caller's SKIP LOCKED select can find the
    # same still-:pending row and also "win" the lock.
    Repo.transaction(fn ->
      query =
        from(w in WebhookEvent,
          where: w.id == ^event_id and w.state == :pending,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      case Repo.one(query) do
        nil ->
          # No row returned either because it doesn't exist, or because
          # SKIP LOCKED skipped it while another transaction holds its
          # lock - in which case a plain read here can still see it as
          # :pending (that transaction hasn't committed the flip yet
          # under READ COMMITTED). Either way it's unavailable to us.
          case Repo.get(WebhookEvent, event_id) do
            nil ->
              Repo.rollback(:not_found)

            %WebhookEvent{} ->
              Repo.rollback(:already_processing)
          end

        webhook_event ->
          update_result =
            webhook_event
            |> Ecto.Changeset.change(%{state: :processing})
            |> Repo.update()

          case update_result do
            {:ok, updated} -> updated
            {:error, changeset} -> Repo.rollback(changeset)
          end
      end
    end)
  end

  @doc """
  Gets and locks a webhook event by ID until processed.
  Returns {:ok, webhook_event} if found and locked, {:error, :not_found} otherwise.
  """
  def get_and_lock_webhook(id) do
    query =
      from(w in WebhookEvent,
        where: w.id == ^id,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    case Repo.one(query) do
      nil -> {:error, :not_found}
      webhook -> {:ok, webhook}
    end
  end

  @doc """
  Updates the state of a webhook event.
  Returns {:ok, webhook_event} if successful, {:error, changeset} if validation fails.
  """
  def update_webhook_state(webhook, state) do
    webhook
    |> Ecto.Changeset.change(%{state: state})
    |> Repo.update()
  end

  @doc """
  Lists all unprocessed webhook event IDs (those in pending state).
  Returns a list of webhook event IDs.
  """
  def list_unprocessed_webhook_ids do
    WebhookEvent
    |> where([w], w.state == :pending)
    |> select([w], w.id)
    |> Repo.all()
  end

  @doc """
  Updates a webhook event's state to complete or failed.
  Returns {:ok, webhook_event} if successful, or {:error, :not_found} if not found.
  """
  def update_webhook_event_state(event_id, new_state)
      when new_state in [:processed, :failed] do
    case Repo.get(WebhookEvent, event_id) do
      nil ->
        {:error, :not_found}

      webhook_event ->
        webhook_event
        |> Ecto.Changeset.change(%{state: new_state})
        |> Repo.update()
    end
  end

  @doc """
  Lists pending webhook events.
  Optional limit parameter to control the number of events returned.
  """
  def list_pending_webhook_events(limit \\ 100) do
    WebhookEvent
    |> where([w], w.state == :pending)
    |> order_by([w], asc: w.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  Gets a webhook event by ID.
  Returns nil if not found.
  """
  def get_webhook_event(event_id) do
    Repo.get(WebhookEvent, event_id)
  end

  @doc """
  Gets a webhook event by provider and event_id.
  Returns nil if not found.
  """
  def get_webhook_event_by_provider_and_event_id(provider, event_id) do
    Repo.get_by(WebhookEvent, provider: provider, event_id: event_id)
  end

  @doc """
  Locks a webhook event by provider and event_id for processing.
  Returns {:ok, webhook_event} if successful, {:error, :not_found} if not found,
  or {:error, :already_processing} if already being processed.
  """
  def lock_webhook_event_by_provider_and_event_id(provider, event_id) do
    # See lock_webhook_event/1 - the select-for-update and the state flip to
    # :processing must share a transaction or the row lock is released before
    # the update runs, letting two concurrent callers both lock the same event.
    Repo.transaction(fn ->
      query =
        from(w in WebhookEvent,
          where:
            w.provider == ^provider and w.event_id == ^event_id and
              w.state == :pending,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      case Repo.one(query) do
        nil ->
          # See lock_webhook_event/1 - a row here (even one that still
          # reads as :pending under our snapshot) means it's locked by
          # another in-flight transaction, not available to us.
          case get_webhook_event_by_provider_and_event_id(provider, event_id) do
            nil ->
              Repo.rollback(:not_found)

            %WebhookEvent{} ->
              Repo.rollback(:already_processing)
          end

        webhook_event ->
          update_result =
            webhook_event
            |> Ecto.Changeset.change(%{state: :processing})
            |> Repo.update()

          case update_result do
            {:ok, updated} -> updated
            {:error, changeset} -> Repo.rollback(changeset)
          end
      end
    end)
  end

  @doc """
  Lists webhook events with optional filters.

  Options:
  - `:provider` - Filter by provider (e.g., "stripe")
  - `:state` - Filter by state (e.g., :processed, :failed, :pending, :processing)
  - `:start_date` - Filter events inserted after this DateTime
  - `:end_date` - Filter events inserted before this DateTime
  - `:limit` - Maximum number of events to return (default: 100)
  - `:order_by` - Order by :inserted_at (default: :desc)
  """
  def list_webhook_events(opts \\ []) do
    limit = Keyword.get(opts, :limit, 100)
    order_by = Keyword.get(opts, :order_by, :desc)

    query =
      WebhookEvent
      |> maybe_filter_by_provider(Keyword.get(opts, :provider))
      |> maybe_filter_by_state(Keyword.get(opts, :state))
      |> maybe_filter_by_date_range(
        Keyword.get(opts, :start_date),
        Keyword.get(opts, :end_date)
      )
      |> order_by([w], [{^order_by, w.inserted_at}])
      |> limit(^limit)

    Repo.all(query)
  end

  # Treasurer webhook table: id, Stripe event id/type, state, received-at.
  # Skip `payload` JSON — the modal refetches via `get_webhook_event/1`.
  @admin_webhook_list_fields [
    :id,
    :provider,
    :state,
    :event_id,
    :event_type,
    :inserted_at
  ]

  @doc """
  Paginated Stripe webhook rows for the treasurer Money webhooks tab.

  Skips `payload` JSON. Click-through uses `get_webhook_event/1`.

  Options: `:limit`, `:offset`, and `:state` (a webhook state atom such as
  `:failed`; `nil` returns every state).
  """
  def list_webhook_events_for_admin(start_date, end_date, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)
    offset = Keyword.get(opts, :offset, 0)
    state = Keyword.get(opts, :state)

    start_date
    |> list_webhook_events_for_admin_query(end_date, limit, offset, state)
    |> Repo.all()
  end

  defp list_webhook_events_for_admin_query(
         start_date,
         end_date,
         limit,
         offset,
         state
       ) do
    from(w in WebhookEvent,
      where: w.provider == :stripe,
      where: w.inserted_at >= ^start_date,
      where: w.inserted_at <= ^end_date,
      select: struct(w, ^@admin_webhook_list_fields),
      order_by: [desc: w.inserted_at],
      limit: ^limit,
      offset: ^offset
    )
    |> maybe_filter_by_state(state)
  end

  defp maybe_filter_by_provider(query, nil), do: query

  defp maybe_filter_by_provider(query, provider) do
    where(query, [w], w.provider == ^provider)
  end

  defp maybe_filter_by_state(query, nil), do: query

  defp maybe_filter_by_state(query, state) do
    where(query, [w], w.state == ^state)
  end

  defp maybe_filter_by_date_range(query, nil, nil), do: query

  defp maybe_filter_by_date_range(query, start_date, nil) do
    where(query, [w], w.inserted_at >= ^start_date)
  end

  defp maybe_filter_by_date_range(query, nil, end_date) do
    where(query, [w], w.inserted_at <= ^end_date)
  end

  defp maybe_filter_by_date_range(query, start_date, end_date) do
    where(
      query,
      [w],
      w.inserted_at >= ^start_date and w.inserted_at <= ^end_date
    )
  end

  @doc """
  Webhook events worth retrying, oldest first, at most `limit` of them:

  - `:pending` or `:failed` events inserted before `min_age_cutoff` and after
    `max_age_cutoff`
  - `:processing` events whose `updated_at` is before `stuck_cutoff` (their
    handler died) and that were inserted after `max_age_cutoff`
  """
  def list_retryable(min_age_cutoff, max_age_cutoff, stuck_cutoff, limit) do
    pending_and_failed =
      min_age_cutoff
      |> pending_and_failed_query(max_age_cutoff, limit)
      |> Repo.all()

    stuck_processing =
      stuck_cutoff
      |> stuck_processing_query(max_age_cutoff, limit)
      |> Repo.all()

    (pending_and_failed ++ stuck_processing)
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(limit)
  end

  defp pending_and_failed_query(min_age_cutoff, max_age_cutoff, limit) do
    from(w in WebhookEvent,
      where: w.state in [:pending, :failed],
      where: w.inserted_at < ^min_age_cutoff,
      where: w.inserted_at > ^max_age_cutoff,
      order_by: [asc: w.inserted_at],
      limit: ^limit
    )
  end

  defp stuck_processing_query(stuck_cutoff, max_age_cutoff, limit) do
    from(w in WebhookEvent,
      where: w.state == :processing,
      where: w.updated_at < ^stuck_cutoff,
      where: w.inserted_at > ^max_age_cutoff,
      order_by: [asc: w.updated_at],
      limit: ^limit
    )
  end

  @doc false
  def ci_query_explain_query do
    from(w in WebhookEvent,
      where: w.state == :pending,
      order_by: [asc: w.inserted_at],
      limit: 100
    )
  end

  @doc false
  def ci_query_explain_retry_pending_and_failed_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    pending_and_failed_query(now, now, 100)
  end

  @doc false
  def ci_query_explain_retry_stuck_processing_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    stuck_processing_query(now, now, 100)
  end

  @doc false
  def ci_query_explain_list_webhook_events_for_admin_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    list_webhook_events_for_admin_query(now, now, 20, 0, nil)
  end
end
