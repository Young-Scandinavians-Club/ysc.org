defmodule YscWeb.Api.PropertiesWaiverTest do
  use YscWeb.ConnCase, async: false

  alias Ysc.Bookings.{WaiverDocument, WaiverVersion}
  alias Ysc.Test.KioskAPIKeyHelper

  @token "test-kiosk-secret"

  setup %{conn: conn} do
    original = KioskAPIKeyHelper.capture_kiosk_api_key!(@token)
    on_exit(fn -> KioskAPIKeyHelper.restore_kiosk_api_key!(original) end)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("authorization", "Bearer #{@token}")}
  end

  test "GET /properties/:property/waiver serves the canonical document", %{
    conn: conn
  } do
    assert %{"data" => data} =
             conn
             |> get(~p"/api/v1/mobile/properties/tahoe/waiver")
             |> json_response(200)

    expected = WaiverDocument.build(:tahoe)
    assert data["property"] == "tahoe"
    assert data["waiver"]["version"] == expected.version
    assert data["waiver"]["sha256"] == expected.sha256
    assert data["waiver"]["text"] == expected.text

    assert data["waiver"]["sha256"] ==
             WaiverVersion.hash(data["waiver"]["text"])

    assert data["waiver"]["validity_months"] == 12
    assert Enum.any?(data["waiver"]["sections"], &(&1["kind"] == "release"))

    assert data["host_agreement"]["sha256"] ==
             WaiverVersion.hash(data["host_agreement"]["text"])
  end

  test "rejects an unknown property", %{conn: conn} do
    assert %{"error" => _} =
             conn
             |> get(~p"/api/v1/mobile/properties/nowhere/waiver")
             |> json_response(400)
  end

  test "requires the kiosk bearer token", %{conn: conn} do
    conn = delete_req_header(conn, "authorization")

    assert conn
           |> get(~p"/api/v1/mobile/properties/tahoe/waiver")
           |> json_response(401)
  end
end
