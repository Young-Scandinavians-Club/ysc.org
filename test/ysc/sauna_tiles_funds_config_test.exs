defmodule Ysc.SaunaTilesFundsConfigTest do
  # Changes application config, so it must not run alongside other tests.
  use Ysc.DataCase, async: false

  import Ysc.SaunaTilesFixtures

  alias Ysc.SaunaTiles

  setup do
    previous = Application.get_env(:ysc, :sauna_tile_funds)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ysc, :sauna_tile_funds, previous),
        else: Application.delete_env(:ysc, :sauna_tile_funds)
    end)
  end

  test "qualifying funds are configurable" do
    Application.put_env(:ysc, :sauna_tile_funds, ["Sauna Roof Fund"])

    assert SaunaTiles.tile_fund?(donation_fixture(fund: "Sauna Roof Fund"))
    refute SaunaTiles.tile_fund?(donation_fixture())
  end
end
