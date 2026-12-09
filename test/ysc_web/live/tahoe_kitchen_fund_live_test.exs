defmodule YscWeb.TahoeKitchenFundLiveTest do
  # Broadcasts reach every subscribed Tahoe page, so keep this serial.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.LedgersFixtures
  import Ysc.TestDataFactory

  alias Ysc.TahoeKitchenFund

  defp donate!(dollars) do
    payment_fixture(%{
      amount: Money.new(dollars, :USD),
      entity_type: :donation,
      entity_id: nil,
      metadata: %{"quickbooks_income_account" => "Tahoe Kitchen Fund"}
    })
  end

  test "members see the fund with the goal, match and a donate link", %{
    conn: conn
  } do
    conn = log_in_user(conn, user_with_membership(:lifetime))

    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    assert has_element?(view, "#tahoe-kitchen-fund")
    assert has_element?(view, "#tahoe-kitchen-fund-raised", "$0")
    assert has_element?(view, "#tahoe-kitchen-fund", "$30,000")
    assert has_element?(view, "#tahoe-kitchen-fund", "100%")

    assert has_element?(
             view,
             ~s(#tahoe-kitchen-fund-donate[href="#{TahoeKitchenFund.donation_url()}"])
           )

    assert has_element?(
             view,
             ~s(#tahoe-kitchen-fund-bar[role="progressbar"][aria-valuenow="0"])
           )
  end

  test "reflects donations already made", %{conn: conn} do
    donate!(3_000)
    conn = log_in_user(conn, user_with_membership(:lifetime))

    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    assert has_element?(view, "#tahoe-kitchen-fund-donated", "$3,000")
    assert has_element?(view, "#tahoe-kitchen-fund-matched", "$3,000")
    assert has_element?(view, "#tahoe-kitchen-fund-raised", "$6,000")
    assert has_element?(view, "#tahoe-kitchen-fund-remaining", "$24,000")
    assert has_element?(view, "#tahoe-kitchen-fund-percent", "20%")
    assert has_element?(view, ~s(#tahoe-kitchen-fund-bar[aria-valuenow="20"]))
  end

  test "updates live when a donation lands", %{conn: conn} do
    conn = log_in_user(conn, user_with_membership(:lifetime))
    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    assert has_element?(view, "#tahoe-kitchen-fund-raised", "$0")

    donate!(1_500)
    TahoeKitchenFund.broadcast_changed()

    assert render(view) =~ "$3,000"
    assert has_element?(view, "#tahoe-kitchen-fund-donated", "$1,500")
    assert has_element?(view, "#tahoe-kitchen-fund-matched", "$1,500")
    assert has_element?(view, "#tahoe-kitchen-fund-percent", "10%")
  end

  test "says the goal was reached", %{conn: conn} do
    donate!(15_000)
    conn = log_in_user(conn, user_with_membership(:lifetime))

    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    assert has_element?(view, "#tahoe-kitchen-fund-remaining", "Goal reached")
    assert has_element?(view, "#tahoe-kitchen-fund-percent", "100%")
  end

  test "signed-out visitors do not see the fund", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    refute has_element?(view, "#tahoe-kitchen-fund")
  end
end
