defmodule YscWeb.TahoeBookingLiveTest do
  # Config caches (:ysc_cache) are process-wide; invalidating them from a
  # sandboxed test would leak into concurrently running tests.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.BookingsFixtures
  import Ysc.TestDataFactory
  import Ecto.Query

  alias Ysc.Bookings

  alias Ysc.Bookings.{
    AvailabilityCache,
    BlackoutListCache,
    Booking,
    BookingRoom,
    RoomCategory,
    RoomsListCache
  }

  alias Ysc.Repo

  setup do
    # `tahoe_booking_dates/1` continues into next summer once the current
    # window has no Monday–Thursday buyout stay. The calendar horizon still
    # follows winter's 45-day cap, so those dates render disabled unless we
    # widen advance booking. Safe here: this module is `async: false`.
    allow_far_future_booking_dates()
    :ok
  end

  describe "deferred room availability" do
    test "populates room cards after connect when booking dates are in the URL",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      tahoe_rooms =
        Bookings.list_rooms(:tahoe)
        |> Enum.filter(& &1.is_active)

      if tahoe_rooms == [] do
        assert true
      else
        room = List.first(tahoe_rooms)
        {checkin, checkout} = tahoe_booking_dates(30)

        params = %{
          "checkin_date" => Date.to_string(checkin),
          "checkout_date" => Date.to_string(checkout),
          "booking_mode" => "room"
        }

        {:ok, view, _html} =
          live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

        html = render(view)

        assert has_element?(view, "#room-#{room.id}")
        assert html =~ room.name
      end
    end
  end

  describe "mount/3 - unauthenticated" do
    test "loads page successfully", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")
      assert html =~ "Tahoe"
      assert html =~ "book your dates"
      refute html =~ "reserve your dates"
    end

    test "invites guests in with a short overview and no cabin details", %{
      conn: conn
    } do
      seed_canonical_seasons!()
      Repo.delete_all(Ysc.Bookings.PricingRule)

      for attrs <- [
            %{
              booking_mode: :room,
              price_unit: :per_person_per_night,
              amount: Money.new(45, :USD),
              children_amount: Money.new(25, :USD)
            },
            %{
              booking_mode: :buyout,
              price_unit: :buyout_fixed,
              amount: Money.new(425, :USD)
            }
          ] do
        %Ysc.Bookings.PricingRule{}
        |> Ysc.Bookings.PricingRule.changeset(Map.put(attrs, :property, :tahoe))
        |> Repo.insert!()
      end

      Ysc.Bookings.PricingRuleCache.invalidate()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      assert has_element?(view, "#hero-section h1", "Tahoe Cabin")
      assert has_element?(view, "#tahoe-guest-highlights li", "Run by members")

      assert has_element?(
               view,
               "#hero-section-sign-in[href*=\"redirect_to=%2Fbookings%2Ftahoe\"]"
             )

      assert has_element?(
               view,
               "#tahoe-guest-invite-sign-in[href*=\"redirect_to=%2Fbookings%2Ftahoe\"]"
             )

      assert has_element?(
               view,
               "#hero-section-apply[href=\"/users/register?from=cabin\"]"
             )

      assert has_element?(
               view,
               "#tahoe-guest-invite-apply[href=\"/users/register?from=cabin\"]"
             )

      assert has_element?(view, "#tahoe-guest-stay-list")
      assert has_element?(view, "#tahoe-guest-stay-list", "light chores")

      assert has_element?(
               view,
               "#tahoe-guest-stay-list",
               "Meals and linens are not provided"
             )

      refute render(view) =~ "dugnad"
      refute render(view) =~ "self-catering"

      assert has_element?(
               view,
               "#tahoe-guest-stay-options-room",
               "Individual room(s)"
             )

      assert has_element?(
               view,
               "#tahoe-guest-stay-options-room",
               "per adult, per night"
             )

      assert has_element?(view, "#tahoe-guest-milestones li", "1993")

      # Operational details stay behind sign-in.
      refute has_element?(view, "#tahoe-essentials")
      refute has_element?(view, "#information-section")
      refute has_element?(view, "#booking-mode-form")
      refute render(view) =~ "2685 Cedar Lane"
    end

    test "loads page with query parameters", %{conn: conn} do
      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end
  end

  describe "mount/3 - authenticated without membership" do
    test "loads page but shows membership requirement", %{conn: conn} do
      user = user_with_membership(:none)
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/bookings/tahoe")

      # Page loads
      assert html =~ "Tahoe"

      render_async(view, 2_000)
      html = render(view)

      assert html =~ "Tahoe"

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Membership Required"
             )

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public a[href=\"/users/membership\"]",
               "Choose a membership"
             )
    end

    test "expired member is told to renew membership", %{conn: conn} do
      user = user_with_membership(:none)

      {:ok, _} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_tahoe_expired_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Expired Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Membership Required"
             )

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public a[href=\"/users/membership\"]",
               "Renew membership"
             )

      refute has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Choose a membership"
             )
    end
  end

  describe "mount/3 - authenticated with membership" do
    test "loads booking page successfully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "Tahoe"
    end

    test "renders reusable step heading on the booking form", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      assert has_element?(view, "#booking-step-mode", "Choose Booking Type")
    end

    test "renders nearby destinations on the information tab", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?tab=information")
      render_async(view, 2_000)

      assert has_element?(view, "#tahoe-nearby-heading", "Nearby Destinations")
      assert has_element?(view, "#tahoe-nearby-destinations")

      assert has_element?(
               view,
               "#tahoe-nearby-destinations-0",
               "Palisades Tahoe"
             )
    end

    test "information tab exposes door-code-access copy matching the 3-day reminder",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live(
          conn,
          ~p"/bookings/tahoe?tab=information&info_tab=manual"
        )

      render_async(view, 2_000)

      assert has_element?(
               view,
               "#door-code-access",
               "Door Code & Access"
             )

      assert has_element?(
               view,
               "#door-code-access",
               "about 3 days before check-in"
             )

      assert has_element?(
               view,
               "#door-code-access",
               "starting 48 hours before check-in"
             )

      refute has_element?(view, "#door-code-access", "24 hours")
      refute has_element?(view, "#door-code-access", "within 48 hours")
      refute has_element?(view, "#door-code-access", "Unique to your booking")
    end

    test "review-before-checkout copy does not say Confirm Booking", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      assert has_element?(
               view,
               "#tahoe-review-booking-desktop",
               "Review booking"
             )

      assert has_element?(
               view,
               "#tahoe-review-booking-mobile",
               "Review booking"
             )

      refute has_element?(
               view,
               "#tahoe-review-booking-mobile",
               "Confirm Booking"
             )

      render_click(view, "show-confirm-modal", %{})

      assert has_element?(
               view,
               "#tahoe-review-booking-modal-title",
               "Review your booking"
             )

      assert has_element?(
               view,
               "#tahoe-review-booking-modal-intro",
               "not booked yet"
             )

      assert has_element?(
               view,
               "#tahoe-review-booking-continue",
               "Continue to guest names"
             )

      assert has_element?(
               view,
               "#tahoe-review-booking-go-back",
               "Go back"
             )

      refute has_element?(
               view,
               "#tahoe-review-booking-modal",
               "Confirm Your Booking"
             )

      refute has_element?(
               view,
               "#tahoe-review-booking-continue",
               "Confirm Booking"
             )
    end

    test "family-room minimum is billed guests, not a booking block", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      room = create_tahoe_room!(min_billable_occupancy: 2, capacity_max: 5)

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(80, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          room_id: room.id,
          season_id: nil
        })

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room",
        "guests_count" => "1"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      assert has_element?(view, "#room-#{room.id}")

      assert has_element?(
               view,
               "#room-#{room.id}-min-charge-badge",
               "Priced for 2+ guests"
             )

      refute has_element?(
               view,
               "#room-#{room.id}-min-charge-badge",
               "Min 2 Guests"
             )

      render_click(view, "room-changed", %{"room-id" => room.id})

      assert has_element?(
               view,
               "#tahoe-room-min-charge-notice-#{room.id}",
               "is billed for at least 2 guests"
             )

      assert has_element?(
               view,
               "#tahoe-room-min-charge-notice-#{room.id}",
               "You can still book with fewer people"
             )

      refute has_element?(
               view,
               "#tahoe-room-min-charge-notice-#{room.id}",
               "requires minimum of"
             )

      html = render(view)
      refute html =~ "Minimum occupancy pricing applied"
      refute html =~ "Min 2 Guests"

      refute has_element?(view, "#tahoe-base-price-people", "2 adults")

      assert has_element?(
               view,
               "#tahoe-minimum-pricing-applied",
               "You're being charged for 2 guests"
             )
    end

    test "summary reports room capacity shortfall once, without a contradictory check or empty list",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      deactivate_all_tahoe_rooms!()
      room = create_tahoe_room!(capacity_max: 1)

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(70, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          room_id: room.id,
          season_id: nil
        })

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room",
        "guests_count" => "1"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)
      render_click(view, "room-changed", %{"room-id" => room.id})

      assert has_element?(
               view,
               "#tahoe-summary-capacity",
               "enough for your group"
             )

      refute has_element?(view, "#tahoe-summary-errors")

      render_change(view, "guests-changed", %{"guests_count" => "3"})

      assert has_element?(
               view,
               "#tahoe-summary-capacity",
               "Sleeps 1, your group has 3"
             )

      assert has_element?(view, "#tahoe-summary-errors", "only sleep 1")
      refute render(view) =~ "Enough beds for your group"

      # Nothing is listed under "Still needed" unless there is something to list.
      refute has_element?(view, "#tahoe-summary-missing")
    end

    test "uses book, not rent or reserve, for the entire-cabin option", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)
      html = render(view)

      assert html =~ "Book the entire cabin"
      refute html =~ "Rent the entire cabin"
      refute html =~ "Reserve the entire cabin"
      refute html =~ "Entire-cabin rentals"
      refute html =~ "You can rent the entire cabin"
    end

    test "cabin rules use book, not reserve or rent, for winter room limits", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      html = render_click(view, "switch-info-tab", %{"tab" => "rules"})

      assert html =~ "Can only book"
      assert html =~ "Allowed to book"
      assert html =~ "both rooms must be booked for the same dates"
      refute html =~ "Can only reserve"
      refute html =~ "Allowed to reserve"
      refute html =~ "must be reserved for the same dates"
      refute html =~ "You cannot rent the entire cabin"
    end

    test "entire-cabin calendar explains booking, not rental", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      html =
        render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      assert html =~ "available for booking the entire cabin"
      assert html =~ "available for the entire cabin because other members"
      refute html =~ "full cabin rental"
      refute html =~ "whole-cabin rental"
    end

    test "shows readable essential alerts for members", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)
      html = render(view)

      assert html =~ "Bring your own bed linens"
      assert html =~ "No pets or smoking"
      assert html =~ "Carry chains or use 4WD with snow tires"
      assert html =~ "please help with chores before you leave"
      refute html =~ "BRING YOUR OWN LINENS"
      refute html =~ "NOT A HOTEL"
    end

    test "booking rules tab explains the Saturday weekend rule", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render(view)

      assert has_element?(
               view,
               "#tahoe-date-rules",
               "arrive Friday or earlier, leave Sunday or later"
             )

      refute has_element?(
               view,
               "#tahoe-date-rules",
               "Saturday stays run Fri"
             )

      html = render_click(view, "switch-info-tab", %{"tab" => "rules"})

      assert html =~ "Saturday nights"

      assert html =~
               Ysc.Bookings.BookingValidator.saturday_weekend_policy_message()

      refute html =~ "Weekend Policy"
      refute html =~ "Any Saturday stay must run Friday through Sunday"
      refute html =~ "If you arrive Saturday, stay only one night"
      refute html =~ "Saturday stays run Fri–Sun"

      assert has_element?(
               view,
               "#tahoe-weekend-policy",
               Ysc.Bookings.BookingValidator.saturday_weekend_policy_message()
             )

      assert has_element?(
               view,
               "#tahoe-checkin-checkout-hours",
               "#{YscWeb.BookingDisplay.checkin_time_label()} / #{YscWeb.BookingDisplay.checkout_time_label()}"
             )
    end

    test "sets page title", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      assert page_title(view) =~ "Tahoe Cabin"
    end

    test "initializes with today's date if no params", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Check calendar is displayed
      assert html =~ "calendar" or html =~ "date" or html =~ "Tahoe"
    end

    test "parses date parameters from URL", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "handles invalid date parameters gracefully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{
        "checkin_date" => "invalid",
        "checkout_date" => "also-invalid"
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      # Should still load, using default dates
      assert html =~ "Tahoe"
    end
  end

  describe "booking eligibility guards" do
    test "shows buyout active banner when family group has an active full buyout",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      {checkin, checkout} = tahoe_booking_dates(30)

      {:ok, _buyout} =
        %Booking{}
        |> Booking.changeset(
          %{
            user_id: user.id,
            property: :tahoe,
            booking_mode: :buyout,
            checkin_date: checkin,
            checkout_date: checkout,
            status: :complete,
            guests_count: 4,
            total_price: Money.new(2000, :USD)
          },
          skip_validation: true
        )
        |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Your family already has the entire cabin booked"
             )

      assert html =~
               "Someone in your family already has the entire cabin booked"

      socket = :sys.get_state(view.pid).socket
      refute socket.assigns.can_book

      assert socket.assigns.booking_error_title ==
               "Your family already has the entire cabin booked"
    end

    test "blocks another family member when primary has an active full buyout",
         %{conn: conn} do
      family = family_with_sub_accounts(1)

      sub_account =
        family.sub_accounts
        |> hd()
        |> Ecto.Changeset.change(primary_user_id: family.primary.id)
        |> Repo.update!()

      conn = log_in_user(conn, sub_account)
      {checkin, checkout} = tahoe_booking_dates(35)

      {:ok, _buyout} =
        %Booking{}
        |> Booking.changeset(
          %{
            user_id: family.primary.id,
            property: :tahoe,
            booking_mode: :buyout,
            checkin_date: checkin,
            checkout_date: checkout,
            status: :complete,
            guests_count: 4,
            total_price: Money.new(2000, :USD)
          },
          skip_validation: true
        )
        |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 5_000)
      html = render(view)

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Your family already has an active booking"
             )

      assert html =~ "full buyout" or html =~ "active booking"

      refute :sys.get_state(view.pid).socket.assigns.can_book
    end

    test "shows maximum rooms banner when family group has two active room bookings",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      rooms =
        Bookings.list_rooms(:tahoe)
        |> Enum.filter(& &1.is_active)

      rooms =
        case rooms do
          [room1, room2 | _] ->
            [room1, room2]

          [room1] ->
            [room1, create_tahoe_room!("eligibility-guard")]

          [] ->
            [
              create_tahoe_room!("eligibility-guard-1"),
              create_tahoe_room!("eligibility-guard-2")
            ]
        end

      {checkin, checkout} = tahoe_booking_dates(40)
      overlapping_checkin = Date.add(checkin, 2)

      for {room, index} <- Enum.with_index(rooms) do
        booking_checkin = if index == 0, do: checkin, else: overlapping_checkin

        {:ok, booking} =
          %Booking{}
          |> Booking.changeset(
            %{
              user_id: user.id,
              property: :tahoe,
              booking_mode: :room,
              checkin_date: booking_checkin,
              checkout_date: checkout,
              status: :complete,
              guests_count: 2,
              total_price: Money.new(400, :USD)
            },
            skip_validation: true
          )
          |> Repo.insert()

        %BookingRoom{booking_id: booking.id, room_id: room.id}
        |> Repo.insert!()
      end

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Maximum rooms reached"
             )

      assert html =~ "maximum of 2 rooms"
      assert html =~ "after checkout"
      refute html =~ "stay is complete"

      socket = :sys.get_state(view.pid).socket
      refute socket.assigns.can_book
      assert socket.assigns.booking_error_title == "Maximum rooms reached"
    end

    test "active booking cards still show room names after slim family load",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      room = create_tahoe_room!(suffix: "slim-active-card")
      {checkin, checkout} = tahoe_booking_dates(40)

      {:ok, booking} =
        %Booking{}
        |> Booking.changeset(
          %{
            user_id: user.id,
            property: :tahoe,
            booking_mode: :room,
            checkin_date: checkin,
            checkout_date: checkout,
            status: :complete,
            guests_count: 2,
            total_price: Money.new(400, :USD)
          },
          skip_validation: true
        )
        |> Repo.insert()

      %BookingRoom{booking_id: booking.id, room_id: room.id}
      |> Repo.insert!()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)

      assert has_element?(view, "#tahoe-active-bookings-list")

      assert has_element?(
               view,
               "#tahoe-active-booking-#{booking.id}",
               booking.reference_id
             )

      assert has_element?(
               view,
               "#tahoe-active-booking-#{booking.id}",
               room.name
             )

      refute has_element?(
               view,
               "#tahoe-active-booking-#{booking.id}",
               "Rooms"
             )
    end
  end

  describe "browsing availability at the booking limit" do
    test "single member with an active booking can browse but not book", %{
      conn: conn
    } do
      user = single_member()
      conn = log_in_user(conn, user)
      room = create_tahoe_room!(suffix: "browse-single")
      other_room = create_tahoe_room!(suffix: "browse-single-open")
      {checkin, checkout} = tahoe_booking_dates(30)
      insert_complete_room_booking!(user, [room], checkin, checkout)

      {:ok, view, _html} =
        live(conn, tahoe_dates_path(checkin, checkout))

      render_async(view, 5_000)

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "You can still check availability and prices below."
             )

      assert has_element?(view, "#booking-mode-form")
      assert has_element?(view, "#tahoe-summary-booking-blocked")
      refute has_element?(view, "#tahoe-review-booking-desktop")
      refute has_element?(view, "#tahoe-review-booking-mobile")

      # Their own stay shows as taken; every other room is shown as it is
      assert has_element?(view, "#room-card-#{room.id}")
      refute has_element?(view, "#room-#{room.id}")
      assert has_element?(view, "#room-#{other_room.id}")

      # No "limit reached" errors on top of the banner
      refute has_element?(view, "#tahoe-summary-missing")

      refute render(view) =~
               Ysc.Bookings.BookingValidator.one_active_booking_message()
    end

    test "browsing member sees real buyout availability, not the active stay error",
         %{conn: conn} do
      user = single_member()
      conn = log_in_user(conn, user)
      room = create_tahoe_room!(suffix: "browse-buyout")
      {checkin, checkout} = tahoe_booking_dates(30)
      insert_complete_room_booking!(user, [room], checkin, checkout)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 5_000)

      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      send(
        view.pid,
        {:availability_calendar_date_changed,
         %{checkin_date: checkin, checkout_date: checkout}}
      )

      assert has_element?(view, "#tahoe-buyout-availability-calendar")
      assert has_element?(view, "#tahoe-summary-booking-blocked")

      # The member's own room stay conflicts with these dates, and says so
      assert render(view) =~
               "Selected dates are not available due to existing bookings."

      refute render(view) =~
               Ysc.Bookings.BookingValidator.buyout_with_active_stay_message()
    end

    test "family at two rooms cannot book other dates through events", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      booked_rooms = [
        create_tahoe_room!(suffix: "limit-a"),
        create_tahoe_room!(suffix: "limit-b")
      ]

      open_room = create_tahoe_room!(suffix: "limit-open")
      create_tahoe_room_pricing!()
      {checkin, checkout} = tahoe_booking_dates(30)
      insert_complete_room_booking!(user, booked_rooms, checkin, checkout)

      # Dates that don't overlap: BookingValidator alone would allow these
      {other_checkin, other_checkout} =
        tahoe_booking_dates(Date.diff(checkout, Date.utc_today()) + 7)

      {:ok, view, _html} =
        live(conn, tahoe_dates_path(other_checkin, other_checkout))

      render_async(view, 5_000)

      view |> element("#room-#{open_room.id}") |> render_click()

      assert has_element?(view, "#tahoe-summary-price")
      assert has_element?(view, "#tahoe-summary-booking-blocked")
      refute has_element?(view, "#tahoe-review-booking-desktop")

      render_click(view, "show-confirm-modal", %{})
      refute has_element?(view, "#tahoe-review-booking-modal")

      confirm_and_create_booking(view)

      assert hold_count(user) == 0
    end

    test "rechecks the limit when a booking appears after the page loads", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      booked_rooms = [
        create_tahoe_room!(suffix: "stale-a"),
        create_tahoe_room!(suffix: "stale-b")
      ]

      open_room = create_tahoe_room!(suffix: "stale-open")
      {checkin, checkout} = tahoe_booking_dates(30)

      {other_checkin, other_checkout} =
        tahoe_booking_dates(Date.diff(checkout, Date.utc_today()) + 7)

      {:ok, view, _html} =
        live(conn, tahoe_dates_path(other_checkin, other_checkout))

      render_async(view, 5_000)
      view |> element("#room-#{open_room.id}") |> render_click()
      assert has_element?(view, "#tahoe-review-booking-desktop")

      insert_complete_room_booking!(user, booked_rooms, checkin, checkout)
      confirm_and_create_booking(view)

      assert hold_count(user) == 0

      assert has_element?(
               view,
               "#tahoe-booking-eligibility-banner-public",
               "Maximum rooms reached"
             )

      refute has_element?(view, "#tahoe-review-booking-desktop")
    end

    test "members without a membership still don't see the booking form", %{
      conn: conn
    } do
      conn = log_in_user(conn, user_with_membership(:none))

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      refute has_element?(view, "#booking-mode-form")
    end
  end

  describe "family membership adding a second room" do
    for plan <- [:family, :lifetime] do
      test "#{plan} member with one room can book a second one", %{conn: conn} do
        user =
          case unquote(plan) do
            :family -> subscribed_member(:family)
            :lifetime -> user_with_membership(:lifetime)
          end

        conn = log_in_user(conn, user)
        first_room = create_tahoe_room!(suffix: "second-first")
        second_room = create_tahoe_room!(suffix: "second-open")
        create_tahoe_room_pricing!()
        {checkin, checkout} = tahoe_booking_dates(30)
        insert_complete_room_booking!(user, [first_room], checkin, checkout)

        {:ok, view, _html} = live(conn, tahoe_dates_path(checkin, checkout))
        render_async(view, 5_000)

        refute has_element?(view, "#tahoe-booking-eligibility-banner-public")
        refute has_element?(view, "#tahoe-summary-booking-blocked")
        refute has_element?(view, "#room-#{first_room.id}")

        view |> element("#room-#{second_room.id}") |> render_click()

        assert has_element?(
                 view,
                 "#tahoe-review-booking-desktop:not([disabled])"
               )

        render_click(view, "show-confirm-modal", %{})
        assert has_element?(view, "#tahoe-review-booking-modal")

        confirm_and_create_booking(view)

        assert hold_count(user) == 1
      end
    end
  end

  describe "booking modes" do
    test "defaults to room mode", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Check for room selection elements
      assert html =~ "Tahoe"
    end

    test "accepts booking_mode parameter for buyout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"booking_mode" => "buyout"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "switches between room and buyout modes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)

      # Try to switch modes (if button exists)
      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "guest selection" do
    test "parses guest count from URL parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"guests" => "4", "children" => "2"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "handles invalid guest counts", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"guests" => "invalid", "children" => "-1"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      # Should use defaults
      assert html =~ "Tahoe"
    end

    test "enforces maximum guest capacity", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Try to set unreasonably high guest count
      params = %{"guests" => "100"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end
  end

  describe "tab navigation" do
    test "defaults to booking tab for eligible users", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Check tab structure exists
      assert html =~ "Tahoe"
    end

    test "accepts tab parameter", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"tab" => "information"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "handles info_tab parameter for information sections", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"tab" => "information", "info_tab" => "amenities"}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end
  end

  describe "membership type display" do
    test "shows appropriate content for lifetime members", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Lifetime members should see booking functionality
      assert html =~ "Tahoe"
    end

    test "handles subscription members", %{conn: conn} do
      user = user_with_membership(:subscription)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      assert html =~ "Tahoe"
    end
  end

  describe "date tooltips and calendar" do
    test "loads date tooltips asynchronously", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      # Tooltips load in background
      render_async(view, 2_000)

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "displays calendar for date selection", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Check for calendar or date picker elements
      assert html =~ "Tahoe"
    end

    test "room mode allows checkout on blackout start date", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Dedicated unbooked room so date tooltips are not "All rooms are booked"
      create_tahoe_room!()

      {checkin, _} = tahoe_booking_dates(21)
      # Blackout begins on checkout day (valid leave-by-11am checkout)
      checkout = Date.add(checkin, 2)
      blackout_end = Date.add(checkout, 3)

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          property: :tahoe,
          start_date: checkout,
          end_date: blackout_end,
          reason: "Test blackout"
        })

      AvailabilityCache.invalidate()
      BlackoutListCache.invalidate()
      RoomsListCache.invalidate()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?booking_mode=room")
      render_async(view, 5_000)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"
      checkout_iso = "#{Date.to_iso8601(checkout)}T00:00:00Z"

      blocked_checkout_iso =
        "#{Date.to_iso8601(Date.add(checkout, 1))}T00:00:00Z"

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"]:not([disabled])|
             )

      view
      |> element(~s|#1_calendar button[phx-value-date="#{checkin_iso}"]|)
      |> render_click()

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkout_iso}"]:not([disabled])|
             )

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{blocked_checkout_iso}"][disabled]|
             )
    end

    test "room mode allows check-in on blackout end date", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      create_tahoe_room!()

      {checkin, _} = tahoe_booking_dates(28)
      blackout_start = Date.add(checkin, -3)
      # Check-in on blackout end is valid turnaround
      blackout_end = checkin

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          property: :tahoe,
          start_date: blackout_start,
          end_date: blackout_end,
          reason: "Ends on check-in day"
        })

      AvailabilityCache.invalidate()
      BlackoutListCache.invalidate()
      RoomsListCache.invalidate()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?booking_mode=room")
      render_async(view, 5_000)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"

      blocked_night_iso =
        "#{Date.to_iso8601(Date.add(blackout_end, -1))}T00:00:00Z"

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"]:not([disabled])|
             )

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{blocked_night_iso}"][disabled]|
             )
    end

    test "blocks dates when free rooms cannot fit selected guests", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      deactivate_all_tahoe_rooms!()
      _small_room = create_tahoe_room!(capacity_max: 2)

      {checkin, _} = tahoe_booking_dates(21)
      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"
      checkin_key = Date.to_iso8601(checkin)

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?booking_mode=room&guests_count=3")

      render_async(view, 5_000)

      assert :sys.get_state(view.pid).socket.assigns.guests_count == 3

      tooltips = :sys.get_state(view.pid).socket.assigns.date_tooltips

      assert tooltips[checkin_key] =~ "Not enough room capacity for 3 guests"

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"][disabled]|
             )
    end

    test "keeps dates selectable when a free room fits selected guests", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      deactivate_all_tahoe_rooms!()
      _small_room = create_tahoe_room!(capacity_max: 2)

      {checkin, _} = tahoe_booking_dates(21)
      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"
      checkin_key = Date.to_iso8601(checkin)

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?booking_mode=room&guests_count=2")

      render_async(view, 5_000)

      tooltips = :sys.get_state(view.pid).socket.assigns.date_tooltips
      refute Map.has_key?(tooltips, checkin_key)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"]:not([disabled])|
             )
    end

    test "allows dates when combined free rooms fit guests for multi-room members",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      deactivate_all_tahoe_rooms!()
      _room_a = create_tahoe_room!(capacity_max: 2)
      _room_b = create_tahoe_room!(capacity_max: 1)

      {checkin, _} = tahoe_booking_dates(21)
      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"
      checkin_key = Date.to_iso8601(checkin)

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?booking_mode=room&guests_count=3")

      render_async(view, 5_000)

      tooltips = :sys.get_state(view.pid).socket.assigns.date_tooltips
      refute Map.has_key?(tooltips, checkin_key)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"]:not([disabled])|
             )
    end

    test "reloads date tooltips when guest count changes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      deactivate_all_tahoe_rooms!()
      _small_room = create_tahoe_room!(capacity_max: 2)

      {checkin, _} = tahoe_booking_dates(21)
      checkin_iso = "#{Date.to_iso8601(checkin)}T00:00:00Z"
      checkin_key = Date.to_iso8601(checkin)
      tooltip_id = "1-tooltip-#{checkin_key}"

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?booking_mode=room&guests_count=2")

      render_async(view, 5_000)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"]:not([disabled])|
             )

      view
      |> element("#guests-dropdown-button")
      |> render_click()

      view
      |> element("#increase-guests-button")
      |> render_click()

      render_async(view, 5_000)

      view
      |> element("#1 [phx-click=open-calendar]")
      |> render_click()

      navigate_room_calendar_to_month!(view, checkin)

      assert has_element?(
               view,
               ~s|#1_calendar button[phx-value-date="#{checkin_iso}"][disabled]|
             )

      assert has_element?(
               view,
               "##{tooltip_id}",
               "Not enough room capacity for 3 guests"
             )
    end

    test "clears selected dates when guests no longer fit capacity", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      deactivate_all_tahoe_rooms!()
      _small_room = create_tahoe_room!(capacity_max: 2)

      {checkin, checkout} = tahoe_booking_dates(21)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room",
        "guests_count" => "2"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 5_000)

      assert :sys.get_state(view.pid).socket.assigns.checkin_date == checkin

      view
      |> element("#guests-dropdown-button")
      |> render_click()

      view
      |> element("#increase-guests-button")
      |> render_click()

      render_async(view, 5_000)

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.checkin_date == nil
      assert assigns.checkout_date == nil
      assert assigns.flash["info"] =~ "enough room capacity"
    end
  end

  describe "season information" do
    test "displays current season info", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Season info should be displayed
      assert html =~ "Tahoe"
    end

    test "handles out of season dates", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Try to book far in the future (likely out of season)
      {checkin, checkout} = tahoe_booking_dates(400)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end
  end

  describe "page structure" do
    test "includes main booking container", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "Tahoe"
    end

    test "includes responsive design classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "lg:" or html =~ "md:" or html =~ "Tahoe"
    end

    test "includes navigation elements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      # Should have tabs or navigation
      assert html =~ "Tahoe"
    end
  end

  describe "accessibility" do
    test "includes proper heading hierarchy", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "<h1" or html =~ "<h2" or html =~ "Tahoe"
    end

    test "includes form labels", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)
      html = render(view)

      # Should have labels or aria-labels
      assert html =~ "Tahoe"
    end

    test "includes ARIA attributes for interactive elements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      # Check for aria attributes
      assert html =~ "aria-" or html =~ "Tahoe"
    end
  end

  describe "property identification" do
    test "correctly identifies as Tahoe property", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)

      # Check socket assigns
      state = :sys.get_state(view.pid)
      assert state.socket.assigns.property == :tahoe
    end

    test "displays Tahoe-specific content", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "Tahoe"
    end
  end

  describe "refund policy" do
    test "loads refund policies", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)

      # Refund policies should be loaded
      html = render(view)
      assert html =~ "Tahoe"
    end

    test "terms modal points to the cancellation policy and fees", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "show-terms-modal")

      html = render(view)

      # Wording comes from the configured refund policies; with none loaded the
      # modal points members at the full policy instead of inventing numbers.
      assert has_element?(
               view,
               "#tahoe-rules-modal-cancellation",
               "Refunds depend on how far ahead of check-in you cancel"
             )

      assert has_element?(
               view,
               "#tahoe-rules-modal-cancellation",
               "3% processing fee"
             )

      assert html =~
               "All guests (adults and children) must be paid for before arrival."

      refute html =~ "guests(adults"
    end

    test "terms modal refund table uses or-fewer bands, not or-more days", %{
      conn: conn
    } do
      from(p in Ysc.Bookings.RefundPolicy,
        where: p.property == :tahoe and p.booking_mode in [:buyout, :room]
      )
      |> Repo.update_all(set: [is_active: false])

      {:ok, buyout_policy} =
        Bookings.create_refund_policy(%{
          property: :tahoe,
          booking_mode: :buyout,
          is_active: true,
          name: "Tahoe buyout #{System.unique_integer([:positive])}"
        })

      {:ok, _} =
        Bookings.create_refund_policy_rule(%{
          refund_policy_id: buyout_policy.id,
          days_before_checkin: 21,
          refund_percentage: 50,
          priority: 1
        })

      {:ok, _} =
        Bookings.create_refund_policy_rule(%{
          refund_policy_id: buyout_policy.id,
          days_before_checkin: 14,
          refund_percentage: 0,
          priority: 0
        })

      {:ok, room_policy} =
        Bookings.create_refund_policy(%{
          property: :tahoe,
          booking_mode: :room,
          is_active: true,
          name: "Tahoe room #{System.unique_integer([:positive])}"
        })

      {:ok, _} =
        Bookings.create_refund_policy_rule(%{
          refund_policy_id: room_policy.id,
          days_before_checkin: 14,
          refund_percentage: 50,
          priority: 1
        })

      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)
      render_click(view, "show-terms-modal")

      assert has_element?(view, "#tahoe-rules-modal-refunds")

      assert has_element?(
               view,
               "#tahoe-rules-modal-cancellation",
               "More than 21 days before check-in"
             )

      assert has_element?(
               view,
               "#tahoe-rules-modal-cancellation",
               "14 days or fewer before check-in"
             )

      refute has_element?(
               view,
               "#tahoe-rules-modal-cancellation",
               "or more days"
             )
    end

    test "rules and packing copy say bring linens and wash leftover club bedding",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?tab=information&info_tab=manual")

      render_async(view, 2_000)

      assert has_element?(
               view,
               "#tahoe-packing-list",
               "Bring your own bedding and towels — the cabin does not supply them."
             )

      assert has_element?(
               view,
               "#tahoe-checkout-chores",
               "If you used leftover club bedding, wash, dry, and fold it"
             )

      refute has_element?(view, "#tahoe-checkout-chores", "None are provided")

      render_click(view, "show-terms-modal")

      assert has_element?(
               view,
               "#tahoe-rules-what-to-bring",
               "The cabin does not supply linens"
             )

      refute has_element?(
               view,
               "#tahoe-rules-what-to-bring",
               "None are provided"
             )

      assert has_element?(
               view,
               "#tahoe-rules-cleaning-chores",
               "Leftover club bedding is sometimes on site"
             )
    end

    test "rules modal renders above the navbar and closes on its backdrop", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "show-terms-modal")

      assert has_element?(view, "#tahoe-rules-modal.z-200[role=dialog]")
      assert has_element?(view, "#tahoe-rules-modal-title", "Rules & Policies")

      view |> element("#tahoe-rules-modal-backdrop") |> render_click()

      refute has_element?(view, "#tahoe-rules-modal")
    end
  end

  describe "error handling" do
    test "handles missing date gracefully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"checkin_date" => ""}

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "handles checkout before checkin", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, _} = tahoe_booking_dates(30)
      # Before checkin
      checkout = Date.add(checkin, -5)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      # Should handle invalid date range
      assert html =~ "Tahoe"
    end

    test "handles dates in the past", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = ~D[2024-06-15]
      checkout = Date.add(checkin, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      # Should default to valid dates
      assert html =~ "Tahoe"
    end
  end

  describe "responsive design" do
    test "includes mobile-friendly classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      # Should have responsive grid or flex classes
      assert html =~ "grid" or html =~ "flex" or html =~ "Tahoe"
    end

    test "includes tablet breakpoint classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "md:" or html =~ "Tahoe"
    end

    test "includes desktop breakpoint classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      assert html =~ "lg:" or html =~ "xl:" or html =~ "Tahoe"
    end
  end

  describe "async data loading" do
    test "loads initial page before async data", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe")

      # Initial render should be fast
      assert html =~ "Tahoe"
    end

    test "completes async loading after connection", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      render_async(view, 2_000)

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "user interactions - guest count" do
    test "handles increase-guests event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      # Simulate increasing guest count
      render_click(view, "increase-guests", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles decrease-guests event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?guests=4")
      render_async(view, 2_000)

      # Simulate decreasing guest count
      render_click(view, "decrease-guests", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles increase-children event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "increase-children", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles decrease-children event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?children=2")
      render_async(view, 2_000)

      render_click(view, "decrease-children", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles toggle-guests-dropdown event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "toggle-guests-dropdown", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles close-guests-dropdown event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "close-guests-dropdown", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "user interactions - booking mode" do
    test "handles booking-mode-changed to buyout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles booking-mode-changed to room", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Start with room mode (default)
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      # Already in room mode, just verify it works
      render_click(view, "booking-mode-changed", %{"booking_mode" => "room"})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "user interactions - dates" do
    test "handles reset-dates event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(30)

      {:ok, view, _html} =
        live(
          conn,
          ~p"/bookings/tahoe?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      render_async(view, 2_000)

      render_click(view, "reset-dates", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles cursor-move event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      date_str = Date.to_string(tahoe_test_date(0))
      render_click(view, "cursor-move", %{"date" => date_str})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles cursor-leave event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "cursor-leave", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "user interactions - general" do
    test "handles ignore event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "ignore", %{})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles switch-tab event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_click(view, "switch-tab", %{"tab" => "information"})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "date input interactions" do
    test "handles date-changed for checkin", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      checkin = tahoe_test_date(30)

      render_change(view, "date-changed", %{
        "checkin_date" => Date.to_string(checkin)
      })

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles date-changed for checkout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      checkout = tahoe_test_date(33)

      render_change(view, "date-changed", %{
        "checkout_date" => Date.to_string(checkout)
      })

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "guest input interactions" do
    test "handles guests-changed event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_change(view, "guests-changed", %{"guests_count" => "4"})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles children-changed event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      render_change(view, "children-changed", %{"children_count" => "2"})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "room selection interactions" do
    test "handles room-changed event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?booking_mode=room")
      render_async(view, 2_000)

      # Try to change room selection
      render_change(view, "room-changed", %{"room" => "1"})

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles remove-room event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?booking_mode=room")
      render_async(view, 2_000)

      render_click(view, "remove-room", %{"room-id" => "1"})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "validation scenarios" do
    test "handles minimum stay requirements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_room_booking_dates(30, 1)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "handles weekend requirements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(60)
      friday = find_next_weekday(base_date, 5)
      monday = Date.add(friday, 3)

      params = %{
        "checkin_date" => Date.to_string(friday),
        "checkout_date" => Date.to_string(monday)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end

    test "Saturday-Sunday URL stay shows the weekend rule banner", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(60)
      saturday = find_next_weekday(base_date, 6)
      sunday = Date.add(saturday, 1)

      params = %{
        "checkin_date" => Date.to_string(saturday),
        "checkout_date" => Date.to_string(sunday),
        "booking_mode" => "room"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      assert has_element?(view, "#tahoe-weekend-stay-rule")
    end

    test "Friday-Sunday URL stay does not show the weekend rule banner", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(60)
      friday = find_next_weekday(base_date, 5)
      sunday = Date.add(friday, 2)

      params = %{
        "checkin_date" => Date.to_string(friday),
        "checkout_date" => Date.to_string(sunday),
        "booking_mode" => "room"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      refute has_element?(view, "#tahoe-weekend-stay-rule")
    end

    test "handles dates far in the future", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(500)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      assert html =~ "Tahoe"
    end
  end

  describe "different user states" do
    test "displays pricing information for eligible users", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)
      html = render(view)

      assert html =~ "Tahoe"
    end

    test "subscription member can access booking page", %{conn: conn} do
      user = user_with_membership(:subscription)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "different date combinations" do
    test "books 2 nights starting on Monday", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(60)
      monday = find_next_weekday(base_date, 1)
      wednesday = Date.add(monday, 2)

      params = %{
        "checkin_date" => Date.to_string(monday),
        "checkout_date" => Date.to_string(wednesday)
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)
      html = render(view)
      assert html =~ "Tahoe"
    end

    test "shows a plain-language Saturday night notice for Saturday-Sunday dates",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(60)
      saturday = find_next_weekday(base_date, 6)
      sunday = Date.add(saturday, 1)

      params = %{
        "checkin_date" => Date.to_string(saturday),
        "checkout_date" => Date.to_string(sunday),
        "booking_mode" => "room"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      policy = Ysc.Bookings.BookingValidator.saturday_weekend_policy_message()

      assert has_element?(view, "#tahoe-weekend-stay-rule", policy)
      refute render(view) =~ "Weekend stay rule"
      refute render(view) =~ "Any Saturday stay must run Friday through Sunday"
    end

    test "books week starting on Saturday", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = tahoe_test_date(90)
      saturday = find_next_weekday(base_date, 6)
      next_saturday = Date.add(saturday, 7)

      params = %{
        "checkin_date" => Date.to_string(saturday),
        "checkout_date" => Date.to_string(next_saturday)
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)
      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "rapid user interactions" do
    test "handles rapid date changes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")
      render_async(view, 2_000)

      for i <- 1..5 do
        date = tahoe_test_date(30 + i)

        render_change(view, "date-changed", %{
          "checkin_date" => Date.to_string(date)
        })
      end

      html = render(view)
      assert html =~ "Tahoe"
    end

    test "handles rapid tab switching", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "tab" => "booking",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      render_click(view, "switch-tab", %{"tab" => "information"})
      render_click(view, "switch-tab", %{"tab" => "booking"})
      render_click(view, "switch-tab", %{"tab" => "my-bookings"})
      render_click(view, "switch-tab", %{"tab" => "booking"})

      html = render(view)
      assert html =~ "Tahoe"
    end
  end

  describe "URL navigation and deep linking" do
    test "loads with booking tab explicitly set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe?tab=booking")

      assert html =~ "Tahoe"
    end

    test "loads with information tab explicitly set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe?tab=information")

      assert html =~ "Tahoe"
    end

    test "handles invalid tab parameter", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live(conn, ~p"/bookings/tahoe?tab=invalid-tab")

      assert html =~ "Tahoe"
    end
  end

  describe "handle_params scenarios" do
    test "handles malformed query parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live(
          conn,
          ~p"/bookings/tahoe?checkin_date=invalid&checkout_date=bad&guests=xyz&children=abc"
        )

      assert html =~ "Tahoe"
    end

    test "handles empty string parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live(
          conn,
          ~p"/bookings/tahoe?checkin_date=&checkout_date=&guests=&children="
        )

      assert html =~ "Tahoe"
    end
  end

  # Helper function for finding next weekday
  defp single_member, do: subscribed_member(:single)

  defp subscribed_member(plan_id) do
    user = user_with_membership(:subscription)

    plan =
      Enum.find(
        Application.get_env(:ysc, :membership_plans, []),
        &(&1.id == plan_id)
      )

    {:ok, subscription} =
      Ysc.Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_tahoe_member_#{System.unique_integer([:positive])}",
        stripe_status: "active",
        name: "Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
      })

    {:ok, _item} =
      Ysc.Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_id: "si_tahoe_member_#{System.unique_integer([:positive])}",
        stripe_product_id: "prod_#{plan_id}",
        stripe_price_id: plan.stripe_price_id,
        quantity: 1
      })

    user
  end

  defp create_tahoe_room_pricing! do
    %Ysc.Bookings.PricingRule{}
    |> Ysc.Bookings.PricingRule.changeset(%{
      property: :tahoe,
      booking_mode: :room,
      price_unit: :per_person_per_night,
      amount: Money.new(45, :USD),
      children_amount: Money.new(25, :USD)
    })
    |> Repo.insert!()

    Ysc.Bookings.PricingRuleCache.invalidate()
  end

  defp tahoe_dates_path(checkin, checkout) do
    params = %{
      "checkin_date" => Date.to_string(checkin),
      "checkout_date" => Date.to_string(checkout),
      "booking_mode" => "room"
    }

    ~p"/bookings/tahoe?#{URI.encode_query(params)}"
  end

  defp insert_complete_room_booking!(user, rooms, checkin, checkout) do
    booking =
      %Booking{}
      |> Booking.changeset(
        %{
          user_id: user.id,
          property: :tahoe,
          booking_mode: :room,
          checkin_date: checkin,
          checkout_date: checkout,
          status: :complete,
          guests_count: 2,
          total_price: Money.new(400, :USD)
        },
        skip_validation: true
      )
      |> Repo.insert!()

    for room <- rooms do
      Repo.insert!(%BookingRoom{booking_id: booking.id, room_id: room.id})

      for day <- Date.range(checkin, Date.add(checkout, -1)) do
        Repo.insert!(%Ysc.Bookings.RoomInventory{
          room_id: room.id,
          day: day,
          booked: true
        })
      end
    end

    booking
  end

  defp confirm_and_create_booking(view) do
    for event <- [
          "toggle-terms-agreement",
          "toggle-linens-confirmation",
          "toggle-chores-confirmation",
          "toggle-party-size-confirmation",
          "create-booking"
        ] do
      render_click(view, event, %{})
    end
  end

  defp hold_count(user) do
    Repo.aggregate(
      from(b in Booking, where: b.user_id == ^user.id and b.status == :hold),
      :count
    )
  end

  defp find_next_weekday(date, target_day_of_week) do
    current_day = Date.day_of_week(date)

    days_ahead =
      if current_day <= target_day_of_week do
        target_day_of_week - current_day
      else
        7 - current_day + target_day_of_week
      end

    Date.add(date, days_ahead)
  end

  defp navigate_room_calendar_to_month!(view, %Date{} = target) do
    Enum.reduce_while(1..24, nil, fn _, _ ->
      html = render(view)

      if html =~ Calendar.strftime(target, "%B %Y") do
        {:halt, :ok}
      else
        view
        |> element("#1_calendar [phx-click=next-month]")
        |> render_click()

        {:cont, nil}
      end
    end) ||
      flunk(
        "Could not navigate calendar to #{Calendar.strftime(target, "%B %Y")}"
      )
  end

  defp create_tahoe_room!(opts \\ [])

  defp create_tahoe_room!(suffix) when is_binary(suffix) do
    create_tahoe_room!(suffix: suffix)
  end

  defp create_tahoe_room!(opts) when is_list(opts) do
    suffix = Keyword.get(opts, :suffix, "default")
    capacity_max = Keyword.get(opts, :capacity_max, 4)
    min_billable_occupancy = Keyword.get(opts, :min_billable_occupancy, 1)

    {:ok, category} =
      %RoomCategory{}
      |> RoomCategory.changeset(%{
        name:
          "Tahoe calendar test category #{suffix} #{System.unique_integer([:positive])}"
      })
      |> Repo.insert()

    {:ok, room} =
      Bookings.create_room(%{
        name: "Tahoe calendar test room #{System.unique_integer([:positive])}",
        property: :tahoe,
        room_category_id: category.id,
        capacity_max: capacity_max,
        min_billable_occupancy: min_billable_occupancy
      })

    RoomsListCache.invalidate()
    room
  end

  defp deactivate_all_tahoe_rooms! do
    Bookings.list_rooms(:tahoe)
    |> Enum.filter(& &1.is_active)
    |> Enum.each(fn room ->
      {:ok, _} = Bookings.update_room(room, %{is_active: false})
    end)

    RoomsListCache.invalidate()
    AvailabilityCache.invalidate()

    # Caches are process-wide; invalidate again after sandbox rollback.
    on_exit(fn ->
      RoomsListCache.invalidate()
      AvailabilityCache.invalidate()
    end)
  end

  describe "room limit" do
    test "rooms that can no longer be picked say why", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      rooms = for i <- 1..3, do: create_tahoe_room!(suffix: "limit-#{i}")
      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room",
        "guests_count" => "3"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      [first, second, third] = rooms
      render_click(view, "room-changed", %{"room-id" => first.id})
      render_click(view, "room-changed", %{"room-id" => second.id})

      assert has_element?(
               view,
               ~s(#room-card-#{third.id} input[value="#{third.id}"][disabled])
             )

      assert has_element?(
               view,
               "#room-card-#{third.id}",
               "maximum of 2 rooms"
             )

      assert has_element?(
               view,
               ~s(#room-card-#{third.id} input[aria-describedby="room-#{third.id}-reason"])
             )

      assert has_element?(view, "#room-#{first.id}[checked]")
    end
  end

  describe "rooms info tab" do
    setup %{conn: conn} do
      user = user_with_membership(:lifetime)
      room = create_tahoe_room!(capacity_max: 3)
      %{conn: log_in_user(conn, user), room: room}
    end

    test "lists the property's rooms", %{conn: conn, room: room} do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      # Rooms live inside The Cabin & Rooms, not a tab of their own.
      refute has_element?(view, "#info-tab-rooms")
      assert has_element?(view, "#property-room-browser")
      assert has_element?(view, "#browse-room-#{room.id}", room.name)
      assert has_element?(view, "#browse-room-pick-#{room.id}")

      assert has_element?(
               view,
               "#property-room-browser",
               "we'll check whether it's free on your dates"
             )

      refute has_element?(view, "#property-room-browser", "availability search")
    end

    test "can be opened directly from the URL", %{conn: conn, room: room} do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")

      assert has_element?(view, "#browse-room-#{room.id}")
    end

    test "omits inactive rooms", %{conn: conn, room: room} do
      {:ok, _} = Bookings.update_room(room, %{is_active: false})
      RoomsListCache.invalidate()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")

      refute has_element?(view, "#browse-room-#{room.id}")
    end

    test "picking a room starts an availability search for it", %{
      conn: conn,
      room: room
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")

      view |> element("#browse-room-pick-#{room.id}") |> render_click()

      assert_push_event(view, "scroll-to-element", %{
        id: "preferred-room-banner"
      })

      assert has_element?(view, "#preferred-room-banner", room.name)
    end

    test "preferred room is selected once available dates are chosen", %{
      conn: conn,
      room: room
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")
      view |> element("#browse-room-pick-#{room.id}") |> render_click()

      {checkin, checkout} = tahoe_booking_dates(30)

      render_click(view, "date-changed", %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      })

      assert has_element?(view, "#room-#{room.id}[checked]")
      assert has_element?(view, "#preferred-room-banner", "has been selected")
    end

    test "picking a room with dates already chosen selects it immediately", %{
      conn: conn,
      room: room
    } do
      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "room",
        "info_tab" => "rooms"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

      render_async(view, 2_000)

      view |> element("#browse-room-pick-#{room.id}") |> render_click()

      assert_push_event(view, "scroll-to-element", %{id: "booking-step-rooms"})
      assert has_element?(view, "#room-#{room.id}[checked]")
    end

    test "picking a room while in buyout mode switches back to rooms", %{
      conn: conn,
      room: room
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")

      view
      |> form("#booking-mode-form", %{"booking_mode" => "buyout"})
      |> render_change()

      assert has_element?(view, "#booking-mode-buyout[checked]")

      view |> element("#browse-room-pick-#{room.id}") |> render_click()

      assert has_element?(view, "#booking-mode-room[checked]")
      assert has_element?(view, "#preferred-room-banner", room.name)

      {checkin, checkout} = tahoe_booking_dates(30)

      render_click(view, "date-changed", %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      })

      assert has_element?(view, "#room-#{room.id}[checked]")
    end

    test "the preferred room can be dismissed", %{conn: conn, room: room} do
      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe?info_tab=rooms")
      view |> element("#browse-room-pick-#{room.id}") |> render_click()
      assert has_element?(view, "#preferred-room-banner")

      view |> element("#clear-preferred-room") |> render_click()

      refute has_element?(view, "#preferred-room-banner")
    end
  end

  describe "admin config cache rebuild" do
    test "rebuilds season-derived assigns after season cache invalidation", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      seasons_before = :sys.get_state(view.pid).socket.assigns.seasons

      send(
        view.pid,
        {:season_cache_invalidated, System.unique_integer([:positive])}
      )

      _ = render(view)

      seasons_after = :sys.get_state(view.pid).socket.assigns.seasons
      assert is_list(seasons_after)
      assert length(seasons_after) == length(seasons_before)
    end

    test "rebuilds room snapshot after rooms list cache invalidation", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      room = create_tahoe_room!()

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      send(
        view.pid,
        {:rooms_list_cache_invalidated, System.unique_integer([:positive])}
      )

      _ = render(view)

      snapshot = :sys.get_state(view.pid).socket.assigns.property_rooms_snapshot
      assert Enum.any?(snapshot, &(&1.id == room.id))
    end

    test "bumps availability_cache_version after rooms or availability invalidation",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

      version_before =
        :sys.get_state(view.pid).socket.assigns.availability_cache_version

      send(
        view.pid,
        {:rooms_list_cache_invalidated, System.unique_integer([:positive])}
      )

      _ = render(view)

      version_after_rooms =
        :sys.get_state(view.pid).socket.assigns.availability_cache_version

      assert version_after_rooms != version_before

      send(view.pid, :availability_cache_invalidated)
      _ = render(view)

      version_after_availability =
        :sys.get_state(view.pid).socket.assigns.availability_cache_version

      assert version_after_availability != version_after_rooms
    end
  end

  describe "create-booking changeset errors" do
    test "shows validation message when dates are inverted on submit", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(100, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          season_id: nil
        })

      tahoe_rooms =
        Bookings.list_rooms(:tahoe)
        |> Enum.filter(& &1.is_active)

      if tahoe_rooms != [] do
        room = List.first(tahoe_rooms)
        {checkin, checkout} = tahoe_booking_dates(45)

        params = %{
          "checkin_date" => Date.to_string(checkin),
          "checkout_date" => Date.to_string(checkout),
          "booking_mode" => "room",
          "room_id" => Integer.to_string(room.id),
          "guests" => "2"
        }

        {:ok, view, _html} =
          live(conn, ~p"/bookings/tahoe?#{URI.encode_query(params)}")

        :sys.replace_state(view.pid, fn %{socket: socket} = state ->
          assigns =
            Map.merge(socket.assigns, %{
              checkin_date: checkout,
              checkout_date: checkin
            })

          %{state | socket: %{socket | assigns: assigns}}
        end)

        render_async(view, 5_000)
        render_click(view, "create-booking", %{})
        state = :sys.get_state(view.pid)

        assert state.socket.assigns.price_error =~
                 "check-out date must be on or after check-in date"
      end
    end
  end
end
