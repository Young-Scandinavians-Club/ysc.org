defmodule YscWeb.Emails.WaiverInvitation do
  @moduledoc """
  Email asking one person to sign the property waiver on their phone before
  arrival. Contains that person's own single-use link.

  This template is rendered directly by
  `YscWeb.Workers.WaiverInvitationWorker` rather than through the generic
  email notifier, because the notifier persists template params (and thus the
  link) in its delivery log. Keep the link out of any persisted store.
  """
  use MjmlEEx,
    mjml_template: "templates/waiver_invitation.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  alias Ysc.Bookings.PropertyDisplay

  def get_template_name, do: "waiver_invitation"

  def get_subject(booking) do
    "Sign the waiver before your #{PropertyDisplay.short_name(booking.property)} stay - YSC"
  end

  @doc "Template variables. `sign_url` is the invitee's private link."
  def prepare_email_data(invitation, booking, sign_url, expires_at) do
    %{
      first_name: invitation.full_name |> String.split(" ", parts: 2) |> hd(),
      inviter_name: booking.user && booking.user.first_name,
      property_name: PropertyDisplay.short_name(booking.property),
      checkin_date: Calendar.strftime(booking.checkin_date, "%b %-d, %Y"),
      checkout_date: Calendar.strftime(booking.checkout_date, "%b %-d, %Y"),
      booking_reference_id: booking.reference_id,
      sign_url: sign_url,
      expires_on: format_expiry(expires_at),
      for_member: invitation.role == "member"
    }
  end

  # The cabins are on Pacific time: say when the link lapses there, not in UTC
  # (a link that expires on the evening of the 18th is already the 19th in UTC).
  defp format_expiry(%DateTime{} = expires_at) do
    expires_at
    |> YscWeb.TimeZone.shift(YscWeb.TimeZone.default())
    |> Calendar.strftime("%b %-d, %Y at %-I:%M %p %Z")
  end

  @doc "Plain-text alternative."
  def text_body(data) do
    intro =
      if data.for_member,
        do:
          "Before your stay at #{data.property_name} (#{data.checkin_date} to #{data.checkout_date}), please read and sign",
        else:
          "#{data.inviter_name || "A YSC member"} has added you to a stay at #{data.property_name} (#{data.checkin_date} to #{data.checkout_date}). Please read and sign"

    """
    Hej #{data.first_name},

    #{intro} the property rules and liability release on your phone. It takes about two minutes and saves time at the cabin.

    #{data.sign_url}

    This link is just for you: please sign for yourself only. It can be used once and expires on #{data.expires_on}. If you are a parent or legal guardian you can also sign for the children on the booking on that page.

    If you were not expecting this, you can ignore this message.

    Young Scandinavians Club
    """
  end
end
