defmodule Ysc.Bookings.CatalogModulesTest do
  @moduledoc """
  Seasons, pricing rules and rooms live in their own modules; `Ysc.Bookings`
  keeps its public API as delegates. Behavior is covered through the facade in
  `Ysc.BookingsTest`; this checks the modules and the facade agree.
  """
  use Ysc.DataCase, async: false

  alias Ysc.Bookings
  alias Ysc.Bookings.{PricingRules, RoomCategory, Rooms, Seasons}

  describe "Seasons" do
    test "create, get, list and delete work directly and through the facade" do
      attrs = %{
        name: "Delegation Summer",
        property: :tahoe,
        start_date: ~D[2031-06-01],
        end_date: ~D[2031-08-31]
      }

      assert {:ok, season} = Seasons.create_season(attrs)
      assert Bookings.get_season!(season.id) == Seasons.get_season!(season.id)
      assert season in Seasons.list_seasons(:tahoe)
      assert Bookings.list_seasons(:tahoe) == Seasons.list_seasons(:tahoe)

      assert {:ok, _} = Bookings.delete_season(season)
      refute season in Seasons.list_seasons(:tahoe)
    end

    test "an invalid season returns an error changeset" do
      assert {:error, %Ecto.Changeset{}} = Seasons.create_season(%{})
    end
  end

  describe "PricingRules" do
    test "the facade lists the same rules as the module" do
      rule = create_pricing_rule_fixture(%{property: :tahoe})

      assert rule.id in Enum.map(
               PricingRules.list_pricing_rules(:tahoe),
               & &1.id
             )

      assert Bookings.list_pricing_rules(:tahoe) ==
               PricingRules.list_pricing_rules(:tahoe)

      assert Bookings.get_pricing_rule!(rule.id) ==
               PricingRules.get_pricing_rule!(rule.id)
    end

    test "deleting through the facade removes the rule" do
      rule = create_pricing_rule_fixture(%{property: :clear_lake})

      assert {:ok, _} = Bookings.delete_pricing_rule(rule)

      refute rule.id in Enum.map(
               PricingRules.list_pricing_rules(:clear_lake),
               & &1.id
             )
    end
  end

  describe "Rooms" do
    test "list_rooms_by_ids/1 ignores nil and duplicate ids and returns [] for none" do
      room = create_room_fixture(%{property: :tahoe})

      assert [found] = Rooms.list_rooms_by_ids([room.id, room.id, nil])
      assert found.id == room.id
      assert Rooms.list_rooms_by_ids([nil]) == []
    end

    test "the facade agrees with the module" do
      room = create_room_fixture(%{property: :tahoe})

      assert Bookings.get_room!(room.id) == Rooms.get_room!(room.id)
      assert Bookings.list_rooms(:tahoe) == Rooms.list_rooms(:tahoe)
      assert Bookings.list_room_categories() == Rooms.list_room_categories()
    end
  end

  defp create_room_fixture(attrs) do
    {:ok, category} =
      %RoomCategory{}
      |> RoomCategory.changeset(%{
        name: "Test Category #{System.unique_integer()}"
      })
      |> Ysc.Repo.insert()

    {:ok, room} =
      %{
        name: "Test Room #{System.unique_integer()}",
        property: :tahoe,
        room_category_id: category.id,
        capacity_max: 4
      }
      |> Map.merge(attrs)
      |> Rooms.create_room()

    room
  end

  defp create_pricing_rule_fixture(attrs) do
    {:ok, rule} =
      %{
        amount: Money.new(100, :USD),
        booking_mode: :room,
        price_unit: :per_person_per_night,
        property: :tahoe
      }
      |> Map.merge(attrs)
      |> PricingRules.create_pricing_rule()

    rule
  end
end
