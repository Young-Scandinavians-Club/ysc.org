defmodule Ysc.Tickets.AbandonedCheckoutReservationTest do
  @moduledoc """
  Checkout only claims a reservation hold when the order is created; the hold
  is consumed once the order completes. Abandoning the checkout (cancel or
  payment timeout) must hand the hold back, otherwise the buyer's next attempt
  is priced at full fare.
  """
  use Ysc.DataCase, async: true

  import Ysc.ReservationPurchasingTestHelpers

  alias Ysc.Events
  alias Ysc.Events.TicketReservation
  alias Ysc.Tickets
  alias Ysc.Tickets.BookingLocker

  setup do
    ctx = setup_single_tier_event(tier_quantity: 10)
    reservation = insert_reservation!(ctx, 2, %{discount_percentage: 45})

    {:ok, order} =
      BookingLocker.atomic_booking(ctx.holder.id, ctx.event.id, %{
        ctx.tier.id => 2
      })

    %{ctx: ctx, reservation: reservation, order: order}
  end

  defp reload(%TicketReservation{id: id}), do: Repo.get!(TicketReservation, id)

  defp discounted_total(ctx) do
    {:ok, total, discount} =
      BookingLocker.estimate_order_total(ctx.holder.id, ctx.event.id, %{
        ctx.tier.id => 2
      })

    {total, discount}
  end

  test "ordering claims the hold without consuming it", %{
    reservation: reservation,
    order: order
  } do
    reloaded = reload(reservation)
    assert reloaded.status == "pending"
    assert reloaded.ticket_order_id == order.id
  end

  test "completing the order consumes the hold", %{
    reservation: reservation,
    order: order
  } do
    {:ok, _} = Tickets.complete_ticket_order(order, nil)

    assert reload(reservation).status == "fulfilled"
  end

  test "cancelling the checkout restores the hold and its discount", %{
    ctx: ctx,
    reservation: reservation,
    order: order
  } do
    assert {:ok, _} = Tickets.cancel_ticket_order(order, "User cancelled")

    assert reload(reservation).status == "active"

    {total, discount} = discounted_total(ctx)
    assert Money.equal?(discount, Money.new(:USD, "22.50"))
    assert Money.equal?(total, Money.new(:USD, "27.50"))

    assert {:ok, second_order} =
             BookingLocker.atomic_booking(ctx.holder.id, ctx.event.id, %{
               ctx.tier.id => 2
             })

    assert Money.equal?(second_order.total_amount, Money.new(:USD, "27.50"))
  end

  test "starting a second checkout supersedes the first and keeps the discount",
       %{ctx: ctx, reservation: reservation, order: first_order} do
    # The first order is still pending (buyer went back from the payment step).
    assert {:ok, second_order} =
             Tickets.create_ticket_order(ctx.holder.id, ctx.event.id, %{
               ctx.tier.id => 2
             })

    assert Repo.get!(Ysc.Tickets.TicketOrder, first_order.id).status ==
             :cancelled

    assert Money.equal?(second_order.total_amount, Money.new(:USD, "27.50"))
    assert Money.equal?(second_order.discount_amount, Money.new(:USD, "22.50"))

    reloaded = reload(reservation)
    assert reloaded.status == "pending"
    assert reloaded.ticket_order_id == second_order.id
  end

  test "an expired payment window restores the hold", %{
    reservation: reservation,
    order: order
  } do
    assert {:ok, expired} = Tickets.expire_ticket_order(order)
    assert expired.status == :expired

    assert reload(reservation).status == "active"
  end

  test "an expired order still reprices with its restored hold", %{
    order: order
  } do
    {:ok, expired} = Tickets.expire_ticket_order(order)
    {:ok, total, discount} = Tickets.recalculate_pending_order_pricing(expired)

    assert Money.positive?(discount)
    assert Money.equal?(total, expired.total_amount)
  end

  test "an expired order completed by a late payment consumes the hold again",
       %{reservation: reservation, order: order} do
    {:ok, expired} = Tickets.expire_ticket_order(order)
    assert reload(reservation).status == "active"

    assert Events.consume_reservations_for_order(expired.id) == 1
    assert reload(reservation).status == "fulfilled"
  end

  test "cancelled holds are not resurrected", %{
    reservation: reservation,
    order: order
  } do
    {:ok, _} = Tickets.cancel_ticket_order(order, "User cancelled")
    {:ok, _} = Events.cancel_ticket_reservation(reload(reservation))

    assert Events.restore_claimed_reservations_for_orders([order.id]) == 0
    assert reload(reservation).status == "cancelled"
  end
end
