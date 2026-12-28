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

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 1800, states: :incomplete]

  alias Ysc.Events.Event
  alias Ysc.Events.TicketReminders
  alias Ysc.Waitlist.Listings
  alias YscWeb.Emails.EventReminder
  alias YscWeb.Emails.Notifier
  alias YscWeb.Emails.WaitlistUpdate

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    TicketReminders.list_due_events()
    |> Enum.map(&send_reminders/1)
    |> Enum.find(:ok, &match?({:error, _}, &1))
  end

  @doc """
  Sends the reminder for one event. Returns `:ok` (including when the event has
  no ticket holders yet or was already sent) or `{:error, reason}`.
  """
  def send_reminders(%Event{} = event) do
    subject = EventReminder.get_subject(event)
    deadline = TicketReminders.delivery_deadline(event)

    result =
      TicketReminders.claim_and_enqueue(event, fn recipients ->
        # Cover image is only needed once we have someone to email. Loading it
        # here skips the SELECT on `:already_sent` / `:no_recipients`.
        shared = EventReminder.prepare_shared_email_data(event)
        sellers = Listings.paying_member_ids(event)

        recipients
        |> Enum.map(&email_attrs(&1, event, shared, sellers, subject, deadline))
        |> Notifier.schedule_emails()
      end)

    case result do
      {:ok, count} ->
        Ysc.Logging.info("Event ticket reminders scheduled",
          event_id: event.id,
          recipient_count: count
        )

        :ok

      reason when reason in [:already_sent, :no_recipients] ->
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

  defp email_attrs(recipient, event, shared, sellers, subject, deadline) do
    offer_tickets_url =
      if MapSet.member?(sellers, recipient.user_id),
        do: WaitlistUpdate.offer_tickets_url(event.id)

    %{
      recipient: recipient.email,
      idempotency_key: "event_reminder_#{event.id}_#{recipient.email}",
      subject: subject,
      template: EventReminder.get_template_name(),
      variables: 
        EventReminder.prepare_email_data(shared, recipient,
          offer_tickets_url: offer_tickets_url
        ),
      text_body: "",
      user_id: recipient.user_id,
      opts: [expires_at: deadline]
    }
  end
end
