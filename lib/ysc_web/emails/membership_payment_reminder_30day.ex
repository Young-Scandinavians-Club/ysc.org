defmodule YscWeb.Emails.MembershipPaymentReminder30Day do
  @moduledoc """
  Email template for 30-day membership payment reminder.

  Sent to users who were approved 30 days ago but haven't paid their membership dues yet.
  """
  # Imported before `use`: the template compiled there calls these.
  import YscWeb.Emails.FreeNightCopy, only: [free_night_terms: 0]

  use MjmlEEx,
    mjml_template: "templates/membership_payment_reminder_30day.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers, only: [membership_payment_reminder_data: 1]

  def get_template_name() do
    "membership_payment_reminder_30day"
  end

  def get_subject() do
    "Final reminder: Pay your membership dues to join YSC"
  end

  def prepare_email_data(user) do
    user
    |> membership_payment_reminder_data()
    |> Map.put(
      :free_night,
      Ysc.Bookings.MembershipFreeNight.signup_offer?(user)
    )
  end
end
