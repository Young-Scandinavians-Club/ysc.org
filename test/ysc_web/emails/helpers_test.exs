defmodule YscWeb.Emails.HelpersTest do
  use ExUnit.Case, async: true

  alias YscWeb.Emails.Helpers

  describe "member_greeting_name/1" do
    test "returns Valued Member for nil, blank, or whitespace-only" do
      assert Helpers.member_greeting_name(nil) == "Valued Member"
      assert Helpers.member_greeting_name("") == "Valued Member"
      assert Helpers.member_greeting_name("   ") == "Valued Member"
    end

    test "returns trimmed name for binary input" do
      assert Helpers.member_greeting_name("  Anna  ") == "Anna"
    end

    test "reads :first_name from maps and structs" do
      assert Helpers.member_greeting_name(%{first_name: "Bo"}) == "Bo"
      assert Helpers.member_greeting_name(%{first_name: nil}) == "Valued Member"
      assert Helpers.member_greeting_name(%{first_name: ""}) == "Valued Member"
    end

    test "defaults for maps without first_name" do
      assert Helpers.member_greeting_name(%{}) == "Valued Member"
    end

    test "defaults for unexpected types" do
      assert Helpers.member_greeting_name(:atom) == "Valued Member"
    end
  end

  describe "member_full_name/1" do
    test "joins first and last name and trims missing parts" do
      assert Helpers.member_full_name(%{first_name: "Anna", last_name: "Berg"}) ==
               "Anna Berg"

      assert Helpers.member_full_name(%{first_name: "Anna", last_name: nil}) ==
               "Anna"

      assert Helpers.member_full_name(%{first_name: nil, last_name: "Berg"}) ==
               "Berg"

      assert Helpers.member_full_name(%{}) == ""
    end
  end

  describe "attendee_greeting_name/1" do
    test "reads atom- or string-keyed first_name" do
      assert Helpers.attendee_greeting_name(%{first_name: "Alex"}) == "Alex"

      assert Helpers.attendee_greeting_name(%{"first_name" => "Jordan"}) ==
               "Jordan"
    end

    test "defaults to there when the name is missing" do
      assert Helpers.attendee_greeting_name(%{}) == "there"
      assert Helpers.attendee_greeting_name(%{first_name: nil}) == "there"
      assert Helpers.attendee_greeting_name(nil) == "there"
    end

    test "keeps empty strings (does not trim)" do
      assert Helpers.attendee_greeting_name(%{first_name: ""}) == ""
      assert Helpers.attendee_greeting_name(%{first_name: "  "}) == "  "
    end

    test "accepts a custom default" do
      assert Helpers.attendee_greeting_name(%{}, "friend") == "friend"
    end
  end

  describe "origin/0 and absolute_url/1" do
    test "absolute_url appends a path to the endpoint origin" do
      origin = YscWeb.Endpoint.url()
      assert Helpers.origin() == origin
      id = "evt-id-123"
      assert Helpers.absolute_url("/events/#{id}") == origin <> "/events/#{id}"
    end
  end

  describe "site URL helpers" do
    test "membership_url/0, upcoming_events_url/0, payment_methods_url/0, news_url/0, home_url/0, and admin_dashboard_url/0" do
      origin = YscWeb.Endpoint.url()

      assert Helpers.membership_url() == origin <> "/users/membership"
      assert Helpers.upcoming_events_url() == origin <> "/events"
      assert Helpers.event_url("evt-id-123") == origin <> "/events/evt-id-123"

      assert Helpers.notification_settings_url() ==
               origin <> "/users/notifications"

      assert Helpers.tahoe_booking_url() == origin <> "/bookings/tahoe"

      assert Helpers.booking_receipt_url("bkg-id-123") ==
               origin <> "/bookings/bkg-id-123/receipt"

      assert Helpers.admin_booking_url("bkg-id-123") ==
               origin <> "/admin/bookings/bkg-id-123"

      assert Helpers.admin_pending_refunds_url(:tahoe) ==
               origin <>
                 "/admin/bookings?section=pending_refunds&property=tahoe"

      assert Helpers.admin_pending_refunds_url(:clear_lake) ==
               origin <>
                 "/admin/bookings?section=pending_refunds&property=clear_lake"

      assert Helpers.admin_pending_refunds_url(:other) ==
               origin <>
                 "/admin/bookings?section=pending_refunds&property=other"

      assert Helpers.payment_methods_url() ==
               origin <> "/users/membership/payment-method"

      assert Helpers.security_settings_url() ==
               origin <> "/users/settings/security"

      assert Helpers.news_url() == origin <> "/news"
      assert Helpers.home_url() == origin <> "/"
      assert Helpers.admin_dashboard_url() == origin <> "/admin"
    end
  end

  describe "sign-in email helpers" do
    test "sign_in_method_label/1 maps auth methods to member-facing labels" do
      assert Helpers.sign_in_method_label(%{
               metadata: %{"auth_method" => "passkey"}
             }) ==
               "Passkey"

      assert Helpers.sign_in_method_label(%{
               metadata: %{"auth_method" => "email_code"}
             }) ==
               "Email code"

      assert Helpers.sign_in_method_label(%{metadata: %{auth_method: "google"}}) ==
               "Google"

      assert Helpers.sign_in_method_label(%{
               metadata: %{"auth_method" => "oauth"}
             }) ==
               "Google or Facebook"

      assert Helpers.sign_in_method_label(%{metadata: %{}}) == "Sign-in"
      assert Helpers.sign_in_method_label(%{}) == "Sign-in"
    end

    test "sign_in_device_description/1 formats browser and OS" do
      assert Helpers.sign_in_device_description(%{
               browser: "Chrome",
               operating_system: "macOS"
             }) == "Chrome on macOS"

      assert Helpers.sign_in_device_description(%{
               browser: nil,
               operating_system: nil
             }) ==
               "Unknown browser on Unknown OS"
    end

    test "sign_in_location/1 prefers geo labels and masks IP when geo is unavailable" do
      assert Helpers.sign_in_location(%{
               city: "Stockholm",
               region: "Stockholm",
               country: "SE",
               ip_address: "24.206.103.29"
             }) == "Stockholm, Sweden"

      assert Helpers.sign_in_location(%{
               city: nil,
               region: nil,
               country: nil,
               ip_address: "203.0.113.1"
             }) == "203.0.xxx.xxx"

      assert Helpers.sign_in_location(%{
               city: nil,
               region: nil,
               country: nil,
               ip_address: "2607:fb90:8e93:2ba1:ac39:6d57:509c:f8ac"
             }) == "2607:fb90:xxxx:..."

      assert Helpers.sign_in_location(%{
               city: nil,
               region: nil,
               country: nil,
               ip_address: nil
             }) == "Unknown location"
    end

    test "sign_in_location/1 deduplicates repeated geo parts" do
      assert Helpers.sign_in_location(%{
               city: "Oslo",
               region: "Oslo",
               country: "NO",
               ip_address: "198.51.100.10"
             }) == "Oslo, Norway"
    end
  end

  describe "format_date/1" do
    test "formats dates and datetimes" do
      assert Helpers.format_date(~D[2026-01-15]) == "January 15, 2026"

      assert Helpers.format_date(~U[2026-01-15 12:00:00Z]) ==
               "January 15, 2026"
    end

    test "returns default for nil and unsupported values" do
      assert Helpers.format_date(nil) == "N/A"
      assert Helpers.format_date(nil, "—") == "—"
      assert Helpers.format_date(:invalid) == "N/A"
    end

    test "parses ISO8601 date strings and returns default for invalid strings" do
      assert Helpers.format_date("2026-01-15") == "January 15, 2026"
      assert Helpers.format_date("not-a-date") == "N/A"
      assert Helpers.format_date("invalid") == "N/A"
    end
  end

  describe "format_weekend_range/2" do
    test "formats weekday names with an en dash and year on the checkout date" do
      assert Helpers.format_weekend_range(~D[2026-05-01], ~D[2026-05-03]) ==
               "Friday, May 1 – Sunday, May 3, 2026"
    end
  end

  describe "format_datetime/1" do
    test "formats datetimes in Pacific time" do
      datetime = ~U[2026-01-15 20:30:00Z]

      assert Helpers.format_datetime(datetime) =~ "January 15, 2026"

      assert Helpers.format_datetime(datetime) =~ "PST" or
               Helpers.format_datetime(datetime) =~ "PDT"
    end

    test "returns default for nil and unsupported values" do
      assert Helpers.format_datetime(nil) == "N/A"
      assert Helpers.format_datetime(:invalid) == "N/A"
    end
  end

  describe "format_event_start_datetime/2" do
    test "formats wall-clock Pacific time without UTC conversion" do
      result =
        Helpers.format_event_start_datetime(
          ~U[2026-07-15 00:00:00Z],
          ~T[17:00:00]
        )

      assert result =~ "July 15, 2026"
      assert result =~ "5:00 PM"
      assert result =~ "PDT"
      refute result =~ "10:00 AM"
    end

    test "formats date only when start_time is nil" do
      result =
        Helpers.format_event_start_datetime(~U[2026-07-15 00:00:00Z], nil)

      assert result == "July 15, 2026"
      refute result =~ " at "
    end

    test "formats wall-clock time strings through DateTimeFormatter" do
      result =
        Helpers.format_event_start_datetime(
          ~U[2026-07-15 00:00:00Z],
          "17:00:00"
        )

      assert result =~ "July 15, 2026"
      assert result =~ "5:00 PM"
      assert result =~ "PDT"
    end

    test "returns default when start_date is nil" do
      assert Helpers.format_event_start_datetime(nil, ~T[17:00:00]) == nil

      assert Helpers.format_event_start_datetime(nil, ~T[17:00:00], "TBD") ==
               "TBD"
    end
  end

  describe "event_cover_image_url/1" do
    test "returns nil when cover_image is not loaded" do
      assert Helpers.event_cover_image_url(%Ysc.Events.Event{}) == nil
    end

    test "returns nil when cover_image is loaded as nil" do
      assert Helpers.event_cover_image_url(%Ysc.Events.Event{cover_image: nil}) ==
               nil
    end

    test "returns optimized path when present" do
      image = %Ysc.Media.Image{
        optimized_image_path: "https://example.com/opt.jpg",
        raw_image_path: "https://example.com/raw.jpg"
      }

      assert Helpers.event_cover_image_url(%Ysc.Events.Event{
               cover_image: image
             }) ==
               "https://example.com/opt.jpg"
    end

    test "falls back to raw path when optimized path is nil" do
      image = %Ysc.Media.Image{
        optimized_image_path: nil,
        raw_image_path: "https://example.com/raw.jpg"
      }

      assert Helpers.event_cover_image_url(%Ysc.Events.Event{
               cover_image: image
             }) ==
               "https://example.com/raw.jpg"
    end
  end

  describe "plain_text_from_html/1" do
    test "strips tags and decodes HTML entities" do
      assert Helpers.plain_text_from_html("At Tupper &amp; Reed") ==
               "At Tupper & Reed"

      assert Helpers.plain_text_from_html("<p>Hello <strong>world</strong></p>") ==
               "Hello world"
    end

    test "returns nil for nil and empty input" do
      assert Helpers.plain_text_from_html(nil) == nil
      assert Helpers.plain_text_from_html("") == nil
    end
  end

  describe "format_money/1" do
    test "formats money with comma separators and two decimals" do
      money = Money.new(:USD, "1234.50")
      assert Helpers.format_money(money) == "$1,234.50"
    end

    test "returns default for nil and non-money values" do
      assert Helpers.format_money(nil) == "$0.00"
      assert Helpers.format_money("invalid") == "$0.00"
      assert Helpers.format_money(nil, "N/A") == "N/A"
    end
  end

  describe "format_membership_money/1" do
    test "formats money using Money default string style" do
      money = Money.new(:USD, "99.00")
      assert Helpers.format_membership_money(money) == "$99.00"
    end

    test "returns default for nil and non-money values" do
      assert Helpers.format_membership_money(nil) == "N/A"
      assert Helpers.format_membership_money(:invalid) == "N/A"
    end
  end

  describe "booking_room_names/1" do
    test "joins room names and returns nil when there are none" do
      assert Helpers.booking_room_names(%{
               rooms: [%{name: "Pine"}, %{name: "Loft"}]
             }) == "Pine, Loft"

      assert Helpers.booking_room_names(%{rooms: []}) == nil
      assert Helpers.booking_room_names(%{}) == nil
    end
  end

  describe "property_as_string/1" do
    test "normalizes atoms, binaries, and other values" do
      assert Helpers.property_as_string(:tahoe) == "tahoe"
      assert Helpers.property_as_string("clear_lake") == "clear_lake"
      assert Helpers.property_as_string(41) == "41"
    end
  end

  describe "require_user!/1" do
    test "returns the user when present" do
      user = %{first_name: "Anna"}
      assert Helpers.require_user!(user) == user
    end

    test "raises when the user is nil" do
      assert_raise ArgumentError, "User cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :require_user!, [nil])
      end
    end
  end

  describe "require_subscription!/1" do
    test "returns the subscription when present" do
      subscription = %{current_period_end: ~D[2026-05-01]}
      assert Helpers.require_subscription!(subscription) == subscription
    end

    test "raises when the subscription is nil" do
      assert_raise ArgumentError, "Subscription cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :require_subscription!, [nil])
      end
    end
  end

  describe "membership_greeting_assigns/1" do
    test "returns a first_name assign" do
      assert Helpers.membership_greeting_assigns(%{first_name: "Anna"}) == %{
               first_name: "Anna"
             }
    end

    test "uses Valued Member when the name is blank" do
      assert Helpers.membership_greeting_assigns(%{first_name: ""}) == %{
               first_name: "Valued Member"
             }
    end

    test "raises when the user is nil" do
      assert_raise ArgumentError, "User cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :membership_greeting_assigns, [nil])
      end
    end
  end

  describe "membership_member_assigns/2" do
    test "includes greeting and membership type name" do
      assert Helpers.membership_member_assigns(%{first_name: "Anna"}, :family) ==
               %{
                 first_name: "Anna",
                 membership_type: "Family"
               }

      assert Helpers.membership_member_assigns(%{first_name: "Bo"}, "single") ==
               %{
                 first_name: "Bo",
                 membership_type: "Single"
               }
    end

    test "falls back to Membership for unknown types" do
      assert Helpers.membership_member_assigns(%{first_name: "Anna"}, :lifetime) ==
               %{
                 first_name: "Anna",
                 membership_type: "Membership"
               }
    end

    test "raises when the user is nil" do
      assert_raise ArgumentError, "User cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :membership_member_assigns, [nil, :single])
      end
    end
  end

  describe "membership_renewal_assigns/2" do
    test "includes greeting, formatted renewal date, and membership URL" do
      origin = YscWeb.Endpoint.url()
      user = %{first_name: "Anna"}
      subscription = %{current_period_end: ~D[2026-05-01]}

      assert Helpers.membership_renewal_assigns(user, subscription) == %{
               first_name: "Anna",
               renewal_date: "May 01, 2026",
               membership_url: origin <> "/users/membership"
             }
    end

    test "raises when the user is nil" do
      assert_raise ArgumentError, "User cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :membership_renewal_assigns, [
          nil,
          %{current_period_end: ~D[2026-05-01]}
        ])
      end
    end

    test "raises when the subscription is nil" do
      assert_raise ArgumentError, "Subscription cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :membership_renewal_assigns, [
          %{first_name: "Anna"},
          nil
        ])
      end
    end
  end

  describe "membership_payment_reminder_data/1" do
    test "builds reminder assigns for a user" do
      origin = YscWeb.Endpoint.url()
      user = %{first_name: "Anna"}

      assert Helpers.membership_payment_reminder_data(user) == %{
               first_name: "Anna",
               pay_membership_url: origin <> "/users/membership",
               upcoming_events_url: origin <> "/events"
             }
    end

    test "raises when user is nil" do
      assert_raise ArgumentError, "User cannot be nil", fn ->
        Ysc.Test.Invoke.call(Helpers, :membership_payment_reminder_data, [nil])
      end
    end
  end
end
