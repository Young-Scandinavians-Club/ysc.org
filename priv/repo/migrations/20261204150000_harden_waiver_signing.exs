defmodule Ysc.Repo.Migrations.HardenWaiverSigning do
  use Ecto.Migration

  # Follow-ups from review of the pre-arrival waiver work.
  #
  # 1. A signature belongs to exactly ONE scope: a kiosk check-in XOR a booking.
  #    (The first version only required at least one.)
  #
  # 2. `check_in_signatures.user_id`: the member account that signed, written at
  #    signing time. Member coverage is matched on this, not on the booking's
  #    *current* owner, so reassigning a booking never moves a signature to the
  #    new owner. `waiver_invitations.user_id` is the same snapshot for member
  #    invitations (the invitation, and the link, belong to that person).
  #
  #    Signatures are append-only (UPDATE trigger), so the backfill of existing
  #    rows disables the trigger for the duration of this migration only. Rows
  #    that cannot be attributed to one owner stay NULL and no longer count as
  #    member coverage (the member simply signs once more).
  #
  # 3. Staged replacement link on `waiver_invitations`: a re-send mints its token
  #    into `pending_*` and only replaces the live `token_hash` once a channel
  #    actually delivered it, so a failed delivery never kills the link the
  #    guest already has.

  def up do
    execute "ALTER TABLE check_in_signatures DROP CONSTRAINT check_in_signatures_scope"

    execute """
    ALTER TABLE check_in_signatures
      ADD CONSTRAINT check_in_signatures_scope
      CHECK ((check_in_id IS NOT NULL) <> (booking_id IS NOT NULL))
    """

    alter table(:check_in_signatures) do
      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :restrict)
    end

    create index(:check_in_signatures, [:user_id])

    alter table(:waiver_invitations) do
      add :user_id,
          references(:users, column: :id, type: :binary_id, on_delete: :restrict)

      add :pending_token_hash, :string, size: 64
      add :pending_token_issued_at, :utc_datetime_usec
      add :pending_expires_at, :utc_datetime_usec
    end

    flush()

    execute """
    UPDATE waiver_invitations i
    SET user_id = b.user_id
    FROM bookings b
    WHERE i.booking_id = b.id AND i.role = 'member'
    """

    execute "ALTER TABLE check_in_signatures DISABLE TRIGGER check_in_signatures_no_update"

    # Kiosk: the single owner of the check-in's bookings (mixed-owner check-ins
    # are rejected by the API; any legacy ones stay NULL).
    execute """
    UPDATE check_in_signatures s
    SET user_id = owners.user_id
    FROM (
      SELECT cib.check_in_id, (array_agg(DISTINCT b.user_id))[1] AS user_id
      FROM check_in_bookings cib
      JOIN bookings b ON b.id = cib.booking_id
      GROUP BY cib.check_in_id
      HAVING COUNT(DISTINCT b.user_id) = 1
    ) owners
    WHERE s.check_in_id = owners.check_in_id AND s.role = 'member'
    """

    # Pre-arrival: the member the invitation was issued to.
    execute """
    UPDATE check_in_signatures s
    SET user_id = i.user_id
    FROM waiver_invitations i
    WHERE s.invitation_id = i.id AND s.role = 'member'
    """

    execute "ALTER TABLE check_in_signatures ENABLE TRIGGER check_in_signatures_no_update"
  end

  def down do
    alter table(:waiver_invitations) do
      remove :pending_expires_at
      remove :pending_token_issued_at
      remove :pending_token_hash
      remove :user_id
    end

    drop index(:check_in_signatures, [:user_id])

    alter table(:check_in_signatures) do
      remove :user_id
    end

    execute "ALTER TABLE check_in_signatures DROP CONSTRAINT check_in_signatures_scope"

    execute """
    ALTER TABLE check_in_signatures
      ADD CONSTRAINT check_in_signatures_scope
      CHECK (check_in_id IS NOT NULL OR booking_id IS NOT NULL)
    """
  end
end
