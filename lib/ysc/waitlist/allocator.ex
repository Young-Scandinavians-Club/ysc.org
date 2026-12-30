defmodule Ysc.Waitlist.Allocator do
  @moduledoc """
  Moves an event's waitlist along.

  `run/2` does everything that can be due, in one transaction holding the event
  row lock, so two runs can't hand out the same ticket:

    1. ends offers that ran out;
    2. closes the waitlist one hour before the event, or if it is cancelled;
    3. opens the waitlist once the event has sold out;
    4. offers available tickets to members in the order they joined.

  A member who accepts fewer is offered as many as there are, up to what they
  still need. A member who wants all their tickets together is only offered them
  when enough are available at once, and is otherwise passed over.

  It is safe to run at any time. Anything that may change the outcome calls
  `run/2` or `enqueue/2`, and `Ysc.Waitlist.Worker` also sweeps every few
  minutes.
  """

  import Ecto.Query

  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.OfferWindow
  alias Ysc.Waitlist.Refusals
  alias Ysc.Waitlist.Seats
  alias Ysc.Waitlist.Worker

  @doc """
  Locks the event row and returns the event, or nil. Take this lock before
  changing any waitlist row, and before locking tickets or orders.
  """
  def lock_event(event_id) do
    from(e in Event, where: e.id == ^event_id, lock: "FOR UPDATE")
    |> Seats.select_event()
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
      OfferWindow.closed?(event, now) -> close(event, :ended)
      true -> advance(event, now)
    end
  end

  defp advance(event, now) do
    expired = expire_offers(event.id, now)
    opened_at = event.waitlist_opened_at

    if event.waitlist_enabled and event.state == :published do
      event = open_if_sold_out(event)
      opened = if event.waitlist_opened_at == opened_at, do: 0, else: 1

      case OfferWindow.at(EventDateTime.starts_at(event), now) do
        {:send, expires_at} ->
          offered = allocate(event, expires_at)

          if offered > 0,
            do: enqueue(event.id, at: DateTime.add(expires_at, 1, :second))

          expired + opened + offered > 0

        # The next sweep after the pause sends them.
        {:wait, _until} ->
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

  # Sets when the waitlist opened. It then stays open, even if seats are freed.
  defp open_if_sold_out(%Event{waitlist_opened_at: nil} = event) do
    tiers = Seats.list_tiers(event.id)

    if Seats.sold_out?(event, tiers) do
      Seats.fix_ended_tiers(event.id, tiers)
      opened_at = now()

      from(e in Event, where: e.id == ^event.id)
      |> Repo.update_all(set: [waitlist_opened_at: opened_at])

      %{event | waitlist_opened_at: opened_at}
    else
      event
    end
  end

  defp open_if_sold_out(event), do: event

  # --- Handing out tickets ---

  defp allocate(%Event{waitlist_opened_at: nil}, _expires_at), do: 0

  defp allocate(event, expires_at) do
    entries = event.id |> line_query() |> Repo.all()

    if entries == [] do
      0
    else
      tiers = Seats.list_tiers(event.id)
      listings = available_listings(event.id)
      free = Seats.count(event, tiers).free

      # No seats means nobody is offered or passed over, so skip the
      # remaining/membership pass. Joining a sold-out event used to do no
      # per-waiter lookups for that reason.
      limits =
        if listings == [] and free == 0 do
          %{}
        else
          Waitlist.allocation_limits(Enum.map(entries, & &1.user), event, tiers)
        end

      pool = %{
        event: event,
        listings: listings,
        free: free,
        refusals: Refusals.load(event.id),
        passed_over: [],
        offered: 0,
        expires_at: expires_at,
        limits: limits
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
  end

  defp serve(entry, pool) do
    listings = Enum.filter(pool.listings, &can_take?(entry, &1, pool.refusals))
    club = club_seats(entry, pool)
    available = add_seats(length(listings), club)

    case take(entry, available) do
      0 when available > 0 -> pass_over(entry, pool)
      0 -> pool
      quantity -> offer_what_they_can_buy(entry, listings, quantity, pool)
    end
  end

  # Someone whose request didn't fit is told that others went ahead of them.
  # Someone who can't buy anything anyway has nothing to act on, so they are
  # left alone.
  defp pass_over(entry, pool) do
    if entry_limit(entry, pool).max > 0,
      do: %{pool | passed_over: [entry | pool.passed_over]},
      else: pool
  end

  # Limits can change after someone joins, or they can buy tickets some other
  # way, so check what they can buy now. Someone who can't buy anything is
  # skipped without a word and keeps their place; one who can buy fewer than
  # they asked for gets that many if they accept fewer.
  defp offer_what_they_can_buy(entry, listings, quantity, pool) do
    case entry_limit(entry, pool).max do
      0 ->
        pool

      max when max >= quantity ->
        offer(entry, Enum.take(listings, quantity), quantity, pool)

      max ->
        if entry.accept_fewer,
          do: offer(entry, Enum.take(listings, max), max, pool),
          else: pool
    end
  end

  defp entry_limit(entry, pool) do
    Map.get(pool.limits, entry.user_id, %{max: 0, member?: false})
  end

  # Nobody is offered their own ticket, or one they have said no to.
  defp can_take?(entry, listing, refusals) do
    listing.user_id != entry.user_id and
      not Refusals.listing?(refusals, entry.id, listing.id)
  end

  defp club_seats(entry, pool) do
    if Refusals.club_seats?(pool.refusals, entry.id, pool.event),
      do: 0,
      else: pool.free
  end

  # The limits were lifted after the event sold out: there is a seat for all.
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

  defp offer(entry, listings, quantity, pool) do
    # A lapsed member is skipped, not removed: they may renew in time.
    if entry_limit(entry, pool).member? do
      Offers.create!(entry, quantity, listings, pool.expires_at)
      Enum.each(pool.passed_over, &tell_passed_over/1)

      %{
        pool
        | listings: pool.listings -- listings,
          free: use_seats(pool.free, quantity - length(listings)),
          passed_over: [],
          offered: pool.offered + 1
      }
    else
      pool
    end
  end

  defp use_seats(:unlimited, _count), do: :unlimited
  defp use_seats(seats, count), do: seats - count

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

    status = if why == :ended, do: "unsold", else: "withdrawn"

    Enum.each(listings, fn listing ->
      listing
      |> Ecto.Changeset.change(status: status, ended_at: now())
      |> Repo.update!()
    end)

    if why == :ended, do: Notifier.tickets_not_sold(event, listings)

    length(offers) + entries + length(listings) > 0
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc false
  def ci_query_explain_query do
    line_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
