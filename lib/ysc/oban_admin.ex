defmodule Ysc.ObanAdmin do
  @moduledoc """
  Read access to Oban's job table for the admin settings page.

  Oban owns the `oban_jobs` table; the admin page only needs to look at it, so
  those reads live here rather than in the LiveView.
  """
  import Ecto.Query, warn: false

  alias Oban.Job
  alias Ysc.Repo

  # Settings jobs table: identity, worker, queue, attempts, state, timestamps.
  # Skip `args` / `errors` / `meta` JSON — `get_job/1` loads the full row for
  # the details modal and reschedule.
  @list_job_fields [
    :id,
    :worker,
    :queue,
    :state,
    :attempt,
    :max_attempts,
    :attempted_at,
    :scheduled_at,
    :completed_at,
    :inserted_at
  ]

  @doc """
  Lists jobs from every state, most recent first.

  Ordered by `completed_at` for finished jobs, `scheduled_at` for scheduled
  ones and `inserted_at` otherwise. Takes `limit:` (default 50).

  Rows are table-shaped (`@list_job_fields`). Args, errors, and meta stay on
  `get_job/1`.
  """
  def list_recent_jobs(opts \\ []) do
    opts
    |> Keyword.get(:limit, 50)
    |> recent_jobs_query()
    |> Repo.all()
  end

  @doc """
  Job counts as `%{queue => %{state => count}}`.

  Queues with no jobs are absent.
  """
  def queue_stats do
    queue_stats_query()
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), fn {_queue, state, count} ->
      {state, count}
    end)
    |> Map.new(fn {queue, state_counts} -> {queue, Map.new(state_counts)} end)
  end

  @doc """
  Gets one job by id, or `nil`.
  """
  def get_job(job_id), do: Repo.get(Job, job_id)

  defp recent_jobs_query(limit) do
    from(j in Job,
      select: struct(j, ^@list_job_fields),
      order_by: [
        desc:
          fragment(
            "COALESCE(?, ?, ?)",
            j.completed_at,
            j.scheduled_at,
            j.inserted_at
          )
      ],
      limit: ^limit
    )
  end

  defp queue_stats_query do
    from(j in Job,
      group_by: [j.queue, j.state],
      select: {j.queue, j.state, count(j.id)}
    )
  end

  @doc false
  def ci_query_explain_query, do: recent_jobs_query(50)

  @doc false
  def ci_query_explain_queue_stats_query, do: queue_stats_query()
end
