defmodule YscWeb.Api.PropertiesControllerTest do
  @moduledoc """
  Tests for the mobile API properties info endpoint.

  Covers static property info, settings overrides, tab structure,
  markdown content, validation, and authentication.
  """
  use YscWeb.ConnCase, async: false

  import Ysc.AccountsFixtures

  alias Ysc.Bookings
  alias Ysc.Bookings.DoorCode
  alias Ysc.Repo
  alias Ysc.Settings
  alias Ysc.SiteSettings.SiteSetting
  alias Ysc.Test.KioskAPIKeyHelper
  alias YscWeb.BookingDisplay

  @test_token "test-kiosk-secret"
  @expected_tab_ids ~w(welcome etiquette bears parking checkout emergency)
  @expected_clear_lake_tab_ids ~w(welcome sleeping etiquette water parking checkout emergency)

  setup %{conn: conn} do
    original = KioskAPIKeyHelper.capture_kiosk_api_key!(@test_token)
    Settings.clear_cache()

    on_exit(fn ->
      KioskAPIKeyHelper.restore_kiosk_api_key!(original)
    end)

    authed_conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{@test_token}")

    {:ok, conn: authed_conn}
  end

  describe "GET /api/v1/mobile/properties/:property/info" do
    test "returns property info for tahoe", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["property"] == "tahoe"
      assert data["name"] == "Lake Tahoe Cabin"
    end

    test "returns property info for clear_lake", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["property"] == "clear_lake"
      assert data["name"] == "Clear Lake Cabin"
    end

    test "response includes all required top-level fields", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert Map.has_key?(data, "property")
      assert Map.has_key?(data, "name")
      assert Map.has_key?(data, "content_format")
      assert data["content_format"] == "markdown"
      assert Map.has_key?(data, "check_in_time")
      assert Map.has_key?(data, "check_out_time")
      assert Map.has_key?(data, "check_in_instructions")
      assert Map.has_key?(data, "check_out_instructions")
      assert Map.has_key?(data, "notices")
      assert Map.has_key?(data, "wifi_network")
      assert Map.has_key?(data, "wifi_password")
      assert Map.has_key?(data, "door_code")
      assert Map.has_key?(data, "rooms")
      assert Map.has_key?(data, "tabs")
      assert Map.has_key?(data, "additional_settings")
    end

    test "rooms is an array of objects with id and name", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert is_list(data["rooms"])

      for room <- data["rooms"] do
        assert Map.has_key?(room, "id")
        assert Map.has_key?(room, "name")
        assert is_binary(room["id"])
        assert is_binary(room["name"])
      end
    end

    test "tahoe response includes rooms when rooms exist", %{conn: conn} do
      {:ok, category} =
        %Ysc.Bookings.RoomCategory{}
        |> Ysc.Bookings.RoomCategory.changeset(%{
          name: "Test Category #{System.unique_integer()}"
        })
        |> Repo.insert()

      {:ok, room} =
        Bookings.create_room(%{
          name: "Test Room #{System.unique_integer()}",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4
        })

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      room_ids = Enum.map(data["rooms"], & &1["id"])
      assert to_string(room.id) in room_ids
    end

    test "tahoe uses static check-in and check-out times when no overrides", %{
      conn: conn
    } do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["check_in_time"] == BookingDisplay.checkin_time_label()
      assert data["check_out_time"] == BookingDisplay.checkout_time_label()
    end

    test "clear_lake uses static check-in and check-out times", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["check_in_time"] == BookingDisplay.checkin_time_label()
      assert data["check_out_time"] == BookingDisplay.checkout_time_label()
    end

    test "tahoe returns tabs in correct order with all categories", %{
      conn: conn
    } do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      tab_ids = Enum.map(tabs, & &1["id"])
      assert tab_ids == @expected_tab_ids
    end

    test "each tab has id, title, and sections", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)

      for tab <- tabs do
        assert Map.has_key?(tab, "id")
        assert Map.has_key?(tab, "title")
        assert Map.has_key?(tab, "sections")
        assert is_list(tab["sections"])
      end
    end

    test "each tab has at least one section", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)

      for tab <- tabs do
        refute Enum.empty?(tab["sections"]),
               "Tab #{tab["id"]} should have at least one section"
      end
    end

    test "each section has title and content", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)

      for tab <- tabs do
        for section <- tab["sections"] do
          assert Map.has_key?(section, "title")
          assert Map.has_key?(section, "content")
          assert is_binary(section["title"])
          assert is_binary(section["content"])
        end
      end
    end

    test "welcome tab has expected sections", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      welcome_tab = Enum.find(tabs, &(&1["id"] == "welcome"))

      section_titles = Enum.map(welcome_tab["sections"], & &1["title"])
      assert "Welcome to the cabin" in section_titles
      assert "Settling in" in section_titles
    end

    test "etiquette tab covers quiet hours and pets", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      etiquette_tab = Enum.find(tabs, &(&1["id"] == "etiquette"))

      sections_text =
        etiquette_tab["sections"] |> Enum.map_join(" ", & &1["content"])

      assert sections_text =~ "10:00 PM"
      assert sections_text =~ "Pets"
    end

    test "parking tab has expected sections", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      parking_tab = Enum.find(tabs, &(&1["id"] == "parking"))

      section_titles = Enum.map(parking_tab["sections"], & &1["title"])
      assert "Parking" in section_titles
      assert "Winter driving" in section_titles
    end

    test "clear_lake water tab covers dock access and mussel inspection", %{
      conn: conn
    } do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      water_tab = Enum.find(tabs, &(&1["id"] == "water"))

      sections_text =
        water_tab["sections"] |> Enum.map_join(" ", & &1["content"])

      assert sections_text =~ "mooring"
      assert sections_text =~ "Quagga"
    end

    test "clear_lake etiquette tab covers quiet hours", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      etiquette_tab = Enum.find(tabs, &(&1["id"] == "etiquette"))

      sections_text =
        etiquette_tab["sections"] |> Enum.map_join(" ", & &1["content"])

      assert sections_text =~ "midnight"
    end

    test "clear_lake sleeping tab describes both seasons", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      sleeping_tab = Enum.find(tabs, &(&1["id"] == "sleeping"))

      titles = Enum.map(sleeping_tab["sections"], & &1["title"])

      text =
        sleeping_tab["sections"] |> Enum.map_join(" ", & &1["content"])

      assert "Winter (Nov 1 – Apr 30)" in titles
      assert "Summer (May 1 – Oct 31)" in titles
      assert text =~ "three rooms"
      assert text =~ "queen"
      assert text =~ "full-size"
      assert text =~ "bedside tables, lamps, heaters"
      assert text =~ "Camp on the lawn"
      assert text =~ "Beds are not set up"
      assert text =~ "Thursday mornings"
    end

    test "emergency tab leads with 911 and the cabin address", %{conn: conn} do
      for {property, address} <- [
            {"tahoe", "2685 Cedar Lane, Homewood, CA 96141"},
            {"clear_lake", "9325 Bass Road, Kelseyville, CA 95451"}
          ] do
        response = get(conn, ~p"/api/v1/mobile/properties/#{property}/info")

        assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
        emergency_tab = Enum.find(tabs, &(&1["id"] == "emergency"))
        [first | _] = emergency_tab["sections"]

        assert first["title"] == "Call 911"
        assert first["content"] =~ address

        assert Enum.any?(
                 emergency_tab["sections"],
                 &String.starts_with?(&1["title"], "Local services")
               )
      end
    end

    test "content has nothing obsolete or pre-arrival", %{conn: conn} do
      for property <- ["tahoe", "clear_lake"] do
        response = get(conn, ~p"/api/v1/mobile/properties/#{property}/info")

        assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)

        text =
          tabs
          |> Enum.flat_map(& &1["sections"])
          |> Enum.map_join(" ", & &1["content"])

        # The kiosk replaced the guest book and shows Wi-Fi itself.
        refute text =~ ~r/guest book/i
        refute text =~ "Wi-Fi"
        refute text =~ ~r/in advance\*\* on the website/
      end
    end

    test "clear_lake returns tabs in correct order", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      tab_ids = Enum.map(tabs, & &1["id"])
      assert tab_ids == @expected_clear_lake_tab_ids
    end

    test "content includes markdown formatting", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      welcome_tab = Enum.find(tabs, &(&1["id"] == "welcome"))
      first_section = hd(welcome_tab["sections"])

      assert first_section["content"] =~ "**"
    end

    test "bears tab Bear Safety has numbered list", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      bears_tab = Enum.find(tabs, &(&1["id"] == "bears"))

      bear_section =
        Enum.find(
          bears_tab["sections"],
          &(&1["title"] == "The electric bear wire")
        )

      assert bear_section["content"] =~ "1."
      assert bear_section["content"] =~ "2."
    end

    test "checkout Dugnad checklist has bullet list", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => %{"tabs" => tabs}} = json_response(response, 200)
      checkout_tab = Enum.find(tabs, &(&1["id"] == "checkout"))

      checklist_section =
        Enum.find(
          checkout_tab["sections"],
          &(&1["title"] == "Dugnad: leave it better than you found it")
        )

      assert checklist_section["content"] =~ "-"
      assert checklist_section["content"] =~ "Club bedding"
    end

    test "tahoe_check_in_time from settings overrides static default", %{
      conn: conn
    } do
      %SiteSetting{
        name: "tahoe_check_in_time",
        value: "4:00 PM",
        group: "tahoe"
      }
      |> Repo.insert!()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["check_in_time"] == "4:00 PM"
    end

    test "tahoe_check_out_time from settings overrides static default", %{
      conn: conn
    } do
      %SiteSetting{
        name: "tahoe_check_out_time",
        value: "10:00 AM",
        group: "tahoe"
      }
      |> Repo.insert!()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["check_out_time"] == "10:00 AM"
    end

    test "additional_settings contains property-prefixed settings", %{
      conn: conn
    } do
      %SiteSetting{name: "tahoe_door_code", value: "1234", group: "tahoe"}
      |> Repo.insert!()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["additional_settings"]["door_code"] == "1234"
    end

    test "top-level door_code uses active door code when present", %{
      conn: conn
    } do
      %SiteSetting{name: "tahoe_door_code", value: "1234", group: "tahoe"}
      |> Repo.insert!()

      {:ok, _door_code} =
        %DoorCode{}
        |> DoorCode.changeset(%{
          code: "ACT1",
          property: :tahoe,
          active_from: DateTime.utc_now()
        })
        |> Repo.insert()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["door_code"] == "ACT1"
    end

    test "top-level door_code falls back to settings when no active door code",
         %{
           conn: conn
         } do
      %SiteSetting{name: "tahoe_door_code", value: "5678", group: "tahoe"}
      |> Repo.insert!()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["door_code"] == "5678"
    end

    test "check_in_instructions from settings appears in response", %{
      conn: conn
    } do
      %SiteSetting{
        name: "tahoe_check_in_instructions",
        value: "Use the keypad. Code is 5678.",
        group: "tahoe"
      }
      |> Repo.insert!()

      Settings.clear_cache()

      response = get(conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["check_in_instructions"] == "Use the keypad. Code is 5678."
    end

    test "returns 400 for invalid property", %{conn: conn} do
      response = get(conn, ~p"/api/v1/mobile/properties/invalid/info")

      assert json_response(response, 400) == %{
               "error" => "invalid property. Use 'tahoe' or 'clear_lake'"
             }
    end

    test "returns 400 for empty property path segment", %{conn: conn} do
      response = get(conn, "/api/v1/mobile/properties//info")

      assert response.status in [400, 404]
    end

    test "returns 401 without authorization header", %{conn: conn} do
      unauthed_conn = delete_req_header(conn, "authorization")
      response = get(unauthed_conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert json_response(response, 401)
    end

    test "returns 401 with invalid token", %{conn: conn} do
      bad_conn =
        conn
        |> delete_req_header("authorization")
        |> put_req_header("authorization", "Bearer wrong-token")

      response = get(bad_conn, ~p"/api/v1/mobile/properties/tahoe/info")

      assert json_response(response, 401)
    end

    test "returns the cabin master's contact when someone holds the role", %{
      conn: conn
    } do
      user_fixture(%{first_name: "Casey", last_name: "Master"})
      |> Ecto.Changeset.change(
        board_position: :clear_lake_cabin_master,
        phone_number: "+14155551234"
      )
      |> Repo.update!()

      response = get(conn, ~p"/api/v1/mobile/properties/clear_lake/info")

      assert %{"data" => data} = json_response(response, 200)
      assert data["cabin_master"]["name"] == "Casey Master"
      assert data["cabin_master"]["phone"] =~ "555"
      assert data["cabin_master"]["email"] == Ysc.EmailConfig.clear_lake_email()
    end

    test "falls back to the cabin mailbox when no one is cabin master", %{
      conn: conn
    } do
      for {property, email} <- [
            {"tahoe", Ysc.EmailConfig.tahoe_email()},
            {"clear_lake", Ysc.EmailConfig.clear_lake_email()}
          ] do
        response = get(conn, ~p"/api/v1/mobile/properties/#{property}/info")

        assert %{"data" => data} = json_response(response, 200)

        assert data["cabin_master"] == %{
                 "name" => nil,
                 "phone" => nil,
                 "email" => email
               }

        # The emergency tab always says how to reach the Cabin Master.
        emergency = Enum.find(data["tabs"], &(&1["id"] == "emergency"))

        cabin_master =
          Enum.find(emergency["sections"], &(&1["title"] == "Cabin Master"))

        assert cabin_master["content"] =~ email
      end
    end

    test "rules text doesn't change when the cabin master changes hands", %{
      conn: conn
    } do
      tabs_now = fn ->
        get(conn, ~p"/api/v1/mobile/properties/tahoe/info")
        |> json_response(200)
        |> get_in(["data", "tabs"])
      end

      before = tabs_now.()

      user_fixture(%{first_name: "Robin", last_name: "Newmaster"})
      |> Ecto.Changeset.change(
        board_position: :tahoe_cabin_master,
        phone_number: "+14155559876"
      )
      |> Repo.update!()

      # The rules are part of the signed waiver; a new Cabin Master must not
      # make everyone re-sign.
      assert tabs_now.() == before
    end

    test "loads cabin master once without password hashes", %{conn: conn} do
      user_fixture(%{first_name: "Riley", last_name: "Master"})
      |> Ecto.Changeset.change(
        board_position: :tahoe_cabin_master,
        board_bio: "properties api must not load this bio"
      )
      |> Repo.update!()

      {response, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> get(conn, ~p"/api/v1/mobile/properties/tahoe/info") end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert %{"data" => data} = json_response(response, 200)
      assert data["property"] == "tahoe"
      assert password_cols == 0

      {_response, user_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> get(conn, ~p"/api/v1/mobile/properties/tahoe/info") end,
          pattern: ~r/FROM "users"/i,
          caller_pids: [self()]
        )

      assert user_queries == 1
    end
  end
end
