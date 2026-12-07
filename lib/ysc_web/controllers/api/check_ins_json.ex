defmodule YscWeb.Api.CheckInsJSON do
  @moduledoc """
  JSON rendering for check-in API responses.

  Signatures are rendered as a receipt (who signed, as what, when, against which
  waiver hash). Signature images, contact details and the waiver text are not
  echoed back: the kiosk bearer key is shared, so we keep PII out of responses.
  """

  def show(%{check_in: check_in}) do
    %{
      data: %{
        id: to_string(check_in.id),
        checked_in_at:
          check_in.checked_in_at && DateTime.to_iso8601(check_in.checked_in_at),
        rules_agreed: check_in.rules_agreed,
        booking_ids: Enum.map(check_in.bookings || [], &to_string(&1.id)),
        vehicles:
          Enum.map(check_in.check_in_vehicles || [], fn v ->
            %{
              id: to_string(v.id),
              type: v.type,
              color: v.color,
              make: v.make
            }
          end),
        signatures: signatures(check_in),
        arrivals: arrivals(check_in)
      }
    }
  end

  defp signatures(%{signatures: signatures}) when is_list(signatures) do
    Enum.map(signatures, fn s ->
      %{
        id: to_string(s.id),
        client_signature_id: s.client_signature_id,
        role: s.role,
        full_name: s.full_name,
        signed_at: DateTime.to_iso8601(s.signed_at),
        waiver_version: s.waiver_version && s.waiver_version.version,
        waiver_sha256: s.waiver_version && s.waiver_version.sha256
      }
    end)
  end

  defp signatures(_), do: []

  defp arrivals(%{arrivals: arrivals}) when is_list(arrivals) do
    Enum.map(arrivals, fn a ->
      %{
        id: to_string(a.id),
        kind: a.kind,
        role: a.role,
        full_name: a.full_name,
        arrived_at: DateTime.to_iso8601(a.arrived_at)
      }
    end)
  end

  defp arrivals(_), do: []
end
