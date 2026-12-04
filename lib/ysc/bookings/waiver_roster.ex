defmodule Ysc.Bookings.WaiverRoster do
  @moduledoc """
  Who in a booking has already signed the waiver for this stay.

  The kiosk shows everyone on the booking and sends the people who haven't
  signed through the signing flow. This module derives each guest's status from
  the booking's check-ins (arrivals and signatures) without any schema change.

  Per guest status:

    * `"signed"`   – the adult signed the waiver during a check-in for this stay
    * `"on_file"`  – the adult confirmed arrival against an earlier, still-valid waiver
    * `"covered"`  – a child named on a parent/guardian signature
    * `"pending"`  – nobody has signed for this person yet

  Adults are matched to arrivals by name: the booking member is matched by the
  `member` role first, everyone else by normalised full name (or first + last
  name, so a middle name does not break the match). Arrivals that match nobody
  on the guest list (someone signed under another name, or joined without being
  listed) are returned as `extra_signers` so the kiosk can still show them and
  count them against unnamed guest slots.
  """

  import Ecto.Query, only: [from: 2]

  alias Ysc.Bookings.CheckInSignature

  @doc """
  Preloads for a booking's check-ins that `build/1` needs. Signatures are
  loaded without their stroke data (large, and not needed here).
  """
  def check_in_preloads do
    signatures =
      from(s in CheckInSignature,
        select:
          struct(s, [:id, :check_in_id, :role, :full_name, :minors, :signed_at])
      )

    [:check_in_vehicles, :arrivals, signatures: signatures]
  end

  @doc """
  Returns `%{guests: %{guest_id => %{status, at}}, extra_signers: [...]}`, or
  `nil` when the booking's check-in data was not preloaded.
  """
  def build(%{check_ins: check_ins, booking_guests: guests})
      when is_list(check_ins) and is_list(guests) do
    arrivals = collect(check_ins, :arrivals)
    signatures = collect(check_ins, :signatures)

    {adult_status, unclaimed} = match_adults(guests, arrivals)

    guest_status =
      Map.new(guests, fn guest ->
        status =
          if guest.is_child do
            child_status(guest, signatures)
          else
            Map.get(adult_status, guest.id, pending())
          end

        {guest.id, status}
      end)

    %{guests: guest_status, extra_signers: Enum.map(unclaimed, &extra_signer/1)}
  end

  def build(_booking), do: nil

  defp collect(check_ins, field) do
    Enum.flat_map(check_ins, fn check_in ->
      case Map.get(check_in, field) do
        list when is_list(list) -> list
        _ -> []
      end
    end)
  end

  # The member first (matched by role), then the other adults in order, each
  # claiming at most one arrival.
  defp match_adults(guests, arrivals) do
    adults =
      guests
      |> Enum.reject(& &1.is_child)
      |> Enum.sort_by(&if(&1.is_booking_user, do: 0, else: 1))

    Enum.reduce(adults, {%{}, arrivals}, fn guest, {acc, remaining} ->
      case take_arrival(guest, remaining) do
        {nil, remaining} ->
          {acc, remaining}

        {arrival, remaining} ->
          {Map.put(acc, guest.id, arrival_status(arrival)), remaining}
      end
    end)
  end

  defp take_arrival(guest, arrivals) do
    match =
      if guest.is_booking_user do
        Enum.find(arrivals, &(&1.role == "member")) ||
          Enum.find(arrivals, &same_person?(&1.full_name, guest))
      else
        Enum.find(arrivals, &same_person?(&1.full_name, guest))
      end

    case match do
      nil -> {nil, arrivals}
      arrival -> {arrival, List.delete(arrivals, arrival)}
    end
  end

  defp child_status(guest, signatures) do
    covering =
      Enum.find(signatures, fn sig ->
        Enum.any?(sig.minors || [], fn minor ->
          same_person?(
            [minor["first_name"], minor["last_name"]],
            guest
          )
        end)
      end)

    case covering do
      nil -> pending()
      sig -> %{status: "covered", at: iso(sig.signed_at)}
    end
  end

  defp arrival_status(%{kind: "returning"} = arrival),
    do: %{status: "on_file", at: iso(arrival.arrived_at)}

  defp arrival_status(arrival),
    do: %{status: "signed", at: iso(arrival.arrived_at)}

  defp pending, do: %{status: "pending", at: nil}

  defp extra_signer(arrival) do
    %{
      full_name: arrival.full_name,
      role: arrival.role,
      status: arrival_status(arrival).status,
      at: iso(arrival.arrived_at)
    }
  end

  defp iso(nil), do: nil
  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  # `name` is either a full-name string or a [first, last] list.
  defp same_person?(name, guest) do
    typed = name_tokens(name)
    listed = name_tokens([guest.first_name, guest.last_name])

    typed != [] and listed != [] and
      (typed == listed or
         (List.first(typed) == List.first(listed) and
            List.last(typed) == List.last(listed)))
  end

  defp name_tokens(name) when is_list(name),
    do: name |> Enum.reject(&is_nil/1) |> Enum.join(" ") |> name_tokens()

  defp name_tokens(name) when is_binary(name) do
    name
    |> String.downcase()
    |> String.split(~r/\s+/, trim: true)
  end

  defp name_tokens(_), do: []
end
