defmodule YscWeb.Emails.WaitlistUpdate do
  @moduledoc """
  Every email about an event waitlist: joining, offers, and tickets sold.

  They share one layout (heading, a few paragraphs, a button) and differ only
  in the copy built here by `prepare_email_data/4`.
  """
  use MjmlEEx,
    mjml_template: "templates/waitlist_update.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers,
    only: [
      absolute_url: 1,
      event_url: 1,
      format_datetime: 1,
      format_event_start_datetime: 3,
      format_money: 1,
      member_greeting_name: 1
    ]

  def get_template_name, do: "waitlist_update"

  def get_subject(%{subject: subject}), do: subject
  def get_subject(_data), do: "Waitlist update"

  @doc """
  Builds the template assigns for one kind of email. `kind` is one of
  `:joined`, `:offer_available`, `:passed_over`, `:offer_ended`,
  `:ticket_sold`, `:ticket_no_longer_valid` and `:ticket_not_sold`.
  """
  def prepare_email_data(kind, recipient, event, details) do
    kind
    |> copy(event, details)
    |> Map.merge(%{
      first_name: member_greeting_name(recipient.first_name),
      event_title: event.title,
      event_date_time:
        format_event_start_datetime(event.start_date, event.start_time, "TBD"),
      event_location: event.location_name || ""
    })
  end

  @doc "The event's waitlist page."
  def waitlist_url(event_id), do: absolute_url("/events/#{event_id}/waitlist")

  @doc "The page where a buyer offers their tickets."
  def offer_tickets_url(event_id),
    do: absolute_url("/events/#{event_id}/waitlist/offer-tickets")

  defp copy(:joined, event, details) do
    %{
      subject: "You're on the waitlist: #{event.title}",
      heading: "You're on the waitlist",
      paragraphs: [
        "You're number #{details.position} in line for #{tickets(details.quantity)}.",
        choice_text(details),
        "When a ticket is available for you, we'll email you a link to buy it. You'll have a limited time to pay, so keep an eye on your inbox. The waitlist closes one hour before the event starts.",
        "Changed your mind? You can leave the waitlist or change how many tickets you want at any time."
      ],
      button_label: "See your place in line →",
      button_url: waitlist_url(event.id)
    }
  end

  defp copy(:offer_available, event, details) do
    {verb, these} =
      if details.quantity == 1, do: {"is", "it"}, else: {"are", "them"}

    %{
      subject: "#{available(details.quantity)}: #{event.title}",
      heading: available(details.quantity),
      paragraphs: [
        "#{String.capitalize(tickets(details.quantity))} #{verb} ready for you.",
        "You choose the ticket type when you buy: #{types_text(details.types)}. If you have a discount, it is taken off at checkout.",
        "Buy #{these} by #{format_datetime(details.expires_at)}. After that we'll offer #{these} to the next person in line, and you'll lose your place."
      ],
      button_label: "Buy your #{word(details.quantity)} →",
      button_url: waitlist_url(event.id)
    }
  end

  defp copy(:passed_over, event, details) do
    %{
      subject: "Still waiting for #{details.quantity} tickets: #{event.title}",
      heading: "We couldn't get you all your tickets yet",
      paragraphs: [
        "A ticket became available, but you asked for #{tickets(details.quantity)} together, so it went to someone who needed fewer.",
        "You've kept your place in line. Tickets often come back one at a time, so waiting for all of them together can take a long time.",
        "If you'd be fine with fewer tickets, you can change your choice on the waitlist page. You won't lose your place."
      ],
      button_label: "Change your choice →",
      button_url: waitlist_url(event.id)
    }
  end

  defp copy(:offer_ended, event, details) do
    {why, next} = offer_ended_text(details.why, details)

    %{
      subject: "Your ticket offer has ended: #{event.title}",
      heading: "Your offer has ended",
      paragraphs: Enum.reject([why, next], &is_nil/1),
      button_label: "Go to the waitlist →",
      button_url: waitlist_url(event.id)
    }
  end

  defp copy(:ticket_sold, event, details) do
    %{
      subject: "Your ticket was sold: #{event.title}",
      heading: "Your ticket was sold",
      paragraphs:
        Enum.reject(
          [
            "Someone on the waitlist bought your ticket #{details.reference_id} (#{details.tier_name}). It no longer works at the door, and it can't be returned to you.",
            "We're refunding #{format_money(details.refund_amount)} to the card or bank account you paid with. That is what you paid, less the card processing fee of #{format_money(details.fee_withheld)}. It usually takes 5 to 10 business days to show up.",
            discount_text(details.discount)
          ],
          &is_nil/1
        ),
      button_label: "See the event →",
      button_url: event_url(event.id)
    }
  end

  defp copy(:ticket_no_longer_valid, event, details) do
    owner_name = escape(details.owner_name)

    %{
      subject: "Your ticket is no longer valid: #{event.title}",
      heading: "Your ticket is no longer valid",
      paragraphs: [
        "#{owner_name} bought you a ticket for this event (#{details.tier_name}) and has now given it up, so it won't work at the door.",
        "If you didn't expect this, please ask #{owner_name}."
      ],
      button_label: "See the event →",
      button_url: event_url(event.id)
    }
  end

  defp copy(:ticket_not_sold, event, details) do
    {subject, it_is} =
      if details.quantity == 1,
        do: {"Your ticket wasn't sold", "it is"},
        else: {"Your tickets weren't sold", "they are"}

    %{
      subject: "#{subject}: #{event.title}",
      heading: subject,
      paragraphs: [
        "The waitlist has closed and nobody on the waitlist bought your #{word(details.quantity)}, so there is no refund.",
        "#{String.capitalize(it_is)} still yours and still valid at the door."
      ],
      button_label: "See the event →",
      button_url: event_url(event.id)
    }
  end

  defp types_text(types) do
    Enum.map_join(types, ", ", fn tier ->
      price =
        if tier.price && Money.positive?(tier.price),
          do: format_money(tier.price),
          else: "free"

      "#{escape(tier.name)} (#{price})"
    end)
  end

  # Members type their own names, and templates don't escape.
  defp escape(value),
    do: value |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp choice_text(%{quantity: 1}),
    do: "We'll email you as soon as it's your turn."

  defp choice_text(%{accept_fewer: true}),
    do:
      "You said you'll take fewer if that's all there is. If you buy some of them, you keep your place until you have them all."

  defp choice_text(_details),
    do:
      "You asked for all of them together. Tickets often come back one at a time, so this can take a long time."

  defp offer_ended_text("expired", details) do
    {"You didn't buy your #{word(details.quantity)} in time, so we've offered #{them(details.quantity)} to the next person in line.",
     "You've been taken off the waitlist. If you still want to go, you can join again at the end of the line."}
  end

  defp offer_ended_text(why, details)
       when why in ["cancelled", "ended_by_admin"] do
    {"The #{word(details.quantity)} we offered you #{if details.quantity == 1, do: "is", else: "are"} no longer available. Sorry about that.",
     "You've kept your place in line, and we'll email you when there is something new."}
  end

  defp offer_ended_text("event_cancelled", _details),
    do: {"The event has been cancelled, so the waitlist is closed.", nil}

  defp offer_ended_text(_closed, _details),
    do: {"The event is about to start, so the waitlist is closed.", nil}

  defp discount_text(nil), do: nil

  defp discount_text(discount) do
    until =
      if discount.expires_at,
        do: " Use it by #{format_datetime(discount.expires_at)}.",
        else: ""

    "You also get your #{percentage(discount.discount_percentage)}% discount back. It works for one ticket of the same type at this event, and it doesn't hold a seat: to use it, join the waitlist or buy a ticket if any go back on sale.#{until}"
  end

  defp percentage(%Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp available(1), do: "A ticket is available"
  defp available(_quantity), do: "Tickets are available"

  defp tickets(1), do: "1 ticket"
  defp tickets(quantity), do: "#{quantity} tickets"

  defp word(1), do: "ticket"
  defp word(_quantity), do: "tickets"

  defp them(1), do: "it"
  defp them(_quantity), do: "them"
end
