defmodule Ysc.Repo.Migrations.AddStripeAttemptedAtToPendingRefunds do
  @moduledoc """
  Records when a pending refund was first sent to Stripe.

  Approving a pending refund is capped at what is left on the payment, but only
  for a first attempt. A retry (after a lost response or a Stripe error resets
  the row to `:pending`) must reach Stripe's idempotency replay and the ledger's
  idempotent booking, because the refund it is retrying may already be booked
  and would otherwise be refused against itself. This column tells the two
  apart. Nullable, so existing rows are unaffected.
  """
  use Ecto.Migration

  def change do
    alter table(:pending_refunds) do
      add :stripe_attempted_at, :utc_datetime
    end
  end
end
