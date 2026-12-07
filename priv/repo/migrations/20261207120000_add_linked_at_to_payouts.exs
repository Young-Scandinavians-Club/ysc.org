defmodule Ysc.Repo.Migrations.AddLinkedAtToPayouts do
  use Ecto.Migration

  # When a payout's Stripe balance transactions were last fetched and linked to
  # its payments and refunds. QuickBooks sync doesn't create a deposit for a
  # payout until this is set, so a payout whose linking failed or hasn't run
  # yet never gets a deposit holding only the payout total.
  #
  # Payouts recorded before this column were linked when their webhook ran,
  # so they're backfilled as linked.
  def up do
    alter table(:payouts) do
      add :linked_at, :utc_datetime
    end

    execute "UPDATE payouts SET linked_at = inserted_at"
  end

  def down do
    alter table(:payouts) do
      remove :linked_at
    end
  end
end
