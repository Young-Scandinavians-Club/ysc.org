defmodule Ysc.Repo.Migrations.CreateEventAuditLogs do
  use Ecto.Migration

  def change do
    # Append-only history of edits to an event and its ticket tiers: who changed
    # what, when, and the old and new values. Written in the same transaction
    # as the edit itself. `event_id` and `subject_id` have no foreign keys: the
    # log must outlive a deleted ticket tier or event.
    create table(:event_audit_logs, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      # Monotonic insertion order. Timestamps can tie and ULIDs are random within
      # a millisecond, so the history is ordered by this.
      add :seq, :bigserial, null: false

      add :event_id, :binary_id, null: false

      # Null for changes made by the system (scheduled publish, background jobs).
      add :actor_id, references(:users, column: :id, type: :binary_id, on_delete: :nilify_all),
        null: true

      # "created" | "updated" | "deleted"
      add :action, :text, null: false
      # "event" | "ticket_tier"
      add :subject_type, :text, null: false
      add :subject_id, :binary_id, null: false
      # Human-readable name of the subject at the time (event title, tier name).
      add :subject_label, :text, null: true

      # %{"field" => [old, new]}
      add :changes, :map, null: false, default: %{}

      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:event_audit_logs, [:event_id, :seq])
    create index(:event_audit_logs, [:actor_id], where: "actor_id IS NOT NULL")
  end
end
