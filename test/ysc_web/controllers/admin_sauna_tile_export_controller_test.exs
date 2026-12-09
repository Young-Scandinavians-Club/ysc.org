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

  # Text of every cell on a sheet (shared strings resolved), in file order.
  defp sheet_strings(binary, sheet_file) do
    {:ok, files} = :zip.unzip(binary, [:memory])
    files = Map.new(files, fn {name, data} -> {to_string(name), data} end)

    shared =
      ~r/<si><t[^>]*>(.*?)<\/t><\/si>/s
      |> Regex.scan(files["xl/sharedStrings.xml"], capture: :all_but_first)
      |> Enum.map(fn [text] -> text end)

    ~r/<c\s[^>]*t="s"[^>]*>\s*<v>(\d+)<\/v>/
    |> Regex.scan(files["xl/worksheets/#{sheet_file}"], capture: :all_but_first)
    |> Enum.map(fn [index] -> Enum.at(shared, String.to_integer(index)) end)
  end

  defp sheet_xml(binary, sheet_file) do
    {:ok, files} = :zip.unzip(binary, [:memory])

    {_, xml} =
      Enum.find(files, fn {name, _} ->
        to_string(name) == "xl/worksheets/#{sheet_file}"
      end)

    xml
  end

  describe "engraver sheets" do
    setup %{conn: conn} do
      conn = log_in_user(conn, user_fixture(%{role: :admin}))

      text =
        tile_order_fixture(
          amount: Money.new(:USD, 200),
          name: "Pat Example",
          email: "pat@example.com"
        )

      {:ok, _} =
        SaunaTiles.submit_design(text, %{"line_1" => "   HEJ", "line_3" => "OK"})

      clip =
        tile_order_fixture(
          amount: Money.new(:USD, 250),
          name: "Sam Q Sample",
          email: "sam@example.com"
        )

      {:ok, _} =
        SaunaTiles.submit_design(clip, %{
          "line_2" => "  A & B",
          "clip_art" => "finland"
        })

      # $250 donor who skipped the art: goes on the text sheet (23 characters).
      plain =
        tile_order_fixture(
          amount: Money.new(:USD, 250),
          name: "Lee Plain",
          email: "lee@example.com"
        )

      {:ok, _} = SaunaTiles.submit_design(plain, %{"line_1" => "PLAIN"})

      _pending =
        tile_order_fixture(name: "Waiting Donor", email: "waiting@example.com")

      %{binary: get(conn, @path).resp_body}
    end

    test "has the engraver's two sheets plus the committee sheets", %{
      binary: binary
    } do
      {:ok, files} = :zip.unzip(binary, [:memory])

      {_, workbook} =
        Enum.find(files, fn {n, _} -> to_string(n) == "xl/workbook.xml" end)

      for name <- ["4x8 Text", "4x8 Clip", "All orders", "Receipt check"] do
        assert workbook =~ ~s(name="#{name}")
      end
    end

    test "the text sheet lists text tiles with 23-character guidance", %{
      binary: binary
    } do
      strings = sheet_strings(binary, "sheet1.xml")

      assert "Up to 23 characters per line (including spaces and punctuation). Leading spaces position the text." in strings

      assert Enum.all?(
               ["Brick", "Line 1", "Line 2", "Line 3"],
               &(&1 in strings)
             )

      refute "Clip Art" in strings

      # Leading spaces survive, and the donor columns are filled in.
      assert "   HEJ" in strings
      assert "OK" in strings
      assert "PLAIN" in strings

      assert "Example" in strings and "Pat" in strings and
               "pat@example.com" in strings

      # Clip art orders and designs still waiting are not on this sheet.
      refute "sam@example.com" in strings
      refute "waiting@example.com" in strings
    end

    test "each brick row has LEN count formulas", %{binary: binary} do
      xml = sheet_xml(binary, "sheet1.xml")

      assert xml =~ "LEN(B11)"
      assert xml =~ "LEN(C11)"
      assert xml =~ "LEN(D11)"
      assert xml =~ "LEN(B12)"
    end

    test "the clip sheet has a Clip Art column and 19-character guidance", %{
      binary: binary
    } do
      strings = sheet_strings(binary, "sheet2.xml")

      assert "Up to 19 characters per line (including spaces and punctuation). Leading spaces position the text." in strings
      assert "Clip Art" in strings
      assert "Finland" in strings
      assert "  A &amp; B" in strings
      # The name is split at its last space: first "Sam Q", last "Sample".
      assert "Sam Q" in strings and "Sample" in strings
      assert "sam@example.com" in strings

      refute "pat@example.com" in strings
      refute "waiting@example.com" in strings
    end

    test "contribution amounts are numbers formatted as dollars", %{
      binary: binary
    } do
      xml = sheet_xml(binary, "sheet2.xml")
      assert xml =~ "<v>250.0</v>"
    end

    test "All orders still lists orders waiting for a design", %{binary: binary} do
      strings = sheet_strings(binary, "sheet3.xml")
      assert "waiting@example.com" in strings
      assert "Pending design" in strings
    end
  end

  describe "receipt check sheet" do
    setup %{conn: conn} do
      conn = log_in_user(conn, user_fixture(%{role: :admin}))
      admin = user_fixture(%{role: :admin})
      member = user_fixture(%{first_name: "Greta", last_name: "Garbo"})

      with_tile =
        tile_order_fixture(
          amount: Money.new(:USD, 250),
          user: member,
          name: "Greta Garbo",
          email: member.email
        )

      small =
        donation_fixture(
          amount: Money.new(:USD, 100),
          email: "small@example.com",
          name: "Small Giver"
        )

      other_fund =
        donation_fixture(
          amount: Money.new(:USD, 999),
          fund: "Sauna Roof Fund",
          email: "roof@example.com"
        )

      {:ok, manual} =
        SaunaTiles.issue_manual_order(admin, %{
          "donor_name" => "Manual Person",
          "donor_email" => "manual@example.com",
          "tile_tier" => "text_only",
          "admin_note" => "top-up across two gifts"
        })

      binary = get(conn, @path).resp_body

      %{
        binary: binary,
        with_tile: with_tile,
        small: small,
        other_fund: other_fund,
        manual: manual,
        member: member
      }
    end

    test "lists each kitchen fund donation with the IDs needed to check receipts",
         ctx do
      strings = sheet_strings(ctx.binary, "sheet4.xml")

      for header <- Export.receipt_headers(), do: assert(header in strings)

      for payment <- [ctx.with_tile.payment, ctx.small] do
        assert payment.id in strings
        assert payment.reference_id in strings
        assert payment.external_payment_id in strings
      end

      assert "Tahoe Kitchen Fund" in strings
      assert ctx.member.id in strings
      assert ctx.member.email in strings
      assert "Greta Garbo" in strings
    end

    test "shows the order a donation produced, and none for a small gift",
         ctx do
      strings = sheet_strings(ctx.binary, "sheet4.xml")

      assert ctx.with_tile.id in strings
      assert "Text + clip art" in strings
      assert "No tile order" in strings
      assert "None" in strings
    end

    test "reads a non-member donor from the ledger", ctx do
      strings = sheet_strings(ctx.binary, "sheet4.xml")
      assert "small@example.com" in strings
      assert "Small Giver" in strings
    end

    test "leaves out donations to other funds", ctx do
      strings = sheet_strings(ctx.binary, "sheet4.xml")
      refute ctx.other_fund.id in strings
      refute "roof@example.com" in strings
    end

    test "lists manual orders that have no donation", ctx do
      strings = sheet_strings(ctx.binary, "sheet4.xml")

      assert ctx.manual.id in strings
      assert "manual@example.com" in strings
      assert "Manual" in strings
      assert "top-up across two gifts" in strings
    end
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
