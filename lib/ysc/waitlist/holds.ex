defmodule Ysc.Waitlist.Holds do
  @moduledoc """
  Seats kept back from public sale for the waitlist.

  A freed seat goes to the waitlist first, so while anyone is waiting the public
  can't buy tickets. Seats already in an open offer are held too, and the public
  can never buy more tickets than the event has seats left (see
  `Ysc.Waitlist.Seats`).
  """

  import Ecto.Query

  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferWindow
  alias Ysc.Waitlist.Refusals
  alias Ysc.Waitlist.Seats

  @none %{tiers: %{}, blocked: MapSet.new(), event: 0, capacity: nil}

  @doc "The result for an event with nothing held."
  def none, do: @none

  @doc """
  Returns

    * `:tiers` - `%{tier_id => seats}` held from the public
    * `:blocked` - types the public can't buy at all right now
    * `:event` - seats held out of the event-wide limit
    * `:capacity` - the event-wide limit once the waitlist has opened, or nil

  Costs one small query for events whose waitlist never opened.
  """
  def for_event(event_id) do
    case event_id |> opened_event_query() |> Repo.one() do
      nil ->
        @none

      event ->
        if EventDateTime.in_past?(event), do: @none, else: compute(event)
    end
  end

  @doc "Same as `for_event/1`, for the event that owns `tier_ids`."
  def for_tiers([]), do: @none

  def for_tiers([tier_id | _]) do
    case Repo.one(
           from(tt in TicketTier,
             where: tt.id == ^tier_id,
             select: tt.event_id
           )
         ) do
      nil -> @none
      event_id -> for_event(event_id)
    end
  end

  defp opened_event_query(event_id) do
    from(e in Event,
      where: e.id == ^event_id and not is_nil(e.waitlist_opened_at),
      where: e.state == :published
    )
    |> Seats.select_event()
  end

  defp compute(event) do
    tiers = Seats.list_tiers(event.id)
    seats = Seats.count(event, tiers)
    capacity = if seats.capacity == :unlimited, do: nil, else: seats.capacity

    if seats.free == 0 or waiting?(event) do
      %{
        tiers: Map.new(tiers, &{&1.id, held_from(&1, seats)}),
        blocked: MapSet.new(tiers, & &1.id),
        event: seats.offered + bounded(seats.free),
        capacity: capacity
      }
    else
      # What a type has left can be more than what the event has left.
      held =
        for tier <- tiers,
            left = Map.fetch!(seats.left, tier.id),
            is_integer(left) and left > seats.free,
            into: %{},
            do: {tier.id, left - seats.free}

      %{@none | tiers: held, event: seats.offered, capacity: capacity}
    end
  end

  # Everything the type has left. A type without a limit has no number to hold
  # back, so it takes the event's, which makes the event show as full.
  defp held_from(tier, seats) do
    case Map.fetch!(seats.left, tier.id) do
      :unlimited -> seats.offered + bounded(seats.free)
      left -> left
    end
  end

  defp bounded(:unlimited), do: 0
  defp bounded(seats), do: seats

  # Members who already said no to the seats that are free don't hold them up.
  defp waiting?(event) do
    event.waitlist_enabled and not OfferWindow.closed?(event) and
      (
        refusals = Refusals.load(event.id)

        event.id
        |> unserved_entry_ids_query()
        |> Repo.all()
        |> Enum.any?(&(not Refusals.club_seats?(refusals, &1, event)))
      )
  end

  # Members who still need more tickets than they have on offer.
  defp unserved_entry_ids_query(event_id) do
    from(e in Entry,
      left_join: o in Offer,
      on: o.entry_id == e.id and o.status == "open",
      where: e.event_id == ^event_id and e.status == "waiting",
      where: e.quantity - e.quantity_bought > coalesce(o.quantity, 0),
      select: e.id
    )
  end

  @doc """
  Leaves out unpaid tickets that will replace someone else's ticket. That seat
  is already counted by the ticket being replaced.
  """
  def where_takes_seat(query) do
    where(query, [t], t.status != :pending or is_nil(t.replaces_ticket_id))
  end

  @doc false
  def ci_query_explain_query do
    opened_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
