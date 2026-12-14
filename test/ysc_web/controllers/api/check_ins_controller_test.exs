defmodule YscWeb.Api.CheckInsControllerTest do
  @moduledoc """
  Tests for the mobile API check-in endpoint.

  Covers successful check-in, input validation, property scope enforcement,
  vehicle handling, and malformed payload protection.
  """
  use YscWeb.ConnCase, async: false

  import Ecto.Query
  import Ysc.BookingsFixtures
  import Swoosh.TestAssertions
  import Ecto.Query, only: [from: 2]

  alias Ysc.Repo

  alias Ysc.Test.KioskAPIKeyHelper

  @test_token "test-kiosk-secret"

  setup %{conn: conn} do
    original = KioskAPIKeyHelper.capture_kiosk_api_key!(@test_token)

    on_exit(fn ->
      KioskAPIKeyHelper.restore_kiosk_api_key!(original)
    end)

    authed_conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{@test_token}")

    {:ok, conn: authed_conn}
  end

  @waiver_text "House rules.\n\nI release the club from claims arising from its ordinary negligence."

  defp waiver_payload do
    %{
      "version" => "2026-12-03",
      "sha256" => Ysc.Bookings.WaiverVersion.hash(@waiver_text),
      "text" => @waiver_text
    }
  end

  @host_text "Host agreement: I am responsible for damage and rule violations by my party."

  defp host_payload do
    %{
      "version" => "2026-12-03",
      "sha256" => Ysc.Bookings.WaiverVersion.hash(@host_text),
      "text" => @host_text
    }
  end

  defp signature_payload(overrides \\ %{}) do
    Map.merge(
      %{
        "client_signature_id" => Ecto.UUID.generate(),
        "role" => "member",
        "full_name" => "Jane Member",
        "signature_strokes" => ["M 1 1 L 50 20"],
        "signature_width" => 400,
        "signature_height" => 160,
        "minors" => [],
        "consent_electronic" => true,
        "liability_release_acknowledged" => true,
        "host_agreement_acknowledged" => true,
        "signed_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      },
      overrides
    )
  end

  # Adds the kiosk's signing fields unless the test overrides them.
  defp with_signing(payload) do
    Map.merge(
      %{
        client_check_in_id: Ecto.UUID.generate(),
        waiver: waiver_payload(),
        host_agreement: host_payload(),
        signatures: [signature_payload()]
      },
      payload
    )
  end

  describe "POST /api/v1/mobile/check-in (create)" do
    test "successfully checks in a booking by ULID id", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert data["rules_agreed"] == true
      assert is_binary(data["id"])
      assert is_binary(data["checked_in_at"])
      assert to_string(booking.id) in data["booking_ids"]
    end

    test "successfully checks in using reference_id", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [booking.reference_id],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert to_string(booking.id) in data["booking_ids"]
    end

    test "successfully checks in with vehicles", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        vehicles: [
          %{type: "sedan", color: "blue", make: "Toyota"}
        ]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert [vehicle] = data["vehicles"]
      assert vehicle["type"] == "sedan"
      assert vehicle["color"] == "blue"
      assert vehicle["make"] == "Toyota"
    end

    test "check-in response includes expected fields", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert Map.has_key?(data, "id")
      assert Map.has_key?(data, "checked_in_at")
      assert Map.has_key?(data, "rules_agreed")
      assert Map.has_key?(data, "booking_ids")
      assert Map.has_key?(data, "vehicles")
    end
  end

  describe "POST /api/v1/mobile/check-in - property validation" do
    test "returns error when property is missing", %{conn: conn} do
      booking = booking_fixture()

      payload = %{
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "property"
    end

    test "returns error for invalid property value", %{conn: conn} do
      booking = booking_fixture()

      payload = %{
        property: "invalid_place",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "tahoe"
    end

    test "returns error when booking belongs to a different property", %{
      conn: conn
    } do
      booking = booking_fixture(property: :tahoe)

      payload = %{
        property: "clear_lake",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "tahoe"
    end
  end

  describe "POST /api/v1/mobile/check-in - rules_agreed validation" do
    test "returns error when rules_agreed is false", %{conn: conn} do
      booking = booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: false
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "rules_agreed"
    end

    test "returns error when rules_agreed is missing", %{conn: conn} do
      booking = booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "rules_agreed"
    end
  end

  describe "POST /api/v1/mobile/check-in - booking_ids validation" do
    test "returns error when booking_ids is missing", %{conn: conn} do
      payload = %{
        property: "tahoe",
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "booking_ids"
    end

    test "returns error when booking_ids is an empty list", %{conn: conn} do
      payload = %{
        property: "tahoe",
        booking_ids: [],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "booking_ids"
    end

    test "returns error when booking_ids contains invalid types (maps)", %{
      conn: conn
    } do
      payload = %{
        property: "tahoe",
        booking_ids: [%{}],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "booking_id"
    end

    test "returns error for non-existent booking id", %{conn: conn} do
      # Use a valid ULID-format string that doesn't match any booking
      nonexistent_ulid = "01ARZ3NDEKTSV4RRFFQ69G5FAV"

      payload = %{
        property: "tahoe",
        booking_ids: [nonexistent_ulid],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "booking not found"
    end
  end

  describe "POST /api/v1/mobile/check-in - vehicle handling" do
    test "proceeds with empty vehicles list when none provided", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        vehicles: []
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert data["vehicles"] == []
    end

    test "ignores invalid vehicle entries (non-maps) gracefully", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        vehicles: [1, "not-a-map"]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => data} = json_response(response, 201)
      assert data["vehicles"] == []
    end
  end

  describe "POST /api/v1/mobile/check-in - booking eligibility" do
    test "rejects draft bookings", %{conn: conn} do
      booking = booking_fixture(%{status: :draft})

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "not confirmed"
    end

    test "rejects canceled bookings", %{conn: conn} do
      booking = active_check_in_booking_fixture(%{status: :canceled})

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "not confirmed"
    end

    test "rejects bookings that have not started yet", %{conn: conn} do
      {checkin, checkout} = tahoe_booking_dates(30)

      booking =
        active_check_in_booking_fixture(%{
          checkin_date: checkin,
          checkout_date: checkout
        })

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "not yet active"
    end

    test "rejects bookings that have already ended", %{conn: conn} do
      today_pst =
        DateTime.now!("America/Los_Angeles")
        |> DateTime.to_date()

      {checkin, checkout} = past_ended_stay_dates(today_pst)

      booking =
        active_check_in_booking_fixture(%{
          checkin_date: checkin,
          checkout_date: checkout
        })

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "already ended"
    end

    test "rejects bookings on checkout day (stay has ended)", %{conn: conn} do
      today_pst =
        DateTime.now!("America/Los_Angeles")
        |> DateTime.to_date()

      booking =
        active_check_in_booking_fixture()
        |> Ecto.Changeset.change(%{
          checkin_date: Date.add(today_pst, -3),
          checkout_date: today_pst
        })
        |> Ysc.Repo.update!()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "already ended"
    end

    test "rejects multi-booking check-in when any booking is ineligible", %{
      conn: conn
    } do
      owner = Ysc.AccountsFixtures.user_fixture()
      valid = active_check_in_booking_fixture(%{user_id: owner.id})

      invalid =
        active_check_in_booking_fixture(%{user_id: owner.id, status: :canceled})

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(valid.id), to_string(invalid.id)],
        rules_agreed: true
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "not confirmed"
    end

    test "rejects bookings that are already checked in", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      base_payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      assert %{"data" => _} =
               json_response(
                 post(
                   conn,
                   ~p"/api/v1/mobile/check-in",
                   with_signing(base_payload)
                 ),
                 201
               )

      # A genuinely new attempt (new idempotency key), not a replay.
      second_response =
        post(conn, ~p"/api/v1/mobile/check-in", with_signing(base_payload))

      assert %{"error" => error} = json_response(second_response, 422)
      assert error =~ "already checked in"
    end
  end

  describe "POST /api/v1/mobile/check-in - authentication" do
    test "returns 401 without auth token", %{conn: conn} do
      unauthed_conn = delete_req_header(conn, "authorization")

      payload = %{
        property: "tahoe",
        booking_ids: ["some-id"],
        rules_agreed: true
      }

      response = post(unauthed_conn, ~p"/api/v1/mobile/check-in", payload)

      assert json_response(response, 401)
    end

    test "returns 401 with wrong token", %{conn: conn} do
      bad_conn = put_req_header(conn, "authorization", "Bearer wrong-token")

      payload = %{
        property: "tahoe",
        booking_ids: ["some-id"],
        rules_agreed: true
      }

      response = post(bad_conn, ~p"/api/v1/mobile/check-in", payload)

      assert json_response(response, 401)
    end
  end

  describe "POST /api/v1/mobile/check-in - electronic signatures" do
    test "stores every signer, the waiver version and returns a receipt", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      guardian =
        signature_payload(%{
          "role" => "parent_guardian",
          "full_name" => "Pat Parent",
          "minors" => [%{"first_name" => "Kid", "last_name" => "Parent"}]
        })

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        kiosk_device_id: "tablet-1",
        signatures: [
          signature_payload(),
          signature_payload(%{
            "role" => "adult_guest",
            "full_name" => "Gus Guest"
          }),
          guardian
        ]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

      assert %{"data" => %{"signatures" => signatures}} =
               json_response(response, 201)

      assert Enum.map(signatures, & &1["role"]) |> Enum.sort() ==
               ["adult_guest", "member", "parent_guardian"]

      sha = Ysc.Bookings.WaiverVersion.hash(@waiver_text)
      assert Enum.all?(signatures, &(&1["waiver_sha256"] == sha))

      stored = Repo.all(Ysc.Bookings.CheckInSignature)
      assert length(stored) == 3

      assert Enum.all?(
               stored,
               &(&1.kiosk_device_id == nil or is_binary(&1.kiosk_device_id))
             )

      assert Enum.all?(stored, &(String.length(&1.record_hash) == 64))

      assert %Ysc.Bookings.WaiverVersion{body: @waiver_text} =
               Repo.get_by!(Ysc.Bookings.WaiverVersion, sha256: sha)
    end

    test "requires the member to be covered by a signature or valid waiver", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        signatures: []
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))
      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "member"
    end

    test "requires the waiver text with a matching SHA-256", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        waiver: %{waiver_payload() | "sha256" => String.duplicate("a", 64)}
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))
      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "does not match"
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end

    test "requires the member's own signature", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        signatures: [signature_payload(%{"role" => "adult_guest"})]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))
      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "member"
    end

    for {label, overrides} <- [
          {"no electronic consent", %{"consent_electronic" => false}},
          {"release not acknowledged",
           %{"liability_release_acknowledged" => false}},
          {"no drawn signature", %{"signature_strokes" => []}},
          {"blank name", %{"full_name" => " "}},
          {"guardian without minors", %{"role" => "parent_guardian"}},
          {"unknown role", %{"role" => "boss"}}
        ] do
      test "rejects a signature with #{label} and writes nothing", %{conn: conn} do
        booking = active_check_in_booking_fixture()

        payload = %{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [
            signature_payload(),
            signature_payload(unquote(Macro.escape(overrides)))
          ]
        }

        response =
          post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))

        assert json_response(response, 422)
        assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
        assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 0
      end
    end

    test "replaying the same client_check_in_id is idempotent", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true
        })

      first = post(conn, ~p"/api/v1/mobile/check-in", payload)
      assert %{"data" => %{"id" => id}} = json_response(first, 201)

      second = post(conn, ~p"/api/v1/mobile/check-in", payload)
      assert %{"data" => %{"id" => ^id}} = json_response(second, 200)

      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 1
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 1
    end

    test "emails a receipt only to signers who gave an address", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        signatures: [
          signature_payload(%{"receipt_email" => "jane@example.com"}),
          signature_payload(%{
            "role" => "adult_guest",
            "full_name" => "Gus Guest"
          })
        ]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))
      assert json_response(response, 201)

      # Exactly one email: the signer who left no address gets none.
      assert_email_sent(fn email ->
        assert email.to == [{"", "jane@example.com"}]
        assert email.subject == "Your YSC cabin sign-in receipt"
        assert email.text_body =~ "ordinary negligence"
        assert email.text_body =~ Ysc.Bookings.WaiverVersion.hash(@waiver_text)
      end)

      refute_email_sent()
    end

    test "sends no receipt while waiver comms are disabled", %{conn: conn} do
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

      on_exit(fn ->
        Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
      end)

      booking = active_check_in_booking_fixture()

      payload = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true,
        signatures: [
          signature_payload(%{"receipt_email" => "jane@example.com"})
        ]
      }

      response = post(conn, ~p"/api/v1/mobile/check-in", with_signing(payload))
      assert json_response(response, 201)

      # The check-in and signature are still recorded; only the email is held back.
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 1
      refute_email_sent()

      assert Repo.aggregate(
               from(j in Oban.Job,
                 where: j.worker == "YscWeb.Workers.CheckInReceiptWorker"
               ),
               :count
             ) == 0
    end

    test "a receipt queued before the switch went off is cancelled, not sent" do
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

      on_exit(fn ->
        Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
      end)

      assert {:cancel, :check_in_waiver_comms_disabled} =
               YscWeb.Workers.CheckInReceiptWorker.perform(%Oban.Job{
                 args: %{"signature_id" => Ecto.UUID.generate()}
               })

      refute_email_sent()
    end

    test "signature rows are append-only at the database level", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )

      [signature] = Repo.all(Ysc.Bookings.CheckInSignature)

      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        signature
        |> Ecto.Changeset.change(full_name: "Someone Else")
        |> Repo.update!()
      end
    end
  end

  describe "POST /api/v1/mobile/check-in/signatures (late arrivals)" do
    defp check_in!(conn, booking) do
      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )
    end

    test "adds a late guest's own signature to the existing check-in", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()
      check_in!(conn, booking)

      guest =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Late Guest"
        })

      response =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: [guest]
        })

      assert %{"data" => %{"signatures" => signatures}} =
               json_response(response, 201)

      assert Enum.map(signatures, & &1["full_name"]) |> Enum.sort() ==
               ["Jane Member", "Late Guest"]

      # Replay is a no-op.
      replay =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: [guest]
        })

      assert json_response(replay, 201)
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 2
    end

    test "rejects a booking that has not been checked in", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      response =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: [signature_payload(%{"role" => "adult_guest"})]
        })

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "has not been checked in"
    end
  end

  describe "returning visitors (waiver reuse)" do
    defp signed_check_in!(conn, booking, extra \\ %{}) do
      payload =
        with_signing(
          Map.merge(
            %{
              property: "tahoe",
              booking_ids: [to_string(booking.id)],
              rules_agreed: true
            },
            extra
          )
        )

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )
    end

    defp lookup(conn, params) do
      conn
      |> post(
        ~p"/api/v1/mobile/waivers/lookup",
        Map.put(params, :property, "tahoe")
      )
      |> json_response(200)
    end

    defp returning_entry(overrides \\ %{}) do
      Map.merge(
        %{
          "client_arrival_id" => Ecto.UUID.generate(),
          "role" => "member",
          "full_name" => "Jane Member",
          "arrived_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "host_agreement_acknowledged" => true
        },
        overrides
      )
    end

    test "the member's earlier signature covers their next stay", %{conn: conn} do
      user = Ysc.AccountsFixtures.user_fixture()
      first = active_check_in_booking_fixture(%{user_id: user.id})
      signed_check_in!(conn, first)

      {checkin, checkout} = {first.checkin_date, first.checkout_date}
      _ = {checkin, checkout}

      second = booking_fixture(%{user_id: user.id, status: :complete})

      assert %{"data" => %{"valid" => true, "waiver_version" => "2026-12-03"}} =
               lookup(conn, %{
                 waiver_sha256: Ysc.Bookings.WaiverVersion.hash(@waiver_text),
                 role: "member",
                 booking_id: second.reference_id
               })
    end

    test "lookup reports outdated when the waiver text has changed", %{
      conn: conn
    } do
      user = Ysc.AccountsFixtures.user_fixture()
      first = active_check_in_booking_fixture(%{user_id: user.id})
      signed_check_in!(conn, first)

      assert %{"data" => %{"valid" => false, "reason" => "outdated"}} =
               lookup(conn, %{
                 waiver_sha256: Ysc.Bookings.WaiverVersion.hash("new rules"),
                 role: "member",
                 booking_id: first.reference_id
               })
    end

    test "lookup reports none for a stranger", %{conn: conn} do
      assert %{"data" => %{"valid" => false, "reason" => "none"}} =
               lookup(conn, %{
                 waiver_sha256: Ysc.Bookings.WaiverVersion.hash(@waiver_text),
                 role: "adult_guest",
                 full_name: "Nobody Here",
                 email: "nobody@example.com"
               })
    end

    test "a guest is matched on name AND email/phone, ignoring case and spacing",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      guest =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Gus Guest",
          "email" => "Gus@Example.com",
          "phone" => "(530) 555-0100",
          "host_agreement_acknowledged" => false
        })

      signed_check_in!(conn, booking, %{
        signatures: [signature_payload(), guest]
      })

      sha = Ysc.Bookings.WaiverVersion.hash(@waiver_text)
      base = %{waiver_sha256: sha, role: "adult_guest"}

      assert %{"data" => %{"valid" => true}} =
               lookup(
                 conn,
                 Map.merge(base, %{
                   full_name: "  gus   GUEST ",
                   email: "gus@example.com"
                 })
               )

      assert %{"data" => %{"valid" => true}} =
               lookup(
                 conn,
                 Map.merge(base, %{
                   full_name: "Gus Guest",
                   phone: "530.555.0100"
                 })
               )

      # Same name, different contact: not them.
      assert %{"data" => %{"valid" => false, "reason" => "none"}} =
               lookup(
                 conn,
                 Map.merge(base, %{
                   full_name: "Gus Guest",
                   email: "other@example.com"
                 })
               )

      # Name alone is never enough.
      assert %{"data" => %{"valid" => false}} =
               lookup(conn, Map.merge(base, %{full_name: "Gus Guest"}))
    end

    test "a returning member's next stay logs a 'returning' arrival with the host agreement",
         %{conn: conn} do
      user = Ysc.AccountsFixtures.user_fixture()
      first = active_check_in_booking_fixture(%{user_id: user.id})
      signed_check_in!(conn, first)
      [original] = Repo.all(Ysc.Bookings.CheckInSignature)

      # Next visit: exercised at the context level so the test does not depend on
      # the fixture's stay window.
      second = booking_fixture(%{user_id: user.id, status: :complete})

      assert {:ok, check_in} =
               Ysc.Bookings.create_check_in(%{
                 rules_agreed: true,
                 bookings: [second],
                 client_check_in_id: Ecto.UUID.generate(),
                 waiver: %{
                   "body" => @waiver_text,
                   "sha256" => Ysc.Bookings.WaiverVersion.hash(@waiver_text),
                   "version" => "2026-12-03"
                 },
                 host_agreement: %{
                   "body" => @host_text,
                   "sha256" => Ysc.Bookings.WaiverVersion.hash(@host_text),
                   "version" => "2026-12-03"
                 },
                 signatures: [],
                 returning: [returning_entry()]
               })

      assert [arrival] = check_in.arrivals
      assert arrival.kind == "returning"
      assert arrival.signature_id == original.id
      assert arrival.host_agreement_acknowledged
      assert arrival.host_agreement_version_id
      assert check_in.signatures == []
    end

    test "many returning guests share one coverage query and keep their own signatures",
         %{conn: conn} do
      first = active_check_in_booking_fixture()

      guests = [
        {"Alice Guest", "alice@example.com"},
        {"Bob Guest", "bob@example.com"},
        {"Cara Guest", "cara@example.com"}
      ]

      guest_payloads =
        Enum.map(guests, fn {name, email} ->
          signature_payload(%{
            "role" => "adult_guest",
            "full_name" => name,
            "email" => email,
            "host_agreement_acknowledged" => false
          })
        end)

      signed_check_in!(conn, first, %{
        signatures: [signature_payload() | guest_payloads]
      })

      originals =
        from(s in Ysc.Bookings.CheckInSignature,
          where: s.role == "adult_guest"
        )
        |> Repo.all()
        |> Map.new(&{&1.full_name, &1.id})

      second = booking_fixture(%{user_id: first.user_id, status: :complete})
      sha = Ysc.Bookings.WaiverVersion.hash(@waiver_text)

      returning =
        Enum.map(guests, fn {name, email} ->
          returning_entry(%{
            "role" => "adult_guest",
            "full_name" => name,
            "email" => email
          })
        end)

      {result, coverage_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.Bookings.create_check_in(%{
              rules_agreed: true,
              bookings: [second],
              client_check_in_id: Ecto.UUID.generate(),
              waiver: %{
                "body" => @waiver_text,
                "sha256" => sha,
                "version" => "2026-12-03"
              },
              host_agreement: %{
                "body" => @host_text,
                "sha256" => Ysc.Bookings.WaiverVersion.hash(@host_text),
                "version" => "2026-12-03"
              },
              signatures: [],
              returning: returning
            })
          end,
          pattern: ~r/regexp_replace\(trim\(/,
          caller_pids: [self()]
        )

      assert {:ok, check_in} = result
      assert length(check_in.arrivals) == 3
      assert Enum.all?(check_in.arrivals, &(&1.kind == "returning"))

      for arrival <- check_in.arrivals do
        assert arrival.signature_id == originals[arrival.full_name]
      end

      # One guest-coverage SELECT for the whole party, not one per adult.
      assert coverage_queries == 1
    end

    test "rejects a returning entry that has no current waiver on file", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(%{
            property: "tahoe",
            booking_ids: [to_string(booking.id)],
            rules_agreed: true,
            signatures: [],
            returning: [returning_entry()]
          })
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "no current waiver on file"
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end

    test "an expired signature (older than 12 months) no longer covers", %{
      conn: conn
    } do
      user = Ysc.AccountsFixtures.user_fixture()
      booking = active_check_in_booking_fixture(%{user_id: user.id})
      signed_check_in!(conn, booking)

      # Backdate by briefly lifting the append-only trigger (test only).
      Repo.query!(
        "ALTER TABLE check_in_signatures DISABLE TRIGGER check_in_signatures_no_update"
      )

      Repo.query!(
        "UPDATE check_in_signatures SET inserted_at = inserted_at - interval '400 days'"
      )

      Repo.query!(
        "ALTER TABLE check_in_signatures ENABLE TRIGGER check_in_signatures_no_update"
      )

      assert %{"data" => %{"valid" => false, "reason" => "expired"}} =
               lookup(conn, %{
                 waiver_sha256: Ysc.Bookings.WaiverVersion.hash(@waiver_text),
                 role: "member",
                 booking_id: booking.reference_id
               })
    end

    test "returning children are not a thing: a minor can only be covered by a guardian signature",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(%{
            property: "tahoe",
            booking_ids: [to_string(booking.id)],
            rules_agreed: true,
            returning: [returning_entry(%{"role" => "parent_guardian"})]
          })
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "invalid role"
    end

    test "late arrival can be confirmed as returning", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      guest =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Gus Guest",
          "email" => "gus@example.com",
          "host_agreement_acknowledged" => false
        })

      first = active_check_in_booking_fixture()
      signed_check_in!(conn, first, %{signatures: [signature_payload(), guest]})
      signed_check_in!(conn, booking)

      response =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          returning: [
            returning_entry(%{
              "role" => "adult_guest",
              "full_name" => "Gus Guest",
              "email" => "gus@example.com"
            })
          ]
        })

      assert %{"data" => %{"arrivals" => arrivals}} =
               json_response(response, 201)

      assert Enum.any?(
               arrivals,
               &(&1["kind"] == "returning" and &1["full_name"] == "Gus Guest")
             )
    end
  end

  describe "late arrivals: replays, ownership and receipts" do
    defp late_payload(booking, extra) do
      Map.merge(
        %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload()
        },
        extra
      )
    end

    defp end_stay_today!(booking) do
      today = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()

      Repo.update_all(
        from(b in Ysc.Bookings.Booking, where: b.id == ^booking.id),
        set: [checkout_date: today]
      )
    end

    test "a committed late signature can be replayed after checkout", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()
      signed_check_in!(conn, booking)

      guest =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Late Guest",
          "receipt_email" => "late@example.com"
        })

      payload = late_payload(booking, %{signatures: [guest]})

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in/signatures", payload),
               201
             )

      assert_email_sent(to: "late@example.com")
      end_stay_today!(booking)

      # The kiosk lost the response and replays on the checkout date: the
      # recorded result comes back, nothing is written and nothing is emailed.
      assert %{"data" => %{"signatures" => signatures}} =
               json_response(
                 post(conn, ~p"/api/v1/mobile/check-in/signatures", payload),
                 201
               )

      assert "Late Guest" in Enum.map(signatures, & &1["full_name"])
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 2
      refute_email_sent()

      # A signature that still needs writing is refused after checkout.
      fresh =
        late_payload(booking, %{
          signatures: [
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Too Late"
            })
          ]
        })

      assert %{"error" => error} =
               json_response(
                 post(conn, ~p"/api/v1/mobile/check-in/signatures", fresh),
                 422
               )

      assert error =~ "has already ended"
    end

    test "a signature id owned by another check-in is rejected, not skipped", %{
      conn: conn
    } do
      first = active_check_in_booking_fixture()
      second = active_check_in_booking_fixture()

      shared =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Shared Id"
        })

      signed_check_in!(conn, first, %{signatures: [signature_payload(), shared]})

      signed_check_in!(conn, second)

      assert %{"error" => error} =
               json_response(
                 post(
                   conn,
                   ~p"/api/v1/mobile/check-in/signatures",
                   late_payload(second, %{signatures: [shared]})
                 ),
                 422
               )

      assert error =~ "already belongs to a different check-in"
      # Nothing was stored for the second booking's check-in.
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 3
    end

    test "a returning entry cannot be covered by a signature from the same request",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      gus =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Gus Guest",
          "email" => "gus@example.com",
          "host_agreement_acknowledged" => false
        })

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [signature_payload(), gus],
          returning: [
            returning_entry(%{
              "role" => "adult_guest",
              "full_name" => "Gus Guest",
              "email" => "gus@example.com"
            })
          ]
        })

      assert %{"error" => error} =
               json_response(
                 post(conn, ~p"/api/v1/mobile/check-in", payload),
                 422
               )

      assert error =~ "must sign"
      # All or nothing: the transaction rolled back.
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end

    test "receipt jobs are queued with the signatures, once per signature", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [
            signature_payload(%{"receipt_email" => "jane@example.com"})
          ]
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )

      assert_email_sent(to: "jane@example.com")

      # A replay of the whole check-in returns the stored one and emails nothing.
      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               200
             )

      refute_email_sent()
    end

    test "kiosk coverage stays with the member who signed after a reassignment",
         %{conn: conn} do
      owner = Ysc.AccountsFixtures.user_fixture()
      booking = active_check_in_booking_fixture(%{user_id: owner.id})
      signed_check_in!(conn, booking)

      sha = Ysc.Bookings.WaiverVersion.hash(@waiver_text)

      assert {:ok, _} =
               Ysc.Bookings.find_waiver_coverage(%{role: "member"}, sha, [
                 owner.id
               ])

      new_owner = Ysc.AccountsFixtures.user_fixture()

      assert {:error, :none} =
               Ysc.Bookings.find_waiver_coverage(%{role: "member"}, sha, [
                 new_owner.id
               ])
    end
  end

  describe "host responsibility agreement" do
    test "is required, with the member's acknowledgment", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      base = %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }

      missing =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(Map.put(base, :host_agreement, nil))
        )

      assert %{"error" => e1} = json_response(missing, 422)
      assert e1 =~ "host_agreement"

      not_acked =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(
            Map.put(base, :signatures, [
              signature_payload(%{"host_agreement_acknowledged" => false})
            ])
          )
        )

      assert %{"error" => e2} = json_response(not_acked, 422)
      assert e2 =~ "host responsibility agreement"
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end

    test "is stored once by hash and linked to the member's arrival", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(%{
            property: "tahoe",
            booking_ids: [to_string(booking.id)],
            rules_agreed: true
          })
        )

      assert %{
               "data" => %{
                 "arrivals" => [%{"kind" => "signed", "role" => "member"}]
               }
             } =
               json_response(response, 201)

      assert %Ysc.Bookings.WaiverVersion{
               kind: "host_agreement",
               body: @host_text
             } =
               Repo.get_by!(Ysc.Bookings.WaiverVersion,
                 sha256: Ysc.Bookings.WaiverVersion.hash(@host_text)
               )

      [arrival] = Repo.all(Ysc.Bookings.CheckInArrival)
      assert arrival.host_agreement_acknowledged
      assert arrival.host_agreement_version_id
    end
  end

  describe "marking each person who signs in" do
    alias Ysc.Bookings.{BookingGuest, CheckInArrival}

    defp add_guest!(booking, first, last, opts) do
      Repo.insert!(%BookingGuest{
        booking_id: booking.id,
        first_name: first,
        last_name: last,
        is_booking_user: Keyword.get(opts, :member, false),
        is_child: Keyword.get(opts, :child, false),
        order_index: Keyword.get(opts, :index, 0)
      })
    end

    defp arrival_for!(name) do
      Repo.get_by!(CheckInArrival, full_name: name)
    end

    test "each arrival is tied to its guest, and the member to their account",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()
      jane = add_guest!(booking, "Jane", "Member", member: true)
      lars = add_guest!(booking, "Lars", "Berg", index: 1)

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [
            # The member types a different name than the guest list has.
            signature_payload(%{"full_name" => "J. Member-Lund"}),
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Lars Berg",
              "host_agreement_acknowledged" => nil
            }),
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Walk In",
              "host_agreement_acknowledged" => nil
            })
          ]
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )

      member = arrival_for!("J. Member-Lund")
      assert member.booking_guest_id == jane.id
      assert member.user_id == booking.user_id

      listed_guest = arrival_for!("Lars Berg")
      assert listed_guest.booking_guest_id == lars.id
      assert is_nil(listed_guest.user_id)

      # Someone nobody listed is still recorded, just not tied to a guest.
      walk_in = arrival_for!("Walk In")
      assert is_nil(walk_in.booking_guest_id)
      assert is_nil(walk_in.user_id)
    end

    test "a late arrival is tied to their own guest and never takes over one who already signed in",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()
      jane = add_guest!(booking, "Jane", "Member", member: true)
      lars = add_guest!(booking, "Lars", "Berg", index: 1)
      sofia = add_guest!(booking, "Sofia", "Berg", index: 2)

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [
            signature_payload(),
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Lars Berg",
              "host_agreement_acknowledged" => nil
            })
          ]
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )

      late =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: [
            # Same name as Lars, who is already signed in: must not re-claim him.
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Lars Berg",
              "host_agreement_acknowledged" => nil
            }),
            signature_payload(%{
              "role" => "adult_guest",
              "full_name" => "Sofia Berg",
              "host_agreement_acknowledged" => nil
            })
          ]
        })

      assert json_response(late, 201)

      arrivals = Repo.all(CheckInArrival)
      assert length(arrivals) == 4

      by_guest =
        arrivals
        |> Enum.filter(& &1.booking_guest_id)
        |> Enum.map(&{&1.booking_guest_id, &1.full_name})
        |> Map.new()

      assert by_guest[jane.id] == "Jane Member"
      assert by_guest[lars.id] == "Lars Berg"
      assert by_guest[sofia.id] == "Sofia Berg"

      # Three arrivals are linked; the duplicate "Lars Berg" is not.
      assert map_size(by_guest) == 3
      assert Enum.count(arrivals, &is_nil(&1.booking_guest_id)) == 1
    end

    test "the kiosk roster reports a guest as signed from the stored link", %{
      conn: conn
    } do
      user = Ysc.AccountsFixtures.user_fixture(last_name: "LinkedRoster")
      booking = active_check_in_booking_fixture(user_id: user.id)
      jane = add_guest!(booking, "Jane", "Member", member: true)

      payload =
        with_signing(%{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          signatures: [signature_payload(%{"full_name" => "Totally Different"})]
        })

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in", payload),
               201
             )

      response =
        get(conn, ~p"/api/v1/mobile/bookings/lookup?last_name=LinkedRoster")

      assert %{"data" => [found | _]} = json_response(response, 200)
      guest = Enum.find(found["guests"], &(&1["id"] == to_string(jane.id)))
      assert guest["waiver"]["status"] == "signed"
      assert found["extra_signers"] == []
    end
  end

  describe "request validation hardening" do
    defp base_payload(booking) do
      %{
        property: "tahoe",
        booking_ids: [to_string(booking.id)],
        rules_agreed: true
      }
    end

    test "an oversized signatures list is rejected, not silently dropped", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()
      too_many = for _ <- 1..51, do: signature_payload()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(
            Map.merge(base_payload(booking), %{
              signatures: too_many,
              returning: [returning_entry()]
            })
          )
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "signatures must be a list"
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end

    test "non-list signatures are rejected", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(Map.put(base_payload(booking), :signatures, %{"a" => 1}))
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "signatures must be a list"
    end

    test "the waiver hash is verified even when everyone is returning", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(
            Map.merge(base_payload(booking), %{
              signatures: [],
              returning: [returning_entry()],
              waiver: %{waiver_payload() | "text" => "different text"}
            })
          )
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "does not match"
    end

    test "waiver lookup rejects non-string identity fields instead of crashing",
         %{conn: conn} do
      response =
        post(conn, ~p"/api/v1/mobile/waivers/lookup", %{
          property: "tahoe",
          waiver_sha256: Ysc.Bookings.WaiverVersion.hash(@waiver_text),
          role: "adult_guest",
          full_name: %{"a" => 1},
          email: "x@example.com"
        })

      assert %{"error" => _} = json_response(response, 422)

      response =
        post(conn, ~p"/api/v1/mobile/waivers/lookup", %{
          property: "tahoe",
          waiver_sha256: Ysc.Bookings.WaiverVersion.hash(@waiver_text),
          role: "adult_guest",
          full_name: "Gus Guest",
          phone: ["5"]
        })

      assert %{"error" => _} = json_response(response, 422)
    end

    test "returning entries with non-string fields are rejected", %{conn: conn} do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(
            Map.merge(base_payload(booking), %{
              signatures: [],
              returning: [returning_entry(%{"full_name" => %{"x" => 1}})]
            })
          )
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "returning entries need string"
    end

    test "a returning entry with a non-string arrived_at is a 422, not a crash",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(
            Map.merge(base_payload(booking), %{
              signatures: [],
              returning: [returning_entry(%{"arrived_at" => %{"x" => 1}})]
            })
          )
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "arrived_at"
    end

    test "one check-in cannot mix bookings of different members", %{conn: conn} do
      alice = Ysc.AccountsFixtures.user_fixture()
      bob = Ysc.AccountsFixtures.user_fixture()
      a = active_check_in_booking_fixture(%{user_id: alice.id})
      b = active_check_in_booking_fixture(%{user_id: bob.id})

      response =
        post(
          conn,
          ~p"/api/v1/mobile/check-in",
          with_signing(%{
            property: "tahoe",
            booking_ids: [to_string(a.id), to_string(b.id)],
            rules_agreed: true
          })
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "same member"
      assert Repo.aggregate(Ysc.Bookings.CheckIn, :count) == 0
    end
  end

  describe "late arrivals: receipts and host agreement" do
    test "a replayed late submission does not email a second receipt", %{
      conn: conn
    } do
      booking = active_check_in_booking_fixture()

      assert json_response(
               post(
                 conn,
                 ~p"/api/v1/mobile/check-in",
                 with_signing(base_payload(booking))
               ),
               201
             )

      guest =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Late Guest",
          "receipt_email" => "late@example.com"
        })

      payload = %{
        property: "tahoe",
        booking_id: booking.reference_id,
        waiver: waiver_payload(),
        signatures: [guest]
      }

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in/signatures", payload),
               201
             )

      assert_email_sent(fn email ->
        assert email.to == [{"", "late@example.com"}]
      end)

      assert json_response(
               post(conn, ~p"/api/v1/mobile/check-in/signatures", payload),
               201
             )

      refute_email_sent()
    end

    test "a partly overlapping late submission stores only the missing record",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      assert json_response(
               post(
                 conn,
                 ~p"/api/v1/mobile/check-in",
                 with_signing(base_payload(booking))
               ),
               201
             )

      a =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Alice Guest"
        })

      b =
        signature_payload(%{
          "role" => "adult_guest",
          "full_name" => "Bob Guest"
        })

      late = fn sigs ->
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: sigs
        })
      end

      assert json_response(late.([a]), 201)

      assert %{"data" => %{"signatures" => signatures}} =
               json_response(late.([b, a]), 201)

      names = signatures |> Enum.map(& &1["full_name"]) |> Enum.sort()
      assert names == ["Alice Guest", "Bob Guest", "Jane Member"]
      assert Repo.aggregate(Ysc.Bookings.CheckInSignature, :count) == 3
    end

    test "a member acknowledgment is refused on the late path (no agreement text there)",
         %{conn: conn} do
      booking = active_check_in_booking_fixture()

      assert json_response(
               post(
                 conn,
                 ~p"/api/v1/mobile/check-in",
                 with_signing(base_payload(booking))
               ),
               201
             )

      response =
        post(conn, ~p"/api/v1/mobile/check-in/signatures", %{
          property: "tahoe",
          booking_id: booking.reference_id,
          waiver: waiver_payload(),
          signatures: [
            signature_payload(%{
              "role" => "member",
              "host_agreement_acknowledged" => true
            })
          ]
        })

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "host_agreement_acknowledged"
    end
  end
end
