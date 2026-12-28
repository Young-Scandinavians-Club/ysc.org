defmodule Ysc.Waitlist.Worker do
  @moduledoc """
  Runs an event's waitlist in the background.

  With an `event_id` it runs that event: right after something changed, or when
  an offer runs out. Without one (Oban.Cron) it
  sweeps every event with an active waitlist, which also resumes offers after the
  night and closes waitlists when events start.
  """

  use Oban.Worker, queue: :tickets, max_attempts: 5

  import Ecto.Query

  alias Ysc.Events.Event
  alias Ysc.Repo
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Offer

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"event_id" => event_id}}) do
    Allocator.run(event_id)
  end

  def perform(%Oban.Job{}) do
    active_event_ids_query()
    |> Repo.all()
    |> Enum.each(&Allocator.run/1)
  end

  # Upcoming events that offer a waitlist, plus any with something still open.
  defp active_event_ids_query do
    since = DateTime.add(DateTime.utc_now(), -2 * 24 * 60 * 60, :second)

    waiting =
      from(e in Entry, where: e.status == "waiting", select: e.event_id)

    listed = from(l in Listing, where: l.status == "listed", select: l.event_id)
    open = from(o in Offer, where: o.status == "open", select: o.event_id)

    from(e in Event,
      where:
        (e.waitlist_enabled and e.state == :published and
           (is_nil(e.start_date) or e.start_date >= ^since)) or
          e.id in subquery(waiting) or e.id in subquery(listed) or
          e.id in subquery(open),
      select: e.id
    )
  end

  @doc false
  def ci_query_explain_query, do: active_event_ids_query()
end
