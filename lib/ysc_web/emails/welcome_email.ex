defmodule YscWeb.Emails.WelcomeEmail do
  @moduledoc """
  Email template for the new-member welcome email.

  Sent once, 3 days after a member's first membership payment clears. Orients
  new members with a few upcoming events, an introduction to the Tahoe cabin
  (sauna, kayaks, nearby slopes) and how its seasonal booking rules work, and an
  introduction to Clear Lake (private dock, nearby wineries).
  """
  # Imported before `use`: the template compiled there calls these.
  import YscWeb.Emails.FreeNightCopy,
    only: [
      clear_lake_url: 0,
      clear_lake_photo_url: 0,
      invitation_headline: 0,
      invitation_pitch: 0,
      free_night_terms: 0
    ]

  use MjmlEEx,
    mjml_template: "templates/welcome_email.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  alias Ysc.Bookings.{Entitlements, MembershipFreeNight, Season}
  alias Ysc.Events

  import YscWeb.Emails.Helpers,
    only: [
      event_cover_image_url: 1,
      event_url: 1,
      absolute_url: 1,
      upcoming_events_url: 0,
      format_event_start_datetime: 2,
      membership_greeting_assigns: 1,
      tahoe_booking_url: 0
    ]

  def get_template_name(), do: "welcome_email"

  def get_subject(email_data \\ %{})

  def get_subject(%{free_night: true}),
    do: "Your free night at Clear Lake is waiting"

  def get_subject(_email_data), do: "Getting started at YSC"

  def prepare_email_data(user) do
    user
    |> membership_greeting_assigns()
    |> Map.merge(%{
      events: upcoming_event_cards(),
      events_url: upcoming_events_url(),
      tahoe_url: tahoe_booking_url(),
      clear_lake_url: absolute_url("/bookings/clear-lake")
    })
    |> Map.merge(free_night_assigns(user))
    |> Map.merge(tahoe_season_copy())
  end

  defp free_night_assigns(user) do
    night =
      user.id
      |> Entitlements.list_usable_for_user()
      |> Enum.find(&MembershipFreeNight.perk?/1)

    %{
      free_night: not is_nil(night),
      free_night_book_by: MembershipFreeNight.book_by(night)
    }
  end

  defp upcoming_event_cards do
    3
    |> Events.list_upcoming_events_with_preload()
    |> Enum.map(&event_render_map/1)
  end

  defp event_render_map(event) do
    %{
      title: event.title,
      date_str: format_event_start_datetime(event.start_date, event.start_time),
      location_name: event.location_name,
      url: event_url(event.id),
      image_url: event_cover_image_url(event)
    }
  end

  defp tahoe_season_copy do
    today = Ysc.ReportingPeriods.today()
    season = Season.for_date(:tahoe, today)
    buyout_allowed = Season.buyout_allowed_on_date?(:tahoe, today)

    %{
      tahoe_season_name: (season && season.name) || "the current season",
      tahoe_buyout_allowed: buyout_allowed
    }
  end
end
