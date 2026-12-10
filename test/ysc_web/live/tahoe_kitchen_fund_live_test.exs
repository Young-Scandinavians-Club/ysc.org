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
             "#tahoe-kitchen-fund-match-note",
             "until the $30,000 combined goal is reached"
           )

    assert has_element?(
             view,
             ~s(#tahoe-kitchen-fund-donate[href="#{TahoeKitchenFund.donation_url()}"])
           )

    assert has_element?(
             view,
             ~s(#tahoe-kitchen-fund-bar[role="progressbar"][aria-valuenow="0"])
           )

    assert has_element?(
             view,
             "#tahoe-kitchen-fund-sauna-tile-heading",
             "Your own tile on the sauna wall"
           )

    assert has_element?(
             view,
             "#tahoe-kitchen-fund-tile-tier-text",
             "$200 and up"
           )

    assert has_element?(
             view,
             "#tahoe-kitchen-fund-tile-tier-art",
             "$250 and up"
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

  test "signed-out visitors can see the fund and donate", %{conn: conn} do
    donate!(3_000)

    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    assert has_element?(view, "#tahoe-kitchen-fund")
    assert has_element?(view, "#tahoe-kitchen-fund-raised", "$6,000")

    assert has_element?(
             view,
             ~s(#tahoe-kitchen-fund-donate[href="#{TahoeKitchenFund.donation_url()}"])
           )
  end

  test "the fund sits below the booking tools, not at the top", %{conn: conn} do
    conn = log_in_user(conn, user_with_membership(:lifetime))
    {:ok, view, _html} = live(conn, ~p"/bookings/tahoe")

    html = render(view)
    {fund_at, _} = :binary.match(html, ~s(id="tahoe-kitchen-fund"))
    {essentials_at, _} = :binary.match(html, ~s(id="tahoe-essentials"))
    {info_at, _} = :binary.match(html, ~s(id="information-section"))

    assert essentials_at < fund_at
    assert fund_at < info_at
  end

  test "dead render keeps the fund anchor without a ledger query", %{
    conn: conn
  } do
    donate!(3_000)
    conn = log_in_user(conn, user_with_membership(:lifetime))

    {html, fund_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn -> conn |> get(~p"/bookings/tahoe") |> html_response(200) end,
        pattern: ~r/quickbooks_income_account/,
        caller_pids: [self()]
      )

    assert html =~ ~s(id="tahoe-kitchen-fund")
    assert html =~ ~s(id="tahoe-kitchen-fund-donate")
    assert html =~ ~s(id="tahoe-kitchen-fund-loading")
    refute html =~ "$6,000"
    assert fund_queries == 0
  end

  test "connected mount loads the totals once", %{conn: conn} do
    donate!(3_000)
    conn = log_in_user(conn, user_with_membership(:lifetime))

    {{:ok, view, _html}, fund_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn -> live(conn, ~p"/bookings/tahoe") end,
        pattern: ~r/quickbooks_income_account/
      )

    assert has_element?(view, "#tahoe-kitchen-fund-raised", "$6,000")
    refute has_element?(view, "#tahoe-kitchen-fund-loading")
    assert fund_queries == 1
  end
end
