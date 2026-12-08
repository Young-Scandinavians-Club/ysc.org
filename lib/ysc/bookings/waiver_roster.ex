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

  An arrival that carries a `booking_guest_id` (written when the person signed
  in) belongs to that guest, full stop. Arrivals without one (rows from before
  that column existed, or people nobody listed) are matched by name: the booking
  member is matched by the `member` role first, everyone else by normalised full
  name (or first + last name, so a middle name does not break the match).
  Arrivals that match nobody
  on the guest list (someone signed under another name, or joined without being
  listed) are returned as `extra_signers` so the kiosk can still show them and
  count them against unnamed guest slots.
  """

  import Ecto.Query, only: [from: 2]

  alias Ysc.Bookings.CheckInSignature
  alias Ysc.Bookings.WaiverVersion

  # Kiosk JSON, admin booking view, and coverage lookup need identity and
  # waiver version/hash — not the drawn strokes or the waiver body (TOAST).
  @signature_display_fields [
    :id,
    :check_in_id,
    :booking_id,
    :invitation_id,
    :client_signature_id,
    :role,
    :full_name,
    :minors,
    :signed_at,
    :user_id,
    :inserted_at,
    :waiver_version_id
  ]

  @waiver_display_fields [:id, :version, :sha256]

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
  Signature columns for kiosk receipts and admin booking views. Omits
  `signature_strokes` (drawn path data) and contact/PII the UI never renders.
  """
  def signature_display_query do
    from(s in CheckInSignature, select: struct(s, ^@signature_display_fields))
  end

  @doc """
  Waiver version columns for those same views. Omits `body` so Postgres does
  not detoast the full text that was shown on the kiosk.
  """
  def waiver_display_query do
    from(v in WaiverVersion, select: struct(v, ^@waiver_display_fields))
  end

  @doc """
  Check-in preloads for admin booking view: vehicles, arrivals, and slim
  signatures + waiver version. Does not load the check-in's bookings.
  """
  def display_preloads do
    [
      :check_in_vehicles,
      :arrivals,
      signatures:
        {signature_display_query(), [waiver_version: waiver_display_query()]}
    ]
  end

  @doc """
  Check-in preloads for kiosk create/replay/late responses. Same as
  `display_preloads/0` plus `bookings` (JSON only needs booking ids).
  """
  def response_preloads do
    [:bookings | display_preloads()]
  end

  @doc false
  def ci_query_explain_query, do: signature_display_query()

  @doc false
  def ci_query_explain_waiver_display_query, do: waiver_display_query()

  @doc """
  Returns `%{guests: %{guest_id => %{status, at}}, extra_signers: [...]}`, or
  `nil` when the booking's check-in data was not preloaded.
  """
  def build(%{check_ins: check_ins, booking_guests: guests})
      when is_list(check_ins) and is_list(guests) do
    arrivals = collect(check_ins, :arrivals)
    signatures = collect(check_ins, :signatures)

    {matched, unclaimed} = match_arrivals(guests, arrivals)

    adult_status =
      Map.new(matched, fn {guest_id, {_index, arrival}} ->
        {guest_id, arrival_status(arrival)}
      end)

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

    %{
      guests: guest_status,
      extra_signers: Enum.map(unclaimed, fn {_index, a} -> extra_signer(a) end)
    }
  end

  def build(_booking), do: nil

  @doc """
  Works out which guest each arrival is, for linking a person at sign-in.

  `arrivals` is every arrival that counts for the stay, in order: the ones
  already stored first, then the ones about to be inserted (a stored arrival
  keeps the guest it already claimed). Returns `%{position => guest_id}` for the
  arrivals that matched a guest; arrivals missing from the map matched nobody.
  """
  def assign_guests(guests, arrivals)
      when is_list(guests) and is_list(arrivals) do
    {matched, _unclaimed} = match_arrivals(guests, arrivals)

    Map.new(matched, fn {guest_id, {index, _arrival}} -> {index, guest_id} end)
  end

  defp collect(check_ins, field) do
    Enum.flat_map(check_ins, fn check_in ->
      case Map.get(check_in, field) do
        list when is_list(list) -> list
        _ -> []
      end
    end)
  end

  # Returns `{%{guest_id => {index, arrival}}, unclaimed}` where `unclaimed` is
  # the `{index, arrival}` pairs that matched no adult. Explicit links are
  # honoured first; the rest are matched by name.
  defp match_arrivals(guests, arrivals) do
    indexed = Enum.with_index(arrivals, fn arrival, i -> {i, arrival} end)

    adults =
      guests
      |> Enum.reject(& &1.is_child)
      |> Enum.sort_by(&if(&1.is_booking_user, do: 0, else: 1))

    {linked, rest} = claim_linked(adults, indexed)
    open_adults = Enum.reject(adults, &Map.has_key?(linked, &1.id))
    {by_name, unclaimed} = match_by_name(open_adults, rest)

    {Map.merge(linked, by_name), unclaimed}
  end

  # An arrival linked to an adult on this booking belongs to them; a second
  # arrival linked to the same guest is left for name matching.
  defp claim_linked(adults, indexed) do
    adult_ids = MapSet.new(adults, & &1.id)

    {linked, rest} =
      Enum.reduce(indexed, {%{}, []}, fn {_index, arrival} = entry,
                                         {linked, rest} ->
        id = Map.get(arrival, :booking_guest_id)

        if MapSet.member?(adult_ids, id) and not Map.has_key?(linked, id) do
          {Map.put(linked, id, entry), rest}
        else
          {linked, [entry | rest]}
        end
      end)

    {linked, Enum.reverse(rest)}
  end

  # The member first (matched by role), then the other adults in order, each
  # claiming at most one arrival.
  defp match_by_name(adults, indexed) do
    Enum.reduce(adults, {%{}, indexed}, fn guest, {acc, remaining} ->
      case take_arrival(guest, remaining) do
        {nil, remaining} -> {acc, remaining}
        {entry, remaining} -> {Map.put(acc, guest.id, entry), remaining}
      end
    end)
  end

  defp take_arrival(guest, indexed) do
    match =
      if guest.is_booking_user do
        Enum.find(indexed, fn {_i, a} -> a.role == "member" end) ||
          Enum.find(indexed, fn {_i, a} -> same_person?(a.full_name, guest) end)
      else
        Enum.find(indexed, fn {_i, a} -> same_person?(a.full_name, guest) end)
      end

    case match do
      nil -> {nil, indexed}
      entry -> {entry, List.delete(indexed, entry)}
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
