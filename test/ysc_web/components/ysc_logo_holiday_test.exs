defmodule YscWeb.YscLogoHolidayTest do
  # Pins the calendar through application env, so it cannot run concurrently.
  use ExUnit.Case, async: false

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias YscWeb.CoreComponents

  setup do
    previous = Application.get_env(:ysc, :holiday_today)
    on_exit(fn -> Application.put_env(:ysc, :holiday_today, previous) end)
  end

  defp logo(assigns) do
    assigns = Map.put_new(assigns, :extra, %{})

    rendered_to_string(~H"""
    <CoreComponents.ysc_logo width={48} height={48} {@extra} />
    """)
  end

  test "wears a santa hat in December" do
    Application.put_env(:ysc, :holiday_today, ~D[2026-12-10])

    html = logo(%{})

    assert html =~ ~s(data-holiday="santa-hat")
    assert html =~ "santa-hat"
    # The hat is anchored to a logo-sized box so image margins can't push it off
    assert html =~ "santa-hat-anchor"
    assert html =~ "The Young Scandinavian Club Logo"
  end

  test "wears the hat on the circle-less mark too" do
    Application.put_env(:ysc, :holiday_today, ~D[2031-12-01])

    assert logo(%{extra: %{no_circle: true}}) =~ ~s(data-holiday="santa-hat")
  end

  test "tilts the hat to follow the ring on the circle logo only" do
    Application.put_env(:ysc, :holiday_today, ~D[2026-12-10])

    assert logo(%{}) =~ "santa-hat--circle"
    refute logo(%{extra: %{no_circle: true}}) =~ "santa-hat--circle"
  end

  test "is plain the rest of the year" do
    for date <- [~D[2026-11-30], ~D[2027-01-01], ~D[2026-07-04]] do
      Application.put_env(:ysc, :holiday_today, date)
      refute logo(%{}) =~ "santa-hat"
    end
  end

  test "seasonal={false} keeps the plain mark in December" do
    Application.put_env(:ysc, :holiday_today, ~D[2026-12-25])

    refute logo(%{extra: %{seasonal: false}}) =~ "santa-hat"
  end
end
