defmodule YscWeb.Workers.EventReminderWorker do
  @moduledoc """
  Sends the "your event is coming up" reminder to ticket holders.

  The ticket confirmation email tells buyers they will get a reminder 24 hours
  before the event. This cron worker keeps that promise: every few minutes it
  finds published events whose reminder time has arrived
  (`Ysc.Events.TicketReminders.list_due_events/1`) and queues one email per
  ticket holder.

  Each event is claimed atomically together with its email jobs, so a retry, an
  overlapping run or a crashed run can never send a reminder twice or leave an
  event half-sent. Moving, cancelling or unpublishing an event needs no
  bookkeeping here: due-ness is recomputed from the event on every run.
  """
  require Ysc.Logging

  use Oban.Worker, queue: :default, max_attempts: 3

  alias Ysc.Events.Event
  alias Ysc.Events.TicketReminders
  alias YscWeb.Emails.EventReminder
  alias YscWeb.Emails.Notifier

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    results = Enum.map(TicketReminders.list_due_events(), &send_reminders/1)

    case Enum.find(results, &match?({:error, _}, &1)) do
      nil -> :ok
      error -> error
    end
  end

  @doc """
  Sends the reminder for one event. Returns `:ok` (including when the event had
  no ticket holders or was already sent) or `{:error, reason}`.
  """
  def send_reminders(%Event{} = event) do
    recipients = TicketReminders.list_recipients(event)
    shared = EventReminder.prepare_shared_email_data(event)
    subject = EventReminder.get_subject(event)

    result =
      TicketReminders.claim_and_enqueue(event, length(recipients), fn ->
        recipients
        |> Enum.map(&email_attrs(&1, event, shared, subject))
        |> Notifier.schedule_emails()
      end)

    case result do
      {:ok, count} ->
        Ysc.Logging.info("Event ticket reminders scheduled",
          event_id: event.id,
          recipient_count: count
        )

        :ok

      :already_sent ->
        :ok
    end
  rescue
    error ->
      Ysc.Logging.error("Failed to send event ticket reminders",
        event_id: event.id,
        error: Exception.message(error),
        stacktrace: __STACKTRACE__
      )

      {:error, error}
  end

  defp email_attrs(recipient, event, shared, subject) do
    %{
      recipient: recipient.email,
      idempotency_key: "event_reminder_#{event.id}_#{recipient.email}",
      subject: subject,
      template: EventReminder.get_template_name(),
      variables: EventReminder.prepare_email_data(shared, recipient),
      text_body: "",
      user_id: recipient.user_id
    }
  end
end
