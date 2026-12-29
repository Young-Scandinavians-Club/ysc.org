defmodule Ysc.Waitlist.Seats do
  @moduledoc """
  Counts an event's seats as a whole, whatever type of ticket they were sold as.

  A ticket type only decides the price, so a ticket sold through the waitlist
  can become another type. One type may then have sold more than its own limit
  and another fewer, while the number of people at the event is unchanged. From
  the moment the waitlist opens, the event-wide count is what matters.

  The event has room for its attendee limit or for the limits of all its ticket
  types together, whichever is lower.
  """

  import Ecto.Query

  alias Ysc.Events.Event
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketReservation
  alias Ysc.Events.TicketTier
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Repo
  alias Ysc.Waitlist.Holds
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferSeat

  # Capacity, sale windows, and the waitlist page. Skip description /
  # attendee_questions (jsonb) and lock_version — nothing here writes the row.
  @tier_fields [
    :id,
    :event_id,
    :name,
    :type,
    :price,
    :quantity,
    :member_only,
    :sale_audience,
    :max_per_buyer,
    :start_date,
    :end_date,
    :waitlist_seats
  ]

  @doc "The event's ticket types that take a seat, so not donations."
  def list_tiers(event_id) do
    event_id |> list_tiers_query() |> Repo.all()
  end

  defp list_tiers_query(event_id) do
    from(tt in TicketTier,
      where: tt.event_id == ^event_id and tt.type != :donation,
      order_by: [desc_nulls_last: fragment("(?).amount", tt.price), asc: tt.id],
      select: struct(tt, ^@tier_fields)
    )
  end

  @doc """
  Returns

    * `:capacity` - seats in total, or `:unlimited`
    * `:free` - seats the club can still give out, or `:unlimited`
    * `:offered` - the club's seats in open offers
    * `:left` - `%{tier_id => seats}` left under each type's own limit, or
      `:unlimited`

  Sold tickets, checkouts in progress, reserved seats and offered seats are all
  taken.
  """
  def count(event, tiers) do
    sold = sold_by_tier(event.id, [:confirmed, :pending])
    reserved = reserved_by_tier(event.id)
    offered = offered(event.id)
    capacity = capacity(event, tiers, sold)

    %{
      capacity: capacity,
      free: subtract(capacity, total(sold) + total(reserved) + offered),
      offered: offered,
      left:
        Map.new(tiers, fn tier ->
          taken = Map.get(sold, tier.id, 0) + Map.get(reserved, tier.id, 0)
          {tier.id, subtract(limit(tier.quantity), taken)}
        end)
    }
  end

  @doc """
  True when every seat is paid for or reserved for a member by an admin.
  Unfinished checkouts don't count.

  A type whose sales have ended doesn't keep the event from being sold out, but
  sales ending is not enough: a type or the whole event has to be full.
  """
  def sold_out?(event, tiers) do
    sold = sold_by_tier(event.id, [:confirmed])
    taken = Map.merge(sold, reserved_by_tier(event.id), fn _, a, b -> a + b end)
    capacity = capacity(event, tiers, taken)

    full? =
      total(taken) >= limit(event.max_attendees) or
        Enum.any?(
          tiers,
          &(Map.get(taken, &1.id, 0) >= limit(&1.quantity))
        )

    full? and total(taken) >= capacity
  end

  @doc """
  Records how many seats the types whose sales have ended contribute, so that a
  refund of one of them still frees a seat. Call once, when the waitlist opens.
  """
  def fix_ended_tiers(event_id, tiers) do
    sold = sold_by_tier(event_id, [:confirmed])

    for tier <- tiers, TicketTierHelpers.tier_sale_ended?(tier) do
      from(tt in TicketTier, where: tt.id == ^tier.id)
      |> Repo.update_all(set: [waitlist_seats: Map.get(sold, tier.id, 0)])
    end

    :ok
  end

  defp capacity(event, tiers, sold) do
    of_types =
      Enum.reduce(tiers, 0, fn tier, sum -> add(sum, seats(tier, sold)) end)

    # Atoms sort after numbers, so `:unlimited` only wins when both are.
    min(limit(event.max_attendees), of_types)
  end

  defp seats(tier, sold) do
    if TicketTierHelpers.tier_sale_ended?(tier),
      do: tier.waitlist_seats || Map.get(sold, tier.id, 0),
      else: limit(tier.quantity)
  end

  defp limit(limit) when is_integer(limit) and limit > 0, do: limit
  defp limit(_none), do: :unlimited

  defp add(:unlimited, _count), do: :unlimited
  defp add(_count, :unlimited), do: :unlimited
  defp add(a, b), do: a + b

  defp subtract(:unlimited, _count), do: :unlimited
  defp subtract(seats, count), do: max(seats - count, 0)

  defp total(by_tier), do: by_tier |> Map.values() |> Enum.sum()

  defp sold_by_tier(event_id, statuses) do
    from(t in Ticket,
      join: tt in assoc(t, :ticket_tier),
      where: t.event_id == ^event_id and tt.type != :donation,
      where: t.status in ^statuses,
      group_by: t.ticket_tier_id,
      select: {t.ticket_tier_id, count(t.id)}
    )
    |> Holds.where_takes_seat()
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

  # Once checkout starts the pending tickets count instead. Listed tickets are
  # still counted by their owner.
  defp offered(event_id), do: event_id |> offered_query() |> Repo.one()

  defp offered_query(event_id) do
    from(s in OfferSeat,
      join: o in Offer,
      on: o.id == s.offer_id,
      where: o.event_id == ^event_id and o.status == "open",
      where: is_nil(o.checkout_order_id),
      where: s.active and is_nil(s.listing_id),
      select: count(s.id)
    )
  end

  @doc "The event fields these counts and the waitlist's opening times need."
  def event_fields do
    [
      :id,
      :reference_id,
      :title,
      :state,
      :start_date,
      :start_time,
      :end_date,
      :end_time,
      :location_name,
      :max_attendees,
      :waitlist_enabled,
      :waitlist_opened_at,
      :waitlist_seats_freed_at
    ]
  end

  @doc "Selects `event_fields/0` from an event query."
  def select_event(query \\ Event),
    do: from(e in query, select: struct(e, ^event_fields()))

  @doc false
  def ci_query_explain_query,
    do: offered_query(Ysc.Ci.QueryExplain.Fixtures.ulid())

  @doc false
  def ci_query_explain_list_tiers_query,
    do: list_tiers_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
end
