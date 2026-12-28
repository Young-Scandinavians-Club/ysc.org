defmodule Ysc.Tickets.PricePaid do
  @moduledoc """
  Records what a buyer paid for each ticket when their order completes.

  `tickets.full_price` is the price before discounts and `tickets.price_paid`
  what was actually paid. Refunds read these, so changing a tier's price later
  never changes what an earlier buyer gets back.

  The recorded amounts always add up to the order total. When a tier's price
  moved between creating the order and paying for it, the order was repriced,
  and any cent left over from splitting a discount goes to the last ticket.
  """

  import Ecto.Query

  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.MoneyHelper
  alias Ysc.Repo
  alias Ysc.Tickets.DonationDisplay
  alias Ysc.Tickets.TicketOrder

  @zero Money.new(0, :USD)

  @doc """
  Fills in the prices of a completed order's tickets. Tickets that already have
  a recorded price (waitlist purchases) are left alone.
  """
  def record_for_order(ticket_order_id) do
    order = ticket_order_id |> order_query() |> Repo.one()

    if order && Enum.any?(order.tickets, &is_nil(&1.price_paid)) do
      order
      |> prices()
      |> Enum.each(fn {ticket_id, full_price, price_paid} ->
        from(t in Ticket, where: t.id == ^ticket_id and is_nil(t.price_paid))
        |> Repo.update_all(
          set: [full_price: full_price, price_paid: price_paid]
        )
      end)
    end

    :ok
  end

  @doc """
  Returns `[{ticket_id, full_price, price_paid}]` for an order with tickets and
  tiers loaded.
  """
  def prices(%{tickets: tickets, total_amount: total} = order) do
    net_by_id = DonationDisplay.money_amounts_by_ticket_id(order)
    total_cents = MoneyHelper.money_to_cents(total)

    rows =
      Enum.map(tickets, fn ticket ->
        {ticket, MoneyHelper.money_to_cents(Map.fetch!(net_by_id, ticket.id))}
      end)

    rows
    |> settle(total_cents - Enum.sum(Enum.map(rows, &elem(&1, 1))))
    |> Enum.map(fn {ticket, cents} ->
      paid = MoneyHelper.cents_to_money(cents, :USD)
      {ticket.id, full_price(ticket, paid), paid}
    end)
  end

  # Puts the difference on the last ticket that can carry it.
  defp settle(rows, 0), do: rows

  defp settle(rows, difference) do
    index =
      rows
      |> Enum.with_index()
      |> Enum.filter(fn {{_ticket, cents}, _index} ->
        cents > 0 and cents + difference >= 0
      end)
      |> List.last()

    case index do
      nil ->
        rows

      {_row, index} ->
        List.update_at(rows, index, fn {ticket, cents} ->
          {ticket, cents + difference}
        end)
    end
  end

  defp full_price(ticket, paid) do
    cond do
      TicketTierHelpers.donation_ticket?(ticket) -> paid
      TicketTierHelpers.free_tier?(ticket.ticket_tier) -> @zero
      true -> ticket.ticket_tier.price || paid
    end
  end

  defp order_query(ticket_order_id) do
    from(o in TicketOrder,
      where: o.id == ^ticket_order_id,
      preload: [tickets: :ticket_tier]
    )
  end

  @doc """
  Tickets on an event whose price could not be worked out from their order, for
  an admin to check. Only orders paid on the site matter here.
  """
  def list_unknown_for_event(event_id) do
    event_id |> unknown_for_event_query() |> Repo.all()
  end

  defp unknown_for_event_query(event_id) do
    from(t in Ticket,
      join: o in assoc(t, :ticket_order),
      where: t.event_id == ^event_id and t.status == :confirmed,
      where: is_nil(t.price_paid) and not is_nil(o.payment_id),
      order_by: [asc: o.completed_at, asc: t.id],
      preload: [:ticket_tier, :user, ticket_order: o]
    )
  end

  @doc """
  Lets an admin record what was paid for one ticket. The price before discounts
  is the paid price plus the ticket's stored discount.

  Returns `{:error, :invalid_price}` when the amount is negative or more than
  the whole order, and `{:error, :already_recorded}` once a price is known.
  """
  def set_by_admin(%Ticket{} = ticket, %Money{} = price_paid) do
    ticket = Repo.preload(ticket, :ticket_order)

    if Money.negative?(price_paid) or
         Money.compare!(price_paid, ticket.ticket_order.total_amount) == :gt do
      {:error, :invalid_price}
    else
      {:ok, full_price} =
        Money.add(price_paid, ticket.discount_amount || @zero)

      {count, _} =
        from(t in Ticket, where: t.id == ^ticket.id and is_nil(t.price_paid))
        |> Repo.update_all(
          set: [price_paid: price_paid, full_price: full_price]
        )

      if count == 1, do: :ok, else: {:error, :already_recorded}
    end
  end

  @doc false
  def ci_query_explain_query do
    unknown_for_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
