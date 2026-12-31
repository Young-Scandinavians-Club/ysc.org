defmodule YscWeb.HomeLiveTest do
  @moduledoc """
  Tests for HomeLive.
  """
  # System.unique_integer() is only unique per process; async tests can collide on user emails.
  # Home newsletter tests also share Hammer rate-limit state per IP.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures, only: [event_fixture: 1, ticket_tier_fixture: 1]
  import Ysc.TicketsFixtures, only: [ticket_order_fixture: 1]

  alias Ysc.Bookings
  alias Ysc.Events.Ticket
  alias Ysc.Newsletter
  alias Ysc.Posts
  alias Ysc.Repo
  alias YscWeb.NewsletterSubscribe

  # The Turnstile widget injects this field client-side; TurnstileMock accepts it.
  @turnstile_params %{"cf-turnstile-response" => "test-token"}

  describe "guest" do
    test "renders marketing home with hero and newsletter section", %{
      conn: conn
    } do
      {:ok, view, html} = live(conn, ~p"/")

      assert page_title(view) =~ "Home"
      assert html =~ "Young Scandinavians Club"
      assert has_element?(view, "#newsletter-heading")
      assert has_element?(view, "#newsletter-email")
      assert has_element?(view, "#home-cabin-tahoe")

      assert has_element?(
               view,
               "#home-cabin-tahoe-cta",
               "Learn More About Tahoe"
             )

      assert has_element?(
               view,
               "#home-cabin-clear-lake-cta",
               "Learn More About Clear Lake"
             )

      assert has_element?(view, "#home-cabin-tahoe-image")
      refute has_element?(view, "#home-quick-actions")
    end

    test "shows the live cabin rates with their unit", %{conn: conn} do
      for attrs <- [
            %{
              amount: Money.new(41, :USD),
              booking_mode: :room,
              price_unit: :per_person_per_night,
              property: :tahoe
            },
            %{
              amount: Money.new(27, :USD),
              booking_mode: :day,
              price_unit: :per_guest_per_day,
              property: :clear_lake
            }
          ] do
        {:ok, _rule} =
          %Ysc.Bookings.PricingRule{}
          |> Ysc.Bookings.PricingRule.changeset(attrs)
          |> Ysc.Repo.insert()
      end

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#home-cabin-tahoe", "$41.00")
      assert has_element?(view, "#home-cabin-tahoe", "per adult, per night")
      assert has_element?(view, "#home-cabin-clear-lake", "$27.00")

      assert has_element?(
               view,
               "#home-cabin-clear-lake",
               "per guest, per night"
             )
    end

    test "groups the club menu into About and Get involved", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#club-menu-desktop-heading-0", "About")
      assert has_element?(view, "#club-menu-desktop-heading-1", "Get involved")
      assert has_element?(view, ~s(#navbar-about-desktop a[href="/volunteer"]))
      assert has_element?(view, ~s(#navbar-about-desktop a[href="/contact"]))
      refute render(view) =~ "Club Info"
    end

    test "uses one consistent apply label and explains eligibility and cost",
         %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/")

      assert has_element?(
               view,
               "#membership-apply-link",
               "Apply for Membership"
             )

      assert has_element?(view, "#membership-apply-note", "Nothing is charged")
      assert html =~ "All Ages Are Welcome"
      refute html =~ "Become a Member"
      refute html =~ "is for Everyone"
    end

    test "accepts query params on initial load", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/?utm_source=test")

      assert page_title(view) =~ "Home"
      assert render(view) =~ "Young Scandinavians Club"
    end

    @tag process_caches: true
    test "refreshes latest news when public content cache is invalidated", %{
      conn: conn
    } do
      author = user_fixture(%{role: "admin"})
      title = "PubSub News #{System.unique_integer()}"

      {:ok, view, _html} = live(conn, ~p"/")
      render(view)

      url_name = "pubsub-news-#{System.unique_integer()}"

      assert {:ok, _post} =
               Posts.create_post(
                 %{
                   "title" => title,
                   "body" => "Body",
                   "url_name" => url_name,
                   "state" => "published",
                   "featured_post" => false,
                   "published_on" => DateTime.utc_now()
                 },
                 author
               )

      assert has_element?(view, "a[href='/posts/#{url_name}']", title)
    end

    @tag process_caches: true
    test "guest news teasers show shared reading time", %{conn: conn} do
      author = user_fixture(%{role: "admin"})
      title = "Reading Time News #{System.unique_integer()}"
      url_name = "reading-time-news-#{System.unique_integer()}"
      raw_body = "<p>" <> String.duplicate("word ", 450) <> "</p>"

      assert {:ok, post} =
               Posts.create_post(
                 %{
                   "title" => title,
                   "raw_body" => raw_body,
                   "url_name" => url_name,
                   "state" => "published",
                   "featured_post" => false,
                   "published_on" => DateTime.utc_now()
                 },
                 author
               )

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "a[href='/posts/#{url_name}']", title)

      assert has_element?(
               view,
               "#home-news-reading-time-#{post.id}",
               "2 min read"
             )
    end

    test "shows upcoming event title when an upcoming event exists", %{
      conn: conn
    } do
      event = Ysc.TestDataFactory.event_with_state(:upcoming)

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ "The Pulse of the Club"
      assert html =~ event.title
    end

    test "shows event start time on guest cards when configured", %{conn: conn} do
      event =
        event_fixture(%{
          title: "Timed Event #{System.unique_integer()}",
          start_time: ~T[18:30:00]
        })

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ event.title
      assert html =~ "6:30 PM"
    end

    test "renders upcoming event card with cover image when present", %{
      conn: conn
    } do
      user = user_fixture()

      event =
        Ysc.TestDataFactory.event_with_state(:upcoming,
          with_image: true,
          user: user
        )

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ event.title
      assert html =~ "blur-hash-image-home-event-image-#{event.id}"
    end

    test "subscribes to newsletter with valid email", %{conn: conn} do
      email = "home_news_ok_#{System.unique_integer()}@example.com"

      {:ok, view, _html} = live(conn, ~p"/")

      view
      |> form("form[phx-submit=subscribe_newsletter]", %{"email" => email})
      |> render_submit(@turnstile_params)

      html = render(view)
      # Double opt-in: the anonymous signup form no longer subscribes
      # immediately — it creates a pending record and sends a confirmation
      # email instead.
      refute Newsletter.get_subscriber_by_email(email).subscribed
      refute has_element?(view, "#newsletter-error")
      assert html =~ "Check your email"
    end

    test "lists published news posts in the latest news section", %{conn: conn} do
      author = user_fixture()
      title = "Home Latest News #{System.unique_integer()}"

      {:ok, _post} =
        %Posts.Post{}
        |> Posts.Post.new_post_changeset(%{
          title: title,
          raw_body: "<p>News body for the home page latest news block.</p>",
          preview_text: "Preview line for the news card.",
          url_name: "home-news-#{System.unique_integer()}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id
        })
        |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ "Latest News"
      assert html =~ title
    end

    test "shows happening soon bar when upcoming events exist", %{conn: conn} do
      _event = Ysc.TestDataFactory.event_with_state(:upcoming)

      Ysc.PublicContentCache.invalidate()

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#happening-soon-bar", "Happening Soon")
    end

    test "does not list cancelled events in the guest upcoming events section",
         %{
           conn: conn
         } do
      cancelled =
        Ysc.TestDataFactory.event_with_state(:cancelled,
          attrs: %{
            title: "Cancelled Home Ev #{System.unique_integer([:positive])}"
          }
        )

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      refute html =~ cancelled.title
    end
  end

  describe "holiday season (guest)" do
    setup do
      previous = Application.get_env(:ysc, :holiday_today)
      on_exit(fn -> Application.put_env(:ysc, :holiday_today, previous) end)
    end

    test "snows and shows the santa hat in December", %{conn: conn} do
      Application.put_env(:ysc, :holiday_today, ~D[2026-12-12])

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#home-snowfall[phx-hook=SnowFall]")
      assert has_element?(view, "[data-holiday=santa-hat]")
      assert has_element?(view, "footer #footer-string-lights")
    end

    test "is quiet the rest of the year", %{conn: conn} do
      Application.put_env(:ysc, :holiday_today, ~D[2026-06-12])

      {:ok, view, _html} = live(conn, ~p"/")

      refute has_element?(view, "#home-snowfall")
      refute has_element?(view, "[data-holiday=santa-hat]")
      refute has_element?(view, "#footer-string-lights")
    end
  end

  describe "logged-in user" do
    setup :register_and_log_in_user

    setup do
      previous = Application.get_env(:ysc, :holiday_today)
      on_exit(fn -> Application.put_env(:ysc, :holiday_today, previous) end)
    end

    test "greets with God Jul and snow in December", %{conn: conn, user: user} do
      Application.put_env(:ysc, :holiday_today, ~D[2026-12-20])

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#member-dashboard h1", "God Jul")

      assert has_element?(
               view,
               "#member-dashboard h1",
               String.capitalize(user.first_name)
             )

      assert has_element?(view, "#home-holiday-greeting-flair")
      assert has_element?(view, "#home-snowfall")
    end

    test "keeps the regular greeting outside December", %{conn: conn} do
      Application.put_env(:ysc, :holiday_today, ~D[2027-01-01])

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      refute has_element?(view, "#member-dashboard h1", "God Jul")
      refute has_element?(view, "#home-holiday-greeting-flair")
      refute has_element?(view, "#home-snowfall")
    end

    test "does not render guest newsletter signup for logged-in users", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)
      refute has_element?(view, "#newsletter-email")
    end

    test "renders home page for logged-in user", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert page_title(view) =~ "Home"
      assert html =~ user.email
    end

    test "loads member dashboard after async home data", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Member Dashboard"
      assert html =~ user.first_name
      assert has_element?(view, "#home-quick-action-tahoe", "Book a stay")
      assert has_element?(view, "#home-quick-action-clear-lake", "Book a stay")
      assert has_element?(view, "#home-quick-action-events", "Events")
      assert has_element?(view, "#home-quick-action-settings", "Account")
      refute has_element?(view, "#home-quick-action-expenses")
      refute has_element?(view, "#home-quick-actions", "Reserve Cabin")
      refute has_element?(view, "#home-cabin-tahoe")
    end

    test "toggles newsletter subscription from the member dashboard", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert NewsletterSubscribe.subscribed?(user.email)
      assert has_element?(view, "#home-newsletter-member-status", "Subscribed")

      view
      |> element(
        "#home-newsletter-member-status button[phx-click='toggle_newsletter_subscription']",
        "Unsubscribe"
      )
      |> render_click()

      refute NewsletterSubscribe.subscribed?(user.email)

      assert has_element?(
               view,
               "#home-newsletter-member-status",
               "Not subscribed"
             )

      view
      |> element(
        "#home-newsletter-member-status button[phx-click='toggle_newsletter_subscription']",
        "Subscribe"
      )
      |> render_click()

      assert NewsletterSubscribe.subscribed?(user.email)
      assert has_element?(view, "#home-newsletter-member-status", "Subscribed")
    end

    test "toggles event notifications from the member dashboard", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert user.event_notifications

      assert has_element?(
               view,
               "#home-event-notifications-status",
               "Event notifications on"
             )

      view
      |> element(
        "#home-event-notifications-status button[phx-click='toggle_event_notifications']",
        "Turn off"
      )
      |> render_click()

      refute Ysc.Accounts.get_user!(user.id).event_notifications

      assert has_element?(
               view,
               "#home-event-notifications-status",
               "Event notifications off"
             )

      view
      |> element(
        "#home-event-notifications-status button[phx-click='toggle_event_notifications']",
        "Turn on"
      )
      |> render_click()

      assert Ysc.Accounts.get_user!(user.id).event_notifications

      assert has_element?(
               view,
               "#home-event-notifications-status",
               "Event notifications on"
             )
    end

    test "uses Norwegian greeting when most_connected_country is Norway", %{
      conn: conn
    } do
      user = user_fixture(%{most_connected_country: "Norway"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Hallo"
      assert html =~ user.first_name
    end

    test "shows membership call-to-action when user has no active membership",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Membership Required"
      assert html =~ "Choose a membership"
      assert html =~ "choose Single or Family and pay your dues"
      refute html =~ "pick a plan"
      refute html =~ "Membership Expired"
      refute html =~ "Renew membership"
    end

    test "shows renew copy when the logged-in user's membership has lapsed", %{
      conn: conn,
      user: user
    } do
      {:ok, _} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_home_expired_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Expired Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Membership Expired"
      assert html =~ "Your membership has expired"
      assert has_element?(view, "#home-membership-cta", "Renew membership")
      refute html =~ "Choose a membership"
      refute html =~ "Get started today!"
    end

    test "shows pending review state for users awaiting board approval", %{
      conn: conn
    } do
      user = user_fixture(%{state: "pending_approval"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Application Under Review"

      assert has_element?(
               view,
               "#home-pending-review-status[href='/pending-review']",
               "View application status"
             )

      assert html =~
               "Cabin bookings and member-only tickets become available after you are approved and your membership dues are paid."

      refute html =~ "Choose a membership"
      refute html =~ "Membership Required"
      refute html =~ "Paying membership dues may still be required"
      refute html =~ "Awaiting board review"
    end

    test "shows expense report launcher for volunteer users", %{conn: conn} do
      user = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Expenses"
      assert html =~ "View reports"
      assert has_element?(view, "#home-quick-action-expenses", "View reports")
      refute has_element?(view, "#home-quick-action-events")
    end

    test "shows expense report launcher for admin users", %{conn: conn} do
      user = user_fixture(%{role: "admin"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Expenses"
      assert html =~ "View reports"
      assert has_element?(view, "#home-quick-action-expenses", "View reports")
      refute has_element?(view, "#home-quick-action-events")
    end

    test "lists upcoming events in the member community section", %{conn: conn} do
      event = Ysc.TestDataFactory.event_with_state(:upcoming)
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Upcoming Events"
      assert html =~ event.title
    end

    test "shows latest updates sidebar when posts exist", %{conn: conn} do
      author = user_fixture()
      title = "Sidebar News #{System.unique_integer()}"

      {:ok, _post} =
        %Posts.Post{}
        |> Posts.Post.new_post_changeset(%{
          title: title,
          raw_body: "<p>Sidebar story body with enough text.</p>",
          url_name: "sidebar-news-#{System.unique_integer()}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id
        })
        |> Repo.insert()

      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Latest Updates"
      assert html =~ title
    end
  end

  describe "logged-in user with itinerary data" do
    test "shows upcoming event tickets when user has confirmed tickets", %{
      conn: conn
    } do
      unique = System.unique_integer([:positive])
      event_title = "Home Slim Event #{unique}"
      tier_name = "HomeSlimTier #{unique}"

      data =
        Ysc.TestDataFactory.complete_ticket_order(
          ticket_count: 1,
          event_attrs: %{title: event_title}
        )

      hd(data.tiers)
      |> Ecto.Changeset.change(%{name: tier_name})
      |> Repo.update!()

      Enum.each(data.tickets, fn ticket ->
        ticket
        |> Ticket.status_changeset(%{status: :confirmed})
        |> Repo.update!()
      end)

      conn = log_in_user(conn, data.user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "h3", event_title)
      assert has_element?(view, "span", tier_name)
      assert has_element?(view, "#home-ticket-#{data.event.id} .border-dashed")
    end

    test "keeps event tickets for events that started but have not ended", %{
      conn: conn
    } do
      today = YscWeb.TimeZone.today()

      {user, event} =
        confirmed_ticket_event("Underway", %{
          start_date: DateTime.new!(today, ~T[00:00:00], "Etc/UTC"),
          start_time: ~T[00:00:00],
          end_date: DateTime.new!(Date.add(today, 1), ~T[00:00:00], "Etc/UTC"),
          end_time: ~T[00:00:00]
        })

      assert reservations_show_event?(conn, user, event)
    end

    test "keeps date-only event tickets for the whole day of the event", %{
      conn: conn
    } do
      today = YscWeb.TimeZone.today()

      {user, event} =
        confirmed_ticket_event("Date Only Today", %{
          start_date: DateTime.new!(today, ~T[00:00:00], "Etc/UTC"),
          start_time: nil,
          end_date: nil,
          end_time: nil
        })

      assert reservations_show_event?(conn, user, event)
    end

    test "hides event tickets once the event is over", %{conn: conn} do
      yesterday = Date.add(YscWeb.TimeZone.today(), -1)

      {user, event} =
        confirmed_ticket_event("Over", %{
          start_date: DateTime.new!(yesterday, ~T[00:00:00], "Etc/UTC"),
          start_time: ~T[10:00:00],
          end_date: nil,
          end_time: ~T[11:00:00]
        })

      refute reservations_show_event?(conn, user, event)
    end

    defp confirmed_ticket_event(title_prefix, event_attrs, user \\ nil) do
      user = user || Ysc.TestDataFactory.user_with_membership(:lifetime)

      event =
        Ysc.TestDataFactory.event_with_state(:upcoming,
          user: user,
          attrs: %{
            title: "#{title_prefix} #{System.unique_integer([:positive])}"
          }
        )

      tier = ticket_tier_fixture(%{event_id: event.id})

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :completed
        })

      order = Repo.preload(order, :tickets)

      Enum.each(order.tickets, fn ticket ->
        ticket
        |> Ticket.status_changeset(%{status: :confirmed})
        |> Repo.update!()
      end)

      # Events store a bare calendar date plus separate Pacific wall-clock
      # times, not an arbitrary UTC instant.
      {:ok, event} =
        event
        |> Ecto.Changeset.change(event_attrs)
        |> Repo.update()

      {user, event}
    end

    defp reservations_show_event?(conn, user, event) do
      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      has_element?(view, "#home-ticket-#{event.id}")
    end

    test "sorts and renders event tickets when an event has no start_date", %{
      conn: conn
    } do
      # DateDisplay.event_start_datetime/1 returns nil when start_date is
      # missing; get_event_datetime_for_sorting/1 falls back to
      # TimeZone.now() so ticket sorting doesn't crash on a malformed event.
      data = Ysc.TestDataFactory.complete_ticket_order()

      {:ok, _event} =
        data.event
        |> Ecto.Changeset.change(%{start_date: nil})
        |> Repo.update()

      conn = log_in_user(conn, data.user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert has_element?(view, "#home-reservations")
      assert html =~ data.event.title
    end

    test "lists bookings and event tickets soonest first", %{conn: conn} do
      user = Ysc.TestDataFactory.user_with_membership(:lifetime)

      booking =
        Ysc.BookingsFixtures.booking_fixture(%{user_id: user.id})
        |> Repo.preload(:rooms)

      assert {:ok, _} = Bookings.update_booking(booking, %{status: :complete})

      # Place one event a day before check-in and one a day after it.
      event_attrs = fn days ->
        %{
          start_date:
            DateTime.new!(
              Date.add(booking.checkin_date, days),
              ~T[00:00:00],
              "Etc/UTC"
            ),
          start_time: ~T[18:00:00],
          end_date: nil,
          end_time: ~T[21:00:00]
        }
      end

      {_, later_event} = confirmed_ticket_event("Later", event_attrs.(1), user)

      {_, sooner_event} =
        confirmed_ticket_event("Sooner", event_attrs.(-1), user)

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#home-itinerary-list > *")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      assert ids == [
               "home-ticket-#{sooner_event.id}",
               "home-itinerary-booking-#{booking.id}",
               "home-ticket-#{later_event.id}"
             ]
    end

    test "shows upcoming booking on the itinerary", %{conn: conn} do
      user = Ysc.TestDataFactory.user_with_membership(:lifetime)

      booking =
        Ysc.BookingsFixtures.booking_fixture(%{user_id: user.id})
        |> Repo.preload(:rooms)

      assert {:ok, _} = Bookings.update_booking(booking, %{status: :complete})

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#home-itinerary-list")
      assert has_element?(view, "#home-itinerary-booking-#{booking.id}")

      assert has_element?(
               view,
               "#home-itinerary-booking-#{booking.id}",
               booking.reference_id
             )

      assert has_element?(
               view,
               "#home-itinerary-booking-#{booking.id}",
               "Lake Tahoe"
             )
    end
  end

  describe "logged-in user with active membership" do
    setup %{conn: conn} do
      user = Ysc.TestDataFactory.user_with_membership(:lifetime)
      %{conn: log_in_user(conn, user), user: user}
    end

    test "shows a compact empty reservations bar when member has no upcoming tickets",
         %{
           conn: conn
         } do
      user = Ysc.TestDataFactory.user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(
               view,
               "#home-reservations-heading",
               "Your stays and tickets"
             )

      refute has_element?(
               view,
               "#home-reservations-heading",
               "Your Reservations"
             )

      assert has_element?(
               view,
               "#home-reservations-empty",
               "No upcoming cabin stays or event tickets."
             )

      assert has_element?(view, "#home-reservations-empty a[href='/events']")
      refute has_element?(view, "#home-reservations-loading")
    end

    test "opens and closes membership QR modal", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      view
      |> element("button", "My Membership QR")
      |> render_click()

      assert has_element?(view, "#membership-qr-modal")
      html = render(view)

      assert html =~
               "Show this at check-in so a volunteer can confirm your membership."

      refute html =~ "Show this to an admin for membership verification"

      render_click(view, "hide_membership_qr", %{})

      refute render(view) =~
               "Show this at check-in so a volunteer can confirm your membership."
    end

    test "hide_membership_qr clears modal after show_membership_qr", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      render_click(view, "show_membership_qr", %{})
      assert has_element?(view, "#membership-qr-modal")

      render_click(view, "hide_membership_qr", %{})
      refute has_element?(view, "#membership-qr-modal")
    end
  end

  describe "logged-in user with an auto-renewing subscription membership" do
    test "shows the renewal date in the browser timezone, matching the QR card",
         %{conn: conn} do
      # The renewal date shown in the auto-renew description text must use
      # the browser timezone like every other membership date on this page
      # (e.g. the "Valid Until" QR card), not silently default to Pacific.
      # Pick a UTC instant whose Eastern and Pacific calendar dates differ
      # (before the DST change, so the US-wide 3-hour offset gap applies) so
      # a Pacific default would visibly disagree with the Eastern-timezone
      # QR card.
      user = user_fixture(%{state: :active})

      {:ok, subscription} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_home_live_tz_test_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          cancel_at_period_end: false,
          current_period_end: ~U[2027-03-05 06:00:00Z]
        })

      {:ok, _item} =
        Ysc.Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_home_live_tz_test_#{System.unique_integer()}",
          stripe_product_id: "prod_home_live_tz_test",
          stripe_price_id: "price_1QfrfDIZd8GkARoBcwlNchx4",
          quantity: 1
        })

      conn =
        conn
        |> put_connect_params(%{"timezone" => "America/New_York"})
        |> log_in_user(user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      view
      |> element("button", "My Membership QR")
      |> render_click()

      html = render(view)

      assert has_element?(
               view,
               "#home-membership-renewal-date",
               "Mar 5, 2027"
             )

      assert html =~ "Mar 5, 2027"
      refute html =~ "Mar 4, 2027"
      assert html =~ "Auto-renews"
      refute html =~ "Won't auto-renew"
      refute html =~ "Auto-renewal"
      refute html =~ "club properties"
    end
  end

  describe "logged-in user with a subscription scheduled to end" do
    test "the member pass says it will not auto-renew, with the end date in the browser timezone",
         %{conn: conn} do
      # #1668 shortened paid-membership copy to "Auto-renews DATE" vs
      # "Won't auto-renew. Active until DATE". Showing the renewing sentence
      # after the member turned renewal off is a billing-facing regression.
      user = user_fixture(%{state: :active})
      ends_at = ~U[2027-03-05 06:00:00Z]

      {:ok, subscription} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_home_live_cancel_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          cancel_at_period_end: true,
          ends_at: ends_at,
          current_period_end: ends_at
        })

      {:ok, _item} =
        Ysc.Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_home_live_cancel_#{System.unique_integer()}",
          stripe_product_id: "prod_home_live_cancel",
          stripe_price_id: "price_1QfrfDIZd8GkARoBcwlNchx4",
          quantity: 1
        })

      conn =
        conn
        |> put_connect_params(%{"timezone" => "America/New_York"})
        |> log_in_user(user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(
               view,
               "#home-membership-renewal-date",
               "Mar 5, 2027"
             )

      # Unique to the scheduled-end short note; "Auto-renews DATE" is the
      # still-renewing sentence on the same date element.
      assert has_element?(view, "#home-member-pass", "Active until")
      refute has_element?(view, "#home-member-pass", "Auto-renews")
      refute render(view) =~ "Mar 4, 2027"
    end
  end

  describe "logged-in sub-account" do
    test "renders member dashboard for a family sub-account", %{conn: conn} do
      %{sub_accounts: [sub | _]} =
        Ysc.TestDataFactory.family_with_sub_accounts(1)

      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Member Dashboard"
      assert html =~ sub.first_name
    end
  end

  describe "passkey prompt" do
    test "dead render hides passkey banner until async home data confirms it",
         %{
           conn: conn
         } do
      user = user_fixture()

      conn =
        conn
        |> log_in_user(user)
        |> put_session("just_logged_in", true)

      conn = get(conn, ~p"/")
      html = html_response(conn, 200)

      refute html =~ ~s|id="passkey-prompt-banner"|
      refute html =~ "Sign in faster with Passkeys"
    end

    test "setup_passkey navigates to passkey registration", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> log_in_user(user)
        |> put_session("just_logged_in", true)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#passkey-prompt-banner")

      assert {:error, {:live_redirect, %{to: "/users/settings/passkeys/new"}}} =
               view
               |> element("#passkey-prompt-banner button", "Set up passkey")
               |> render_click()
    end

    test "dismiss_passkey_prompt hides banner", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> log_in_user(user)
        |> put_session("just_logged_in", true)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#passkey-prompt-banner")

      view
      |> element("button[aria-label='Dismiss']")
      |> render_click()

      refute has_element?(view, "#passkey-prompt-banner")
    end

    test "dismiss_passkey_prompt via Maybe later shows scheduled toast", %{
      conn: conn
    } do
      user = user_fixture()

      conn =
        conn
        |> log_in_user(user)
        |> put_session("just_logged_in", true)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#passkey-prompt-banner")

      view
      |> element("button", "Maybe later")
      |> render_click()

      refute has_element?(view, "#passkey-prompt-banner")

      html = render(view)
      assert html =~ "remind" or html =~ "30 days"
    end

    test "does not show banner when user already has a passkey", %{conn: conn} do
      user = user_fixture()
      passkey_fixture(user)

      conn =
        conn
        |> log_in_user(user)
        |> put_session("just_logged_in", true)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      refute has_element?(view, "#passkey-prompt-banner")
    end
  end

  describe "guest — marketing sections and edge cases" do
    test "does not show happening soon bar when only news exists",
         %{
           conn: conn
         } do
      draft_upcoming_published_events!()

      author = user_fixture()
      title = "News Only Home #{System.unique_integer()}"

      {:ok, _post} =
        %Posts.Post{}
        |> Posts.Post.new_post_changeset(%{
          title: title,
          raw_body: "<p>News body for the home page latest news block.</p>",
          preview_text: "Preview for the bar.",
          url_name: "news-only-home-#{System.unique_integer()}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id,
          featured_post: false
        })
        |> Repo.insert()

      # Re-draft and invalidate immediately before mount so parallel suites cannot
      # repopulate upcoming events between setup and the guest home render.
      draft_upcoming_published_events!()

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      refute has_element?(view, "#happening-soon-bar")
      assert html =~ title
    end

    test "renders Nordic Living and membership sections", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#membership-section")
      assert has_element?(view, "#membership-heading", "Membership")
      assert has_element?(view, "#membership-single", "Single")
      assert has_element?(view, "#membership-family", "Family")
      assert has_element?(view, "#membership-apply-link")
      assert render(view) =~ "Nordic Living"

      assert has_element?(
               view,
               "#home-community-eyebrow",
               "Velkommen (Welcome)"
             )

      refute has_element?(view, "#home-community-eyebrow", "Velkommen back")
    end

    test "shows guest event card with description, location, and Just Added badge",
         %{
           conn: conn
         } do
      organizer = user_fixture()
      unique = System.unique_integer([:positive])

      event =
        event_fixture(%{
          title: "Described Event #{unique}",
          description: "Unique home description #{unique} for line clamp.",
          location_name: "Nordic Hall #{unique}",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :hour)
            |> DateTime.truncate(:second),
          end_date:
            DateTime.add(DateTime.utc_now(), 3, :hour)
            |> DateTime.truncate(:second)
        })

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ event.title
      assert html =~ "Unique home description #{unique}"
      assert html =~ "Nordic Hall #{unique}"
      assert html =~ "Just Added"
    end

    test "shows Sold Out badge when the only ticket tier is fully sold", %{
      conn: conn
    } do
      organizer = user_fixture()
      buyer = Ysc.TestDataFactory.user_with_membership(:lifetime)

      # Timed upcoming event: date-only start_date values (UTC-now + a few
      # hours, no start_time) are Pacific midnight of *today* and already
      # closed for checkout after EventDateTime.starts_at/1.
      event =
        event_fixture(%{
          title: "Sold Out Home #{System.unique_integer([:positive])}",
          organizer_id: organizer.id,
          start_time: ~T[18:30:00]
        })

      tier =
        ticket_tier_fixture(%{event_id: event.id, quantity: 1, type: :paid})

      order =
        ticket_order_fixture(%{
          user: buyer,
          event: event,
          tier: tier,
          ticket_selections: %{tier.id => 1},
          status: :completed
        })

      order = Repo.preload(order, :tickets)

      Enum.each(order.tickets, fn t ->
        t |> Ticket.status_changeset(%{status: :confirmed}) |> Repo.update!()
      end)

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ event.title
      assert html =~ "Sold Out"
    end

    test "lists a post with nil preview_text in latest news (uses body-derived preview)",
         %{conn: conn} do
      author =
        user_fixture(%{
          email: "news_author_#{Ecto.UUID.generate()}@example.com"
        })

      title = "Home News No Preview #{System.unique_integer([:positive])}"

      {:ok, _post} =
        %Posts.Post{}
        |> Posts.Post.new_post_changeset(%{
          title: title,
          raw_body: "<p>Body scrub short.</p>",
          preview_text: nil,
          url_name: "home-news-raw-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now() |> DateTime.add(5, :second),
          user_id: author.id,
          featured_post: false
        })
        |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)

      assert html =~ title
    end
  end

  describe "logged-in user — greetings and loading" do
    test "shows Swedish greeting when most_connected_country is Sweden", %{
      conn: conn
    } do
      user = user_fixture(%{most_connected_country: "Sweden"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Hej"
      assert html =~ user.first_name
    end

    test "shows Finnish greeting when most_connected_country is Finland", %{
      conn: conn
    } do
      user = user_fixture(%{most_connected_country: "Finland"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Hei"
    end

    test "shows Danish greeting when most_connected_country is Denmark", %{
      conn: conn
    } do
      user = user_fixture(%{most_connected_country: "Denmark"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Hej"
    end

    test "shows Icelandic greeting when most_connected_country is Iceland", %{
      conn: conn
    } do
      user = user_fixture(%{most_connected_country: "Iceland"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Halló"
    end

    test "shows dashboard loading skeleton before async data completes", %{
      conn: conn
    } do
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/")

      assert html =~ "home-reservations-loading"
      assert html =~ "home-upcoming-events-loading"
      assert html =~ "home-notifications-loading"

      render_async(view, 5_000)
      html = render(view)
      assert html =~ "Member Dashboard"
      refute html =~ "home-reservations-loading"
      refute html =~ "home-upcoming-events-loading"
      refute html =~ "home-notifications-loading"
    end

    test "show_membership_qr is a no-op when user has no active membership", %{
      conn: conn
    } do
      user =
        Ysc.TestDataFactory.user_with_membership(:none, %{
          email: "nomem_#{Ecto.UUID.generate()}@example.com"
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      render_click(view, "show_membership_qr", %{})

      refute has_element?(view, "#membership-qr-modal")
    end
  end

  describe "logged-in user — events launcher" do
    test "account menu links straight to My Tickets", %{conn: conn} do
      user = user_fixture(%{role: "member"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(
               view,
               ~s(#account-menu-tickets[href="/users/tickets"]),
               "My Tickets"
             )
    end

    test "account menu offers install modes, hidden until the browser supports one",
         %{
           conn: conn
         } do
      user = user_fixture(%{role: "member"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(
               view,
               ~s(#account-menu-install-app[hidden][phx-hook="InstallApp"])
             )

      assert has_element?(
               view,
               "#account-menu-install-button[data-install-mode=button]"
             )

      assert has_element?(
               view,
               "#account-menu-install-ios-hint[data-install-mode=ios]"
             )
    end

    test "shows Browse Events launcher for regular members", %{conn: conn} do
      user = user_fixture(%{role: "member"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)
      html = render(view)

      assert html =~ "Browse Events"
      refute html =~ "View reports"
    end
  end

  describe "logged-in user — family and bookings" do
    test "shows other household members in the Your Family section", %{
      conn: conn
    } do
      primary = Ysc.TestDataFactory.user_with_membership(:lifetime)

      sub =
        user_fixture(%{first_name: "FamilyKid"})
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      conn = log_in_user(conn, primary)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#home-family", "Your Family")
      assert has_element?(view, "#home-family-member-#{sub.id}", "FamilyKid")
    end

    test "shows Clear Lake upcoming booking on the itinerary", %{conn: conn} do
      user = Ysc.TestDataFactory.user_with_membership(:lifetime)

      booking =
        Ysc.BookingsFixtures.booking_fixture(%{
          user_id: user.id,
          property: :clear_lake
        })
        |> Repo.preload(:rooms)

      assert {:ok, _} = Bookings.update_booking(booking, %{status: :complete})

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_async(view, 5_000)

      assert has_element?(view, "#home-itinerary-list")

      assert has_element?(
               view,
               "#home-itinerary-booking-#{booking.id}",
               booking.reference_id
             )

      assert has_element?(
               view,
               "#home-itinerary-booking-#{booking.id}",
               "Clear Lake"
             )
    end
  end

  describe "guest — marketing extras" do
    test "guest home page title and meta mention the club", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/")
      assert page_title(view) =~ "Home"
      assert html =~ "Young Scandinavians Club" or html =~ "Scandinavian"
    end

    test "guest newsletter area links to privacy policy", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)
      assert html =~ "privacy policy"
      assert html =~ ~p"/privacy-policy"
    end

    test "guest home includes a hero video asset path", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "/video/" and
               (html =~ "tahoe_hero" or html =~ "clear_lake_hero")

      assert html =~ "hero-media-stage"
      assert html =~ "hero-media-stage__inner"
      assert html =~ "hero-media-stage__bleed"
      assert html =~ "srcset="
      assert html =~ "100vw, 1920px"
    end

    test "guest home includes Nordic heritage flag row", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      html = render(view)
      assert html =~ "fi-fi" or html =~ "fi-se" or html =~ "fi-no"
      assert has_element?(view, ".grayscale")
    end
  end

  describe "guest — newsletter submit handler branches" do
    setup do
      # Reset the IP rate limit for the loopback address used by the test conn
      # so these tests don't get blocked by earlier newsletter submissions in the suite.
      :ets.delete_all_objects(Ysc.NewsletterRateLimit)
      :ok
    end

    test "subscribe_newsletter assigns error message for invalid email from server",
         %{
           conn: conn
         } do
      {:ok, view, _html} = live(conn, ~p"/")

      submit_newsletter(view, %{"email" => "notvalid"})

      assert has_element?(view, "#newsletter-error")
      assert render(view) =~ "Please enter a valid email address."
    end

    test "subscribe_newsletter shows error for disposable email domain", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      submit_newsletter(view, %{
        "email" => "test@mailinator.com"
      })

      assert has_element?(view, "#newsletter-error")
      assert render(view) =~ "Temporary email addresses are not allowed"
    end

    test "subscribe_newsletter shows error for domain with no MX records", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      stub_mx_no_records(view)

      domain = "mx-reject-#{System.unique_integer([:positive])}.example.org"

      submit_newsletter(view, %{"email" => "user@#{domain}"})

      assert has_element?(view, "#newsletter-error")
      assert render(view) =~ "email domain appears to be invalid"
    end

    test "subscribe_newsletter shows success state for valid email", %{
      conn: conn
    } do
      email = "nl_branch_ok_#{System.unique_integer([:positive])}@example.com"
      {:ok, view, _html} = live(conn, ~p"/")

      submit_newsletter(view, %{"email" => email})

      html = render(view)
      refute Newsletter.get_subscriber_by_email(email).subscribed

      assert html =~ "Check your email"
    end

    test "subscribe_newsletter shows rate-limit error on a second attempt for the same email",
         %{conn: conn} do
      email = "nl_rate_#{System.unique_integer([:positive])}@example.com"
      {:ok, view, _html} = live(conn, ~p"/")

      submit_newsletter(view, %{"email" => email})
      html = submit_newsletter(view, %{"email" => email})

      assert has_element?(view, "#newsletter-error")
      assert html =~ "Too many subscription attempts"
    end

    test "subscribe_newsletter rejects a submit without a Turnstile token", %{
      conn: conn
    } do
      test_pid = self()
      email = "nl_no_token_#{System.unique_integer([:positive])}@example.com"

      stub(TurnstileMock, :verify, fn _params, _ip ->
        flunk("Turnstile.verify must not run without a token")
      end)

      stub(TurnstileMock, :refresh, fn socket ->
        send(test_pid, :turnstile_refreshed)
        socket
      end)

      {:ok, view, _html} = live(conn, ~p"/")

      html =
        render_submit(view, "subscribe_newsletter", %{"email" => email})

      assert has_element?(view, "#newsletter-error")
      assert html =~ NewsletterSubscribe.guest_error(:turnstile)
      assert_received :turnstile_refreshed
      assert is_nil(Newsletter.get_subscriber_by_email(email))
    end

    test "subscribe_newsletter rejects a failed Turnstile check", %{conn: conn} do
      email = "nl_bad_token_#{System.unique_integer([:positive])}@example.com"

      stub(TurnstileMock, :verify, fn _params, _ip ->
        {:error, %{"error-codes" => ["invalid-input-response"]}}
      end)

      {:ok, view, _html} = live(conn, ~p"/")

      html = submit_newsletter(view, %{"email" => email})

      assert has_element?(view, "#newsletter-error")
      assert html =~ NewsletterSubscribe.guest_error(:turnstile)
      assert is_nil(Newsletter.get_subscriber_by_email(email))
    end
  end

  defp submit_newsletter(view, params) do
    render_submit(
      view,
      "subscribe_newsletter",
      Map.merge(@turnstile_params, params)
    )
  end

  defp draft_upcoming_published_events! do
    import Ecto.Query

    alias Ysc.Events.Event

    # Isolate from upcoming events left in the shared sandbox by earlier tests in this module.
    from(e in Event,
      where: e.start_date > ^DateTime.utc_now() and e.state == :published
    )
    |> Repo.update_all(set: [state: :draft])

    Ysc.PublicContentCache.invalidate()
  end
end
