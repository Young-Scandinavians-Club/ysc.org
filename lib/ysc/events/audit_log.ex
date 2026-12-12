defmodule Ysc.Events.AuditLog do
  @moduledoc """
  One row of the event audit log: a single create, update or delete of an event
  or one of its ticket tiers.

  Rows are append-only and written by `Ysc.Events.Audit` in the same
  transaction as the edit they describe. `changes` maps each changed field to
  `[old, new]`, serialised to JSON-safe values.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]
  schema "event_audit_logs" do
    belongs_to :event, Ysc.Events.Event
    belongs_to :actor, Ysc.Accounts.User

    field :action, Ecto.Enum, values: [:created, :updated, :deleted]
    field :subject_type, Ecto.Enum, values: [:event, :ticket_tier]
    field :subject_id, Ecto.ULID
    field :subject_label, :string
    field :changes, :map, default: %{}

    # Database-assigned insertion order (bigserial), used to order the history.
    field :seq, :integer, read_after_writes: true

    # Microsecond precision so entries made in quick succession keep their order.
    timestamps(updated_at: false, type: :utc_datetime_usec)
  end
end
