defmodule YscWeb.AdminSaunaTileNewLiveTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.Export
  alias Ysc.SaunaTiles.TileOrder

  defp submit(view, params) do
    render_submit(view, "save", %{"tile" => params})
  end

  describe "access" do
    test "redirects visitors who are not signed in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log-in"}}} =
               live(conn, ~p"/admin/sauna-tiles/new")
    end

    test "refuses ordinary members", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())
      assert {:error, {:redirect, _}} = live(conn, ~p"/admin/sauna-tiles/new")
    end
  end

  describe "as an admin" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture(%{role: :admin}))}
    end

    test "creates a tile with no donation and shows its private link", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")

      view
      |> form("#admin-sauna-tile-form",
        tile: %{
          "donor_name" => "Test Person",
          "donor_email" => "test@example.com",
          "tile_tier" => "clip_art"
        }
      )
      |> render_submit()

      assert has_element?(view, "#sauna-tile-created")
      assert [order] = Ysc.Repo.all(TileOrder)
      assert order.payment_id == nil
      assert order.tile_tier == :clip_art
      assert order.donor_name == "Test Person"
      assert order.status == :pending_design

      assert has_element?(
               view,
               ~s(#sauna-tile-created-link[href="#{SaunaTiles.design_url(order)}"])
             )
    end

    test "the created link opens the editor, with clip art for a clip art tile",
         %{conn: conn} do
      {:ok, order} =
        SaunaTiles.create_admin_order(%{
          donor_name: "Test Person",
          tile_tier: "clip_art"
        })

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert has_element?(view, "#sauna-tile-form")
      assert has_element?(view, "#sauna-tile-clip-art")
      refute render(view) =~ "donation of"

      submit(view, %{"line_1" => "HEJ", "clip_art" => "norway"})

      assert has_element?(view, "#sauna-tile-submitted")
    end

    test "a text-only admin tile gets no clip art", %{conn: conn} do
      {:ok, order} =
        SaunaTiles.create_admin_order(%{
          donor_name: "Plain",
          tile_tier: "text_only"
        })

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")
      refute has_element?(view, "#sauna-tile-clip-art")
    end

    test "needs a name, a valid email and a tile type", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")

      html =
        view
        |> form("#admin-sauna-tile-form",
          tile: %{
            "donor_name" => "",
            "donor_email" => "not-an-email",
            "tile_tier" => "clip_art"
          }
        )
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert html =~ "must be an email address"
      assert Ysc.Repo.all(TileOrder) == []
    end

    test "the order appears in the export as added by an admin" do
      {:ok, _} =
        SaunaTiles.create_admin_order(%{
          donor_name: "Test Person",
          tile_tier: "text_only"
        })

      [row] = Export.rows(SaunaTiles.list_orders_for_export())
      cells = Map.new(Enum.zip(Export.headers(), row))

      assert cells["Donor name"] == "Test Person"
      assert cells["Donation amount"] == ""
      assert cells["Payment reference"] == "Added by admin"
      assert cells["Tile type"] == "Text only"
    end
  end
end
