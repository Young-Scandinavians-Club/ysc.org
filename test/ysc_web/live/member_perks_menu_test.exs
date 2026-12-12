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

  test "drops a canceled ticket hold without remounting the event page", %{
    conn: conn,
    user: user
  } do
    event = Ysc.EventsFixtures.event_fixture(%{state: :published})
    tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})

    {:ok, reservation} =
      Ysc.Events.create_ticket_reservation(%{
        ticket_tier_id: tier.id,
        user_id: user.id,
        created_by_id: user_fixture().id,
        quantity: 1
      })

    {:ok, view, _html} = live(conn, ~p"/events/#{event.id}")

    assert has_element?(view, "#member-perks-count", "1")
    assert has_element?(view, "#perk-ticket-hold-#{reservation.id}")

    assert {:ok, _} = Ysc.Events.cancel_ticket_reservation(reservation)

    render(view)

    refute has_element?(view, "#member-perks")
  end

  test "leaves out tickets held for an unpublished event", %{
    conn: conn,
    user: user
  } do
    hold_tickets = fn state ->
      event = Ysc.EventsFixtures.event_fixture(%{state: state})
      tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})

      {:ok, reservation} =
        Ysc.Events.create_ticket_reservation(%{
          ticket_tier_id: tier.id,
          user_id: user.id,
          created_by_id: user_fixture().id,
          quantity: 1
        })

      reservation
    end

    published = hold_tickets.(:published)
    draft = hold_tickets.(:draft)

    assert [%{id: id}] = Ysc.MemberPerks.for_user(user).ticket_holds
    assert id == published.id
    refute id == draft.id

    {:ok, view, _html} = live(conn, ~p"/events")
    assert has_element?(view, "#member-perks-count", "1")
  end

  test "the membership page offers the night after an unpaid checkout", %{
    conn: conn,
    user: user
  } do
    {:ok, _} =
      Ysc.Subscriptions.create_subscription(%{
        user_id: user.id,
        name: "Membership",
        stripe_id: "sub_unpaid_page",
        stripe_status: "incomplete"
      })

    {:ok, view, _html} = live(conn, ~p"/users/membership")

    assert has_element?(view, "#membership-free-night-offer")
    refute has_element?(view, "#membership-free-night-rejoin-note")
  end
end
