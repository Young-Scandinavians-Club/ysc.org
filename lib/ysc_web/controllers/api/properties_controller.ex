defmodule YscWeb.Api.PropertiesController do
  @moduledoc """
  REST API controller for property information.

  Returns property rules, check-in/check-out instructions, and notices
  for a given property.
  """
  use YscWeb, :controller

  alias Ysc.Bookings
  alias Ysc.Bookings.{CabinMaster, PropertyInfo, WaiverDocument}

  action_fallback YscWeb.Api.FallbackController

  @valid_properties ~w(tahoe clear_lake)

  @doc """
  Returns property information including rules, check-in/check-out instructions,
  and any active notices from site settings.

  Path params:
    - property: "tahoe" or "clear_lake"
  """
  def info(conn, %{"property" => property})
      when property in @valid_properties do
    property_atom = String.to_existing_atom(property)
    cabin_master = CabinMaster.get(property_atom)

    settings = PropertyInfo.load_settings(property)
    static_info = PropertyInfo.static_info(property_atom)
    rooms = Bookings.list_rooms(property_atom)
    active_door_code = Bookings.get_active_door_code(property_atom)

    render(conn, :info,
      property: property_atom,
      settings: settings,
      static_info: static_info,
      rooms: rooms,
      active_door_code: active_door_code,
      cabin_master: CabinMaster.contact_from_user(cabin_master, property_atom)
    )
  end

  def info(conn, %{"property" => _invalid}) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "invalid property. Use 'tahoe' or 'clear_lake'"})
  end

  @doc """
  Returns the canonical waiver document for a property: the exact text a signer
  agrees to (consent notice, rules, assumption of risk, liability release, emergency medical authorization, guardian addendum, governing law), its
  SHA-256, and the member's host responsibility agreement.

  The kiosk and the pre-arrival signing page both sign this document, so a
  signature made on one is found by the other. Send `text`/`sha256`/`version`
  unchanged in the check-in `waiver` payload.

  Path params:
    - property: "tahoe" or "clear_lake"
  """
  def waiver(conn, %{"property" => property})
      when property in @valid_properties do
    property_atom = String.to_existing_atom(property)
    waiver = WaiverDocument.build(property_atom)
    host = WaiverDocument.host_agreement(property_atom)

    json(conn, %{
      data: %{
        property: property_atom,
        waiver: %{
          version: waiver.version,
          sha256: waiver.sha256,
          text: waiver.text,
          sections: waiver.sections,
          validity_months: WaiverDocument.validity_months()
        },
        host_agreement:
          Map.take(host, [:version, :sha256, :title, :body, :text])
      }
    })
  end

  def waiver(conn, %{"property" => _invalid}) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "invalid property. Use 'tahoe' or 'clear_lake'"})
  end
end
