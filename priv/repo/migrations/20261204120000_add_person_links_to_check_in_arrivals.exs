defmodule Ysc.Repo.Migrations.AddPersonLinksToCheckInArrivals do
  use Ecto.Migration

  # Marks each person who signs in individually. An arrival row is one adult's
  # arrival for one stay; these columns record *who* that adult is:
  #
  #   * booking_guest_id - the guest on the booking's guest list they were
  #     matched to (NULL for someone who signed under a name nobody listed)
  #   * user_id          - the member account, for the booking member's own
  #     arrival (NULL for every guest)
  #
  # Arrival rows are append-only (UPDATE trigger), so the links are written at
  # insert time and old rows are not backfilled: the roster falls back to name
  # matching for those. Foreign keys restrict deletes (never SET NULL, which
  # would be an UPDATE and be rejected by the trigger).
  def change do
    alter table(:check_in_arrivals) do
      add :booking_guest_id,
          references(:booking_guests,
            column: :id,
            type: :binary_id,
            on_delete: :restrict
          )

      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :restrict)
    end

    create index(:check_in_arrivals, [:booking_guest_id])
    create index(:check_in_arrivals, [:user_id])
  end
end
