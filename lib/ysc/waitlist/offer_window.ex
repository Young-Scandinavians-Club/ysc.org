defmodule Ysc.Waitlist.OfferWindow do
  @moduledoc """
  Decides whether a waitlist offer can go out now, and how long it lasts.

  All times are Pacific wall-clock:

    * normally an offer lasts 24 hours;
    * in the last 48 hours before the event it lasts 3 hours, and none are sent
      between 9 PM and 8 AM;
    * on the day of the event it lasts 30 minutes, sent from 8 AM until the
      event starts.

  An offer never runs past the start of the event.
  """

  @timezone "America/Los_Angeles"
  @opens_at ~T[08:00:00]
  @quiet_from ~T[21:00:00]

  @day_seconds 24 * 60 * 60
  @short_notice_seconds 48 * 60 * 60
  @short_offer_seconds 3 * 60 * 60
  @event_day_offer_seconds 30 * 60

  @doc """
  Returns:

    * `{:send, expires_at}` - send offers now
    * `{:wait, until}` - offers are paused until then
    * `:closed` - the event has started
  """
  def at(starts_at, now \\ DateTime.utc_now())

  # No date yet: nothing to run into.
  def at(nil, now), do: {:send, add(now, @day_seconds)}

  def at(%DateTime{} = starts_at, %DateTime{} = now) do
    local_now = DateTime.shift_zone!(now, @timezone)
    local_start = DateTime.shift_zone!(starts_at, @timezone)

    cond do
      DateTime.compare(now, starts_at) != :lt ->
        :closed

      DateTime.to_date(local_now) == DateTime.to_date(local_start) ->
        event_day(local_now, starts_at, now)

      DateTime.diff(starts_at, now) <= @short_notice_seconds ->
        short_notice(local_now, starts_at, now)

      true ->
        {:send, earliest(add(now, @day_seconds), starts_at)}
    end
  end

  defp event_day(local_now, starts_at, now) do
    if before?(local_now, @opens_at) do
      {:wait, earliest(opening(DateTime.to_date(local_now)), starts_at)}
    else
      {:send, earliest(add(now, @event_day_offer_seconds), starts_at)}
    end
  end

  defp short_notice(local_now, starts_at, now) do
    cond do
      before?(local_now, @opens_at) ->
        {:wait, opening(DateTime.to_date(local_now))}

      not before?(local_now, @quiet_from) ->
        tomorrow = local_now |> DateTime.to_date() |> Date.add(1)
        {:wait, earliest(opening(tomorrow), starts_at)}

      true ->
        {:send, earliest(add(now, @short_offer_seconds), starts_at)}
    end
  end

  defp before?(local, time),
    do: Time.compare(DateTime.to_time(local), time) == :lt

  defp opening(date) do
    date
    |> DateTime.new!(@opens_at, @timezone)
    |> DateTime.shift_zone!("Etc/UTC")
  end

  defp earliest(a, b), do: if(DateTime.compare(a, b) == :gt, do: b, else: a)

  defp add(now, seconds),
    do: now |> DateTime.add(seconds, :second) |> DateTime.truncate(:second)
end
