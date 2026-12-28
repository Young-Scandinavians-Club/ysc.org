defmodule Ysc.Waitlist.Holds do
  @moduledoc """
  Seats kept back from public sale for the waitlist.

  A freed seat goes to the waitlist first, so while anyone is waiting for a
  tier the public can't buy it. Seats already in an open offer are held too.

  Public checkout and the event page both read `for_event/1`; the waitlist
  itself uses `free_seats/2` to see what the club has to give out.
  """

  import Ecto.Query

  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketReservation
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferSeat

  @none %{tiers: %{}, blocked: MapSet.new(), event: 0}

  @doc "The result for an event with nothing held."
  def none, do: @none

  @doc """
  Returns

    * `:tiers` - `%{tier_id => seats}` held from the public
    * `:blocked` - tiers the public can't buy at all because people are waiting
    * `:event` - seats held out of the event-wide limit

  Costs one small query for events without an open waitlist.
  """
  def for_event(event_id) do
    case opened_tiers(event_id) do
      [] ->
        @none

      [{event, _tier} | _] = rows ->
        if EventDateTime.in_past?(event),
          do: @none,
          else: compute(event, Enum.map(rows, &elem(&1, 1)))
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

  defp opened_tiers(event_id), do: event_id |> opened_tiers_query() |> Repo.all()

  defp opened_tiers_query(event_id) do
    from(tt in TicketTier,
      join: e in Event,
      on: e.id == tt.event_id,
      where: tt.event_id == ^event_id and not is_nil(tt.waitlist_opened_at),
      where: e.state == :published,
      select:
        {struct(e, [
           :id,
           :state,
           :start_date,
           :start_time,
           :max_attendees,
           :waitlist_enabled
         ]),
         struct(tt, [
           :id,
           :event_id,
           :type,
           :quantity,
           :waitlist_opened_at,
           :waitlist_seats_freed_at
         ])}
    )
  end

  defp compute(event, tiers) do
    waiting = if event.waitlist_enabled, do: waiting_by_tier(event.id), else: %{}
    offered = offered_by_tier(event.id)

    if waiting == %{} and offered == %{} do
      @none
    else
      free = free_seats(event, tiers, offered)

      Enum.reduce(
        tiers,
        %{@none | event: offered |> Map.values() |> Enum.sum()},
        fn tier, acc ->
          add_tier(acc, tier, waiting, offered, free)
        end
      )
    end
  end

  defp add_tier(acc, tier, waiting, offered, free) do
    offered = Map.get(offered, tier.id, 0)
    needed = needed_for(tier, waiting)

    if needed > 0 do
      # Atoms sort after numbers, so `:unlimited` only wins when both are.
      seats = min(Map.fetch!(free.tiers, tier.id), free.event)
      claim = min(seats, needed)

      %{
        acc
        | tiers: Map.put(acc.tiers, tier.id, offered + bounded(seats)),
          blocked: MapSet.put(acc.blocked, tier.id),
          event: acc.event + claim
      }
    else
      if offered > 0,
        do: %{acc | tiers: Map.put(acc.tiers, tier.id, offered)},
        else: acc
    end
  end

  # Members who turned down the seats that are free now don't hold them up.
  defp needed_for(tier, waiting) do
    waiting
    |> Map.get(tier.id, [])
    |> Enum.reject(fn {_needed, declined_at} ->
      turned_down_club_seats?(declined_at, tier)
    end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sum()
  end

  @doc """
  True when a member turned down an offer after the club last freed a seat on
  this tier, so the free seats are ones they have already said no to.
  """
  def turned_down_club_seats?(nil, _tier), do: false

  def turned_down_club_seats?(_declined_at, %{waitlist_seats_freed_at: nil}),
    do: true

  def turned_down_club_seats?(declined_at, %{waitlist_seats_freed_at: freed_at}),
    do: DateTime.compare(declined_at, freed_at) != :lt

  @doc """
  Seats the club can still give out: `%{tiers: %{tier_id => n}, event: n}`,
  where `n` is `:unlimited` without a limit. Subtracts sold seats, checkouts in
  progress, reserved seats and seats in open offers.
  """
  def free_seats(event, tiers) do
    free_seats(event, tiers, offered_by_tier(event.id))
  end

  defp free_seats(event, tiers, offered) do
    sold = sold_by_tier(event.id)
    reserved = reserved_by_tier(event.id)
    taken = fn id -> Enum.sum(Enum.map([sold, reserved, offered], &Map.get(&1, id, 0))) end

    %{
      tiers: Map.new(tiers, &{&1.id, remaining(&1.quantity, taken.(&1.id))}),
      event:
        remaining(
          event.max_attendees,
          [sold, reserved, offered]
          |> Enum.flat_map(&Map.values/1)
          |> Enum.sum()
        )
    }
  end

  defp remaining(limit, taken) when is_integer(limit) and limit > 0,
    do: max(limit - taken, 0)

  defp remaining(_limit, _taken), do: :unlimited

  defp bounded(:unlimited), do: 0
  defp bounded(n), do: n

  defp waiting_by_tier(event_id) do
    from(e in Entry,
      left_join: o in Offer,
      on: o.entry_id == e.id and o.status == "open",
      where: e.event_id == ^event_id and e.status == "waiting",
      where: e.quantity - e.quantity_bought > coalesce(o.quantity, 0),
      select:
        {e.ticket_tier_id,
         {e.quantity - e.quantity_bought - coalesce(o.quantity, 0),
          e.declined_at}}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # Seats from the club in open offers. Once checkout starts the pending
  # tickets count instead. Listed tickets are still counted by their owner.
  defp offered_by_tier(event_id) do
    from(s in OfferSeat,
      join: o in assoc(s, :offer),
      where: o.event_id == ^event_id and o.status == "open",
      where: is_nil(o.checkout_order_id),
      where: s.active and is_nil(s.listing_id),
      group_by: o.ticket_tier_id,
      select: {o.ticket_tier_id, count(s.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp sold_by_tier(event_id) do
    from(t in Ticket,
      join: tt in assoc(t, :ticket_tier),
      where: t.event_id == ^event_id and tt.type != :donation,
      where: t.status in [:confirmed, :pending],
      group_by: t.ticket_tier_id,
      select: {t.ticket_tier_id, count(t.id)}
    )
    |> where_takes_seat()
    |> Repo.all()
    |> Map.new()
  end

  defp reserved_by_tier(event_id) do
    from(r in TicketReservation,
      join: tt in assoc(r, :ticket_tier),
      where: tt.event_id == ^event_id and tt.type != :donation
    )
    |> Ysc.Events.where_ticket_reservation_hold_active()
    |> group_by([r], r.ticket_tier_id)
    |> select([r], {r.ticket_tier_id, type(sum(r.quantity), :integer)})
    |> Repo.all()
    |> Map.new()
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
    opened_tiers_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
