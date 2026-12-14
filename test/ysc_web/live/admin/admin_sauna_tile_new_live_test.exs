defmodule YscWeb.AdminSaunaTileNewLiveTest do
  @moduledoc """
  Admin page to issue a thank-you tile by hand for a donor whose gifts add up
  to the minimum (or to try the editor).
  """
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.SaunaTilesFixtures

  alias Ysc.Donations
  alias Ysc.Repo
  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.Export
  alias Ysc.SaunaTiles.TileOrder

  defp usd(amount), do: Money.new(:USD, amount)

  defp lookup(view, email) do
    view
    |> form("#sauna-tile-lookup-form", lookup: %{"email" => email})
    |> render_submit()
  end

  defp issue(view, params) do
    view |> form("#admin-sauna-tile-form", tile: params) |> render_submit()
  end

  # Oban runs inline in tests: collect the design-link mails sent to this process.
  defp sent_design_links do
    Stream.repeatedly(fn ->
      receive do
        {:email,
         %Swoosh.Email{subject: "Design your YSC thank-you tile"} = email} ->
          email
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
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

    test "refuses volunteers", %{conn: conn} do
      conn = log_in_user(conn, user_fixture(%{role: :volunteer}))

      assert {:error, {:redirect, %{to: "/admin"}}} =
               live(conn, ~p"/admin/sauna-tiles/new")
    end
  end

  describe "as an admin" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: :admin})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "looks a donor up and shows their kitchen fund donations and combined total",
         %{
           conn: conn
         } do
      d1 = donation_fixture(email: "top@example.com", amount: usd(100))
      d2 = donation_fixture(email: "top@example.com", amount: usd("125.00"))

      other =
        donation_fixture(
          email: "top@example.com",
          amount: usd(900),
          fund: "Sauna Roof Fund"
        )

      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")
      lookup(view, "top@example.com")

      assert has_element?(view, "#sauna-tile-donation-#{d1.id}")
      assert has_element?(view, "#sauna-tile-donation-#{d2.id}")
      refute has_element?(view, "#sauna-tile-donation-#{other.id}")
      assert has_element?(view, "#sauna-tile-total", "$225.00")
    end

    test "says so when no kitchen fund donation is found", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")
      lookup(view, "nobody@example.com")

      assert has_element?(view, "#sauna-tile-no-donations")
      assert has_element?(view, "#sauna-tile-total", "$0.00")
    end

    test "issues a manual order below the single-donation minimum and emails the link once",
         %{
           conn: conn,
           admin: admin
         } do
      d1 =
        donation_fixture(
          email: "top@example.com",
          amount: usd(100),
          name: "Top Up"
        )

      donation_fixture(email: "top@example.com", amount: usd(125))

      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")
      lookup(view, "top@example.com")

      issue(view, %{
        "donor_name" => "Top Up",
        "donor_email" => "top@example.com",
        "tile_tier" => "text_only",
        "payment_id" => d1.id,
        "admin_note" => "top-up, total $225 across 2 donations"
      })

      assert [order] = Repo.all(TileOrder)
      assert order.source == :admin
      assert order.issued_by_id == admin.id
      assert order.payment_id == d1.id
      assert order.tile_tier == :text_only
      assert order.admin_note == "top-up, total $225 across 2 donations"

      assert has_element?(view, "#sauna-tile-created")

      assert has_element?(
               view,
               ~s(#sauna-tile-created-link[href="#{SaunaTiles.design_url(order)}"])
             )

      assert [email] = sent_design_links()
      assert email.to == [{"", "top@example.com"}]
      assert email.html_body =~ SaunaTiles.design_url(order)

      # Sending the same issuance again (a retry or double click) sends nothing new.
      assert :ok = Donations.send_design_link(order, :issued)
      assert :ok = Donations.send_design_link(order, :issued)
      assert sent_design_links() == []
    end

    test "the issued link opens the editor for that tile type", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")

      issue(view, %{
        "donor_name" => "Art Donor",
        "donor_email" => "",
        "tile_tier" => "clip_art",
        "admin_note" => "testing the editor"
      })

      assert [order] = Repo.all(TileOrder)
      assert order.payment_id == nil

      # No email address: nothing sent, the link is shown instead.
      assert sent_design_links() == []
      assert render(view) =~ "No email address"

      {:ok, tile_view, _html} = live(conn, ~p"/sauna-tiles/#{order.token}")
      assert has_element?(tile_view, "#sauna-tile-clip-art")
    end

    test "requires a note", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")

      html =
        issue(view, %{
          "donor_name" => "No Note",
          "donor_email" => "nonote@example.com",
          "tile_tier" => "text_only",
          "admin_note" => ""
        })

      assert html =~ "can&#39;t be blank"
      assert Repo.all(TileOrder) == []
      assert sent_design_links() == []
    end

    test "a donation that already has a tile cannot get a second one; resend instead",
         %{
           conn: conn
         } do
      existing =
        tile_order_fixture(email: "ada@example.com", name: "Ada Lovelace")

      {:ok, view, _html} = live(conn, ~p"/admin/sauna-tiles/new")
      lookup(view, "ada@example.com")

      assert has_element?(view, "#sauna-tile-existing-#{existing.id}")
      refute render(view) =~ ~s(value="#{existing.payment_id}")

      view |> element("#sauna-tile-resend-#{existing.id}") |> render_click()
      assert [email] = sent_design_links()
      assert email.html_body =~ SaunaTiles.design_url(existing)

      # A double click within the same minute does not send twice.
      view |> element("#sauna-tile-resend-#{existing.id}") |> render_click()
      assert sent_design_links() == []
    end

    test "resend is not deduplicated across minutes" do
      order = tile_order_fixture()
      now = DateTime.utc_now()

      assert :ok = Donations.send_design_link(order, :resend, now)
      assert :ok = Donations.send_design_link(order, :resend, now)

      assert :ok =
               Donations.send_design_link(
                 order,
                 :resend,
                 DateTime.add(now, 120)
               )

      assert length(sent_design_links()) == 2
    end

    test "manual orders are marked in the Excel export with the note" do
      admin = user_fixture(%{role: :admin})

      {:ok, _} =
        SaunaTiles.issue_manual_order(admin, %{
          "donor_name" => "Top Up",
          "donor_email" => "top@example.com",
          "tile_tier" => "text_only",
          "admin_note" => "top-up, total $225 across 2 donations"
        })

      _auto = tile_order_fixture()

      rows =
        SaunaTiles.list_orders_for_export()
        |> Export.rows()
        |> Enum.map(&Map.new(Enum.zip(Export.headers(), &1)))

      manual = Enum.find(rows, &(&1["Source"] == "Manual"))
      auto = Enum.find(rows, &(&1["Source"] == "Donation"))

      assert manual["Admin note"] == "top-up, total $225 across 2 donations"
      assert manual["Donor name"] == "Top Up"
      assert manual["Donation amount"] == ""
      assert auto["Admin note"] == ""
    end
  end
end
