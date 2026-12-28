defmodule Ysc.Waitlist.Discounts do
  @moduledoc """
  Discounts returned to members whose discounted ticket sold on the waitlist.

  See `Ysc.Waitlist.ReturnedDiscount` for the rules. Checkout treats each one as
  a discount on a single ticket, applied after any reserved seats.
  """

  import Ecto.Query

  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketReservation
  alias Ysc.Repo
  alias Ysc.Tickets.ReservationDiscount
  alias Ysc.Waitlist.ReturnedDiscount

  @zero Money.new(0, :USD)

  @doc "Usable returned discounts for a member on an event, best first."
  def list_available(nil, _event_id), do: []

  def list_available(user_id, event_id) do
    user_id |> available_query(event_id) |> Repo.all()
  end

  defp available_query(user_id, event_id) do
    now = DateTime.utc_now()

    from(d in ReturnedDiscount,
      join: tt in assoc(d, :ticket_tier),
      where: d.user_id == ^user_id and tt.event_id == ^event_id,
      where: d.status == "available",
      where: is_nil(d.expires_at) or d.expires_at > ^now,
      order_by: [desc: d.discount_percentage, asc: d.inserted_at],
      preload: [ticket_tier: tt]
    )
  end

  @doc "Discounts an unpaid or completed order is using."
  def list_for_order(ticket_order_id) do
    from(d in ReturnedDiscount,
      where: d.ticket_order_id == ^ticket_order_id,
      order_by: [desc: d.discount_percentage, asc: d.inserted_at]
    )
    |> Repo.all()
  end

  @doc """
  Shapes returned discounts like reservations for one ticket, so the checkout
  price calculation can use them. They are never saved.
  """
  def as_holds(discounts) do
    Enum.map(discounts, fn discount ->
      %TicketReservation{
        id: discount.id,
        ticket_tier_id: discount.ticket_tier_id,
        user_id: discount.user_id,
        quantity: 1,
        discount_percentage: discount.discount_percentage,
        inserted_at: discount.inserted_at
      }
    end)
  end

  @doc """
  Reserves up to `quantity` of the member's discounts on a tier for an unpaid
  order, and returns them. Must run in the transaction that creates the order.
  """
  def claim(_user_id, _tier_id, quantity, _order_id) when quantity <= 0, do: []

  def claim(user_id, tier_id, quantity, ticket_order_id) do
    now = DateTime.utc_now()

    discounts =
      from(d in ReturnedDiscount,
        where: d.user_id == ^user_id and d.ticket_tier_id == ^tier_id,
        where: d.status == "available",
        where: is_nil(d.expires_at) or d.expires_at > ^now,
        order_by: [desc: d.discount_percentage, asc: d.inserted_at],
        limit: ^quantity,
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    set_status(discounts, "claimed", ticket_order_id)
    discounts
  end

  defp set_status([], _status, _order_id), do: :ok

  defp set_status(discounts, status, ticket_order_id) do
    ids = Enum.map(discounts, & &1.id)

    from(d in ReturnedDiscount, where: d.id in ^ids)
    |> Repo.update_all(
      set: [status: status, ticket_order_id: ticket_order_id, updated_at: now()]
    )

    :ok
  end

  @doc """
  Hands back the discounts of abandoned orders. The order link stays so a late
  payment is still priced with them, as for reservations.
  """
  def restore_for_orders([]), do: 0

  def restore_for_orders(ticket_order_ids) do
    {count, _} =
      from(d in ReturnedDiscount,
        where: d.ticket_order_id in ^ticket_order_ids and d.status == "claimed"
      )
      |> Repo.update_all(set: [status: "available", updated_at: now()])

    count
  end

  @doc "Marks an order's discounts as used once it is paid."
  def consume_for_order(ticket_order_id) do
    {count, _} =
      from(d in ReturnedDiscount,
        where:
          d.ticket_order_id == ^ticket_order_id and
            d.status in ["claimed", "available"]
      )
      |> Repo.update_all(set: [status: "used", updated_at: now()])

    count
  end

  @doc "What an order's returned discounts took off, at the given tier prices."
  def amount_for_order(ticket_order_id, tickets) do
    prices =
      Map.new(tickets, fn ticket ->
        {ticket.ticket_tier_id, Ticket.list_price(ticket)}
      end)

    ticket_order_id
    |> list_for_order()
    |> Enum.reduce(@zero, fn discount, acc ->
      Money.add!(
        acc,
        ReservationDiscount.amount(
          Map.get(prices, discount.ticket_tier_id),
          1,
          discount.discount_percentage
        )
      )
    end)
  end

  @doc """
  Gives the owner of a sold ticket their discount back under its original rules.

  Returns the new discount, or `nil` when the ticket had none or its expiry
  date has passed.
  """
  def return_for_ticket(%Ticket{discount_amount: discount_amount} = ticket) do
    if discount_amount && Money.positive?(discount_amount) do
      {percentage, expires_at} = original_terms(ticket)

      if expired?(expires_at) do
        nil
      else
        Repo.insert!(
          %ReturnedDiscount{
            user_id: ticket.user_id,
            ticket_tier_id: ticket.ticket_tier_id,
            source_ticket_id: ticket.id,
            discount_percentage: percentage,
            expires_at: expires_at
          },
          on_conflict: :nothing,
          conflict_target: [:source_ticket_id]
        )
      end
    end
  end

  # An order can use several discounts on one tier, and tickets don't point at
  # the one they used. Match on the percentage this ticket actually got.
  defp original_terms(ticket) do
    actual = actual_percentage(ticket)

    reservations =
      from(r in TicketReservation,
        where:
          r.ticket_order_id == ^ticket.ticket_order_id and
            r.ticket_tier_id == ^ticket.ticket_tier_id and
            r.discount_percentage > 0,
        select: {r.discount_percentage, r.expires_at}
      )
      |> Repo.all()

    returned =
      from(d in ReturnedDiscount,
        where:
          d.ticket_order_id == ^ticket.ticket_order_id and
            d.ticket_tier_id == ^ticket.ticket_tier_id,
        select: {d.discount_percentage, d.expires_at}
      )
      |> Repo.all()

    Enum.min_by(
      reservations ++ returned,
      fn {percentage, _expires_at} ->
        percentage
        |> Decimal.sub(actual)
        |> Decimal.abs()
        |> Decimal.to_float()
      end,
      fn -> {actual, nil} end
    )
  end

  defp actual_percentage(%Ticket{full_price: %Money{} = full_price} = ticket) do
    if Money.positive?(full_price) do
      ticket.discount_amount
      |> Money.to_decimal()
      |> Decimal.div(Money.to_decimal(full_price))
      |> Decimal.mult(100)
      |> Decimal.round(2)
      |> Decimal.min(100)
    else
      Decimal.new(0)
    end
  end

  defp actual_percentage(_ticket), do: Decimal.new(0)

  defp expired?(nil), do: false
  defp expired?(at), do: DateTime.compare(at, DateTime.utc_now()) != :gt

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc false
  def ci_query_explain_query do
    available_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end
end
