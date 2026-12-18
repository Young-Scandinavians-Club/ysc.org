defmodule Ysc.Repo.Migrations.AddSourceToBookingEntitlements do
  use Ecto.Migration

  def change do
    alter table(:booking_entitlements) do
      # NULL for admin grants; set for automatic membership perks.
      add :source, :string, null: true
      # Idempotency key for automatic grants (one per payment).
      add :source_reference, :string, null: true
    end

    create unique_index(:booking_entitlements, [:source_reference])

    # The daily reminder sweep: unused automatic nights of one source, by age.
    create index(:booking_entitlements, [:source, :inserted_at],
             where: "status = 'active' AND source IS NOT NULL",
             name: :booking_entitlements_active_perks_index
           )

    # The admin "outstanding" list, which skips automatic nights. Without this
    # it reads every active night to find the few grants staff made.
    create index(:booking_entitlements, [:expires_at, :inserted_at],
             where: "status = 'active' AND source IS NULL",
             name: :booking_entitlements_active_grants_index
           )
  end
end
