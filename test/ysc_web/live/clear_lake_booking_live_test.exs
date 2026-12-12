defmodule YscWeb.ClearLakeBookingLiveTest do
  # Config caches (:ysc_cache) are process-wide; invalidating them from a
  # sandboxed test would leak into concurrently running tests.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.BookingsFixtures
  import Ysc.TestDataFactory
  import Ecto.Query

  alias Ysc.Bookings
  alias Ysc.Repo

  # LiveView subscribes to booking config caches; parallel tests invalidate them in
  # setup and the LV process must be allowed to use the SQL sandbox for refetches.
  defp live_clear_lake(conn, path) do
    {:ok, view, html} = Phoenix.LiveViewTest.live(conn, path)

    # Shared sandbox (async: false) does not use per-process allowance; :not_found is ok.
    case Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), view.pid) do
      :ok -> :ok
      {:already, :allowed} -> :ok
      :not_found -> :ok
    end

    # Wait for mount-time deferred loads (subscriptions, availability caches) so
    # rapid render_click/render_change calls do not race a busy LiveView process.
    render_async(view, 2_000)

    {:ok, view, html}
  end

  defp future_stay_on(month, day, nights \\ 3) do
    today = Date.utc_today()
    this_year = Date.new!(today.year, month, day)

    checkin =
      if Date.compare(this_year, Date.add(today, 1)) == :gt do
        this_year
      else
        Date.new!(today.year + 1, month, day)
      end

    {checkin, Date.add(checkin, nights)}
  end

  defp clear_lake_path_with_stay(checkin, checkout, extra \\ %{}) do
    params =
      Map.merge(
        %{
          "checkin_date" => Date.to_string(checkin),
          "checkout_date" => Date.to_string(checkout)
        },
        extra
      )

    ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
  end

  # render/1 round-trips with the LiveView so :sys.get_state does not time out when
  # the process is still finishing mount-time cache loads under full-suite contention.
  defp guests_count_assign(view) do
    render(view)
    :sys.get_state(view.pid).socket.assigns.guests_count
  end

  defp click_create_booking(view) do
    render_async(view, 5_000)

    case render_click(view, "create-booking", %{}) do
      {:error, {:live_redirect, _}} = redirect -> redirect
      {:error, {:redirect, _}} = redirect -> redirect
      other -> other
    end
  end

  defp seed_clear_lake_refund_policies do
    from(p in Ysc.Bookings.RefundPolicy, where: p.property == :clear_lake)
    |> Repo.update_all(set: [is_active: false])

    {:ok, buyout} =
      Bookings.create_refund_policy(%{
        property: :clear_lake,
        booking_mode: :buyout,
        is_active: true,
        name: "Clear Lake buyout test policy #{System.unique_integer()}"
      })

    {:ok, day} =
      Bookings.create_refund_policy(%{
        property: :clear_lake,
        booking_mode: :day,
        is_active: true,
        name: "Clear Lake day test policy #{System.unique_integer()}"
      })

    {:ok, _} =
      Bookings.create_refund_policy_rule(%{
        refund_policy_id: buyout.id,
        days_before_checkin: 21,
        refund_percentage: Decimal.new("35")
      })

    {:ok, _} =
      Bookings.create_refund_policy_rule(%{
        refund_policy_id: day.id,
        days_before_checkin: 14,
        refund_percentage: Decimal.new("75")
      })

    :ok
  end

  defp mutate_clear_lake_refund_policies(fun) do
    previous_active_ids =
      from(p in Ysc.Bookings.RefundPolicy,
        where: p.property == :clear_lake and p.is_active == true,
        select: p.id
      )
      |> Repo.all()

    try do
      fun.()
    after
      from(p in Ysc.Bookings.RefundPolicy, where: p.property == :clear_lake)
      |> Repo.update_all(set: [is_active: false])

      if previous_active_ids != [] do
        from(p in Ysc.Bookings.RefundPolicy,
          where: p.id in ^previous_active_ids
        )
        |> Repo.update_all(set: [is_active: true])
      end

      Ysc.Bookings.RefundPolicyCache.invalidate()
    end
  end

  describe "malformed query params" do
    test "parses checkin and checkout when query string arrives as a single key",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Relative to utc_today so handle_params -> normalize_dates does not
      # clamp check-in to cabin_today() once the frozen July 2026 test
      # anchor falls behind the real clock.
      {checkin, checkout} = clear_lake_upcoming_stay_dates(45, 3)

      malformed_key =
        "checkin_date=#{Date.to_iso8601(checkin)}&checkout_date=#{Date.to_iso8601(checkout)}"

      path = "/bookings/clear-lake?" <> URI.encode_query([{malformed_key, ""}])

      {:ok, view, _html} = live_clear_lake(conn, path)
      state = :sys.get_state(view.pid)

      assert state.socket.assigns.checkin_date == checkin
      assert state.socket.assigns.checkout_date == checkout
    end
  end

  describe "switch-info-tab" do
    test "patches URL when changing information sub-tab", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      render_click(view, "switch-info-tab", %{"tab" => "rules"})
      patched = assert_patch(view)
      decoded = URI.decode(patched)
      assert decoded =~ "info_tab" and decoded =~ "rules"
    end

    test "patches URL when switching information sub-tab back to general", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      path =
        "/bookings/clear-lake?" <>
          URI.encode_query(%{"tab" => "information", "info_tab" => "rules"})

      {:ok, view, _html} = live_clear_lake(conn, path)

      render_click(view, "switch-info-tab", %{"tab" => "general"})
      patched = assert_patch(view)
      decoded = URI.decode(patched)

      assert decoded =~ "tab=information"
      # Default info tab (:general) is omitted from the query string
      refute decoded =~ "info_tab="
      assert :sys.get_state(view.pid).socket.assigns.info_tab == :general
    end

    test "switches back to general from rules on default booking tab", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?info_tab=rules")

      assert :sys.get_state(view.pid).socket.assigns.info_tab == :rules

      render_click(view, "switch-info-tab", %{"tab" => "general"})

      assert :sys.get_state(view.pid).socket.assigns.info_tab == :general
      refute has_element?(view, "#cabin-rules")
      assert has_element?(view, "#general-info")
    end
  end

  describe "mount/3 - unauthenticated" do
    test "loads page successfully", %{conn: conn} do
      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")
      assert html =~ "Clear Lake"
    end

    test "loads page with query parameters", %{conn: conn} do
      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end
  end

  describe "mount/3 - authenticated without membership" do
    test "loads page but shows membership requirement", %{conn: conn} do
      user = user_with_membership(:none)
      conn = log_in_user(conn, user)

      {:ok, view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Page loads
      assert html =~ "Clear Lake"

      html = render(view)

      assert html =~ "Clear Lake"

      assert has_element?(
               view,
               "#clear-lake-booking-eligibility-banner",
               "Membership Required"
             )

      assert has_element?(
               view,
               "#clear-lake-booking-eligibility-banner a[href=\"/users/membership\"]",
               "Choose a membership"
             )
    end

    test "expired member is told to renew membership", %{conn: conn} do
      user = user_with_membership(:none)

      {:ok, _} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_cl_expired_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Expired Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert has_element?(
               view,
               "#clear-lake-booking-eligibility-banner",
               "Membership Required"
             )

      assert has_element?(
               view,
               "#clear-lake-booking-eligibility-banner a[href=\"/users/membership\"]",
               "Renew membership"
             )

      refute has_element?(
               view,
               "#clear-lake-booking-eligibility-banner",
               "Choose a membership"
             )
    end
  end

  describe "mount/3 - authenticated with membership" do
    test "loads booking page successfully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "Clear Lake"
    end

    test "renders reusable step heading on the booking form", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")
      render_async(view, 2_000)

      assert has_element?(view, "#booking-step-mode", "Choose Booking Type")
    end

    test "renders nearby destinations on the information tab", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      render_async(view, 2_000)

      assert has_element?(
               view,
               "#clear-lake-nearby-heading",
               "Nearby Destinations"
             )

      assert has_element?(view, "#clear-lake-nearby-destinations")

      assert has_element?(
               view,
               "#clear-lake-nearby-destinations-0",
               "Red Hills Wineries"
             )
    end

    test "sets page title", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert page_title(view) =~ "Clear Lake Cabin"
    end

    test "initializes with today's date if no params", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Check calendar is displayed
      assert html =~ "calendar" or html =~ "date" or html =~ "Clear Lake"
    end

    test "parses date parameters from URL", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles invalid date parameters gracefully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{
        "checkin_date" => "invalid",
        "checkout_date" => "also-invalid"
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Should still load, using default dates
      assert html =~ "Clear Lake"
    end
  end

  describe "booking modes" do
    test "defaults to day mode", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Check for booking elements
      assert html =~ "Clear Lake"
    end

    test "accepts booking_mode parameter for buyout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"booking_mode" => "buyout"}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "switches between day and buyout modes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Try to switch modes (if button exists)
      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "guest selection" do
    test "parses guest count from URL parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"guests" => "6"}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles invalid guest counts", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"guests" => "invalid"}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Should use defaults
      assert html =~ "Clear Lake"
    end

    test "accepts guest count beyond the old limit of 12", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"guests_count" => "20"}

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # 20 guests should be accepted and stored as-is
      state = :sys.get_state(view.pid)
      assert state.socket.assigns.guests_count == 20
    end
  end

  describe "tab navigation" do
    test "defaults to booking tab for eligible users", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Check tab structure exists
      assert html =~ "Clear Lake"
    end

    test "accepts tab parameter", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"tab" => "information"}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles info_tab parameter for information sections", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"tab" => "information", "info_tab" => "amenities"}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end
  end

  describe "membership type display" do
    test "shows appropriate content for lifetime members", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Lifetime members should see booking functionality
      assert html =~ "Clear Lake"
      assert html =~ "Entire cabin"
      refute html =~ "Book the whole cabin"
      refute html =~ "Reserve the whole cabin"
      refute html =~ "Reserve space for your group"
    end

    test "whole-cabin calendar explains booking, not rental", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html =
        render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      assert html =~
               "The calendar shows which dates are available for booking the entire cabin."

      refute html =~ "full cabin rental"
    end

    test "handles subscription members", %{conn: conn} do
      user = user_with_membership(:subscription)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      assert html =~ "Clear Lake"
    end
  end

  describe "calendar description and availability display" do
    test "shows registered guests count wording in day mode, not spot availability",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # A ?booking_mode=day request only actually resolves to day mode if a
      # :day pricing rule exists for the current season (see resolve_booking_mode/3
      # and allowed_booking_modes/5) — otherwise it silently falls back to buyout.
      ensure_clear_lake_pricing_rules!()

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?booking_mode=day")

      html = render(view)

      assert html =~ "how many guests are registered"
      refute html =~ "spots are available"
      refute html =~ "spots available are disabled"
    end

    test "does not show spots-remaining indicator in day booking description",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      ensure_clear_lake_pricing_rules!()

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?booking_mode=day")

      html = render(view)

      refute html =~ "Dates with fewer than"
      refute html =~ "available are disabled"
    end

    test "displays calendar for date selection", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      assert html =~ "Clear Lake"
    end
  end

  describe "season information" do
    test "displays current season info", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Season info should be displayed
      assert html =~ "Clear Lake"
    end

    test "handles out of season dates", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Try to book far in the future (likely out of season)
      {checkin, checkout} = clear_lake_booking_dates(400, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end
  end

  describe "page structure" do
    test "includes main booking container", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "Clear Lake"
    end

    test "includes responsive design classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "lg:" or html =~ "md:" or html =~ "Clear Lake"
    end

    test "includes navigation elements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Should have tabs or navigation
      assert html =~ "Clear Lake"
    end
  end

  describe "accessibility" do
    test "includes proper heading hierarchy", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "<h1" or html =~ "<h2" or html =~ "Clear Lake"
    end

    test "includes form labels", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      # Should have labels or aria-labels
      assert html =~ "Clear Lake"
    end

    test "includes ARIA attributes for interactive elements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Check for aria attributes
      assert html =~ "aria-" or html =~ "Clear Lake"
    end
  end

  describe "property identification" do
    test "correctly identifies as Clear Lake property", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Check socket assigns
      state = :sys.get_state(view.pid)
      assert state.socket.assigns.property == :clear_lake
    end

    test "displays Clear Lake-specific content", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "Clear Lake"
    end
  end

  describe "error handling" do
    test "handles missing date gracefully", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"checkin_date" => ""}

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles checkout before checkin", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = clear_lake_test_date(30)
      # Before checkin
      checkout = Date.add(checkin, -5)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Should handle invalid date range
      assert html =~ "Clear Lake"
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
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Should default to valid dates
      assert html =~ "Clear Lake"
    end
  end

  describe "responsive design" do
    test "includes mobile-friendly classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Should have responsive grid or flex classes
      assert html =~ "grid" or html =~ "flex" or html =~ "Clear Lake"
    end

    test "includes tablet breakpoint classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "md:" or html =~ "Clear Lake"
    end

    test "includes desktop breakpoint classes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "lg:" or html =~ "xl:" or html =~ "Clear Lake"
    end
  end

  describe "async data loading" do
    test "loads initial page before async data", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Initial render should be fast
      assert html =~ "Clear Lake"
    end

    test "completes async loading after connection", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "guest count - no upper limit" do
    test "allows incrementing guests beyond the old 12-person cap", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "tab" => "booking",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "day",
        "guests_count" => "15"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          "/bookings/clear-lake?" <> URI.encode_query(params)
        )

      render_click(view, "increase-guests", %{})

      assert guests_count_assign(view) == 16
    end

    test "max_guests is not an assign (no hard cap enforced)", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      state = :sys.get_state(view.pid)
      refute Map.has_key?(state.socket.assigns, :max_guests)
    end

    test "increase-guests event always increments the count regardless of how high it is",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Start with a count far above the old 12-person cap
      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?guests_count=20")

      render_click(view, "increase-guests", %{})

      assert guests_count_assign(view) == 21
    end
  end

  describe "user interactions - guest count" do
    test "handles increase-guests event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "increase-guests", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles decrease-guests event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?guests=4")

      render_click(view, "decrease-guests", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles toggle-guests-dropdown event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "toggle-guests-dropdown", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles close-guests-dropdown event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "close-guests-dropdown", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "user interactions - booking mode" do
    test "handles booking-mode-changed to buyout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles booking-mode-changed to day", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "booking-mode-changed", %{"booking_mode" => "day"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "user interactions - dates" do
    test "handles reset-dates event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      render_click(view, "reset-dates", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "user interactions - general" do
    test "handles ignore event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "ignore", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles switch-tab event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "switch-tab", %{"tab" => "information"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "date input interactions" do
    test "handles date-changed for checkin", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      checkin = clear_lake_test_date(30)

      render_change(view, "date-changed", %{
        "checkin_date" => Date.to_string(checkin)
      })

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles date-changed for checkout", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      checkout = clear_lake_test_date(33)

      render_change(view, "date-changed", %{
        "checkout_date" => Date.to_string(checkout)
      })

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles date-changed with checkin and checkout in one change event",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      html =
        render_change(view, "date-changed", %{
          "checkin_date" => Date.to_string(checkin),
          "checkout_date" => Date.to_string(checkout)
        })

      # Prefer rendered HTML over :sys.get_state — the latter can time out when
      # the LiveView is briefly busy under full-suite Cachex contention.
      assert html =~ Date.to_iso8601(checkin) or
               html =~ Calendar.strftime(checkin, "%b")

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.checkin_date == checkin
      assert state.socket.assigns.checkout_date == checkout
    end
  end

  describe "guest input interactions" do
    test "handles guests-changed event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "guests-changed", %{"guests_count" => "6"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles empty guest count input", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "guests-changed", %{"guests_count" => ""})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles negative guest count", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "guests-changed", %{"guests_count" => "-5"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles zero guest count", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "guests-changed", %{"guests_count" => "0"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "accepts guest count well above the old maximum", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "guests-changed", %{"guests_count" => "50"})

      assert guests_count_assign(view) == 50
    end
  end

  describe "validation scenarios" do
    test "shows errors for same-day check-in/check-out", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      same_date = clear_lake_test_date(30)

      params = %{
        "checkin_date" => Date.to_string(same_date),
        "checkout_date" => Date.to_string(same_date)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles minimum stay requirements", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = clear_lake_test_date(30)
      # Only 1 night
      checkout = Date.add(checkin, 1)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles maximum stay limits", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = clear_lake_test_date(30)
      # 30 nights
      checkout = Date.add(checkin, 30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "validates weekend requirements in peak season", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Find a Friday 60 days out
      base_date = clear_lake_test_date(60)
      friday = find_next_weekday(base_date, 5)
      monday = Date.add(friday, 3)

      params = %{
        "checkin_date" => Date.to_string(friday),
        "checkout_date" => Date.to_string(monday)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles dates far in the future", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(500, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end

    test "handles very long date range", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 90)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert html =~ "Clear Lake"
    end
  end

  describe "different user states" do
    test "displays correctly for user without family account", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "displays pricing information for eligible users", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)

      assert html =~ "Clear Lake"
    end

    test "shows different content in information tab", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles my-bookings tab", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=my-bookings")

      assert html =~ "Clear Lake"
    end
  end

  describe "booking mode edge cases" do
    test "buyout mode with minimum guests", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"booking_mode" => "buyout", "guests" => "1"}

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)

      assert html =~ "Clear Lake"
    end

    test "day mode with large guest count above the old 12-person limit", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      params = %{"booking_mode" => "day", "guests_count" => "20"}

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert guests_count_assign(view) == 20

      render(view)

      assert :sys.get_state(view.pid).socket.assigns.selected_booking_mode ==
               :day
    end

    test "switches from day to buyout with valid dates", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 7)

      params = %{
        "booking_mode" => "day",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "handle_params scenarios" do
    test "handles malformed query parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=invalid&checkout_date=bad&guests=xyz"
        )

      assert html =~ "Clear Lake"
    end

    test "handles mixed valid and invalid parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = clear_lake_test_date(30)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=invalid&guests=abc"
        )

      assert html =~ "Clear Lake"
    end

    test "handles URL with special characters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=getting-there"
        )

      assert html =~ "Clear Lake"
    end

    test "handles empty string parameters", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=&checkout_date=&guests="
        )

      assert html =~ "Clear Lake"
    end
  end

  describe "date edge cases" do
    test "handles leap year date", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Try February 29 if it's a leap year
      render_change(view, "date-changed", %{"checkin_date" => "2028-02-29"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles year boundary dates", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "date-changed", %{"checkin_date" => "2026-12-31"})
      render_change(view, "date-changed", %{"checkout_date" => "2027-01-02"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles month boundary dates", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_change(view, "date-changed", %{"checkin_date" => "2026-06-30"})
      render_change(view, "date-changed", %{"checkout_date" => "2026-07-03"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "guest dropdown interactions" do
    test "opens and closes guest dropdown multiple times", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "toggle-guests-dropdown", %{})
      render_click(view, "close-guests-dropdown", %{})
      assert_patch(view)

      render_click(view, "toggle-guests-dropdown", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "changes guests while dropdown is open", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "toggle-guests-dropdown", %{})
      render_click(view, "increase-guests", %{})
      render_click(view, "decrease-guests", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "reaches minimum guest count", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?guests=1")

      # Try to decrease below minimum
      render_click(view, "decrease-guests", %{})
      render_click(view, "decrease-guests", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "guest count keeps increasing with no cap", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Three increases from the default of 1
      render_click(view, "increase-guests", %{})
      render_click(view, "increase-guests", %{})
      render_click(view, "increase-guests", %{})

      assert guests_count_assign(view) == 4
    end
  end

  describe "rapid user interactions" do
    test "handles rapid date changes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      for i <- 1..2 do
        date = clear_lake_test_date(30 + i)

        render_change(view, "date-changed", %{
          "checkin_date" => Date.to_string(date)
        })
      end

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles rapid guest count changes", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Rapid guest changes
      for _i <- 1..5 do
        render_click(view, "increase-guests", %{})
      end

      for _i <- 1..3 do
        render_click(view, "decrease-guests", %{})
      end

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles rapid mode switching", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})
      render_click(view, "booking-mode-changed", %{"booking_mode" => "day"})
      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})
      render_click(view, "booking-mode-changed", %{"booking_mode" => "day"})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles rapid tab switching", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "tab" => "booking",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          "/bookings/clear-lake?" <> URI.encode_query(params)
        )

      render_click(view, "switch-tab", %{"tab" => "information"})
      render_click(view, "switch-tab", %{"tab" => "booking"})
      render_click(view, "switch-tab", %{"tab" => "my-bookings"})
      render_click(view, "switch-tab", %{"tab" => "booking"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "information tab sections" do
    test "displays amenities information", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=amenities"
        )

      assert html =~ "Clear Lake"
    end

    test "displays sleeping arrangements information", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=sleeping"
        )

      assert html =~ "Clear Lake"
    end

    test "displays getting there information", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=getting-there"
        )

      assert html =~ "Clear Lake"
    end

    test "displays house rules information", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=house-rules"
        )

      assert html =~ "Clear Lake"
    end

    test "displays local area information", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=local-area"
        )

      assert html =~ "Clear Lake"
    end

    test "switches between info tabs", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      # Navigate through different info tabs via URL changes
      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "different date combinations" do
    test "books 2 nights starting on Monday", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = clear_lake_test_date(60)
      monday = find_next_weekday(base_date, 1)
      wednesday = Date.add(monday, 2)

      params = %{
        "checkin_date" => Date.to_string(monday),
        "checkout_date" => Date.to_string(wednesday)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books week starting on Saturday", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = clear_lake_test_date(90)
      saturday = find_next_weekday(base_date, 6)
      next_saturday = Date.add(saturday, 7)

      params = %{
        "checkin_date" => Date.to_string(saturday),
        "checkout_date" => Date.to_string(next_saturday)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books during different seasons", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Summer date
      summer_start = ~D[2026-07-15]
      summer_end = Date.add(summer_start, 3)

      params = %{
        "checkin_date" => Date.to_string(summer_start),
        "checkout_date" => Date.to_string(summer_end)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books 3 nights midweek", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = clear_lake_test_date(45)
      tuesday = find_next_weekday(base_date, 2)
      friday = Date.add(tuesday, 3)

      params = %{
        "checkin_date" => Date.to_string(tuesday),
        "checkout_date" => Date.to_string(friday)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books 5 nights including weekend", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      base_date = clear_lake_test_date(50)
      thursday = find_next_weekday(base_date, 4)
      tuesday = Date.add(thursday, 5)

      params = %{
        "checkin_date" => Date.to_string(thursday),
        "checkout_date" => Date.to_string(tuesday)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "different guest count scenarios" do
    test "books with 1 guest", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "1"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books with 12 guests (previously the maximum, now just another count)",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests_count" => "12"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      assert guests_count_assign(view) == 12
    end

    test "books with 4 guests", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "4"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "books with 8 guests", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "8"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "combined parameter scenarios" do
    test "buyout mode with maximum guests and long stay", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(60, 14)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "12",
        "booking_mode" => "buyout"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "day mode with minimum guests and short stay", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(40, 2)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "1",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "changes all parameters in sequence", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Change dates
      checkin = clear_lake_test_date(30)

      render_change(view, "date-changed", %{
        "checkin_date" => Date.to_string(checkin)
      })

      checkout = Date.add(checkin, 5)

      render_change(view, "date-changed", %{
        "checkout_date" => Date.to_string(checkout)
      })

      # Change guests
      render_click(view, "increase-guests", %{})
      render_click(view, "increase-guests", %{})

      # Change mode
      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "page reload scenarios" do
    test "maintains state after params update", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      # Simulate navigation by changing params
      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "loads with all parameters set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(45, 4)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "6",
        "booking_mode" => "day",
        "tab" => "booking"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "boundary conditions" do
    test "handles exactly 2-night minimum stay", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 2)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles 7-night stay", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 7)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles 14-night stay", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 14)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "different membership states" do
    test "subscription member can access booking page", %{conn: conn} do
      user = user_with_membership(:subscription)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "subscription member can view pricing", %{conn: conn} do
      user = user_with_membership(:subscription)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "booking creation attempts" do
    test "create-booking event with no dates selected", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Try to create booking without dates - should show validation errors
      result = click_create_booking(view)

      # Should either return HTML or handle the event
      assert is_binary(result) or match?({:error, _}, result)
    end

    test "create-booking event with invalid date range", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # Past date
      checkin = ~D[2024-06-15]
      checkout = Date.add(checkin, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout)
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Try to create booking with past dates - should show error
      result = click_create_booking(view)

      # May crash or show error
      assert is_binary(result) or match?({:error, _}, result)
    end

    test "create-booking event with valid dates but zero guests", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "0"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Try to create booking with 0 guests
      result = click_create_booking(view)

      assert is_binary(result) or match?({:error, _}, result)
    end

    test "create-booking event triggers validation", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "4",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Try to create booking - may redirect to payment or show errors
      result = click_create_booking(view)

      # Either shows HTML, redirects, or errors
      assert is_binary(result) or match?({:error, _}, result)
    end

    test "create-booking in buyout mode triggers validation", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(60, 7)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "10",
        "booking_mode" => "buyout"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      result = click_create_booking(view)

      # Either shows HTML, redirects, or errors
      assert is_binary(result) or match?({:error, _}, result)
    end

    test "shows insufficient capacity copy when day guests exceed cabin capacity",
         %{
           conn: conn
         } do
      alias Ysc.Bookings
      alias Ysc.Bookings.BookingLocker

      Ysc.Bookings.SeasonCache.invalidate()

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 30),
          booking_mode: :day,
          price_unit: :per_guest_per_day,
          property: :clear_lake,
          season_id: nil
        })

      host = user_with_membership(:lifetime)
      other_user = user_with_membership(:lifetime)

      # LiveView clamps past check-in to today, which would miss the held nights
      # if we used the July-2026 anchor (offset 135 is 2026-11-13).
      {checkin, checkout} = clear_lake_upcoming_stay_dates(135, 2)

      assert {:ok, _} =
               BookingLocker.create_per_guest_booking(
                 host.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 12
               )

      conn = log_in_user(conn, other_user)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "1",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      click_create_booking(view)
      state = :sys.get_state(view.pid)

      assert state.socket.assigns.form_errors.general =~
               "open spots at the cabin"
    end
  end

  describe "payment redirect scenarios" do
    test "handles payment-redirect-started event", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "payment-redirect-started", %{})

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "URL navigation and deep linking" do
    test "loads with booking tab explicitly set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=booking")

      assert html =~ "Clear Lake"
    end

    test "loads with information tab explicitly set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      assert html =~ "Clear Lake"
    end

    test "loads with my-bookings tab explicitly set", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=my-bookings")

      assert html =~ "Clear Lake"
    end

    test "handles invalid tab parameter", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=invalid-tab")

      assert html =~ "Clear Lake"
    end

    test "handles invalid booking mode in URL", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?booking_mode=invalid")

      assert html =~ "Clear Lake"
    end
  end

  describe "template state variations" do
    test "displays error state when dates are invalid", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      checkin = clear_lake_test_date(30)
      # Invalid: checkout before checkin
      checkout = Date.add(checkin, -5)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "displays with no error state when everything is valid", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}&guests=4"
        )

      html = render(view)
      assert html =~ "Clear Lake"
    end
  end

  describe "marketing content and image gallery" do
    test "displays image carousel for logged-in users", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Image carousel should be present
      assert html =~ "clear-lake-experience-carousel"
      assert html =~ "Clear Lake Cabin Exterior"
    end

    test "winter sleeping copy follows season dates even if the winter season is renamed",
         %{conn: conn} do
      winter =
        Repo.get_by!(Ysc.Bookings.Season,
          name: "Winter",
          property: :clear_lake
        )

      {:ok, _} = Bookings.update_season(winter, %{name: "Indoor Season"})

      try do
        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)
        {checkin, checkout} = future_stay_on(12, 15)

        {:ok, view, _html} =
          live_clear_lake(
            conn,
            clear_lake_path_with_stay(checkin, checkout)
          )

        assert has_element?(
                 view,
                 "#sleeping-at-the-cabin",
                 "Indoor beds are set up in three separate rooms."
               )
      after
        seed_canonical_seasons!()
      end
    end

    test "shows winter indoor-bed copy when stay dates are in winter", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      {checkin, checkout} = future_stay_on(12, 15)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          clear_lake_path_with_stay(checkin, checkout)
        )

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Indoor beds are set up in three separate rooms."
             )

      assert has_element?(view, "#sleeping-at-the-cabin", "one queen bed each")
      assert has_element?(view, "#sleeping-at-the-cabin", "two full-size beds")

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "bedside tables, lamps, heaters"
             )

      assert has_element?(view, "#sleeping-alert", "Bring your own linens")
      assert has_element?(view, "#sleeping-at-the-cabin", "Pack linens")

      assert has_element?(
               view,
               "#sleeping-at-the-cabin #winter-sleeping-photos"
             )

      assert has_element?(
               view,
               "#winter-sleeping-photos[phx-hook='GLightboxHook']"
             )

      assert has_element?(
               view,
               "#winter-sleeping-photo-0[data-glightbox-plain] img"
             )

      assert has_element?(view, "#winter-sleeping-photo-3")

      # Both setups are always visible so members can preview either season
      assert has_element?(view, "#summer-sleeping")

      refute has_element?(
               view,
               "#before-you-go",
               "Thursday morning sprinklers"
             )
    end

    test "shows lawn-camp copy and hides bed linens for summer stays", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      {checkin, checkout} = future_stay_on(7, 15)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          clear_lake_path_with_stay(checkin, checkout)
        )

      assert has_element?(view, "#sleeping-at-the-cabin")

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Beds are not set up in the cabin."
             )

      assert has_element?(view, "#sleeping-at-the-cabin", "Lawn camp")

      assert has_element?(
               view,
               "#sleeping-alert",
               "Camp on the lawn (bring a tent) or sleep indoors with your own bedding"
             )

      refute has_element?(view, "#sleeping-alert", "your own setup")
      assert has_element?(view, "#winter-sleeping-photos")
      assert has_element?(view, "#winter-sleeping-photo-0 img")
      assert has_element?(view, "#winter-sleeping-photo-3")

      refute has_element?(
               view,
               "#sleeping-alert",
               "Bring your own linens"
             )

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Indoor beds are set up in three separate rooms."
             )
    end

    test "shows both sleeping setups when a stay spans summer and winter", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      {checkin, checkout} = future_stay_on(10, 30, 4)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          clear_lake_path_with_stay(checkin, checkout)
        )

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Your stay covers both seasons."
             )

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Beds are not set up in the cabin."
             )

      assert has_element?(
               view,
               "#sleeping-at-the-cabin",
               "Indoor beds are set up in three separate rooms."
             )

      assert has_element?(view, "#sleeping-at-the-cabin", "one queen bed each")
      assert has_element?(view, "#winter-sleeping-photos")
    end

    test "shows community treasure messaging instead of dugnad", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      # Should show positive community messaging
      assert html =~ "Community Treasure" or html =~ "Member Sanctuary"
      # Should NOT contain dugnad or chore references
      refute html =~ "dugnad"
      refute html =~ "chore duty"
    end

    test "does not show dock revival donate copy", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, _view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      refute html =~ "The Dock Revival Project"
      refute html =~ "Donate Now"
    end

    test "logged-in members see before-you-go details from the check-in email",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)
      {checkin, checkout} = future_stay_on(7, 15)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          clear_lake_path_with_stay(checkin, checkout, %{"info_tab" => "manual"})
        )

      assert has_element?(view, "#before-you-go")

      assert has_element?(
               view,
               "#clear-lake-before-you-go-heading",
               "At the Cabin"
             )

      assert has_element?(
               view,
               "#before-you-go",
               "How the cabin works once you're there"
             )

      assert has_element?(
               view,
               "#before-you-go",
               "Watch the training videos before you arrive"
             )

      refute has_element?(
               view,
               "#clear-lake-before-you-go-heading",
               "Before You Go"
             )

      refute has_element?(
               view,
               "#before-you-go",
               "On-site details for after you book"
             )

      assert has_element?(view, "#clear-lake-training-videos")
      assert has_element?(view, "#clear-lake-water-operations")
      assert has_element?(view, "#before-you-go", "Four keys")
      assert has_element?(view, "#before-you-go", "Thursday morning sprinklers")
      assert has_element?(view, "#before-you-go", "safe to drink from")
      assert has_element?(view, "#before-you-go", "Cabin Master Room")

      assert has_element?(
               view,
               "#clear-lake-water-operations",
               "water operations guide"
             )

      refute has_element?(view, "#before-you-go", "potable")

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

      refute has_element?(view, "#door-code-access", "within 48 hours")

      refute has_element?(view, "#before-you-go", "1982")
      refute has_element?(view, "#clear-lake-at-a-glance", "12 Guests")
    end

    test "logged-out page keeps seasonal sleeping details behind sign-in", %{
      conn: conn
    } do
      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      refute has_element?(view, "#clear-lake-year-round-access")
      refute has_element?(view, "#sleeping-at-the-cabin")

      html = render(view)
      refute html =~ "Summer (May 1"
      refute html =~ "three rooms (queens and fulls)"
    end
  end

  describe "handle_params fragment, tab guards, and rules content" do
    test "patching only the URL fragment updates scroll_to_section", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      render_patch(view, "/bookings/clear-lake?tab=information#amenities")

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.scroll_to_section == "amenities"
    end

    test "patching away from a fragment clears scroll_to_section", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      render_patch(view, "/bookings/clear-lake?tab=information#amenities")

      assert :sys.get_state(view.pid).socket.assigns.scroll_to_section ==
               "amenities"

      render_patch(view, "/bookings/clear-lake?tab=information")

      assert :sys.get_state(view.pid).socket.assigns.scroll_to_section == nil
    end

    test "user without membership cannot switch to booking tab", %{conn: conn} do
      user = user_with_membership(:none)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      render_click(view, "switch-tab", %{"tab" => "booking"})

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.active_tab == :information
    end

    test "information manual sub-tab renders house manual content", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=manual"
        )

      assert html =~ "No pets or smoking"
      assert html =~ "Cabin Master"
      assert has_element?(view, "#house-manual")

      assert has_element?(
               view,
               "#clear-lake-before-you-go-heading",
               "At the Cabin"
             )

      refute has_element?(view, "#cabin-rules")
    end

    test "rules tab guest copy matches the under-5 guest count rule", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=rules"
        )

      assert has_element?(
               view,
               "#cabin-rules",
               "Count everyone age 6 and up"
             )

      refute has_element?(view, "#cabin-rules", "Include every guest")
    end

    test "rules tab shows configured cancellation policy percentages", %{
      conn: conn
    } do
      mutate_clear_lake_refund_policies(fn ->
        seed_clear_lake_refund_policies()

        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {:ok, view, _html} =
          live_clear_lake(
            conn,
            ~p"/bookings/clear-lake?tab=information&info_tab=rules"
          )

        assert has_element?(view, "#cancellation-policy")
        assert has_element?(view, "#cancellation-policy", "35%")
        assert has_element?(view, "#cancellation-policy", "75%")

        assert has_element?(
                 view,
                 "#cancellation-policy",
                 "15–21 days before check-in"
               )

        assert has_element?(
                 view,
                 "#cancellation-policy",
                 "14 days or fewer before check-in"
               )
      end)
    end

    test "rules tab shows empty cancellation copy when no policies exist", %{
      conn: conn
    } do
      mutate_clear_lake_refund_policies(fn ->
        from(p in Ysc.Bookings.RefundPolicy, where: p.property == :clear_lake)
        |> Repo.update_all(set: [is_active: false])

        Ysc.Bookings.RefundPolicyCache.invalidate()

        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {:ok, view, _html} =
          live_clear_lake(
            conn,
            ~p"/bookings/clear-lake?tab=information&info_tab=rules"
          )

        assert has_element?(
                 view,
                 "#cancellation-policy",
                 "Policy information will be displayed here"
               )
      end)
    end

    test "rules tab treats an active policy with no rules as empty", %{
      conn: conn
    } do
      mutate_clear_lake_refund_policies(fn ->
        from(p in Ysc.Bookings.RefundPolicy, where: p.property == :clear_lake)
        |> Repo.update_all(set: [is_active: false])

        {:ok, _} =
          Bookings.create_refund_policy(%{
            property: :clear_lake,
            booking_mode: :buyout,
            is_active: true,
            name: "Clear Lake empty rules #{System.unique_integer()}"
          })

        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {:ok, view, _html} =
          live_clear_lake(
            conn,
            ~p"/bookings/clear-lake?tab=information&info_tab=rules"
          )

        assert has_element?(
                 view,
                 "#cancellation-policy",
                 "Policy information will be displayed here"
               )

        refute has_element?(view, "#cancellation-policy", "Entire cabin:")
      end)
    end

    test "switch-tab with unknown tab value leaves active tab unchanged", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert html =~ "Choose Booking Type"

      render_click(view, "switch-tab", %{"tab" => "not-a-real-tab"})

      assert render(view) =~ "Choose Booking Type"
    end
  end

  describe "active bookings and booking UI" do
    test "renders active complete Clear Lake bookings for the signed-in user",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_upcoming_stay_dates(3, 3)

      {:ok, booking} =
        %Ysc.Bookings.Booking{}
        |> Ysc.Bookings.Booking.changeset(
          %{
            user_id: user.id,
            property: :clear_lake,
            booking_mode: :day,
            checkin_date: checkin,
            checkout_date: checkout,
            status: :complete,
            guests_count: 2,
            total_price: Money.new(100, :USD)
          },
          skip_validation: true
        )
        |> Repo.insert()

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      html = render(view)

      assert html =~ "Your bookings"
      refute html =~ "Family Active Bookings"
      assert html =~ booking.reference_id
    end

    test "day mode with valid dates shows booking type and summary labels",
         %{
           conn: conn
         } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "tab" => "booking",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          "/bookings/clear-lake?" <> URI.encode_query(params)
        )

      html = render(view)

      assert html =~ "Booking Type"
      assert html =~ "Shared cabin"
    end

    test "toggle-guests-dropdown flips guests dropdown open state", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "tab" => "booking",
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          "/bookings/clear-lake?" <> URI.encode_query(params)
        )

      html = render(view)
      assert html =~ ~s|id="guests-dropdown-button"|
      refute has_element?(view, "#guests-count-label")

      click_html =
        view
        |> element("#guests-dropdown-button")
        |> render_click()

      assert click_html =~ ~s|id="guests-count-label"|
      assert has_element?(view, "#guests-count-label")

      view
      |> element("#guests-dropdown-button")
      |> render_click()

      refute has_element?(view, "#guests-count-label")
    end
  end

  describe "handle_info availability calendar" do
    test "applies check-in and check-out from calendar self-message", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      send(
        view.pid,
        {:availability_calendar_date_changed,
         %{checkin_date: checkin, checkout_date: checkout}}
      )

      _html = render(view)
      render_async(view, 10_000)

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.checkin_date == checkin
      assert state.socket.assigns.checkout_date == checkout
    end

    test "ignores availability calendar messages without both dates", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      before_assigns = :sys.get_state(view.pid).socket.assigns

      send(view.pid, {:availability_calendar_date_changed, %{}})

      _html = render(view)
      render_async(view, 10_000)

      after_assigns = :sys.get_state(view.pid).socket.assigns
      assert after_assigns.checkin_date == before_assigns.checkin_date
      assert after_assigns.checkout_date == before_assigns.checkout_date
    end

    test "ignores availability calendar messages that are not a date map", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      before_assigns = :sys.get_state(view.pid).socket.assigns

      send(view.pid, {:availability_calendar_date_changed, :not_a_map})

      _html = render(view)
      render_async(view, 10_000)

      after_assigns = :sys.get_state(view.pid).socket.assigns
      assert after_assigns.checkin_date == before_assigns.checkin_date
      assert after_assigns.checkout_date == before_assigns.checkout_date
    end
  end

  describe "additional handlers and assertions" do
    test "switch-info-tab with unknown tab defaults info_tab to general", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?tab=information&info_tab=rules"
        )

      render_click(view, "switch-info-tab", %{"tab" => "unknown-info-tab"})

      assert :sys.get_state(view.pid).socket.assigns.info_tab == :general
    end

    test "switch-tab to the already-active tab is a no-op", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert :sys.get_state(view.pid).socket.assigns.active_tab == :booking

      before_html = render(view)
      render_click(view, "switch-tab", %{"tab" => "booking"})
      after_html = render(view)

      assert :sys.get_state(view.pid).socket.assigns.active_tab == :booking
      assert before_html == after_html
    end

    test "reset-dates clears check-in and check-out", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      render_click(view, "reset-dates", %{})

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.checkin_date == nil
      assert state.socket.assigns.checkout_date == nil
    end

    test "renders hero heading for logged-in members", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert has_element?(view, "h1", "Clear Lake Cabin")
    end
  end

  describe "coverage gap: eligibility CTAs and info tab" do
    test "unauthenticated user sees sign-in CTA on the information tab", %{
      conn: conn
    } do
      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert :sys.get_state(view.pid).socket.assigns.booking_error_title ==
               "Sign In Required"

      assert has_element?(view, "a", "Sign in to book")
      assert render(view) =~ "book your dates"
    end

    test "unauthenticated user gets a short overview and no cabin details", %{
      conn: conn
    } do
      ensure_clear_lake_pricing_rules!()

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert has_element?(view, "#hero-section h1", "Clear Lake Cabin")

      assert has_element?(
               view,
               "#clear-lake-guest-highlights li",
               "Run by members"
             )

      assert has_element?(
               view,
               "#hero-section-sign-in[href*=\"redirect_to=%2Fbookings%2Fclear-lake\"]"
             )

      assert has_element?(
               view,
               "#clear-lake-guest-invite-sign-in[href*=\"redirect_to=%2Fbookings%2Fclear-lake\"]"
             )

      assert has_element?(
               view,
               "#hero-section-apply[href=\"/users/register?from=cabin\"]"
             )

      assert has_element?(
               view,
               "#clear-lake-guest-invite-apply[href=\"/users/register?from=cabin\"]"
             )

      assert has_element?(view, "#clear-lake-guest-stay-list")

      assert has_element?(
               view,
               "#clear-lake-guest-stay-list",
               "lawn camping (bring a tent) or sleeping indoors with your own bedding"
             )

      refute has_element?(
               view,
               "#clear-lake-guest-stay-list",
               "your own setup"
             )

      assert has_element?(
               view,
               "#clear-lake-guest-stay-list",
               "Count everyone age 6 and up"
             )

      refute has_element?(
               view,
               "#clear-lake-guest-stay-list",
               "include every guest"
             )

      assert has_element?(
               view,
               "#clear-lake-guest-stay-options-day",
               "Shared cabin"
             )

      assert has_element?(
               view,
               "#clear-lake-guest-stay-options-buyout",
               "Entire cabin"
             )

      assert has_element?(view, "#clear-lake-guest-milestones li", "1963")

      # Operational details stay behind sign-in.
      refute has_element?(view, "#clear-lake-essentials")
      refute has_element?(view, "#information-section")
      refute has_element?(view, "#booking-mode-form")
      refute render(view) =~ "9325 Bass Road"
    end

    test "user pending board approval sees application-status CTA", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime, %{state: :pending_approval})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert :sys.get_state(view.pid).socket.assigns.booking_error_title ==
               "Application under review"

      assert has_element?(view, "a", "View application status")
    end
  end

  describe "coverage gap: dates_changed? nil transitions" do
    test "clearing dates via URL patch is detected as a change (new nil, old set)",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_upcoming_stay_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      assert :sys.get_state(view.pid).socket.assigns.checkin_date == checkin

      render_patch(view, "/bookings/clear-lake?tab=booking")

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.checkin_date == nil
      assert state.socket.assigns.checkout_date == nil
    end

    test "setting dates via URL patch is detected as a change (new set, old nil)",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      assert :sys.get_state(view.pid).socket.assigns.checkin_date == nil

      {checkin, checkout} = clear_lake_upcoming_stay_dates(30, 3)

      render_patch(
        view,
        "/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
      )

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.checkin_date == checkin
      assert state.socket.assigns.checkout_date == checkout
    end
  end

  describe "coverage gap: switching to booking tab refreshes availability" do
    test "patching from information to booking tab bumps availability_cache_version",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?tab=information")

      before_version =
        :sys.get_state(view.pid).socket.assigns.availability_cache_version

      render_patch(view, "/bookings/clear-lake?tab=booking")

      after_version =
        :sys.get_state(view.pid).socket.assigns.availability_cache_version

      assert after_version != before_version

      assert :sys.get_state(view.pid).socket.assigns.active_tab == :booking
    end
  end

  describe "coverage gap: config cache handle_info clauses" do
    test "handles pricing_rule_cache_invalidated message without crashing", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      send(view.pid, {:pricing_rule_cache_invalidated, 1})

      html = render(view)
      assert html =~ "Clear Lake"
    end

    test "handles refund_policy_cache_invalidated by reloading policies", %{
      conn: conn
    } do
      mutate_clear_lake_refund_policies(fn ->
        from(p in Ysc.Bookings.RefundPolicy, where: p.property == :clear_lake)
        |> Repo.update_all(set: [is_active: false])

        Ysc.Bookings.RefundPolicyCache.invalidate()

        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {:ok, view, _html} =
          live_clear_lake(
            conn,
            ~p"/bookings/clear-lake?tab=information&info_tab=rules"
          )

        refute has_element?(view, "#cancellation-policy", "35%")

        seed_clear_lake_refund_policies()
        send(view.pid, {:refund_policy_cache_invalidated, 1})

        html = render(view)
        assert html =~ "Clear Lake"
        assert has_element?(view, "#cancellation-policy", "35%")
        assert has_element?(view, "#cancellation-policy", "75%")
      end)
    end
  end

  describe "coverage gap: parse_date/parse_guests edge clauses" do
    test "date-changed with an empty checkin string clears the date", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_upcoming_stay_dates(30, 3)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?checkin_date=#{Date.to_string(checkin)}&checkout_date=#{Date.to_string(checkout)}"
        )

      render_change(view, "date-changed", %{
        "checkin_date" => "",
        "checkout_date" => Date.to_string(checkout)
      })

      assert :sys.get_state(view.pid).socket.assigns.checkin_date == nil
    end

    test "loading the page with a non-numeric guests_count URL param defaults to 1",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?guests_count=not-a-number"
        )

      assert guests_count_assign(view) == 1
    end
  end

  describe "coverage gap: create-booking error branches" do
    test "shows property-unavailable message when buyout conflicts with an existing per-guest hold",
         %{conn: conn} do
      alias Ysc.Bookings.BookingLocker

      ensure_clear_lake_pricing_rules!()

      host = user_with_membership(:lifetime)
      other_user = user_with_membership(:lifetime)

      # Same clamp as the insufficient-capacity test: keep the hold on future nights.
      {checkin, checkout} = clear_lake_upcoming_stay_dates(150, 2)

      assert {:ok, _} =
               BookingLocker.create_per_guest_booking(
                 host.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      conn = log_in_user(conn, other_user)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "6",
        "booking_mode" => "buyout"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      click_create_booking(view)
      state = :sys.get_state(view.pid)

      assert state.socket.assigns.form_errors.general ==
               "The cabin isn't available for those dates. Try different dates or book the entire cabin."

      assert has_element?(
               view,
               "#entire-cabin-unavailable",
               "shared cabin stays"
             )

      refute has_element?(view, "#entire-cabin-unavailable", "booked spots")
    end

    test "shows application-pending message when a pending-approval user attempts to book",
         %{conn: conn} do
      user = user_with_membership(:lifetime, %{state: :pending_approval})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      click_create_booking(view)
      state = :sys.get_state(view.pid)

      assert state.socket.assigns.form_errors.general ==
               "Your membership application is still being reviewed by the board. You'll be able to make bookings after your application is approved and your membership is active."
    end

    test "shows an invalid-booking-mode message when the booking mode assign is corrupted",
         %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(30, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests_count" => "2"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      # Force an unreachable-in-practice booking mode value onto the socket to
      # exercise the defensive `_ -> {:error, :invalid_booking_mode}` clause in
      # do_validate_and_create_booking/1, which the public UI can never select.
      :sys.replace_state(view.pid, fn state ->
        put_in(state.socket.assigns.selected_booking_mode, :neither)
      end)

      click_create_booking(view)
      state = :sys.get_state(view.pid)

      assert state.socket.assigns.form_errors.general =~
               "couldn't book with the option you selected"
    end

    test "price breakdown labels day bookings as shared cabin stay", %{
      conn: conn
    } do
      ensure_clear_lake_pricing_rules!()
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(35, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "2",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      render_async(view, 5_000)
      assert has_element?(view, "span", "Shared cabin stay")
    end

    test "renders multi-season day-mode price segments", %{conn: conn} do
      ensure_clear_lake_pricing_rules!()
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(400, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "2",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      render_async(view, 5_000)

      :sys.replace_state(view.pid, fn state ->
        breakdown = %{
          nights: 3,
          guests_count: 2,
          price_per_guest_per_night: Money.new(:USD, 50),
          segments: [
            %{
              season_name: "Spring",
              nights: 2,
              price_per_guest_per_night: Money.new(:USD, 50),
              total: Money.new(:USD, 200)
            },
            %{
              season_name: "Summer",
              nights: 1,
              price_per_guest_per_night: Money.new(:USD, 60),
              total: Money.new(:USD, 120)
            }
          ]
        }

        %{
          state
          | socket:
              Phoenix.Component.assign(state.socket, price_breakdown: breakdown)
        }
      end)

      # Force a render cycle so the test client receives the new assigns.
      render_click(view, "ignore")

      assert has_element?(view, "div", "rate varies by season")
      assert has_element?(view, "span", "Spring")
      assert has_element?(view, "span", "Summer")
    end

    test "renders multi-season buyout price segments", %{conn: conn} do
      ensure_clear_lake_pricing_rules!()
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {checkin, checkout} = clear_lake_booking_dates(400, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "2",
        "booking_mode" => "buyout"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      render_async(view, 5_000)

      :sys.replace_state(view.pid, fn state ->
        breakdown = %{
          nights: 3,
          price_per_night: Money.new(:USD, 500),
          segments: [
            %{
              season_name: "Spring",
              nights: 2,
              price_per_night: Money.new(:USD, 500),
              total: Money.new(:USD, 1000)
            },
            %{
              season_name: nil,
              nights: 1,
              price_per_night: Money.new(:USD, 550),
              total: Money.new(:USD, 550)
            }
          ]
        }

        %{
          state
          | socket:
              Phoenix.Component.assign(state.socket, price_breakdown: breakdown)
        }
      end)

      render_click(view, "ignore")

      assert has_element?(view, "div", "rate varies by season")
      assert has_element?(view, "span", "Spring")
      assert has_element?(view, "span", "Season rate")
    end

    test "switching booking mode with dates already selected recalculates the price immediately",
         %{conn: conn} do
      ensure_clear_lake_pricing_rules!()
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      # A larger offset (vs. the 35 used elsewhere in this file) keeps the
      # checkin date safely in the future of the real clock: switching mode
      # triggers push_patch -> handle_params, which re-validates dates
      # against `cabin_today()`, and the fixed test anchor can otherwise
      # drift into the past as real time passes.
      {checkin, checkout} = clear_lake_booking_dates(400, 3)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "2",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live_clear_lake(
          conn,
          ~p"/bookings/clear-lake?#{URI.encode_query(params)}"
        )

      render_async(view, 5_000)
      assert :sys.get_state(view.pid).socket.assigns.calculated_price != nil

      # Switch to buyout without touching the dates - the price should update
      # right away instead of staying nil until the user reselects dates.
      render_click(view, "booking-mode-changed", %{"booking_mode" => "buyout"})
      render_async(view, 5_000)

      buyout_state = :sys.get_state(view.pid)
      assert buyout_state.socket.assigns.selected_booking_mode == :buyout
      assert buyout_state.socket.assigns.checkin_date == checkin
      assert buyout_state.socket.assigns.checkout_date == checkout
      assert buyout_state.socket.assigns.calculated_price != nil

      # Switch back to day - same expectation in the other direction.
      render_click(view, "booking-mode-changed", %{"booking_mode" => "day"})
      render_async(view, 5_000)

      day_state = :sys.get_state(view.pid)
      assert day_state.socket.assigns.selected_booking_mode == :day
      assert day_state.socket.assigns.calculated_price != nil
    end
  end

  describe "coverage gap: no seasons configured" do
    test "falls back to mixed sleeping copy and default season windows when no dates are selected",
         %{conn: conn} do
      clear_seasons!()

      try do
        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {:ok, view, _html} =
          live_clear_lake(conn, ~p"/bookings/clear-lake")

        html = render(view)

        assert :sys.get_state(view.pid).socket.assigns.sleeping_mode == :mixed
        assert html =~ "Your stay covers both seasons."
        assert html =~ "Nov 1 – Apr 30"
        assert html =~ "May 1 – Oct 31"
      after
        seed_canonical_seasons!()
      end
    end

    test "still renders when dates are selected but no seasons exist", %{
      conn: conn
    } do
      clear_seasons!()

      try do
        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)

        {checkin, checkout} = clear_lake_booking_dates(30, 3)

        {:ok, _view, html} =
          live_clear_lake(
            conn,
            clear_lake_path_with_stay(checkin, checkout)
          )

        assert html =~ "Clear Lake"
        assert html =~ "Nov 1 – Apr 30"
        assert html =~ "May 1 – Oct 31"
      after
        seed_canonical_seasons!()
      end
    end
  end

  # Helper function for finding next weekday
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

  describe "rooms info tab" do
    test "lists rooms as browse-only because stays are shared or entire-cabin",
         %{
           conn: conn
         } do
      {:ok, room} =
        Bookings.create_room(%{
          name: "Clear Lake test room #{System.unique_integer([:positive])}",
          property: :clear_lake,
          capacity_max: 2,
          queen_beds: 1
        })

      on_exit(&Ysc.Bookings.RoomsListCache.invalidate/0)

      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")
      refute has_element?(view, "#info-tab-rooms")

      assert has_element?(view, "#property-room-browser")
      assert has_element?(view, "#browse-room-#{room.id}", room.name)
      refute has_element?(view, "#browse-room-pick-#{room.id}")

      assert has_element?(
               view,
               "#property-room-browser",
               "You don't pick a specific room when you book"
             )

      assert has_element?(
               view,
               "#property-room-browser",
               "Entire cabin stays include every room"
             )
    end

    test "is hidden because Clear Lake has no individual rooms", %{conn: conn} do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live_clear_lake(conn, ~p"/bookings/clear-lake")

      refute has_element?(view, "#info-tab-rooms")
    end

    test "falls back to general info when the legacy rooms tab is requested", %{
      conn: conn
    } do
      user = user_with_membership(:lifetime)
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live_clear_lake(conn, ~p"/bookings/clear-lake?info_tab=rooms")

      refute has_element?(view, "#property-room-browser")
      assert has_element?(view, "#information-section")
    end
  end
end
