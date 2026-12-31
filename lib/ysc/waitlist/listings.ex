defmodule Ysc.Waitlist.Listings do
  @moduledoc """
  Offering tickets to the waitlist and taking them back.

  A listed ticket is still the owner's and still works at the door. It can be
  taken back until a buyer starts checkout.
  """

  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Events.TicketTier
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Ledgers
  alias Ysc.Repo
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferSeat
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.OfferWindow

  @zero Money.new(0, :USD)

  @doc """
  The member's tickets for an event, each with what can be done with it:

      %{ticket: ticket, listing: listing | nil, state: state,
        refund_amount: money | nil, fee_withheld: money | nil}

  `state` is `:offerable`, `:listed`, `:in_checkout`, `:not_open` (the event
  has not sold out yet) or `{:unavailable, reason}`.

  Pass `ticket_order_id:` to limit the rows to one order (the confirmation
  page only offers tickets from that purchase).
  """
  def list_for_owner(%User{} = user, %Event{} = event, opts \\ []) do
    tickets =
      user.id |> owner_tickets_query(event.id, opts) |> Repo.all()

    owner_rows(user, tickets, %{event.id => event}, refunds?: true)
  end

  @doc """
  `list_for_owner/3` for many events at once, grouped `%{event_id => rows}`.

  One tickets query, one listings query, and one in-checkout query. Skips
  Stripe fee lookups: dashboard and My Tickets only need `Waitlist.sale_summary/1`.
  The selling page still uses `list_for_owner/3`, which splits the fee.
  """
  def list_for_owners(_user, []), do: %{}

  def list_for_owners(%User{} = user, events) when is_list(events) do
    events_by_id = Map.new(events, &{&1.id, &1})
    event_ids = Map.keys(events_by_id)

    tickets =
      user.id |> owner_tickets_across_events_query(event_ids) |> Repo.all()

    user
    |> owner_rows(tickets, events_by_id, refunds?: false)
    |> Enum.group_by(& &1.ticket.event_id)
  end

  defp owner_rows(user, tickets, events_by_id, opts) do
    listings = live_listings(Enum.map(tickets, & &1.id))
    in_checkout = in_checkout_listing_ids(Map.values(listings))

    fees =
      if Keyword.get(opts, :refunds?, true),
        do: fees_by_payment(tickets),
        else: %{}

    Enum.map(tickets, fn ticket ->
      event = Map.fetch!(events_by_id, ticket.event_id)
      listing = Map.get(listings, ticket.id)

      state =
        cond do
          listing && MapSet.member?(in_checkout, listing.id) -> :in_checkout
          listing -> :listed
          true -> owner_state(event, ticket, user)
        end

      {refund_amount, fee_withheld} =
        cond do
          match?({:unavailable, _}, state) -> {nil, nil}
          not Keyword.get(opts, :refunds?, true) -> {nil, nil}
          true -> refund_breakdown(ticket, fees)
        end

      %{
        ticket: ticket,
        listing: listing,
        state: state,
        refund_amount: refund_amount,
        fee_withheld: fee_withheld
      }
    end)
  end

  @owner_ticket_fields [
    :id,
    :reference_id,
    :status,
    :event_id,
    :ticket_order_id,
    :ticket_tier_id,
    :user_id,
    :checked_in,
    :price_paid
  ]
  @owner_tier_fields [:id, :name, :type, :price]
  @owner_order_fields [
    :id,
    :user_id,
    :payment_id,
    :payment_channel,
    :total_amount
  ]
  @owner_registration_fields [:id, :ticket_id, :first_name]

  defp owner_tickets_query(user_id, event_id, opts \\ []) do
    from(t in owner_tickets_base_query(user_id, opts),
      where: t.event_id == ^event_id
    )
  end

  # Dashboard / My Tickets load every opened waitlist event in one IN, not
  # once per event.
  defp owner_tickets_across_events_query(user_id, event_ids) do
    from(t in owner_tickets_base_query(user_id, []),
      where: t.event_id in ^event_ids
    )
  end

  defp owner_tickets_base_query(user_id, opts) do
    query =
      from(t in Ticket,
        join: o in assoc(t, :ticket_order),
        join: tt in assoc(t, :ticket_tier),
        where: t.status == :confirmed,
        where: o.user_id == ^user_id and tt.type != :donation,
        order_by: [asc: t.inserted_at, asc: t.id],
        select: struct(t, ^@owner_ticket_fields),
        preload: [
          registration: ^owner_registration_query(),
          ticket_tier: ^owner_tier_query(),
          ticket_order: ^owner_order_query()
        ]
      )

    case Keyword.get(opts, :ticket_order_id) do
      nil ->
        query

      ticket_order_id ->
        from(t in query, where: t.ticket_order_id == ^ticket_order_id)
    end
  end

  defp owner_registration_query,
    do:
      from(td in TicketDetail, select: struct(td, ^@owner_registration_fields))

  defp owner_tier_query,
    do: from(tt in TicketTier, select: struct(tt, ^@owner_tier_fields))

  defp owner_order_query,
    do: from(o in TicketOrder, select: struct(o, ^@owner_order_fields))

  defp live_listings([]), do: %{}

  defp live_listings(ticket_ids) do
    from(l in Listing,
      where: l.ticket_id in ^ticket_ids and l.status == "listed"
    )
    |> Repo.all()
    |> Map.new(&{&1.ticket_id, &1})
  end

  defp in_checkout_listing_ids([]), do: MapSet.new()

  defp in_checkout_listing_ids(listings) do
    listings
    |> Enum.map(& &1.id)
    |> in_checkout_query()
    |> Repo.all()
    |> MapSet.new()
  end

  defp in_checkout_query(listing_ids) do
    from(s in OfferSeat,
      join: o in Offer,
      on: o.id == s.offer_id,
      where: s.listing_id in ^listing_ids and s.active,
      where: o.status == "open" and not is_nil(o.checkout_order_id),
      select: s.listing_id
    )
  end

  # The rules for whether this member can offer this ticket.
  defp owner_state(event, ticket, user) do
    order = ticket.ticket_order

    cond do
      not event.waitlist_enabled ->
        {:unavailable, :waitlist_off}

      event.state != :published ->
        {:unavailable, :event_unavailable}

      OfferWindow.closed?(event) ->
        {:unavailable, :waitlist_closed}

      ticket.checked_in ->
        {:unavailable, :checked_in}

      ticket.user_id != user.id or order.user_id != user.id ->
        {:unavailable, :not_the_buyer}

      not is_nil(order.payment_channel) ->
        {:unavailable, :paid_in_person}

      is_nil(order.payment_id) or
          TicketTierHelpers.free_tier?(ticket.ticket_tier) ->
        {:unavailable, :nothing_paid}

      is_nil(ticket.price_paid) ->
        {:unavailable, :price_unknown}

      not Money.positive?(ticket.price_paid) ->
        {:unavailable, :nothing_paid}

      is_nil(event.waitlist_opened_at) ->
        :not_open

      true ->
        :offerable
    end
  end

  @doc """
  Members who paid for a ticket they could offer, for the reminder email.
  Empty when the event has no waitlist.
  """
  def paying_member_ids(%Event{waitlist_enabled: false}), do: MapSet.new()

  def paying_member_ids(%Event{id: event_id}) do
    event_id |> paying_member_ids_query() |> Repo.all() |> MapSet.new()
  end

  defp paying_member_ids_query(event_id) do
    from(t in Ticket,
      join: o in assoc(t, :ticket_order),
      join: tt in assoc(t, :ticket_tier),
      where: t.event_id == ^event_id and t.status == :confirmed,
      where: tt.type != :donation and not is_nil(o.payment_id),
      where: not is_nil(o.user_id) and t.user_id == o.user_id,
      where: fragment("(?).amount > 0", t.price_paid),
      distinct: true,
      select: o.user_id
    )
  end

  @doc """
  Offers the member's tickets to the waitlist.

  Returns `{:ok, listings}`, or `{:error, reason}` when any of the tickets
  can't be offered; then none are.
  """
  def offer_tickets(%User{} = user, event_id, ticket_ids) do
    ticket_ids = Enum.uniq(ticket_ids)

    result =
      Repo.transaction(fn ->
        event = Allocator.lock_event(event_id)

        cond do
          is_nil(event) ->
            Repo.rollback(:event_unavailable)

          ticket_ids == [] ->
            Repo.rollback(:no_tickets)

          not Accounts.has_active_membership?(user) ->
            Repo.rollback(:membership_required)

          true ->
            :ok
        end

        rows =
          user
          |> list_for_owner(event)
          |> Enum.filter(&(&1.ticket.id in ticket_ids))

        if length(rows) != length(ticket_ids), do: Repo.rollback(:not_found)

        Enum.map(rows, fn
          %{state: :offerable} = row -> insert_listing!(row, user)
          %{state: {:unavailable, reason}} -> Repo.rollback(reason)
          %{state: :not_open} -> Repo.rollback(:not_open)
          %{state: _listed} -> Repo.rollback(:already_listed)
        end)
      end)

    with {:ok, _listings} <- result do
      Allocator.run(event_id)
      result
    end
  end

  defp insert_listing!(%{ticket: ticket} = row, user) do
    Repo.insert!(%Listing{
      ticket_id: ticket.id,
      event_id: ticket.event_id,
      user_id: user.id,
      refund_amount: row.refund_amount,
      fee_withheld: row.fee_withheld,
      listed_at: DateTime.utc_now()
    })
  end

  @doc """
  Takes a ticket back off the waitlist. Refused while a buyer is paying for it.

  A member who had it on offer is told, and keeps their place in line.
  """
  def withdraw(%User{} = user, listing_id) do
    case Repo.get(Listing, listing_id) do
      %Listing{user_id: user_id} = listing when user_id == user.id ->
        withdraw_listing(listing)

      _ ->
        {:error, :not_found}
    end
  end

  @doc "Same as `withdraw/2`, for an admin acting on any listing."
  def withdraw_as_admin(listing_id) do
    case Repo.get(Listing, listing_id) do
      nil -> {:error, :not_found}
      listing -> withdraw_listing(listing)
    end
  end

  defp withdraw_listing(listing) do
    result =
      Repo.transaction(fn ->
        Allocator.lock_event(listing.event_id)
        listing = Repo.get!(Listing, listing.id)

        cond do
          listing.status != "listed" -> Repo.rollback(:already_ended)
          in_checkout?(listing) -> Repo.rollback(:in_checkout)
          true -> end_listing!(listing, "withdrawn")
        end
      end)

    with {:ok, _listing} <- result do
      Allocator.run(listing.event_id)
      result
    end
  end

  defp in_checkout?(listing),
    do: [listing] |> in_checkout_listing_ids() |> MapSet.size() > 0

  @doc """
  Ends a listing and any offer it was part of. Runs inside a transaction that
  holds the event lock.
  """
  def end_listing!(%Listing{} = listing, status) do
    from(s in OfferSeat,
      join: o in assoc(s, :offer),
      where: s.listing_id == ^listing.id and s.active and o.status == "open",
      select: o
    )
    |> Repo.all()
    |> Enum.each(&Offers.finish!(&1, "cancelled"))

    listing
    |> Ecto.Changeset.change(
      status: status,
      ended_at: DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update!()
  end

  @doc """
  Withdraws tickets that were cancelled, refunded or checked in some other way.
  """
  def withdraw_for_tickets([]), do: :ok

  def withdraw_for_tickets(ticket_ids) do
    from(l in Listing,
      where: l.ticket_id in ^ticket_ids and l.status == "listed"
    )
    |> Repo.all()
    |> Enum.group_by(& &1.event_id)
    |> Enum.each(fn {event_id, listings} ->
      {:ok, _} =
        Repo.transaction(fn ->
          Allocator.lock_event(event_id)

          # Re-read under the lock: one may have just been sold.
          Enum.each(listings, fn listing ->
            listing = Repo.get!(Listing, listing.id)

            if listing.status == "listed",
              do: end_listing!(listing, "withdrawn")
          end)
        end)

      Allocator.enqueue(event_id)
    end)
  end

  @doc """
  True while a buyer is paying for any of these tickets, which is when the door
  must not check them in. Call it after locking the ticket rows.
  """
  def any_in_checkout?([]), do: false

  def any_in_checkout?(ticket_ids) do
    from(l in Listing,
      join: s in OfferSeat,
      on: s.listing_id == l.id and s.active,
      join: o in assoc(s, :offer),
      where: l.ticket_id in ^ticket_ids and l.status == "listed",
      where: o.status == "open" and not is_nil(o.checkout_order_id)
    )
    |> Repo.exists?()
  end

  @doc """
  Splits what was paid for a ticket into `{refund, fee_withheld}`.

  The fee is the ticket's share of the Stripe fee actually charged on the
  order, in proportion to what was paid for it.
  """
  def refund_breakdown(%Ticket{} = ticket) do
    ticket = Repo.preload(ticket, ticket_order: :payment)
    refund_breakdown(ticket, fees_by_payment([ticket]))
  end

  defp refund_breakdown(%Ticket{price_paid: %Money{} = paid} = ticket, fees) do
    order = ticket.ticket_order
    fee = Map.get(fees, order.payment_id, @zero)

    withheld =
      if Money.positive?(order.total_amount) do
        fee
        |> Money.mult!(Money.to_decimal(paid))
        |> Money.div!(Money.to_decimal(order.total_amount))
        |> Money.round(rounding_mode: :half_up)
      else
        @zero
      end

    withheld =
      if Money.compare!(withheld, paid) == :gt, do: paid, else: withheld

    {Money.sub!(paid, withheld), withheld}
  end

  defp refund_breakdown(_ticket, _fees), do: {nil, nil}

  defp fees_by_payment(tickets) do
    tickets
    |> Enum.map(& &1.ticket_order.payment_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Ledgers.stripe_fees_by_payment_ids()
  end

  @doc false
  def ci_query_explain_query do
    owner_tickets_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end

  @doc false
  def ci_query_explain_owner_tickets_for_order_query do
    owner_tickets_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      ticket_order_id: Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end

  @doc false
  def ci_query_explain_owner_tickets_across_events_query do
    owner_tickets_across_events_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      [
        Ysc.Ci.QueryExplain.Fixtures.ulid(),
        Ysc.Ci.QueryExplain.Fixtures.ulid()
      ]
    )
  end
end
