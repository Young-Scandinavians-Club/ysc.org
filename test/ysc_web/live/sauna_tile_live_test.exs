defmodule YscWeb.SaunaTileLiveTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.SaunaTilesFixtures

  alias Ysc.SaunaTiles

  defp usd(amount), do: Money.new(:USD, amount)

  # The text in a box: the value of its input when editable, else its text.
  defp cell_text(view, row, col) do
    fragment =
      view
      |> element("#sauna-tile-preview-r#{row}c#{col}")
      |> render()
      |> LazyHTML.from_fragment()

    text =
      case LazyHTML.attribute(fragment, "value") do
        [value] -> value
        _ -> LazyHTML.text(fragment)
      end

    text |> String.replace("\u00A0", " ") |> String.trim()
  end

  # The boxes are filled by the SaunaTileGrid hook, which writes the hidden
  # line inputs and fires the form's change event; tests send that event.
  defp change(view, params) do
    render_change(view, "validate", %{"tile" => params})
  end

  defp submit(view, params) do
    render_submit(view, "save", %{"tile" => params})
  end

  describe "access" do
    test "an unknown token shows a generic invalid-link page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/not-a-real-token")

      assert has_element?(view, "#sauna-tile-invalid")
      refute has_element?(view, "#sauna-tile-form")
      refute has_element?(view, "#sauna-tile-preview")
    end

    test "works without signing in", %{conn: conn} do
      order = tile_order_fixture()
      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert has_element?(view, "#sauna-tile-form")
      assert has_element?(view, "#sauna-tile-preview")
    end

    test "a token opens only its own order, even for a signed-in member", %{
      conn: conn
    } do
      mine = tile_order_fixture(name: "Mine")
      theirs = tile_order_fixture(name: "Theirs")
      {:ok, _} = SaunaTiles.submit_design(theirs, %{"line_1" => "SECRET TEXT"})

      conn = log_in_user(conn, user_fixture())
      {:ok, view, html} = live(conn, ~p"/sauna-tiles/#{mine.token}")

      assert has_element?(view, "#sauna-tile-form")
      refute html =~ "SECRET TEXT"
      refute cell_text(view, 0, 0) == "S"
    end

    test "an order id, payment id or a guessed neighbour token is not accepted",
         %{conn: conn} do
      order = tile_order_fixture()

      for bad <- [order.id, order.payment_id, String.upcase(order.token) <> "x"] do
        {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{bad}")
        assert has_element?(view, "#sauna-tile-invalid")
      end
    end

    test "a design cannot be written through someone else's page", %{conn: conn} do
      mine = tile_order_fixture()
      theirs = tile_order_fixture()

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{mine.token}")

      render_submit(view, "save", %{
        "tile" => %{
          "line_1" => "MINE",
          "id" => theirs.id,
          "token" => theirs.token
        }
      })

      assert SaunaTiles.get_order_by_token(mine.token).line_1 == "MINE"
      assert SaunaTiles.get_order_by_token(theirs.token).line_1 == ""

      assert SaunaTiles.get_order_by_token(theirs.token).status ==
               :pending_design
    end
  end

  describe "text-only tile ($200)" do
    setup %{conn: conn} do
      order = tile_order_fixture(amount: usd(200))
      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")
      %{view: view, order: order}
    end

    test "offers no clip art", %{view: view} do
      refute has_element?(view, "#sauna-tile-clip-art")
      refute has_element?(view, "#sauna-tile-preview-art")
    end

    test "a saved design fills the boxes from the first column", %{
      conn: conn,
      order: order
    } do
      {:ok, _} =
        SaunaTiles.submit_design(order, %{
          "line_1" => "HEJ",
          "line_2" => "A & B"
        })

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert cell_text(view, 0, 0) == "H"
      assert cell_text(view, 0, 1) == "E"
      assert cell_text(view, 0, 2) == "J"
      assert cell_text(view, 0, 3) == ""
      assert cell_text(view, 1, 2) == "&"
      assert cell_text(view, 2, 0) == ""
    end

    test "every box is an input, 23 per line, so text can start anywhere", %{
      view: view
    } do
      for row <- 0..2 do
        assert view
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.query(~s([data-box][data-row="#{row}"]))
               |> Enum.count() == 23
      end

      assert has_element?(
               view,
               ~s(#sauna-tile-preview[phx-hook="SaunaTileGrid"])
             )

      assert has_element?(
               view,
               ~s(input[type=hidden][name="tile[line_1]"][data-line="0"])
             )
    end

    test "leading spaces put the text in a later box", %{
      conn: conn,
      order: order
    } do
      {:ok, _} =
        SaunaTiles.submit_design(order, %{
          "line_1" => "     HEJ",
          "line_3" => "          X"
        })

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert cell_text(view, 0, 4) == ""
      assert cell_text(view, 0, 5) == "H"
      assert cell_text(view, 0, 7) == "J"
      assert cell_text(view, 2, 10) == "X"
    end

    test "each line has a Clear button for the grid hook", %{view: view} do
      assert has_element?(view, ~s(#sauna-tile-clear-1[data-clear-line="0"]))
      assert has_element?(view, ~s(#sauna-tile-clear-3[data-clear-line="2"]))
    end

    test "shows live character counts out of 23", %{view: view} do
      assert has_element?(view, "#sauna-tile-count-1", "0 / 23")
      change(view, %{"line_1" => "HEJ"})
      assert has_element?(view, "#sauna-tile-count-1", "3 / 23")
    end

    test "flags a line that is too long and refuses to submit it", %{
      view: view,
      order: order
    } do
      html = change(view, %{"line_1" => String.duplicate("A", 24)})

      assert html =~ "maximum is 23"
      assert has_element?(view, "#sauna-tile-count-1.text-red-600")

      submit(view, %{"line_1" => String.duplicate("A", 24)})

      refute has_element?(view, "#sauna-tile-submitted")

      assert SaunaTiles.get_order_by_token(order.token).status ==
               :pending_design
    end

    test "submits, confirms, and can be edited again", %{
      view: view,
      order: order
    } do
      submit(view, %{"line_1" => "FIRST"})

      assert has_element?(view, "#sauna-tile-submitted")
      saved = SaunaTiles.get_order_by_token(order.token)
      assert saved.status == :submitted
      assert saved.line_1 == "FIRST"
      assert %DateTime{} = saved.submitted_at

      assert has_element?(view, "#sauna-tile-submit", "Update my tile design")

      submit(view, %{"line_1" => "SECOND"})

      assert SaunaTiles.get_order_by_token(order.token).line_1 == "SECOND"
    end

    test "a forged clip art value is rejected", %{view: view, order: order} do
      render_submit(view, "save", %{
        "tile" => %{"line_1" => "HEJ", "clip_art" => "norway"}
      })

      saved = SaunaTiles.get_order_by_token(order.token)
      assert saved.clip_art == nil
      assert saved.status == :pending_design
    end
  end

  describe "clip art tile ($250)" do
    setup %{conn: conn} do
      order = tile_order_fixture(amount: usd(250))
      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")
      %{view: view, order: order}
    end

    test "offers all seven clip arts, in the paper form's order", %{view: view} do
      html = render(view)

      positions =
        for art <- ~w(nordics denmark finland iceland norway sweden usa) do
          assert has_element?(view, "#sauna-tile-art-#{art}")
          {pos, _} = :binary.match(html, ~s(id="sauna-tile-art-#{art}"))
          pos
        end

      assert positions == Enum.sort(positions)
      assert has_element?(view, "#sauna-tile-art-none")
    end

    test "clip art leaves 19 boxes per line", %{view: view} do
      change(view, %{"line_1" => "HEJ", "clip_art" => "sweden"})

      for row <- 0..2 do
        assert view
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.query(~s([data-box][data-row="#{row}"]))
               |> Enum.count() == 19
      end
    end

    test "picking clip art shows it and moves the text 4 columns right", %{
      view: view
    } do
      refute has_element?(view, "#sauna-tile-preview-art")

      # The grid is re-rendered from the server's lines when the art changes.
      change(view, %{"line_1" => "HEJ", "clip_art" => "sweden"})

      assert has_element?(
               view,
               ~s(#sauna-tile-preview-art[src="/images/sauna_tiles/sweden.svg"])
             )

      assert cell_text(view, 0, 0) == ""
      assert cell_text(view, 0, 3) == ""
      assert cell_text(view, 0, 4) == "H"
      assert cell_text(view, 0, 6) == "J"
    end

    test "the limit drops to 19 characters when clip art is chosen", %{
      view: view
    } do
      text = String.duplicate("A", 20)

      assert change(view, %{"line_1" => text, "clip_art" => ""}) =~ "20 / 23"
      refute render(view) =~ "maximum is"

      html = change(view, %{"line_1" => text, "clip_art" => "usa"})
      assert html =~ "20 / 19"
      assert html =~ "maximum is 19"
    end

    test "submits text with the chosen clip art", %{view: view, order: order} do
      submit(view, %{
        "line_1" => "STEIN",
        "line_2" => "PETERSEN",
        "clip_art" => "denmark"
      })

      assert has_element?(view, "#sauna-tile-submitted")
      saved = SaunaTiles.get_order_by_token(order.token)
      assert saved.clip_art == :denmark
      assert saved.line_2 == "PETERSEN"
    end

    test "resumes a saved design on a later visit", %{conn: conn, order: order} do
      {:ok, _} =
        SaunaTiles.submit_design(order, %{
          "line_1" => "BACK AGAIN",
          "clip_art" => "finland"
        })

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert has_element?(view, "#sauna-tile-already-submitted")

      assert has_element?(
               view,
               ~s(#sauna-tile-preview-art[src="/images/sauna_tiles/finland.svg"])
             )

      assert cell_text(view, 0, 4) == "B"
    end
  end

  describe "finalized order" do
    test "is read-only", %{conn: conn} do
      order = tile_order_fixture()
      {:ok, _} = SaunaTiles.submit_design(order, %{"line_1" => "LOCKED"})
      SaunaTiles.finalize_submitted_orders()

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")

      assert has_element?(view, "#sauna-tile-finalized")
      refute has_element?(view, "#sauna-tile-form")
      assert cell_text(view, 0, 0) == "L"

      assert has_element?(
               view,
               ~s(#sauna-tile-preview[aria-label*="Line 1: LOCKED"])
             )
    end

    test "an edit sent after the finalize is refused", %{conn: conn} do
      order = tile_order_fixture()
      {:ok, _} = SaunaTiles.submit_design(order, %{"line_1" => "BEFORE"})

      {:ok, view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")
      SaunaTiles.finalize_submitted_orders()

      render_submit(view, "save", %{"tile" => %{"line_1" => "AFTER"}})

      assert SaunaTiles.get_order_by_token(order.token).line_1 == "BEFORE"
      assert has_element?(view, "#sauna-tile-finalized")
    end
  end
end
