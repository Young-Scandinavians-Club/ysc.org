defmodule Ysc.Waitlist.OfferWindowTest do
  use ExUnit.Case, async: true

  alias Ysc.Waitlist.OfferWindow

  # The event starts Saturday June 20, 2026 at 6 PM Pacific.
  @starts_at DateTime.new!(~D[2026-06-20], ~T[18:00:00], "America/Los_Angeles")

  defp pacific(date, time),
    do: DateTime.new!(date, time, "America/Los_Angeles")

  defp assert_at({kind, at}, kind, expected),
    do: assert(DateTime.compare(at, expected) == :eq)

  test "lasts 24 hours well before the event" do
    now = pacific(~D[2026-06-10], ~T[23:00:00])

    @starts_at
    |> OfferWindow.at(now)
    |> assert_at(:send, pacific(~D[2026-06-11], ~T[23:00:00]))
  end

  test "lasts 24 hours without an event date" do
    now = pacific(~D[2026-06-10], ~T[12:00:00])

    nil
    |> OfferWindow.at(now)
    |> assert_at(:send, pacific(~D[2026-06-11], ~T[12:00:00]))
  end

  test "lasts 3 hours in the last 48 hours" do
    now = pacific(~D[2026-06-19], ~T[10:00:00])

    @starts_at
    |> OfferWindow.at(now)
    |> assert_at(:send, pacific(~D[2026-06-19], ~T[13:00:00]))
  end

  test "pauses from 9 PM to 8 AM in the last 48 hours" do
    @starts_at
    |> OfferWindow.at(pacific(~D[2026-06-19], ~T[21:00:00]))
    |> assert_at(:wait, pacific(~D[2026-06-20], ~T[08:00:00]))

    @starts_at
    |> OfferWindow.at(pacific(~D[2026-06-19], ~T[06:30:00]))
    |> assert_at(:wait, pacific(~D[2026-06-19], ~T[08:00:00]))

    assert {:send, _} =
             OfferWindow.at(@starts_at, pacific(~D[2026-06-19], ~T[20:59:00]))
  end

  test "lasts 30 minutes on the day of the event, from 8 AM" do
    @starts_at
    |> OfferWindow.at(pacific(~D[2026-06-20], ~T[07:59:00]))
    |> assert_at(:wait, pacific(~D[2026-06-20], ~T[08:00:00]))

    @starts_at
    |> OfferWindow.at(pacific(~D[2026-06-20], ~T[08:00:00]))
    |> assert_at(:send, pacific(~D[2026-06-20], ~T[08:30:00]))
  end

  test "never runs past the start of the event" do
    @starts_at
    |> OfferWindow.at(pacific(~D[2026-06-20], ~T[17:50:00]))
    |> assert_at(:send, @starts_at)
  end

  test "is closed once the event starts" do
    assert OfferWindow.at(@starts_at, @starts_at) == :closed
  end
end
