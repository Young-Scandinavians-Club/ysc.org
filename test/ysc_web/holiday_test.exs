defmodule YscWeb.HolidayTest do
  use ExUnit.Case, async: true

  alias YscWeb.Holiday

  describe "december?/1" do
    test "is true for every day of December in any year" do
      for year <- [2026, 2027, 2040], day <- [1, 15, 25, 31] do
        assert Holiday.december?(Date.new!(year, 12, day))
      end
    end

    test "is false for the other eleven months" do
      for month <- 1..11 do
        refute Holiday.december?(Date.new!(2026, month, 15))
      end
    end

    test "edges: Nov 30 is out, Dec 1 is in, Dec 31 is in, Jan 1 is out" do
      refute Holiday.december?(~D[2026-11-30])
      assert Holiday.december?(~D[2026-12-01])
      assert Holiday.december?(~D[2026-12-31])
      refute Holiday.december?(~D[2027-01-01])
    end

    test "accepts a DateTime" do
      assert Holiday.december?(~U[2026-12-24 18:00:00Z])
      refute Holiday.december?(~U[2026-07-04 18:00:00Z])
    end
  end

  describe "christmas_greeting/1" do
    test "greets each Nordic country in its own language" do
      assert Holiday.christmas_greeting("Sweden") == "God Jul"
      assert Holiday.christmas_greeting("NO") == "God Jul"
      assert Holiday.christmas_greeting("Denmark") == "Glædelig Jul"
      assert Holiday.christmas_greeting("FI") == "Hyvää joulua"
      assert Holiday.christmas_greeting("Iceland") == "Gleðileg jól"
    end

    test "falls back to God Jul" do
      assert Holiday.christmas_greeting(nil) == "God Jul"
      assert Holiday.christmas_greeting("United States") == "God Jul"
    end
  end
end
