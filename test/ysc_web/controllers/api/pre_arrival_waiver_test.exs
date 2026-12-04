defmodule YscWeb.Api.PreArrivalWaiverTest do
  @moduledoc """
  End to end: people sign on their phone before arrival, then the kiosk finds
  those signatures through `POST /api/v1/mobile/waivers/lookup` (shows "Welcome
  back") and checks them in without re-signing.
  """
  use YscWeb.ConnCase, async: false

  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings.{CheckInArrival, WaiverDocument, WaiverInvitations}
  alias Ysc.Repo
  alias Ysc.Test.KioskAPIKeyHelper

  @token "test-kiosk-secret"

  setup %{conn: conn} do
    original = KioskAPIKeyHelper.capture_kiosk_api_key!(@token)
    on_exit(fn -> KioskAPIKeyHelper.restore_kiosk_api_key!(original) end)

    member = user_fixture(%{first_name: "Mia", last_name: "Member"})

    booking =
      active_check_in_booking_fixture(%{user_id: member.id, children_count: 1})

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{@token}")

    {:ok,
     conn: conn,
     member: member,
     booking: booking,
     waiver: WaiverDocument.build(:tahoe)}
  end

  defp sign!(booking, waiver, invite_fun, name, extra \\ %{}) do
    {:ok, invitation} = invite_fun.()
    {:ok, token, _} = WaiverInvitations.issue_token(invitation)

    params =
      Map.merge(
        %{
          "waiver_sha256" => waiver.sha256,
          "full_name" => name,
          "consent_electronic" => true,
          "liability_release_acknowledged" => true,
          "signature_strokes" => ["M1 1 L5 5 L9 9 L12 4 L20 20 L30 31"],
          "signature_width" => 400,
          "signature_height" => 160
        },
        extra
      )

    {:ok, result} = WaiverInvitations.sign(token, params)
    {result, booking}
  end

  defp lookup(conn, params) do
    conn
    |> post(
      ~p"/api/v1/mobile/waivers/lookup",
      Map.put(params, :property, "tahoe")
    )
    |> json_response(200)
  end

  test "the kiosk shows 'welcome back' for a guest who signed on their phone",
       %{
         conn: conn,
         booking: booking,
         waiver: waiver
       } do
    sign!(
      booking,
      waiver,
      fn ->
        WaiverInvitations.invite(booking, %{
          "full_name" => "Greta Guest",
          "email" => "greta@example.com"
        })
      end,
      "Greta Guest"
    )

    assert %{
             "data" => %{
               "valid" => true,
               "waiver_version" => version,
               "expires_at" => _
             }
           } =
             lookup(conn, %{
               waiver_sha256: waiver.sha256,
               role: "adult_guest",
               full_name: "greta guest",
               email: "GRETA@example.com"
             })

    assert version == waiver.version

    # Someone else typing the right name with the wrong contact gets nothing.
    assert %{"data" => %{"valid" => false, "reason" => "none"}} =
             lookup(conn, %{
               waiver_sha256: waiver.sha256,
               role: "adult_guest",
               full_name: "Greta Guest",
               email: "mallory@example.com"
             })
  end

  test "the kiosk finds the member's phone signature through the booking", %{
    conn: conn,
    booking: booking,
    waiver: waiver
  } do
    sign!(
      booking,
      waiver,
      fn -> WaiverInvitations.invite_member(booking) end,
      "Mia Member"
    )

    assert %{"data" => %{"valid" => true}} =
             lookup(conn, %{
               waiver_sha256: waiver.sha256,
               role: "member",
               booking_id: booking.reference_id
             })
  end

  test "an edited waiver makes a phone signature outdated, like any other", %{
    conn: conn,
    booking: booking,
    waiver: waiver
  } do
    sign!(
      booking,
      waiver,
      fn -> WaiverInvitations.invite_member(booking) end,
      "Mia Member"
    )

    assert %{"data" => %{"valid" => false, "reason" => "outdated"}} =
             lookup(conn, %{
               waiver_sha256: String.duplicate("b", 64),
               role: "member",
               booking_id: booking.reference_id
             })
  end

  test "check-in with everyone 'returning' records arrivals and needs no new signature",
       %{
         conn: conn,
         booking: booking,
         waiver: waiver
       } do
    sign!(
      booking,
      waiver,
      fn -> WaiverInvitations.invite_member(booking) end,
      "Mia Member"
    )

    sign!(
      booking,
      waiver,
      fn ->
        WaiverInvitations.invite(booking, %{
          "full_name" => "Greta Guest",
          "phone" => "415-555-0188"
        })
      end,
      "Greta Guest"
    )

    host = WaiverDocument.host_agreement(:tahoe)
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    payload = %{
      property: "tahoe",
      booking_ids: [to_string(booking.id)],
      rules_agreed: true,
      client_check_in_id: Ecto.UUID.generate(),
      waiver: %{
        version: waiver.version,
        sha256: waiver.sha256,
        text: waiver.text
      },
      host_agreement: %{
        version: host.version,
        sha256: host.sha256,
        text: host.text
      },
      signatures: [],
      returning: [
        %{
          client_arrival_id: Ecto.UUID.generate(),
          role: "member",
          full_name: "Mia Member",
          arrived_at: now,
          host_agreement_acknowledged: true
        },
        %{
          client_arrival_id: Ecto.UUID.generate(),
          role: "adult_guest",
          full_name: "Greta Guest",
          phone: "(415) 555-0188",
          arrived_at: now
        }
      ]
    }

    assert %{"data" => data} =
             conn
             |> post(~p"/api/v1/mobile/check-in", payload)
             |> json_response(201)

    assert data["signatures"] == []

    assert Enum.sort(Enum.map(data["arrivals"], & &1["kind"])) == [
             "returning",
             "returning"
           ]

    assert Repo.aggregate(CheckInArrival, :count) == 2
  end
end
