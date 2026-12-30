defmodule YscWeb.WaitlistMessages do
  @moduledoc """
  Wording shared by the waitlist pages: what went wrong, and dates.
  """

  alias YscWeb.Emails.Helpers

  @doc "A sentence for an error reason from `Ysc.Waitlist` or `Ysc.Tickets`."
  def error(:membership_required),
    do: "You need an active membership to use the waitlist."

  def error(:waitlist_closed), do: "This waitlist is closed."

  def error(:not_open),
    do: "The event hasn't sold out yet, so its waitlist isn't open."

  def error(:not_waiting), do: "You're no longer on this waitlist."

  def error(:has_offer),
    do: "Buy or turn down the ticket we've offered you first."

  def error(:offer_ended),
    do: "That offer has ended, or the ticket is no longer available."

  def error(:in_checkout),
    do: "Someone is paying for this right now. Try again in a few minutes."

  def error(:checkout_payment_in_progress),
    do:
      "You have another ticket payment in progress for this event. Finish it first, or try again in a few minutes."

  def error(:member_only_not_eligible),
    do: "Your membership doesn't include these member-only tickets."

  def error(:member_only_limit_exceeded),
    do: "That's more member-only tickets than your membership allows."

  def error(:tier_purchase_limit_exceeded),
    do:
      "That's more than one person can buy of this ticket type, counting the tickets you already have."

  def error(:ticket_quantity_exceeds_limit),
    do: "That's more tickets than you can buy at once."

  def error(:purchase_limit_exceeded),
    do:
      "That's more tickets than you can buy for this event, counting the ones you already have."

  def error(:invalid_ticket_types), do: "Choose a type for every ticket."
  def error(:already_listed), do: "That ticket is already for sale."
  def error(:already_ended), do: "That ticket is no longer for sale."
  def error(:no_tickets), do: "Choose at least one ticket."
  def error(:not_found), do: "We couldn't find that. It may have just changed."
  def error(_reason), do: "Something went wrong. Please try again."

  @doc "Date and time an event starts, for a page subtitle."
  def event_starts(%{start_date: nil}), do: nil

  def event_starts(event),
    do:
      Helpers.format_event_start_datetime(
        event.start_date,
        event.start_time,
        ""
      )

  @doc "A deadline in club time."
  def time(datetime), do: Helpers.format_datetime(datetime)

  @doc "One line about a discount returned after selling a ticket."
  def discount(discount) do
    until =
      if discount.expires_at,
        do: " Use it by #{time(discount.expires_at)}.",
        else: ""

    "#{percentage(discount.discount_percentage)}% off one #{discount.ticket_tier.name} ticket, taken off at checkout.#{until}"
  end

  def percentage(%Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)
end
