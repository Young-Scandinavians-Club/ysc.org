defmodule YscWeb.TimeZone do
  @moduledoc """
  Browser timezone resolution for LiveViews.

  LiveSocket sends the IANA name via connect params (`timezone`). Invalid or
  missing values fall back to Pacific time (`America/Los_Angeles`).

  Everything else is implemented in `Ysc.TimeZone`; these delegates keep the
  existing `YscWeb.TimeZone` API working.
  """

  alias Ysc.TimeZone

  defdelegate default(), to: TimeZone
  defdelegate from_name(name), to: TimeZone
  defdelegate now(), to: TimeZone
  defdelegate now(timezone), to: TimeZone
  defdelegate today(), to: TimeZone
  defdelegate today(timezone), to: TimeZone
  defdelegate shift(datetime, timezone), to: TimeZone
  defdelegate at(date, time), to: TimeZone
  defdelegate at(date, time, timezone), to: TimeZone
  defdelegate at_utc(date, time), to: TimeZone
  defdelegate at_utc(date, time, timezone), to: TimeZone
  defdelegate format_datetime_local(datetime), to: TimeZone
  defdelegate format_datetime_local(datetime, timezone), to: TimeZone
  defdelegate parse_datetime_local(value), to: TimeZone
  defdelegate parse_datetime_local(value, timezone), to: TimeZone

  @doc """
  Reads the browser timezone from LiveView connect params.

  Falls back to `default/0` on the disconnected render (no connect params),
  blank values, and unknown IANA names.
  """
  def from_connect_params(socket) do
    params = Phoenix.LiveView.get_connect_params(socket) || %{}
    from_name(Map.get(params, "timezone"))
  end
end
