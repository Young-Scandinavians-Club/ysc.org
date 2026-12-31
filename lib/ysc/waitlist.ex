defmodule Ysc.Waitlist do
  @moduledoc """
  Waitlists for sold-out events.

  An admin turns the waitlist on per event. The event has one line, which opens
  when the event sells out and closes one hour before it starts. Members join
  the line; people who can't go offer their tickets to it. When a ticket is
  available, `Ysc.Waitlist.Allocator` offers it to the first member whose
  request fits, and if they pay, the original buyer is refunded.

  A ticket on the waitlist is just a seat. Ticket types only differ in price, so
  the new buyer picks whichever type applies to them.

  This module is what members do for themselves. The rest lives in:

    * `Ysc.Waitlist.Allocator` - who gets which ticket, and when
    * `Ysc.Waitlist.OfferWindow` - how long an offer lasts
    * `Ysc.Waitlist.Listings` - offering a ticket and taking it back
    * `Ysc.Waitlist.Checkout` - buying offered tickets and swapping them
    * `Ysc.Waitlist.Refunds` - paying back the original buyer
    * `Ysc.Waitlist.Discounts` - discounts returned to the original buyer
    * `Ysc.Waitlist.Seats` - how many seats the event has left
    * `Ysc.Waitlist.Holds` - seats kept back from public sale
    * `Ysc.Waitlist.Admin` - the admin view
  """

  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.MemberOnlyTickets
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listings
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferWindow
  alias Ysc.Waitlist.Seats

  @doc "The event for a waitlist page, by id or reference. Nil when missing."
  def get_event(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} -> Repo.one(event_query(id))
      :error -> nil
    end
  end

  defp event_query(id),
    do: Seats.select_event(from(e in Event, where: e.id == ^id))

  @doc """
  True while members can use the event's waitlist: it is on and hasn't closed.
  It may not have opened yet, see `opened?/1`.
  """
  def open_for_event?(%Event{} = event) do
    event.waitlist_enabled and event.state == :published and
      not OfferWindow.closed?(event)
  end

  @doc "True once the event has sold out and members can join the line."
  def opened?(%Event{} = event),
    do: open_for_event?(event) and not is_nil(event.waitlist_opened_at)

  @doc """
  The member's tickets for each of the events whose waitlist is open, as
  `%{event_id => rows}` from `Listings.list_for_owners/2`.

  Empty for someone without a membership, who can't sell tickets there. Pass
  the rows, or some of them, to `sale_summary/1`. Does not split Stripe fees
  (the selling page still uses `Listings.list_for_owner/3` for that).
  """
  def list_sellable_rows(_user, []), do: %{}

  def list_sellable_rows(%User{} = user, event_ids) do
    events =
      event_ids
      |> opened_events_query()
      |> Repo.all()
      |> Enum.filter(&opened?/1)

    if events != [] and Accounts.has_active_membership?(user) do
      Listings.list_for_owners(user, events)
    else
      %{}
    end
  end

  defp opened_events_query(event_ids) do
    Seats.select_event(
      from(e in Event,
        where: e.id in ^event_ids,
        where: e.waitlist_enabled and not is_nil(e.waitlist_opened_at)
      )
    )
  end

  @doc """
  What the member can do with these tickets, or nil when none can be sold:

      %{status: status, for_sale: count, total: count}

  `status` is `:can_sell` (none is for sale yet), `:for_sale` (some are, and
  something can still be changed) or `:being_bought` (every one for sale is
  being paid for, so nothing can be taken back).
  """
  def sale_summary(rows) do
    counts = Enum.frequencies_by(rows, & &1.state)
    offerable = Map.get(counts, :offerable, 0)
    listed = Map.get(counts, :listed, 0)
    in_checkout = Map.get(counts, :in_checkout, 0)

    status =
      cond do
        listed + in_checkout == 0 and offerable == 0 -> nil
        listed + in_checkout == 0 -> :can_sell
        listed + offerable == 0 -> :being_bought
        true -> :for_sale
      end

    status &&
      %{status: status, for_sale: listed + in_checkout, total: length(rows)}
  end

  @doc "The member's place in line for an event, or nil."
  def get_entry(user_id, event_id) do
    Repo.get_by(Entry, user_id: user_id, event_id: event_id, status: "waiting")
  end

  @doc """
  Ticket types this member can choose for a ticket from the waitlist, most
  expensive first.

  Limits per type don't apply here, only what one person may buy. Types whose
  sales have ended, such as early-bird tickets, are left out — the same
  `tier_on_sale?/1` gate as public checkout (Finding 66 / 112).
  """
  def list_types(%User{} = user, %Event{} = event) do
    {types, _max} = types_and_max_quantity(user, event)
    types
  end

  @doc """
  Ticket types this member can choose, and how many tickets they may still buy
  across those types, up to what fits in one checkout.

  One pass: the waitlist page needs both, and computing them separately used
  to re-run the owned-ticket queries.
  """
  def types_and_max_quantity(%User{} = user, %Event{} = event) do
    # The page's user can carry subscriptions loaded when the session began.
    # Forget them, so the membership is looked up again, and forget the cached
    # plan, which lives for a few minutes. A stale "no plan" makes every member
    # ticket look unbuyable, and an empty list leaves the member with an offer
    # they can't use.
    user = Ecto.reset_fields(user, [:subscriptions])
    Ysc.Accounts.MembershipCache.invalidate_user(user)

    {rows, allowance} = remaining_types(user, event)
    types = Enum.map(rows, &elem(&1, 0))
    {types, max_quantity_of(rows, allowance)}
  end

  # Types sold to members only share one allowance, so what is left is counted
  # once for all of them, not once per type.
  defp max_quantity_of(rows, allowance) do
    {member_only, others} =
      Enum.split_with(rows, fn {tier, _remaining} ->
        MemberOnlyTickets.member_only?(tier)
      end)

    member_only_total =
      member_only |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> cap_at(allowance)

    others_total = others |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    min(
      others_total + member_only_total,
      Tickets.max_checkout_quantity_per_tier()
    )
  end

  defp cap_at(total, :unlimited), do: total
  defp cap_at(total, allowance), do: min(total, allowance)

  defp remaining_types(user, event) do
    event.id
    |> Seats.list_tiers()
    |> Enum.filter(&TicketTierHelpers.tier_on_sale?/1)
    |> then(&Tickets.waitlist_remaining_with_allowance(user, event.id, &1))
    |> then(fn {rows, allowance} ->
      {Enum.filter(rows, fn {_tier, remaining} -> remaining > 0 end), allowance}
    end)
  end

  @doc """
  The most tickets this member may still buy for the event, whatever the types,
  up to what fits in one checkout.
  """
  def max_quantity(%User{} = user, %Event{} = event) do
    {_types, max} = types_and_max_quantity(user, event)
    max
  end

  @doc """
  How many tickets each of these members may still buy, and whether they
  currently have an active membership.

  One pass for the allocator: tiers are already loaded, owned tickets and
  member-only counts are grouped by user, membership is batched. Do not call
  `max_quantity/2` per waiter — that invalidates the membership cache and
  re-lists tiers each time.

  Returns `%{user_id => %{max: integer, member?: boolean}}`.
  """
  def allocation_limits(users, %Event{} = event, tiers) when is_list(users) do
    remaining =
      Tickets.waitlist_remaining_for_users(
        users,
        event.id,
        Enum.filter(tiers, &TicketTierHelpers.tier_on_sale?/1)
      )

    Map.new(users, fn user ->
      %{rows: rows, allowance: allowance, member?: member?} =
        Map.fetch!(remaining, user.id)

      buyable_rows = Enum.filter(rows, fn {_tier, rem} -> rem > 0 end)

      {user.id,
       %{max: max_quantity_of(buyable_rows, allowance), member?: member?}}
    end)
  end

  @doc "How many members are ahead of this one, plus one."
  def position(%Entry{} = entry) do
    1 + (entry |> ahead_query() |> Repo.aggregate(:count, :id))
  end

  defp ahead_query(entry) do
    from(e in Entry,
      where: e.event_id == ^entry.event_id and e.status == "waiting",
      where:
        e.joined_at < ^entry.joined_at or
          (e.joined_at == ^entry.joined_at and e.id < ^entry.id)
    )
  end

  @doc """
  Puts the member in line for an event.

  `attrs` holds `quantity` and `accept_fewer`. Returns `{:ok, entry}`,
  `{:error, changeset}` or `{:error, reason}`, where the reason is
  `:waitlist_closed`, `:not_open`, `:membership_required` or
  `:purchase_limit_exceeded`.
  """
  def join(%User{} = user, event_id, attrs) do
    changeset =
      Entry.choices_changeset(
        %Entry{
          event_id: event_id,
          user_id: user.id,
          joined_at: DateTime.utc_now()
        },
        attrs
      )

    with {:ok, event} <- opened_event(event_id),
         {:ok, choices} <- Ecto.Changeset.apply_action(changeset, :insert),
         :ok <- check_can_buy(user, event, choices.quantity),
         {:ok, entry} <- insert_and_notify(changeset) do
      Allocator.run(event_id)
      {:ok, entry}
    end
  end

  defp check_can_buy(user, event, quantity) do
    cond do
      not Accounts.has_active_membership?(user) ->
        {:error, :membership_required}

      quantity > max_quantity(user, event) ->
        {:error, :purchase_limit_exceeded}

      true ->
        :ok
    end
  end

  defp insert_and_notify(changeset) do
    Repo.transaction(fn ->
      case Repo.insert(changeset) do
        {:ok, entry} ->
          Notifier.joined(entry, position(entry))
          entry

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Changes how many tickets a waiting member wants, or whether fewer is fine.
  Asking for more tickets moves them to the end of the line.
  """
  def update_entry(%User{} = user, entry_id, attrs) do
    with {:ok, entry} <- own_entry(user, entry_id),
         {:ok, event} <- opened_event(entry.event_id),
         changeset = Entry.choices_changeset(entry, attrs),
         {:ok, choices} <- Ecto.Changeset.apply_action(changeset, :update),
         :ok <-
           check_can_buy(
             user,
             event,
             choices.quantity - entry.quantity_bought
           ),
         {:ok, updated} <- update_locked(entry, changeset, choices) do
      Allocator.run(entry.event_id)
      {:ok, updated}
    end
  end

  defp update_locked(entry, changeset, choices) do
    changeset =
      if choices.quantity > entry.quantity,
        do: Ecto.Changeset.change(changeset, joined_at: DateTime.utc_now()),
        else: changeset

    locked_unless_offered(entry, fn -> Repo.update!(changeset) end)
  end

  @doc "Takes the member out of line. Refused while they have an open offer."
  def leave(%User{} = user, entry_id) do
    with {:ok, entry} <- own_entry(user, entry_id),
         {:ok, _entry} <-
           locked_unless_offered(entry, fn ->
             entry |> Entry.status_changeset("left") |> Repo.update!()
           end) do
      Allocator.run(entry.event_id)
      :ok
    end
  end

  # An offer was made for what they asked for at the time, so they answer it
  # before changing anything.
  defp locked_unless_offered(entry, fun) do
    Repo.transaction(fn ->
      Allocator.lock_event(entry.event_id)

      open_offer =
        from(o in Offer, where: o.entry_id == ^entry.id and o.status == "open")

      still_waiting =
        from(e in Entry, where: e.id == ^entry.id and e.status == "waiting")

      cond do
        not Repo.exists?(still_waiting) -> Repo.rollback(:not_waiting)
        Repo.exists?(open_offer) -> Repo.rollback(:has_offer)
        true -> fun.()
      end
    end)
  end

  defp own_entry(user, entry_id) do
    case Repo.get(Entry, entry_id) do
      %Entry{user_id: user_id, status: "waiting"} = entry
      when user_id == user.id ->
        {:ok, entry}

      _ ->
        {:error, :not_waiting}
    end
  end

  defp opened_event(event_id) do
    event = get_event(event_id)

    cond do
      is_nil(event) or not open_for_event?(event) -> {:error, :waitlist_closed}
      is_nil(event.waitlist_opened_at) -> {:error, :not_open}
      true -> {:ok, event}
    end
  end

  @doc """
  Tells the waitlist the club has put seats back: a refunded ticket, or more
  capacity. They are offered to the waitlist before going on public sale.
  """
  def seats_freed(event_id) do
    {count, _} =
      from(e in Event,
        where: e.id == ^event_id and not is_nil(e.waitlist_opened_at)
      )
      |> Repo.update_all(set: [waitlist_seats_freed_at: DateTime.utc_now()])

    if count > 0, do: Allocator.enqueue(event_id)
    :ok
  end

  @doc """
  Queues a run for an event whose sales, settings or dates changed. Does
  nothing for events that never had a waitlist.
  """
  def event_changed(event_id) do
    active =
      from(e in Event,
        where: e.id == ^event_id,
        where: e.waitlist_enabled or not is_nil(e.waitlist_opened_at)
      )

    if Repo.exists?(active), do: Allocator.enqueue(event_id)
    :ok
  end

  @doc false
  def ci_query_explain_query do
    event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_opened_events_query do
    opened_events_query([
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    ])
  end
end
