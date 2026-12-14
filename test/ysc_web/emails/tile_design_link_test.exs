defmodule YscWeb.Emails.TileDesignLinkTest do
  use Ysc.DataCase, async: true

  import Ysc.SaunaTilesFixtures

  alias Ysc.Accounts.EmailCategories
  alias Ysc.SaunaTiles
  alias YscWeb.Emails.Notifier
  alias YscWeb.Emails.TileDesignLink

  test "is registered as a transactional (account) email" do
    assert Notifier.get_template_module("tile_design_link") == TileDesignLink
    assert EmailCategories.get_category("tile_design_link") == :account
  end

  test "carries the private link and describes a thank-you for kitchen donors" do
    order =
      tile_order_fixture(amount: Money.new(:USD, 250), name: "Ada Lovelace")

    data = TileDesignLink.prepare_email_data(order)

    assert data.first_name == "Ada"
    assert data.tile_url == SaunaTiles.design_url(order)
    assert data.tile_clip_art

    html = TileDesignLink.render(data)
    assert html =~ data.tile_url
    assert html =~ "Hej Ada"
    assert html =~ "new Tahoe cabin kitchen"
    assert html =~ "sauna wall"
    assert html =~ "clip art"
    refute String.downcase(html) =~ "fundrais"
  end

  test "text-only tiles do not mention clip art" do
    order = tile_order_fixture(amount: Money.new(:USD, 200))

    html =
      order |> TileDesignLink.prepare_email_data() |> TileDesignLink.render()

    refute html =~ "clip art"
  end
end
