defmodule YscWeb.HolidayClockTest do
  # Un-pins the suite-wide calendar (test_helper) and may change the default
  # timezone, so it must not run concurrently with anything else.
  use ExUnit.Case, async: false

  alias YscWeb.Holiday

  setup do
    previous_today = Application.get_env(:ysc, :holiday_today)
    previous_zone = Application.get_env(:ysc, :default_timezone)
    Application.delete_env(:ysc, :holiday_today)

    on_exit(fn ->
      Application.put_env(:ysc, :holiday_today, previous_today)

      if previous_zone do
        Application.put_env(:ysc, :default_timezone, previous_zone)
      else
        Application.delete_env(:ysc, :default_timezone)
      end
    end)
  end

  test "december?/0 reads the real clock in the club's timezone when not pinned" do
    {:ok, now} = DateTime.now(YscWeb.TimeZone.default())

    assert Holiday.december?() == (now.month == 12)
    assert Holiday.december?(nil) == (now.month == 12)
  end

  test "falls back to the UTC date when the configured timezone is unknown" do
    Application.put_env(:ysc, :default_timezone, "Not/A_Real_Zone")

    assert Holiday.december?() == (Date.utc_today().month == 12)
  end

  test "an explicit date still wins over the clock" do
    assert Holiday.december?(~D[2026-12-24])
    refute Holiday.december?(~D[2026-07-24])
  end
end
