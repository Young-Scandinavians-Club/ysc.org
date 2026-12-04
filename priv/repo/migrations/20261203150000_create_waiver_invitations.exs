defmodule Ysc.Repo.Migrations.CreateWaiverInvitations do
  use Ecto.Migration

  # Pre-arrival waiver signing. A member lists the people coming; each adult gets
  # a unique, expiring, single-use link (emailed and/or texted) to a mobile page
  # where they read the current waiver and sign for themselves.
  #
  # Only the SHA-256 of the link token is stored, so a database read cannot be
  # turned into a working link.
  #
  # Pre-arrival signatures exist before any kiosk check-in, so
  # `check_in_signatures.check_in_id` becomes optional and a signature can be
  # attached to the booking instead (exactly one of the two scopes is required;
  # the "exactly one" CHECK is tightened by 20261204150000).
  #
  # Rolling back: signatures are legal records, so they are never silently lost.
  # Before the NOT NULL on `check_in_id` is restored, booking-scoped (pre-arrival)
  # signatures, and the arrivals that cite them, are copied to
  # `rolled_back_pre_arrival_signatures` / `rolled_back_pre_arrival_arrivals`
  # and removed from the live tables. A kiosk-only database has nothing to move.

  def change do
    create table(:waiver_invitations, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :booking_id,
          references(:bookings, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      # member | adult_guest. A guardian is an adult who additionally names the
      # children they sign for on the signing page.
      add :role, :string, null: false, size: 32
      add :full_name, :string, null: false, size: 200
      add :email, :string, size: 254
      add :phone, :string, size: 50

      # Normalised name + contact; one live invitation per person per booking.
      add :invitee_key, :string, null: false, size: 64

      # SHA-256 (hex) of the emailed/texted token. Null until first sent.
      add :token_hash, :string, size: 64
      add :token_issued_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec

      # Single use: set (atomically) when the person signs.
      add :consumed_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec

      add :send_count, :integer, null: false, default: 0
      add :last_sent_at, :utc_datetime_usec
      add :email_sent_at, :utc_datetime_usec
      add :sms_sent_at, :utc_datetime_usec

      timestamps(type: :utc_datetime)
    end

    create unique_index(:waiver_invitations, [:token_hash])

    create unique_index(:waiver_invitations, [:booking_id, :invitee_key],
             where: "revoked_at IS NULL",
             name: :waiver_invitations_booking_invitee_live_index
           )

    create index(:waiver_invitations, [:booking_id])

    execute(
      "ALTER TABLE check_in_signatures ALTER COLUMN check_in_id DROP NOT NULL",
      "ALTER TABLE check_in_signatures ALTER COLUMN check_in_id SET NOT NULL"
    )

    alter table(:check_in_signatures) do
      add :booking_id,
          references(:bookings, column: :id, type: :binary_id, on_delete: :restrict)

      add :invitation_id,
          references(:waiver_invitations,
            column: :id,
            type: :binary_id,
            on_delete: :restrict
          )

      # kiosk | pre_arrival
      add :source, :string, null: false, size: 24, default: "kiosk"

      # Web signing audit trail (the kiosk records a device id instead).
      add :signed_ip, :string, size: 64
      add :signed_user_agent, :string, size: 500
    end

    create constraint(:check_in_signatures, :check_in_signatures_scope,
             check: "check_in_id IS NOT NULL OR booking_id IS NOT NULL"
           )

    create index(:check_in_signatures, [:booking_id])
    create index(:check_in_signatures, [:invitation_id])

    # Reverse-only: runs FIRST on rollback, before the columns and constraints
    # above are undone (see the note at the top).
    execute(
      "SELECT 1",
      """
      DO $$
      BEGIN
        CREATE TABLE IF NOT EXISTS rolled_back_pre_arrival_signatures AS
          SELECT * FROM check_in_signatures WHERE false;
        INSERT INTO rolled_back_pre_arrival_signatures
          SELECT * FROM check_in_signatures WHERE check_in_id IS NULL;

        CREATE TABLE IF NOT EXISTS rolled_back_pre_arrival_arrivals AS
          SELECT * FROM check_in_arrivals WHERE false;
        INSERT INTO rolled_back_pre_arrival_arrivals
          SELECT * FROM check_in_arrivals
          WHERE signature_id IN (SELECT id FROM check_in_signatures WHERE check_in_id IS NULL);

        DELETE FROM check_in_arrivals
          WHERE signature_id IN (SELECT id FROM check_in_signatures WHERE check_in_id IS NULL);
        DELETE FROM check_in_signatures WHERE check_in_id IS NULL;
      END
      $$;
      """
    )
  end
end
