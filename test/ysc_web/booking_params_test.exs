defmodule YscWeb.BookingParamsTest do
  use ExUnit.Case, async: true

  alias YscWeb.BookingParams

  describe "dates_from_params/1" do
    test "reads ISO dates under string keys" do
      assert BookingParams.dates_from_params(%{
               "checkin_date" => "2030-05-01",
               "checkout_date" => "2030-05-04"
             }) == {~D[2030-05-01], ~D[2030-05-04]}
    end

    test "reads ISO dates under atom keys" do
      assert BookingParams.dates_from_params(%{
               checkin_date: "2030-05-01",
               checkout_date: "2030-05-04"
             }) == {~D[2030-05-01], ~D[2030-05-04]}
    end

    test "string keys win over atom keys" do
      assert BookingParams.dates_from_params(%{
               "checkin_date" => "2030-05-01",
               checkin_date: "2031-01-01"
             }) == {~D[2030-05-01], nil}
    end

    test "missing, blank, malformed and non-string values become nil" do
      assert BookingParams.dates_from_params(%{}) == {nil, nil}

      assert BookingParams.dates_from_params(%{
               "checkin_date" => "",
               "checkout_date" => "not-a-date"
             }) == {nil, nil}

      assert BookingParams.dates_from_params(%{
               "checkin_date" => 20_300_501,
               "checkout_date" => ~D[2030-05-04]
             }) == {nil, nil}
    end

    test "one valid and one invalid date are independent" do
      assert BookingParams.dates_from_params(%{
               "checkin_date" => "2030-05-01",
               "checkout_date" => "2030-13-45"
             }) == {~D[2030-05-01], nil}
    end
  end

  describe "tab_from_params/1" do
    test "defaults to :booking" do
      assert BookingParams.tab_from_params(%{"tab" => "information"}) ==
               :information

      assert BookingParams.tab_from_params(%{"tab" => "booking"}) == :booking
      assert BookingParams.tab_from_params(%{"tab" => "other"}) == :booking
      assert BookingParams.tab_from_params(%{}) == :booking
    end
  end

  describe "info_tab_from_params/1" do
    test "maps known sub-tabs, folds rooms into general, else nil" do
      assert BookingParams.info_tab_from_params(%{"info_tab" => "general"}) ==
               :general

      assert BookingParams.info_tab_from_params(%{"info_tab" => "manual"}) ==
               :manual

      assert BookingParams.info_tab_from_params(%{"info_tab" => "rules"}) ==
               :rules

      assert BookingParams.info_tab_from_params(%{"info_tab" => "rooms"}) ==
               :general

      assert BookingParams.info_tab_from_params(%{"info_tab" => "nope"}) == nil
      assert BookingParams.info_tab_from_params(%{}) == nil
    end
  end

  describe "put_info_tab/2" do
    test "adds non-default sub-tabs as strings" do
      assert BookingParams.put_info_tab(%{"a" => "1"}, :rules) == %{
               "a" => "1",
               "info_tab" => "rules"
             }
    end

    test "omits nil and the default :general" do
      assert BookingParams.put_info_tab(%{"a" => "1"}, nil) == %{"a" => "1"}

      assert BookingParams.put_info_tab(%{"a" => "1"}, :general) == %{
               "a" => "1"
             }
    end
  end

  describe "parse_date/1" do
    test "parses ISO dates; blank and non-binaries are nil" do
      assert BookingParams.parse_date("2030-05-01") == ~D[2030-05-01]
      assert BookingParams.parse_date("") == nil
      assert BookingParams.parse_date(nil) == nil
      assert BookingParams.parse_date(~D[2030-05-01]) == nil
    end

    test "raises on a malformed non-empty string" do
      assert_raise ArgumentError, fn ->
        BookingParams.parse_date("05/01/2030")
      end
    end
  end

  describe "parse_integer/1" do
    test "parses integers; blank and non-binaries are nil" do
      assert BookingParams.parse_integer("4") == 4
      assert BookingParams.parse_integer("") == nil
      assert BookingParams.parse_integer(nil) == nil
      assert BookingParams.parse_integer(4) == nil
    end

    test "raises on a non-numeric string" do
      assert_raise ArgumentError, fn -> BookingParams.parse_integer("four") end
    end
  end

  describe "assign_scroll_section/2" do
    defp scroll_to(uri) do
      %Phoenix.LiveView.Socket{}
      |> BookingParams.assign_scroll_section(uri)
      |> Map.fetch!(:assigns)
      |> Map.fetch!(:scroll_to_section)
    end

    test "uses the URI fragment" do
      assert scroll_to("https://ysc.org/bookings/tahoe?tab=information#rules") ==
               "rules"
    end

    test "is nil without a URI, a fragment or with an empty fragment" do
      assert scroll_to(nil) == nil
      assert scroll_to("https://ysc.org/bookings/tahoe") == nil
      assert scroll_to("https://ysc.org/bookings/tahoe#") == nil
    end
  end
end
