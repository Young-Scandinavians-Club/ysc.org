defmodule Ysc.Bookings.DoorCodesTest do
  use Ysc.DataCase, async: true

  alias Ysc.Bookings
  alias Ysc.Bookings.DoorCodes

  describe "create_door_code/1" do
    test "makes the new code the only active one for its property" do
      assert {:ok, first} =
               DoorCodes.create_door_code(%{property: :tahoe, code: "1111"})

      assert {:ok, second} =
               DoorCodes.create_door_code(%{property: :tahoe, code: "2222"})

      assert DoorCodes.get_active_door_code(:tahoe).id == second.id
      assert Ysc.Repo.reload!(first).active_to
    end

    test "does not touch another property's active code" do
      assert {:ok, clear_lake} =
               DoorCodes.create_door_code(%{
                 property: :clear_lake,
                 code: "3333"
               })

      assert {:ok, _} =
               DoorCodes.create_door_code(%{property: :tahoe, code: "4444"})

      assert DoorCodes.get_active_door_code(:clear_lake).id == clear_lake.id
    end

    test "rejects attributes without a property or code" do
      assert {:error, :invalid_attributes} =
               DoorCodes.create_door_code(%{property: :tahoe})

      assert {:error, :invalid_attributes} =
               DoorCodes.create_door_code(%{code: "5555"})
    end
  end

  describe "listing" do
    test "get_recent_door_codes/2 returns the latest three and can exclude one code" do
      for code <- ~w(1000 2000 3000 4000) do
        {:ok, _} = DoorCodes.create_door_code(%{property: :tahoe, code: code})
      end

      assert length(DoorCodes.get_recent_door_codes(:tahoe)) == 3

      refute "4000" in Enum.map(
               DoorCodes.get_recent_door_codes(:tahoe, "4000"),
               & &1.code
             )
    end

    test "get_door_code!/1 raises for an unknown id" do
      assert_raise Ecto.NoResultsError, fn ->
        DoorCodes.get_door_code!(Ecto.ULID.generate())
      end
    end
  end

  describe "the Bookings facade" do
    test "delegates door codes and blackouts to the extracted modules" do
      assert {:ok, code} =
               Bookings.create_door_code(%{property: :tahoe, code: "9999"})

      assert Bookings.get_active_door_code(:tahoe).id == code.id

      assert Bookings.list_door_codes(:tahoe) ==
               DoorCodes.list_door_codes(:tahoe)

      assert Bookings.list_blackouts() ==
               Ysc.Bookings.Blackouts.list_blackouts()

      assert Bookings.has_blackout?(:tahoe, ~D[2030-01-01], ~D[2030-01-03]) ==
               Ysc.Bookings.Blackouts.has_blackout?(
                 :tahoe,
                 ~D[2030-01-01],
                 ~D[2030-01-03]
               )
    end
  end
end
