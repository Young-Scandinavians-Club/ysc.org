defmodule Ysc.Waitlist do
  @moduledoc """
  Waitlists for sold-out events.

  An admin turns a waitlist on per event. Each ticket tier has its own line,
  which opens when that tier sells out and stays open until the event starts.
  Members join the line; people who can't go offer their tickets to it. When a
  ticket is available, `Ysc.Waitlist.Allocator` offers it to the first member
  whose request fits, and if they pay, the original buyer is refunded.

  This module is what members do for themselves. The rest lives in:

    * `Ysc.Waitlist.Allocator` - who gets which ticket, and when
    * `Ysc.Waitlist.OfferWindow` - how long an offer lasts
    * `Ysc.Waitlist.Listings` - offering a ticket and taking it back
    * `Ysc.Waitlist.Checkout` - buying offered tickets and swapping them
    * `Ysc.Waitlist.Refunds` - paying back the original buyer
    * `Ysc.Waitlist.Discounts` - discounts returned to the original buyer
    * `Ysc.Waitlist.Holds` - seats kept back from public sale
    * `Ysc.Waitlist.Admin` - the admin view
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer

  @event_fields [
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
    :waitlist_enabled
  ]

  @doc "The event for a waitlist page, by id or reference. Nil when missing."
  def get_event(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} -> Repo.one(event_query(id))
      :error -> nil
    end
  end

  defp event_query(id) do
    from(e in Event, where: e.id == ^id, select: struct(e, ^@event_fields))
  end

  @doc "True while members can use the event's waitlist."
  def open_for_event?(%Event{} = event) do
    event.waitlist_enabled and event.state == :published and
      not EventDateTime.in_past?(event)
  end

  @doc "Tiers whose waitlist has opened, cheapest first."
  def list_open_tiers(event_id), do: event_id |> open_tiers_query() |> Repo.all()

  defp open_tiers_query(event_id) do
    from(tt in TicketTier,
      where: tt.event_id == ^event_id and not is_nil(tt.waitlist_opened_at),
      where: tt.type != :donation,
      order_by: [asc: fragment("(?).amount", tt.price), asc: tt.id]
    )
  end

  @doc "The member's places in line for an event, by tier id."
  def entries_by_tier(user_id, event_id) do
    from(e in Entry,
      where:
        e.user_id == ^user_id and e.event_id == ^event_id and
          e.status == "waiting"
    )
    |> Repo.all()
    |> Map.new(&{&1.ticket_tier_id, &1})
  end

  @doc "How many members are ahead of this one for the same tier, plus one."
  def position(%Entry{} = entry) do
    1 + (entry |> ahead_query() |> Repo.aggregate(:count, :id))
  end

  defp ahead_query(entry) do
    from(e in Entry,
      where: e.ticket_tier_id == ^entry.ticket_tier_id and e.status == "waiting",
      where:
        e.joined_at < ^entry.joined_at or
          (e.joined_at == ^entry.joined_at and e.id < ^entry.id)
    )
  end

  @doc """
  Puts the member in line for a tier.

  `attrs` holds `quantity` and `accept_fewer`. Returns `{:ok, entry}`,
  `{:error, changeset}` or `{:error, reason}`, where the reasons are those of
  `Ysc.Tickets.validate_waitlist_request/4` plus `:waitlist_closed` and
  `:not_open`.
  """
  def join(%User{} = user, tier_id, attrs) do
    with {:ok, tier} <- open_tier(tier_id),
         changeset =
           Entry.choices_changeset(
             %Entry{
               event_id: tier.event_id,
               ticket_tier_id: tier.id,
               user_id: user.id,
               joined_at: DateTime.utc_now()
             },
             attrs
           ),
         {:ok, choices} <- Ecto.Changeset.apply_action(changeset, :insert),
         :ok <-
           Tickets.validate_waitlist_request(
             user,
             tier.event_id,
             tier,
             choices.quantity
           ),
         {:ok, entry} <- insert_and_notify(changeset) do
      Allocator.run(tier.event_id)
      {:ok, entry}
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
         {:ok, tier} <- open_tier(entry.ticket_tier_id),
         changeset = Entry.choices_changeset(entry, attrs),
         {:ok, choices} <- Ecto.Changeset.apply_action(changeset, :update),
         :ok <-
           Tickets.validate_waitlist_request(
             user,
             tier.event_id,
             tier,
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

  defp open_tier(tier_id) do
    with %TicketTier{} = tier <- Repo.get(TicketTier, tier_id),
         %Event{} = event <- get_event(tier.event_id),
         true <- open_for_event?(event) do
      if tier.waitlist_opened_at,
        do: {:ok, tier},
        else: {:error, :not_open}
    else
      _ -> {:error, :waitlist_closed}
    end
  end

  @doc """
  Tells the waitlist the club has put seats back: a refunded ticket, or more
  capacity. They are offered to the waitlist before going on public sale.
  """
  def seats_freed(event_id) do
    {count, _} =
      from(tt in TicketTier,
        where: tt.event_id == ^event_id and not is_nil(tt.waitlist_opened_at)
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
        left_join: tt in TicketTier,
        on: tt.event_id == e.id and not is_nil(tt.waitlist_opened_at),
        where: e.id == ^event_id,
        where: e.waitlist_enabled or not is_nil(tt.id)
      )

    if Repo.exists?(active), do: Allocator.enqueue(event_id)
    :ok
  end

  @doc false
  def ci_query_explain_query do
    open_tiers_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
