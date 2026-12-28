defmodule Ysc.Repo.Migrations.AddPricePaidToTickets do
  use Ecto.Migration

  # Refunds used to be worked out from the tier's current price, so changing the
  # price after a sale changed what earlier buyers got back.
  #
  # Only orders whose amounts are certain are filled in. The rest keep NULL and
  # are listed for an admin on the event's waitlist tab.
  def up do
    alter table(:tickets) do
      # Before discounts.
      add :full_price, :money_with_currency
      # After discounts: what the buyer paid for this ticket.
      add :price_paid, :money_with_currency
    end

    flush()

    # Orders that never took a payment on the site: free, complimentary and
    # in-person sales. Their price before discounts isn't on record.
    execute """
    UPDATE tickets t
    SET price_paid = ('USD', 0)::money_with_currency
    FROM ticket_orders o
    WHERE o.id = t.ticket_order_id
      AND o.completed_at IS NOT NULL
      AND o.payment_id IS NULL
      AND (o.total_amount).amount = 0
    """

    # Orders where today's prices less the stored discounts still add up to
    # exactly what was charged. Donation tickets take the remainder of the
    # order, so with one present the sum proves nothing: those orders are only
    # filled in when no tier on them has been edited since the purchase.
    execute """
    WITH lines AS (
      SELECT t.id,
             t.ticket_order_id,
             tt.type::text = 'donation' AS donation,
             CASE WHEN tt.type::text = 'free' THEN 0
                  ELSE COALESCE((tt.price).amount, 0) END AS gross,
             COALESCE((t.discount_amount).amount, 0) AS discount,
             tt.updated_at AS tier_updated_at
      FROM tickets t
      JOIN ticket_tiers tt ON tt.id = t.ticket_tier_id
    ),
    orders AS (
      SELECT l.ticket_order_id,
             (o.total_amount).amount AS total,
             SUM(CASE WHEN l.donation THEN 0
                      ELSE GREATEST(l.gross - l.discount, 0) END) AS ticket_total,
             COUNT(*) FILTER (WHERE l.donation) AS donations,
             bool_and(l.tier_updated_at <= o.completed_at) AS tiers_unchanged
      FROM lines l
      JOIN ticket_orders o ON o.id = l.ticket_order_id
      WHERE o.completed_at IS NOT NULL
        AND o.payment_id IS NOT NULL
      GROUP BY l.ticket_order_id, o.total_amount
    ),
    certain AS (
      SELECT * FROM orders
      WHERE (donations = 0 AND round(ticket_total, 2) = round(total, 2))
         OR (donations > 0 AND tiers_unchanged AND ticket_total <= total)
    )
    UPDATE tickets t
    SET full_price = (
          'USD',
          CASE WHEN l.donation
               THEN round((c.total - c.ticket_total) / c.donations, 2)
               ELSE l.gross END
        )::money_with_currency,
        price_paid = (
          'USD',
          CASE WHEN l.donation
               THEN round((c.total - c.ticket_total) / c.donations, 2)
               ELSE round(GREATEST(l.gross - l.discount, 0), 2) END
        )::money_with_currency
    FROM lines l
    JOIN certain c ON c.ticket_order_id = l.ticket_order_id
    WHERE t.id = l.id
    """
  end

  def down do
    alter table(:tickets) do
      remove :full_price
      remove :price_paid
    end
  end
end
