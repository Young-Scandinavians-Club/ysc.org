defmodule Ysc.Repo.Migrations.RestoreReservationsFulfilledByAbandonedOrders do
  use Ecto.Migration

  # Ticket checkout fulfills a reservation hold when the order is created, but
  # cancelling or expiring the order never handed the hold back. Buyers who
  # abandoned a discounted checkout and came back were charged full price
  # because they no longer had an active hold.
  #
  # Restore holds whose order never completed (`completed_at IS NULL`, which
  # excludes refunded orders) and whose hold has not itself lapsed.
  def up do
    execute """
    UPDATE ticket_reservations tr
    SET status = 'active', fulfilled_at = NULL
    FROM ticket_orders o
    WHERE tr.ticket_order_id = o.id
      AND tr.status = 'fulfilled'
      AND o.status IN ('cancelled', 'expired')
      AND o.completed_at IS NULL
      AND (tr.expires_at IS NULL OR tr.expires_at > now())
    """
  end

  def down do
    :ok
  end
end
