defmodule Ysc.Events.EventDateTimeTest do
  use ExUnit.Case, async: true

  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime

  describe "combine/2" do
    test "combines Date and Pacific Time into a UTC DateTime" do
      # 10:00 Pacific on 2024-12-01 is PST (UTC-8) -> 18:00 UTC.
      assert EventDateTime.combine(~D[2024-12-01], ~T[10:00:00]) ==
               ~U[2024-12-01 18:00:00Z]
    end

    test "combines DateTime and Time using the date portion" do
      date = ~U[2024-12-01 15:30:00Z]

      assert EventDateTime.combine(date, ~T[10:00:00]) ==
               ~U[2024-12-01 18:00:00Z]
    end

    test "uses the Pacific offset in effect for the date (PDT vs PST)" do
      # 10:00 Pacific on 2024-07-01 is PDT (UTC-7) -> 17:00 UTC.
      assert EventDateTime.combine(~D[2024-07-01], ~T[10:00:00]) ==
               ~U[2024-07-01 17:00:00Z]
    end

    test "returns nil when either argument is nil" do
      assert EventDateTime.combine(nil, ~T[10:00:00]) == nil
      assert EventDateTime.combine(~D[2024-12-01], nil) == nil
    end
  end

  describe "start_datetime/1" do
    test "returns combined start datetime for an event" do
      event = %Event{
        start_date: ~U[2024-12-01 00:00:00Z],
        start_time: ~T[18:00:00]
      }

      # 18:00 Pacific (PST, UTC-8) on 2024-12-01 -> 02:00 UTC the next day.
      assert EventDateTime.start_datetime(event) == ~U[2024-12-02 02:00:00Z]
    end

    test "returns nil when start date or time is missing" do
      assert EventDateTime.start_datetime(%Event{
               start_date: nil,
               start_time: ~T[18:00:00]
             }) ==
               nil

      assert EventDateTime.start_datetime(%Event{
               start_date: ~U[2024-12-01 00:00:00Z],
               start_time: nil
             }) == nil
    end
  end

  describe "starts_at/2" do
    test "date-only events start at Pacific midnight, not the UTC-midnight encoding" do
      # Admin date picker stores Saturday Aug 29 as ~U[2026-08-29 00:00:00Z].
      # Aug 29 2026 is PDT (UTC-7), so Pacific midnight is 07:00 UTC.
      assert EventDateTime.starts_at(~U[2026-08-29 00:00:00Z], nil) ==
               ~U[2026-08-29 07:00:00Z]

      # Winter: Dec 1 2024 is PST (UTC-8) -> 08:00 UTC.
      assert EventDateTime.starts_at(~U[2024-12-01 00:00:00Z], nil) ==
               ~U[2024-12-01 08:00:00Z]
    end

    test "timed events still combine as Pacific wall-clock" do
      assert EventDateTime.starts_at(~U[2024-12-01 00:00:00Z], ~T[10:00:00]) ==
               ~U[2024-12-01 18:00:00Z]
    end

    test "returns nil when start date is missing" do
      assert EventDateTime.starts_at(nil, nil) == nil
      assert EventDateTime.starts_at(nil, ~T[10:00:00]) == nil
    end

    test "date-only %Date{} values use Pacific midnight of that calendar day" do
      assert EventDateTime.starts_at(~D[2026-08-29], nil) ==
               ~U[2026-08-29 07:00:00Z]
    end

    test "returns nil when the stored start date is not a date" do
      assert EventDateTime.starts_at(%{}, nil) == nil
    end

    test "Event struct delegates to starts_at/2" do
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: nil
      }

      assert EventDateTime.starts_at(event) == ~U[2026-08-29 07:00:00Z]
    end
  end

  describe "in_future?/1" do
    test "returns true when event start is in the future" do
      event = %Event{
        start_date: DateTime.add(DateTime.utc_now(), 7, :day),
        start_time: ~T[18:00:00]
      }

      assert EventDateTime.in_future?(event)
    end

    test "returns false when event start is in the past or unknown" do
      past_event = %Event{
        start_date: DateTime.add(DateTime.utc_now(), -7, :day),
        start_time: ~T[18:00:00]
      }

      assert EventDateTime.in_future?(past_event) == false

      assert EventDateTime.in_future?(%Event{start_date: nil, start_time: nil}) ==
               false
    end
  end

  describe "in_past?/1" do
    test "returns true when event start date is in the past without a time" do
      event = %Event{
        start_date: DateTime.add(DateTime.utc_now(), -1, :day),
        start_time: nil
      }

      assert EventDateTime.in_past?(event)
    end

    test "returns true when combined start datetime is in the past" do
      event = %Event{
        start_date: DateTime.add(DateTime.utc_now(), -7, :day),
        start_time: ~T[18:00:00]
      }

      assert EventDateTime.in_past?(event)
    end

    test "returns false when event has no start date or is in the future" do
      future_event = %Event{
        start_date: DateTime.add(DateTime.utc_now(), 7, :day),
        start_time: ~T[18:00:00]
      }

      assert EventDateTime.in_past?(%Event{start_date: nil}) == false
      assert EventDateTime.in_past?(future_event) == false
    end

    test "date-only events stay bookable after UTC midnight until Pacific midnight" do
      # Saturday Aug 29 stored as picker UTC midnight. Friday 8pm PDT is
      # Saturday 03:00 UTC — after the stored DateTime, before the event day.
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: nil
      }

      refute EventDateTime.in_past?(event, ~U[2026-08-29 03:00:00Z])
      refute EventDateTime.in_past?(event, ~U[2026-08-29 07:00:00Z])
      assert EventDateTime.in_past?(event, ~U[2026-08-29 07:00:01Z])
    end
  end

  describe "ended?/2" do
    test "date-only events run through the end of the Pacific day" do
      event = %Event{start_date: ~U[2026-08-29 00:00:00Z], start_time: nil}

      # Aug 29 23:59 PDT is Aug 30 06:59 UTC.
      refute EventDateTime.ended?(event, ~U[2026-08-30 06:59:59Z])
      assert EventDateTime.ended?(event, ~U[2026-08-30 07:00:00Z])
    end

    test "timed events end at end_time on the start day" do
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: ~T[18:00:00],
        end_time: ~T[21:00:00]
      }

      # 9pm PDT is 04:00 UTC the next day.
      refute EventDateTime.ended?(event, ~U[2026-08-30 03:59:59Z])
      assert EventDateTime.ended?(event, ~U[2026-08-30 04:00:00Z])
    end

    test "timed events without an end time last through the start day" do
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: ~T[18:00:00]
      }

      refute EventDateTime.ended?(event, ~U[2026-08-30 06:59:59Z])
      assert EventDateTime.ended?(event, ~U[2026-08-30 07:00:00Z])
    end

    test "end_time before start_time without end_date runs past midnight" do
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: ~T[20:00:00],
        end_time: ~T[01:00:00]
      }

      # 1am PDT on Aug 30 is 08:00 UTC.
      refute EventDateTime.ended?(event, ~U[2026-08-30 07:59:59Z])
      assert EventDateTime.ended?(event, ~U[2026-08-30 08:00:00Z])
    end

    test "multi-day events end on end_date" do
      event = %Event{
        start_date: ~U[2026-08-29 00:00:00Z],
        start_time: ~T[18:00:00],
        end_date: ~U[2026-08-31 00:00:00Z]
      }

      refute EventDateTime.ended?(event, ~U[2026-08-31 12:00:00Z])
      assert EventDateTime.ended?(event, ~U[2026-09-01 07:00:00Z])
    end

    test "events without dates never end" do
      refute EventDateTime.ended?(%Event{start_date: nil})
    end
  end

  describe "format_pass_datetime/2" do
    test "returns TBD when start date is nil" do
      assert EventDateTime.format_pass_datetime(nil, ~T[15:30:00]) == "TBD"
    end

    test "formats date without time" do
      assert EventDateTime.format_pass_datetime(~D[2024-03-15], nil) ==
               "Fri, Mar 15, 2024"
    end

    test "formats DateTime start date without time" do
      assert EventDateTime.format_pass_datetime(~U[2024-03-15 12:00:00Z], nil) ==
               "Fri, Mar 15, 2024"
    end

    test "formats date with time" do
      assert EventDateTime.format_pass_datetime(~D[2024-03-15], ~T[15:30:00]) ==
               "Fri, Mar 15, 2024 at 3:30 PM"
    end

    test "formats wall-clock time strings through DateTimeFormatter" do
      assert EventDateTime.format_pass_datetime(~D[2024-03-15], "15:30:00") ==
               "Fri, Mar 15, 2024 at 3:30 PM"
    end

    test "omits unparseable times instead of appending them" do
      assert EventDateTime.format_pass_datetime(~D[2024-03-15], "not a time") ==
               "Fri, Mar 15, 2024"
    end
  end
end
