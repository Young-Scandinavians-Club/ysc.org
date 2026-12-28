defmodule Ysc.Waitlist.Allocator do
  @moduledoc """
  Moves an event's waitlist along.

  `run/2` does everything that can be due, in one transaction holding the event
  row lock, so two runs can't hand out the same ticket:

    1. ends offers that ran out;
    2. closes the waitlist once the event has started or is cancelled;
    3. opens the waitlist of any tier that has sold out;
    4. offers available tickets to members in the order they joined.

  A member who accepts fewer is offered as many as there are, up to what they
  still need. A member who wants all their tickets together is only offered them
  when enough are available at once, and is otherwise passed over.

  It is safe to run at any time. Anything that may change the outcome calls
  `run/2` or `enqueue/2`, and `Ysc.Waitlist.Worker` also sweeps every few
  minutes.
  """

  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Holds
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.OfferWindow
  alias Ysc.Waitlist.Worker

  @doc """
  Locks the event row and returns the event, or nil. Take this lock before
  changing any waitlist row, and before locking tickets or orders.
  """
  def lock_event(event_id) do
    from(e in Event,
      where: e.id == ^event_id,
      lock: "FOR UPDATE",
      select:
        struct(e, [
          :id,
          :title,
          :state,
          :start_date,
          :start_time,
          :max_attendees,
          :waitlist_enabled
        ])
    )
    |> Repo.one()
  end

  @doc """
  Schedules a run in the background. With `:at`, at that time. Inside a
  transaction the job only exists once it commits.
  """
  def enqueue(event_id, opts \\ []) do
    job_opts = if opts[:at], do: [scheduled_at: opts[:at]], else: []

    {:ok, _job} =
      %{"event_id" => event_id} |> Worker.new(job_opts) |> Oban.insert()

    :ok
  end

  @doc "Runs the waitlist for one event now. Returns `:ok`."
  def run(event_id, now \\ DateTime.utc_now()) do
    {:ok, changed?} =
      Repo.transaction(fn ->
        case lock_event(event_id) do
          nil -> false
          event -> run_locked(event, now)
        end
      end)

    if changed?, do: Tickets.broadcast_availability(event_id)
    :ok
  end

  defp run_locked(event, now) do
    release_stale_checkouts(event.id)

    cond do
      event.state == :cancelled -> close(event, :cancelled)
      started?(event, now) -> close(event, :started)
      true -> advance(event, now)
    end
  end

  defp started?(event, now) do
    case EventDateTime.starts_at(event) do
      nil -> false
      starts_at -> DateTime.compare(now, starts_at) != :lt
    end
  end

  defp advance(event, now) do
    expired = expire_offers(event.id, now)

    if event.waitlist_enabled and event.state == :published do
      opened = open_sold_out_tiers(event)

      case OfferWindow.at(EventDateTime.starts_at(event), now) do
        {:send, expires_at} ->
          offered = allocate(event, expires_at)

          if offered > 0,
            do: enqueue(event.id, at: DateTime.add(expires_at, 1, :second))

          expired + opened + offered > 0

        {:wait, until} ->
          if waiting?(event.id), do: enqueue(event.id, at: until)
          expired + opened > 0

        :closed ->
          expired > 0
      end
    else
      expired > 0
    end
  end

  # Checkout normally clears itself when the order is cancelled or expires.
  # This covers an order that ended any other way.
  defp release_stale_checkouts(event_id) do
    from(o in Offer,
      join: order in TicketOrder,
      on: order.id == o.checkout_order_id,
      where: o.event_id == ^event_id and o.status == "open",
      where: order.status in [:cancelled, :expired],
      select: o
    )
    |> Repo.update_all(set: [checkout_order_id: nil])
  end

  defp expire_offers(event_id, now) do
    offers =
      from(o in Offer,
        where: o.event_id == ^event_id and o.status == "open",
        where: is_nil(o.checkout_order_id) and o.expires_at <= ^now
      )
      |> Repo.all()

    Enum.each(offers, &Offers.finish!(&1, "expired"))
    length(offers)
  end

  @doc """
  Marks tiers that have sold out, which opens their waitlist until the event.

  Sold means paid for or reserved for a member by an admin. Unfinished
  checkouts don't count.
  """
  def open_sold_out_tiers(event) do
    tiers =
      from(tt in TicketTier,
        where: tt.event_id == ^event.id and tt.type != :donation,
        select: struct(tt, [:id, :quantity, :waitlist_opened_at])
      )
      |> Repo.all()

    if Enum.all?(tiers, & &1.waitlist_opened_at) do
      0
    else
      taken = taken_by_tier(event.id)
      event_full? = full?(event.max_attendees, Enum.sum(Map.values(taken)))

      ids =
        for tier <- tiers,
            is_nil(tier.waitlist_opened_at),
            event_full? or full?(tier.quantity, Map.get(taken, tier.id, 0)),
            do: tier.id

      {count, _} =
        from(tt in TicketTier, where: tt.id in ^ids)
        |> Repo.update_all(
          set: [
            waitlist_opened_at: DateTime.truncate(DateTime.utc_now(), :second)
          ]
        )

      count
    end
  end

  defp full?(limit, taken) when is_integer(limit) and limit > 0,
    do: taken >= limit

  defp full?(_limit, _taken), do: false

  defp taken_by_tier(event_id) do
    sold =
      from(t in Ticket,
        join: tt in assoc(t, :ticket_tier),
        where: t.event_id == ^event_id and t.status == :confirmed,
        where: tt.type != :donation,
        group_by: t.ticket_tier_id,
        select: {t.ticket_tier_id, count(t.id)}
      )
      |> Repo.all()
      |> Map.new()

    reserved =
      sold_tier_ids(event_id)
      |> Ysc.Events.batch_count_reserved_tickets_for_tiers()

    Map.merge(sold, reserved, fn _tier_id, a, b -> a + b end)
  end

  defp sold_tier_ids(event_id) do
    from(tt in TicketTier,
      where: tt.event_id == ^event_id and tt.type != :donation,
      select: tt.id
    )
    |> Repo.all()
  end

  defp waiting?(event_id) do
    from(e in Entry, where: e.event_id == ^event_id and e.status == "waiting")
    |> Repo.exists?()
  end

  # --- Handing out tickets ---

  defp allocate(event, expires_at) do
    entries = event.id |> line_query() |> Repo.all()

    if entries == [] do
      0
    else
      tiers =
        from(tt in TicketTier,
          where:
            tt.event_id == ^event.id and not is_nil(tt.waitlist_opened_at),
          select:
            struct(tt, [
              :id,
              :name,
              :type,
              :price,
              :quantity,
              :waitlist_seats_freed_at
            ])
        )
        |> Repo.all()

      pool = %{
        tiers: Map.new(tiers, &{&1.id, &1}),
        listings: available_listings(event.id),
        free: Holds.free_seats(event, tiers),
        passed_over: %{},
        offered: 0,
        expires_at: expires_at
      }

      entries |> Enum.reduce(pool, &serve/2) |> Map.fetch!(:offered)
    end
  end

  @doc false
  def line_query(event_id) do
    from(e in Entry,
      left_join: o in Offer,
      on: o.entry_id == e.id and o.status == "open",
      where: e.event_id == ^event_id and e.status == "waiting",
      where: is_nil(o.id),
      order_by: [asc: e.joined_at, asc: e.id],
      preload: [:user]
    )
  end

  defp available_listings(event_id) do
    from(l in Listing,
      left_join: s in Ysc.Waitlist.OfferSeat,
      on: s.listing_id == l.id and s.active,
      where: l.event_id == ^event_id and l.status == "listed",
      where: is_nil(s.id),
      order_by: [asc: l.listed_at, asc: l.id]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.ticket_tier_id)
  end

  defp serve(entry, pool) do
    case Map.get(pool.tiers, entry.ticket_tier_id) do
      nil ->
        pool

      tier ->
        listings =
          pool.listings
          |> Map.get(tier.id, [])
          |> Enum.filter(&can_take?(entry, &1))

        club = club_seats(entry, tier, pool.free)
        available = add_seats(length(listings), club)

        case take(entry, available) do
          0 when available > 0 -> pass_over(entry, pool)
          0 -> pool
          quantity -> offer(entry, tier, quantity, listings, pool)
        end
    end
  end

  # Nobody is offered their own ticket, or one that was already on offer when
  # they last said no.
  defp can_take?(entry, listing) do
    listing.user_id != entry.user_id and
      (is_nil(entry.declined_at) or
         DateTime.compare(listing.listed_at, entry.declined_at) == :gt)
  end

  defp club_seats(entry, tier, free) do
    if Holds.turned_down_club_seats?(entry.declined_at, tier),
      do: 0,
      else: min_seats(Map.fetch!(free.tiers, tier.id), free.event)
  end

  defp min_seats(:unlimited, seats), do: seats
  defp min_seats(seats, :unlimited), do: seats
  defp min_seats(a, b), do: min(a, b)

  # Both limits were lifted after the tier sold out: there is a seat for all.
  defp add_seats(_listed, :unlimited), do: 1_000_000
  defp add_seats(listed, club), do: listed + club

  @doc false
  def take(entry, available) do
    needed = Entry.needed(entry)

    cond do
      available >= needed -> needed
      entry.accept_fewer -> available
      true -> 0
    end
  end

  defp pass_over(entry, pool) do
    update_in(pool.passed_over, fn passed ->
      Map.update(passed, entry.ticket_tier_id, [entry], &[entry | &1])
    end)
  end

  defp offer(entry, tier, quantity, listings, pool) do
    # A lapsed member is skipped, not removed: they may renew in time.
    if Accounts.has_active_membership?(entry.user) do
      used = Enum.take(listings, quantity)
      club_used = quantity - length(used)

      Offers.create!(
        entry,
        quantity,
        used,
        tier.price || Money.new(0, :USD),
        pool.expires_at
      )

      pool.passed_over
      |> Map.get(tier.id, [])
      |> Enum.each(&tell_passed_over/1)

      %{
        pool
        | listings: Map.update(pool.listings, tier.id, [], &(&1 -- used)),
          free: use_seats(pool.free, tier.id, club_used),
          passed_over: Map.delete(pool.passed_over, tier.id),
          offered: pool.offered + 1
      }
    else
      pool
    end
  end

  defp use_seats(free, tier_id, count) do
    %{
      tiers: Map.update!(free.tiers, tier_id, &subtract(&1, count)),
      event: subtract(free.event, count)
    }
  end

  defp subtract(:unlimited, _count), do: :unlimited
  defp subtract(seats, count), do: seats - count

  # Sent once, the first time someone behind them gets a ticket instead.
  defp tell_passed_over(%Entry{passed_over_at: nil} = entry) do
    entry
    |> Ecto.Changeset.change(passed_over_at: DateTime.utc_now())
    |> Repo.update!()

    Notifier.passed_over(entry)
  end

  defp tell_passed_over(_entry), do: :ok

  # --- Closing ---

  # A checkout under way is left alone so it can finish; the run after it ends
  # closes what is left.
  defp close(event, why) do
    offers =
      from(o in Offer,
        where: o.event_id == ^event.id and o.status == "open",
        where: is_nil(o.checkout_order_id)
      )
      |> Repo.all()

    Enum.each(offers, &Offers.finish!(&1, "closed"))

    paying =
      from(o in Offer,
        where: o.event_id == ^event.id and o.status == "open",
        select: o.entry_id
      )

    {entries, _} =
      from(e in Entry,
        where: e.event_id == ^event.id and e.status == "waiting",
        where: e.id not in subquery(paying)
      )
      |> Repo.update_all(set: [status: "closed", updated_at: now()])

    listings =
      from(l in Listing,
        left_join: s in Ysc.Waitlist.OfferSeat,
        on: s.listing_id == l.id and s.active,
        where: l.event_id == ^event.id and l.status == "listed",
        where: is_nil(s.id)
      )
      |> Repo.all()

    status = if why == :started, do: "unsold", else: "withdrawn"

    Enum.each(listings, fn listing ->
      listing
      |> Ecto.Changeset.change(status: status, ended_at: now())
      |> Repo.update!()
    end)

    if why == :started, do: Notifier.tickets_not_sold(event, listings)

    length(offers) + entries + length(listings) > 0
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc false
  def ci_query_explain_query do
    line_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
