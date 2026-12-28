defmodule Ysc.Waitlist.Refusals do
  @moduledoc """
  Tickets that members in line have already said no to.

  A member who turns down an offer and keeps their place isn't offered the same
  ticket again. For a seat from the club, that means until the club next puts
  seats back.
  """

  import Ecto.Query

  alias Ysc.Repo
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.OfferSeat

  @doc "What everyone waiting for an event has turned down."
  def load(event_id) do
    event_id
    |> refused_seats_query()
    |> Repo.all()
    |> Map.new()
  end

  # A club seat has no listing, so its key ends in nil.
  defp refused_seats_query(event_id) do
    from(s in OfferSeat,
      join: o in assoc(s, :offer),
      join: e in Entry,
      on: e.id == o.entry_id and e.status == "waiting",
      where: o.event_id == ^event_id,
      where: o.status in ["declined", "ended_by_admin"],
      group_by: [o.entry_id, s.listing_id],
      select: {{o.entry_id, s.listing_id}, max(o.ended_at)}
    )
  end

  @doc "True when the member turned down this listed ticket."
  def listing?(refusals, entry_id, listing_id),
    do: Map.has_key?(refusals, {entry_id, listing_id})

  @doc "True when the member turned down the seats the club has to give out."
  def club_seats?(refusals, entry_id, event) do
    case Map.get(refusals, {entry_id, nil}) do
      nil ->
        false

      refused_at ->
        is_nil(event.waitlist_seats_freed_at) or
          DateTime.compare(refused_at, event.waitlist_seats_freed_at) != :lt
    end
  end

  @doc false
  def ci_query_explain_query,
    do: refused_seats_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
end
