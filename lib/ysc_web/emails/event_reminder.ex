defmodule YscWeb.Emails.EventReminder do
  @moduledoc """
  Reminder sent to ticket holders shortly before an event.

  The ticket confirmation email promises this email ("You'll receive a reminder
  email 24 hours before the event"); `YscWeb.Workers.EventReminderWorker`
  delivers it. It repeats the essentials (when, where, minimum age) and links
  straight to the tickets, which open without signing in.
  """
  use MjmlEEx,
    mjml_template: "templates/event_reminder.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers,
    only: [attendee_greeting_name: 1]

  alias Ysc.Events.Event
  alias YscWeb.Emails.EventHelpers

  @event_fields [:title, :location_name, :address, :age_restriction]

  def get_template_name, do: "event_reminder"

  def get_subject(%Event{title: title}), do: get_subject(title)

  def get_subject(title) when is_binary(title),
    do: "Reminder: #{title} is coming up"

  def get_subject(_), do: "Reminder: your event is coming up"

  @doc """
  Event fields shared by every recipient of one event's reminder.

  Compute once per event, then add the per-recipient fields with
  `prepare_email_data/2`.
  """
  def prepare_shared_email_data(%Event{} = event) do
    EventHelpers.event_display(event,
      preload: [:cover_image],
      fields: @event_fields
    )
  end

  @doc """
  Merges `shared` (from `prepare_shared_email_data/1`) with one recipient from
  `Ysc.Events.TicketReminders.list_recipients/1`.

  Pass `offer_tickets_url:` for a recipient who can offer tickets to the
  event's waitlist.
  """
  def prepare_email_data(shared, recipient, opts \\ []) do
    %{ticket_links: links, ticket_count: count} = recipient

    Map.merge(shared, %{
      offer_tickets_url: opts[:offer_tickets_url],
      first_name: attendee_greeting_name(recipient),
      ticket_count: count,
      ticket_links: link_buttons(links, count)
    })
  end

  defp link_buttons(links, count) do
    links
    |> Enum.with_index()
    |> Enum.map(fn
      {url, 0} when count == 1 -> %{url: url, label: "Open your ticket →"}
      {url, 0} -> %{url: url, label: "Open your tickets →"}
      {url, _} -> %{url: url, label: "Open more tickets →"}
    end)
  end
end
