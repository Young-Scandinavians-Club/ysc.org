defmodule Ysc.Repo.Migrations.AddTicketReminderFieldsToEvents do
  use Ecto.Migration

  def change do
    alter table(:events) do
      # Set once the "your event is coming up" email has gone to ticket holders.
      add :ticket_reminder_sent_at, :utc_datetime
      add :ticket_reminder_recipient_count, :integer
    end

    # The reminder worker scans published events that have not been reminded yet.
    create index(:events, [:start_date],
             where: "state = 'published' AND ticket_reminder_sent_at IS NULL",
             name: :events_pending_ticket_reminder_idx
           )
  end
end
