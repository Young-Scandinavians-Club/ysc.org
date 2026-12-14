defmodule YscWeb.BookingParams do
  @moduledoc """
  URL and form parameter helpers shared by the cabin booking LiveViews
  (`YscWeb.TahoeBookingLive`, `YscWeb.ClearLakeBookingLive`).

  Only helpers that are identical for both properties live here. The query
  string repair logic (`find_malformed_query_key`, `parse_query_string`) and the
  per-property parsers (booking mode, guest counts) differ between the
  properties on purpose and stay in the LiveViews.
  """

  import Phoenix.Component, only: [assign: 2]

  @doc """
  Reads `checkin_date` / `checkout_date` (string or atom keys) as ISO 8601
  dates. Missing or malformed values become `nil`.

  Returns `{checkin_date, checkout_date}`.
  """
  def dates_from_params(params) do
    {date_from_params(params, "checkin_date", :checkin_date),
     date_from_params(params, "checkout_date", :checkout_date)}
  end

  defp date_from_params(params, string_key, atom_key) do
    case params[string_key] || params[atom_key] do
      date_str when is_binary(date_str) ->
        case Date.from_iso8601(date_str) do
          {:ok, date} -> date
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  The requested top-level tab. Anything but `"information"` is `:booking`.
  """
  def tab_from_params(params) do
    case Map.get(params, "tab") do
      "information" -> :information
      "booking" -> :booking
      _ -> :booking
    end
  end

  @doc """
  The requested information sub-tab, or `nil` when absent or unknown.
  """
  def info_tab_from_params(params) do
    case Map.get(params, "info_tab") do
      "general" -> :general
      "manual" -> :manual
      "rules" -> :rules
      # The Rooms tab was folded into The Cabin & Rooms.
      "rooms" -> :general
      _ -> nil
    end
  end

  @doc """
  Adds `info_tab` to URL params, omitting `nil` and the default `:general`.
  """
  def put_info_tab(params, info_tab)
      when not is_nil(info_tab) and info_tab != :general do
    Map.put(params, "info_tab", Atom.to_string(info_tab))
  end

  def put_info_tab(params, _info_tab), do: params

  @doc """
  Parses an ISO 8601 date string. `""` and non-binaries are `nil`.

  Raises on a malformed non-empty string (`Date.from_iso8601!/1`); callers rely
  on that for values that come from the page's own date inputs.
  """
  def parse_date(""), do: nil

  def parse_date(date_str) when is_binary(date_str),
    do: Date.from_iso8601!(date_str)

  def parse_date(_), do: nil

  @doc """
  Parses an integer string. `""` and non-binaries are `nil`.

  Raises on a non-numeric string (`String.to_integer/1`).
  """
  def parse_integer(""), do: nil

  def parse_integer(int_str) when is_binary(int_str),
    do: String.to_integer(int_str)

  def parse_integer(_), do: nil

  @doc """
  Assigns `:scroll_to_section` from the fragment of `uri`, or `nil` when there
  is no URI or fragment.
  """
  def assign_scroll_section(socket, uri) do
    if uri do
      parsed_uri = URI.parse(uri)

      if parsed_uri.fragment && parsed_uri.fragment != "" do
        assign(socket, scroll_to_section: parsed_uri.fragment)
      else
        assign(socket, scroll_to_section: nil)
      end
    else
      assign(socket, scroll_to_section: nil)
    end
  end
end
