defmodule Ysc.TimeZoneTest do
  use ExUnit.Case, async: true

  alias Ysc.TimeZone

  describe "today/1 and now/1" do
    test "default to the configured timezone (Pacific)" do
      assert TimeZone.default() == "America/Los_Angeles"
      assert TimeZone.now().time_zone == "America/Los_Angeles"

      assert TimeZone.today() ==
               "America/Los_Angeles" |> DateTime.now!() |> DateTime.to_date()
    end

    test "use a valid IANA zone" do
      assert TimeZone.now("Europe/Stockholm").time_zone == "Europe/Stockholm"

      assert TimeZone.today("Pacific/Auckland") ==
               "Pacific/Auckland" |> DateTime.now!() |> DateTime.to_date()
    end

    test "fall back to the default for blank, unknown and non-binary zones" do
      for bad <- ["", "Not/AZone", nil, :atom, 42] do
        assert TimeZone.now(bad).time_zone == "America/Los_Angeles"
        assert TimeZone.today(bad) == TimeZone.today()
      end
    end
  end

  describe "YscWeb.TimeZone delegates" do
    test "return the same results as Ysc.TimeZone" do
      assert YscWeb.TimeZone.default() == TimeZone.default()

      assert YscWeb.TimeZone.today("Europe/Stockholm") ==
               TimeZone.today("Europe/Stockholm")

      assert YscWeb.TimeZone.today() == TimeZone.today()
      assert YscWeb.TimeZone.from_name("bad") == TimeZone.from_name("bad")

      assert YscWeb.TimeZone.at_utc(~D[2024-06-15], ~T[13:00:00]) ==
               ~U[2024-06-15 20:00:00Z]

      assert YscWeb.TimeZone.format_datetime_local(~U[2024-06-15 20:00:00Z]) ==
               "2024-06-15T13:00"

      assert YscWeb.TimeZone.parse_datetime_local("2024-06-15T13:00") ==
               {:ok, ~U[2024-06-15 20:00:00Z]}
    end
  end
end
