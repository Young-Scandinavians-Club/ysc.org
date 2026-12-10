defmodule YscWeb.MemberPerksMenuTest do
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Bookings.MembershipFreeNight

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  test "is hidden when nothing is waiting", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/events")

    refute has_element?(view, "#member-perks")
  end

  test "shows a free night with a link to book it", %{conn: conn, user: user} do
    {:ok, ent} = MembershipFreeNight.grant_for_renewal(user, "in_navbar")

    {:ok, view, _html} = live(conn, ~p"/events")

    assert has_element?(view, "#member-perks-count", "1")

    assert has_element?(
             view,
             "#perk-entitlement-#{ent.id}",
             "1 free night at Clear Lake"
           )

    assert has_element?(
             view,
             "#perk-entitlement-#{ent.id} a[href='/bookings/clear-lake']"
           )
  end

  test "also shows on controller-rendered pages", %{conn: conn, user: user} do
    {:ok, _} = MembershipFreeNight.grant_for_renewal(user, "in_dead")

    html = conn |> get(~p"/bylaws") |> html_response(200)

    assert html =~ ~s(id="member-perks")
  end
end
