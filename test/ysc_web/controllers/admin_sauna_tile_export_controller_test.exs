defmodule YscWeb.AdminSaunaTileExportControllerTest do
  use YscWeb.ConnCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.SaunaTilesFixtures

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.Export

  @path "/admin/sauna-tiles/export.xlsx"

  # An .xlsx file is a zip; the text of every cell lives in sharedStrings.
  defp shared_strings(binary) do
    {:ok, files} = :zip.unzip(binary, [:memory])

    {_name, xml} =
      Enum.find(files, fn {name, _} ->
        to_string(name) == "xl/sharedStrings.xml"
      end)

    xml
  end

  describe "access" do
    test "redirects visitors who are not signed in", %{conn: conn} do
      conn = get(conn, @path)
      assert redirected_to(conn) =~ "/users/log-in"
    end

    test "refuses ordinary members", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get(@path)
      refute conn.status == 200

      refute get_resp_header(conn, "content-type") |> Enum.join() =~
               "spreadsheetml"
    end

    test "refuses volunteers, who can open other /admin pages", %{conn: conn} do
      conn =
        conn |> log_in_user(user_fixture(%{role: :volunteer})) |> get(@path)

      assert redirected_to(conn) == "/admin"
    end
  end

  describe "as an admin" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture(%{role: :admin}))}
    end

    test "downloads an .xlsx with every order", %{conn: conn} do
      member = user_fixture(%{first_name: "Greta", last_name: "Garbo"})

      art =
        tile_order_fixture(
          amount: Money.new(:USD, 250),
          name: "Greta Garbo",
          email: member.email,
          user: member
        )

      {:ok, _} =
        SaunaTiles.submit_design(art, %{
          "line_1" => "GRETA & FRIENDS",
          "line_2" => "=1+1",
          "clip_art" => "sweden"
        })

      _pending =
        tile_order_fixture(
          amount: Money.new(:USD, 200),
          name: "Guest Donor",
          email: "guest@example.com"
        )

      conn = get(conn, @path)

      assert conn.status == 200
      assert [content_type] = get_resp_header(conn, "content-type")

      assert content_type =~
               "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert disposition =~ ~r/sauna-tile-orders-\d{4}-\d{2}-\d{2}\.xlsx/

      strings = shared_strings(conn.resp_body)

      for expected <- [
            "Donor name",
            "Line 1",
            "Clip art",
            "Greta Garbo",
            "GRETA &amp; FRIENDS",
            "Sweden",
            "Text + clip art",
            "Submitted",
            "Guest Donor",
            "guest@example.com",
            "Text only",
            "Pending design",
            "$250.00",
            "$200.00"
          ] do
        assert strings =~ expected,
               "expected #{inspect(expected)} in the workbook"
      end

      # Text starting with "=" is stored as text, never as a formula.
      assert strings =~ "=1+1"
    end

    test "downloads a header-only workbook when there are no orders", %{
      conn: conn
    } do
      conn = get(conn, @path)
      assert conn.status == 200
      assert shared_strings(conn.resp_body) =~ "Donor name"
    end
  end

  describe "Export.rows/1" do
    test "describes donor, membership, donation and design" do
      member = user_fixture(%{first_name: "Greta", last_name: "Garbo"})

      order =
        tile_order_fixture(
          amount: Money.new(:USD, 250),
          name: "G. Garbo",
          email: "g@example.com",
          user: member
        )

      {:ok, _} =
        SaunaTiles.submit_design(order, %{
          "line_1" => "ONE",
          "line_2" => "TWO",
          "line_3" => "THREE",
          "clip_art" => "nordics"
        })

      [row] = Export.rows(SaunaTiles.list_orders_for_export())

      assert length(row) == length(Export.headers())

      cells = Map.new(Enum.zip(Export.headers(), row))
      assert cells["Donor name"] == "G. Garbo"
      assert cells["Donor email"] == "g@example.com"
      assert cells["Member account"] == "Yes"
      assert cells["Member name"] == "Greta Garbo"
      assert cells["Donation amount"] == "$250.00"
      assert cells["Tile type"] == "Text + clip art"
      assert cells["Clip art"] == "All Nordics"

      assert [cells["Line 1"], cells["Line 2"], cells["Line 3"]] == [
               "ONE",
               "TWO",
               "THREE"
             ]

      assert cells["Status"] == "Submitted"
      assert cells["Submitted at"] =~ ~r/^\d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC$/
    end

    test "leaves member columns blank for a donor without an account" do
      tile_order_fixture(amount: Money.new(:USD, 200))
      [row] = Export.rows(SaunaTiles.list_orders_for_export())
      cells = Map.new(Enum.zip(Export.headers(), row))

      assert cells["Member account"] == "No"
      assert cells["Member name"] == ""
      assert cells["Active membership"] == ""
      assert cells["Tile type"] == "Text only"
      assert cells["Clip art"] == "None"
      assert cells["Submitted at"] == ""
    end
  end
end
