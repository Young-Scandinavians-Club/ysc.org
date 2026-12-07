defmodule Ysc.Repo.Migrations.CreateCheckInSignatures do
  use Ecto.Migration

  # Electronic sign-in records for the property kiosk (replaces the paper
  # sign-in book). Each row is one person's signature on one exact version of
  # the waiver/rules text. Rows are append-only: a trigger rejects UPDATEs so the
  # audit trail cannot be rewritten after the fact (Cal. Civ. Code § 1633.9
  # attribution burden).

  def change do
    # Exact text that was displayed on the kiosk, keyed by its SHA-256 so we
    # can prove which version a signer saw.
    create table(:waiver_versions, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true
      add :sha256, :string, null: false, size: 64
      add :version, :string, null: false, size: 100
      add :body, :text, null: false
      # waiver | host_agreement
      add :kind, :string, null: false, size: 32, default: "waiver"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:waiver_versions, [:sha256])

    # Idempotency key so a kiosk replaying a queued (offline) check-in cannot
    # create a duplicate record.
    alter table(:check_ins) do
      add :client_check_in_id, :string, size: 64
      add :kiosk_device_id, :string, size: 100
    end

    create unique_index(:check_ins, [:client_check_in_id])

    create table(:check_in_signatures, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :check_in_id,
          references(:check_ins, column: :id, type: :binary_id, on_delete: :restrict),
          null: false

      add :waiver_version_id,
          references(:waiver_versions, column: :id, type: :binary_id, on_delete: :restrict),
          null: false

      # Idempotency key for a single signature (late-guest replays).
      add :client_signature_id, :string, null: false, size: 64
      # member | adult_guest | parent_guardian
      add :role, :string, null: false, size: 32
      add :full_name, :string, null: false, size: 200
      add :email, :string, size: 254
      add :phone, :string, size: 50
      add :receipt_email, :string, size: 254

      # Vector strokes (SVG path data) of the drawn signature.
      add :signature_strokes, {:array, :text}, null: false
      add :signature_width, :integer, null: false
      add :signature_height, :integer, null: false

      # For parent_guardian signatures: the minors covered, as
      # [%{"first_name" => ..., "last_name" => ...}].
      add :minors, {:array, :map}, null: false, default: []

      add :consent_electronic, :boolean, null: false, default: false
      add :liability_release_acknowledged, :boolean, null: false, default: false

      # Device clock at the moment of signing (kiosk may be offline); the
      # server receipt time is `inserted_at`.
      add :signed_at, :utc_datetime_usec, null: false
      add :kiosk_device_id, :string, size: 100

      # SHA-256 over the signature's canonical fields, for tamper evidence.
      add :record_hash, :string, null: false, size: 64

      timestamps(type: :utc_datetime)
    end

    create unique_index(:check_in_signatures, [:client_signature_id])
    create index(:check_in_signatures, [:check_in_id])
    create index(:check_in_signatures, [:waiver_version_id])

    # Per-stay arrival log: who is physically in the cabin for this stay. A person
    # either signed the waiver now (`signed`) or confirmed an existing, current
    # signature (`returning`). Also records the member's per-visit host
    # responsibility agreement.
    create table(:check_in_arrivals, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :check_in_id,
          references(:check_ins, column: :id, type: :binary_id, on_delete: :restrict),
          null: false

      add :signature_id,
          references(:check_in_signatures,
            column: :id,
            type: :binary_id,
            on_delete: :restrict
          ),
          null: false

      add :host_agreement_version_id,
          references(:waiver_versions, column: :id, type: :binary_id, on_delete: :restrict)

      add :client_arrival_id, :string, null: false, size: 80
      # signed | returning
      add :kind, :string, null: false, size: 16
      add :role, :string, null: false, size: 32
      add :full_name, :string, null: false, size: 200
      add :host_agreement_acknowledged, :boolean, null: false, default: false
      add :arrived_at, :utc_datetime_usec, null: false
      add :kiosk_device_id, :string, size: 100

      timestamps(type: :utc_datetime)
    end

    create unique_index(:check_in_arrivals, [:client_arrival_id])
    create index(:check_in_arrivals, [:check_in_id])
    create index(:check_in_arrivals, [:signature_id])

    execute(
      """
      CREATE FUNCTION ysc_forbid_update() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION '% rows are append-only and cannot be updated', TG_TABLE_NAME;
      END;
      $$ LANGUAGE plpgsql;
      """,
      "DROP FUNCTION ysc_forbid_update()"
    )

    execute(
      """
      CREATE TRIGGER check_in_signatures_no_update
      BEFORE UPDATE ON check_in_signatures
      FOR EACH ROW EXECUTE FUNCTION ysc_forbid_update();
      """,
      "DROP TRIGGER check_in_signatures_no_update ON check_in_signatures"
    )

    execute(
      """
      CREATE TRIGGER check_in_arrivals_no_update
      BEFORE UPDATE ON check_in_arrivals
      FOR EACH ROW EXECUTE FUNCTION ysc_forbid_update();
      """,
      "DROP TRIGGER check_in_arrivals_no_update ON check_in_arrivals"
    )

    execute(
      """
      CREATE TRIGGER waiver_versions_no_update
      BEFORE UPDATE ON waiver_versions
      FOR EACH ROW EXECUTE FUNCTION ysc_forbid_update();
      """,
      "DROP TRIGGER waiver_versions_no_update ON waiver_versions"
    )
  end
end
