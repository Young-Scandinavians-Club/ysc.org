defmodule Ysc.Waitlist.Checkout do
  @moduledoc """
  Buying offered tickets.

  Paying uses the normal event checkout. What is special is the order: it is
  for exactly the seats offered, as whichever ticket types the buyer picks, and
  limits per type don't apply because a type is only a price. Each new ticket for
  a listed seat points at the ticket it replaces (`replaces_ticket_id`), so the
  seat is never counted twice.

  Start a checkout with `Ysc.Tickets.create_waitlist_ticket_order/3`. When the
  order is paid, `complete!/1` swaps the tickets in the same transaction that
  completes it. When it is cancelled or runs out, `release/1` puts the offer
  back as it was.
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Events.Ticket
  alias Ysc.Repo
  alias Ysc.Tickets.ReservationDiscount
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Tickets.TimeoutWorker
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Discounts
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Listings
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.OfferWindow
  alias Ysc.Waitlist.RefundWorker

  @checkout_minutes 5
  @zero Money.new(0, :USD)

  @doc """
  Creates the unpaid order for an offer. Call inside a transaction; rolls it
  back with a reason when the offer can't be bought any more.

  `selections` is `[{tier, quantity}]`, already checked against the offer.
  """
  def create_order!(%User{} = user, %Offer{} = offer, selections) do
    event = Allocator.lock_event(offer.event_id)
    offer = Repo.get!(Offer, offer.id)

    if reason = refusal(user, event, offer), do: Repo.rollback(reason)

    seats = Offers.lock_seats(offer.id)
    ensure_tickets_available!(seats)

    order = insert_order!(user, offer)

    # Any type can take any seat, so they are paired in order.
    tickets =
      selections
      |> Enum.flat_map(&priced_tickets(&1, user, order))
      |> Enum.zip_with(seats, fn {tier, percentage}, {_seat, listing} ->
        insert_ticket!(order, user, event, tier, listing, percentage)
      end)

    order =
      order
      |> Ecto.Changeset.change(
        total_amount: sum(tickets, & &1.price_paid),
        discount_amount: sum(tickets, & &1.discount_amount)
      )
      |> Repo.update!()

    offer
    |> Ecto.Changeset.change(checkout_order_id: order.id)
    |> Repo.update!()

    {:ok, _job} =
      TimeoutWorker.schedule_order_timeout(order.id, order.expires_at)

    %{order | tickets: tickets, user: user}
  end

  # One `{tier, discount_percentage}` per ticket, with the member's own returned
  # discounts for the type used first.
  defp priced_tickets({tier, quantity}, user, order) do
    percentages =
      user.id
      |> Discounts.claim(tier.id, quantity, order.id)
      |> Enum.map(& &1.discount_percentage)

    for index <- 1..quantity//1, do: {tier, Enum.at(percentages, index - 1)}
  end

  defp refusal(user, event, offer) do
    cond do
      is_nil(event) or event.state != :published -> :event_not_available
      OfferWindow.closed?(event) -> :offer_ended
      offer.user_id != user.id or offer.status != "open" -> :offer_ended
      Offer.in_checkout?(offer) -> :checkout_payment_in_progress
      not ahead?(offer.expires_at) -> :offer_ended
      true -> nil
    end
  end

  defp ahead?(at), do: DateTime.compare(at, DateTime.utc_now()) == :gt

  # Locking the tickets makes a check-in at the door wait for this, or this for
  # the check-in, so a seat can't be used and sold at once.
  defp ensure_tickets_available!(seats) do
    ids = for {_seat, %Listing{} = listing} <- seats, do: listing.ticket_id

    tickets =
      from(t in Ticket,
        where: t.id in ^ids,
        order_by: [asc: t.id],
        lock: "FOR UPDATE",
        select: struct(t, [:id, :status, :checked_in])
      )
      |> Repo.all()

    available? =
      seats != [] and length(tickets) == length(ids) and
        Enum.all?(tickets, &(&1.status == :confirmed and not &1.checked_in))

    if not available?, do: Repo.rollback(:offer_ended)
  end

  defp insert_order!(user, offer) do
    expires_at =
      DateTime.utc_now()
      |> DateTime.add(@checkout_minutes, :minute)
      |> DateTime.truncate(:second)

    %TicketOrder{}
    |> TicketOrder.create_changeset(%{
      user_id: user.id,
      event_id: offer.event_id,
      total_amount: @zero,
      expires_at: expires_at
    })
    |> Ecto.Changeset.put_change(:waitlist_offer_id, offer.id)
    |> insert!(TicketOrder)
  end

  defp insert_ticket!(order, user, event, tier, listing, percentage) do
    price = tier.price || @zero

    discount =
      price
      |> ReservationDiscount.per_ticket_amount(1, percentage)
      |> Money.round(rounding_mode: :half_up)

    ticket =
      %Ticket{}
      |> Ticket.changeset(
        %{
          event_id: order.event_id,
          ticket_tier_id: tier.id,
          user_id: user.id,
          ticket_order_id: order.id,
          status: :pending,
          expires_at: order.expires_at,
          discount_amount: discount
        },
        user: user,
        event: event
      )
      |> Ecto.Changeset.put_change(:full_price, price)
      |> Ecto.Changeset.put_change(
        :price_paid,
        Money.sub!(price, discount)
      )
      |> Ecto.Changeset.put_change(
        :replaces_ticket_id,
        listing && listing.ticket_id
      )
      |> insert!(Ticket)

    %{ticket | ticket_tier: tier}
  end

  defp insert!(changeset, schema) do
    case Repo.insert_with_reference_retry(changeset, schema) do
      {:ok, row} -> row
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp sum(tickets, fun),
    do: Enum.reduce(tickets, @zero, &Money.add!(&2, fun.(&1)))

  @doc "True for an order that buys tickets offered on the waitlist."
  def waitlist_order?(%TicketOrder{waitlist_offer_id: id}), do: not is_nil(id)
  def waitlist_order?(_order), do: false

  @doc """
  Loads the order's `{total, discount}` from its tickets. Waitlist orders keep
  the price they were created with.
  """
  def order_pricing(%TicketOrder{id: id}) do
    tickets = Repo.all(from(t in Ticket, where: t.ticket_order_id == ^id))

    {sum(tickets, & &1.price_paid),
     sum(tickets, &(&1.discount_amount || @zero))}
  end

  @doc """
  Whether a paid order can still take its seats. Returns
  `{:error, :waitlist_ticket_gone}` when it can't, without rolling back.
  """
  def ensure_completable(%TicketOrder{} = order) do
    {:ok, result} =
      Repo.transaction(fn ->
        Allocator.lock_event(order.event_id)

        if completable?(order),
          do: :ok,
          else: {:error, :waitlist_ticket_gone}
      end)

    result
  end

  # An order someone else already completed is fine: completing it again does
  # nothing.
  defp completable?(order) do
    offer = Repo.get(Offer, order.waitlist_offer_id)

    completed =
      from(o in TicketOrder,
        where: o.id == ^order.id and o.status == :completed
      )

    Repo.exists?(completed) or
      (offer_usable?(offer, order) and not lost_ticket?(order.id))
  end

  defp offer_usable?(%Offer{status: "open"} = offer, order),
    do: offer.checkout_order_id in [nil, order.id]

  defp offer_usable?(_offer, _order), do: false

  defp lost_ticket?(order_id) do
    from(t in Ticket,
      join: old in assoc(t, :replaces_ticket),
      left_join: l in Listing,
      on: l.ticket_id == old.id and l.status == "listed",
      where: t.ticket_order_id == ^order_id,
      where: old.status != :confirmed or old.checked_in or is_nil(l.id)
    )
    |> Repo.exists?()
  end

  @doc """
  Swaps the tickets of a waitlist order that has just been paid.

  Call inside the transaction that completes the order, before anything else
  takes a lock. Rolls back with `:waitlist_ticket_gone` when the payment came in
  so late that the seat is no longer this buyer's; the payment is then refunded
  and the original owner keeps their ticket.
  """
  def complete!(%TicketOrder{} = order) do
    event = Allocator.lock_event(order.event_id)
    offer = Repo.get(Offer, order.waitlist_offer_id)

    if not offer_usable?(offer, order), do: Repo.rollback(:waitlist_ticket_gone)

    new_tickets =
      from(t in Ticket,
        where: t.ticket_order_id == ^order.id,
        where: not is_nil(t.replaces_ticket_id)
      )
      |> Repo.all()

    listings =
      for {_seat, %Listing{} = listing} <- Offers.lock_seats(offer.id),
          into: %{},
          do: {listing.ticket_id, listing}

    Enum.each(new_tickets, fn ticket ->
      swap!(event, Map.get(listings, ticket.replaces_ticket_id), ticket)
    end)

    finish_offer!(offer)
    Allocator.enqueue(order.event_id)
    :ok
  end

  defp swap!(_event, nil, _new_ticket), do: Repo.rollback(:waitlist_ticket_gone)

  defp swap!(event, listing, new_ticket) do
    now = now()

    {count, _} =
      from(t in Ticket,
        where: t.id == ^listing.ticket_id,
        where: t.status == :confirmed and t.checked_in == false
      )
      |> Repo.update_all(set: [status: :cancelled, updated_at: now])

    if count != 1 or listing.status != "listed",
      do: Repo.rollback(:waitlist_ticket_gone)

    old_ticket =
      Ticket
      |> Repo.get!(listing.ticket_id)
      |> Repo.preload([
        :registration,
        :ticket_tier,
        :user,
        ticket_order: :payment
      ])

    {refund_amount, fee_withheld} = Listings.refund_breakdown(old_ticket)

    listing =
      listing
      |> Ecto.Changeset.change(
        status: "sold",
        ended_at: now,
        new_ticket_id: new_ticket.id,
        refund_amount: refund_amount,
        fee_withheld: fee_withheld,
        refund_status: "pending"
      )
      |> Repo.update!()

    close_empty_order(old_ticket.ticket_order_id, now)
    returned = Discounts.return_for_ticket(old_ticket)

    {:ok, _job} = RefundWorker.enqueue(listing.id)
    Notifier.ticket_sold(event, old_ticket, listing, returned)
    Notifier.ticket_no_longer_valid(event, old_ticket)
  end

  # Same as an admin refund: an order with no tickets left is cancelled.
  defp close_empty_order(order_id, now) do
    live =
      from(t in Ticket,
        where: t.ticket_order_id == ^order_id,
        where: t.status in [:confirmed, :pending],
        select: 1
      )

    if not Repo.exists?(live) do
      from(o in TicketOrder,
        where: o.id == ^order_id and o.status == :completed
      )
      |> Repo.update_all(
        set: [
          status: :cancelled,
          cancelled_at: now,
          cancellation_reason: "Sold through the waitlist",
          updated_at: now
        ]
      )
    end
  end

  defp finish_offer!(offer) do
    offer
    |> Ecto.Changeset.change(
      status: "accepted",
      ended_at: DateTime.utc_now(),
      checkout_order_id: nil
    )
    |> Repo.update!()

    Offers.release_seats(offer.id)

    entry = Repo.get!(Entry, offer.entry_id)
    bought = min(entry.quantity_bought + offer.quantity, entry.quantity)

    entry
    |> Ecto.Changeset.change(
      quantity_bought: bought,
      status: if(bought == entry.quantity, do: "fulfilled", else: entry.status)
    )
    |> Repo.update!()
  end

  @doc """
  Called when an unpaid order is cancelled or runs out. The offer can be used
  again until its own end time.
  """
  def release(%{id: order_id, event_id: event_id}) do
    {count, _} =
      from(o in Offer,
        where: o.checkout_order_id == ^order_id and o.status == "open"
      )
      |> Repo.update_all(set: [checkout_order_id: nil, updated_at: now()])

    if count > 0, do: Allocator.enqueue(event_id)
    :ok
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc false
  def ci_query_explain_query do
    from(o in Offer,
      where: o.checkout_order_id == ^Ysc.Ci.QueryExplain.Fixtures.ulid(),
      where: o.status == "open"
    )
  end
end
