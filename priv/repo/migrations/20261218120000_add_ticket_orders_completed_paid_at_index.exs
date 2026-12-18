defmodule Ysc.Repo.Migrations.AddTicketOrdersCompletedPaidAtIndex do
  @moduledoc """
  Speeds non-member income lookups that filter paid ticket orders by
  `completed_at`.

  `Ysc.NonmemberIncome` (weekly 501(c)(7) threshold check) sums public ticket
  revenue in a year window with `WHERE status IN ('completed', 'cancelled')
  AND completed_at IS NOT NULL AND completed_at >= $from AND completed_at <
  $to`. Without a `completed_at` index that is a sequential scan of every
  paid order, using the status index only until most rows are paid.

  Partial so pending/expired holds stay out of the index.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:ticket_orders, [:completed_at],
             where: "status IN ('completed', 'cancelled') AND completed_at IS NOT NULL",
             name: :ticket_orders_completed_paid_at,
             concurrently: true
           )
  end
end
