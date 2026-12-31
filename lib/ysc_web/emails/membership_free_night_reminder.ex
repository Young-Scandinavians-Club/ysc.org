defmodule YscWeb.Emails.MembershipFreeNightReminder do
  @moduledoc """
  The one-time nudge to a new member who hasn't used their free Clear Lake
  night. Sent by `YscWeb.Workers.FreeNightReminderWorker`.
  """
  # Imported before `use`: the template compiled there calls these.
  import YscWeb.Emails.FreeNightCopy,
    only: [
      clear_lake_url: 0,
      clear_lake_photo_url: 0,
      invitation_pitch: 0,
      free_night_rules_url: 0,
      free_night_terms: 0
    ]

  use MjmlEEx,
    mjml_template: "templates/membership_free_night_reminder.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  alias Ysc.Bookings.MembershipFreeNight

  import YscWeb.Emails.Helpers, only: [membership_greeting_assigns: 1]

  def get_template_name(), do: "membership_free_night_reminder"

  def get_subject(), do: "Your free night at Clear Lake is still waiting"

  def prepare_email_data(user, night) do
    user
    |> membership_greeting_assigns()
    |> Map.put(:free_night_book_by, MembershipFreeNight.book_by(night))
    |> Map.put(:entitlement_id, night.id)
  end

  def text_body(%{first_name: first_name, free_night_book_by: book_by}) do
    """
    Hej #{first_name},

    You haven't used your free night at Clear Lake yet. It's yours until you book it, up to #{book_by}.

    #{invitation_pitch()}

    Book here and it comes off your total at checkout: #{clear_lake_url()}

    #{free_night_terms()}
    Full rules: #{free_night_rules_url()}

    This is the only reminder we'll send.

    Young Scandinavians Club
    """
  end
end
