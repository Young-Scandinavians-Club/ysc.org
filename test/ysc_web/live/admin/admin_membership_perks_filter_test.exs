defmodule YscWeb.AdminMembershipPerksFilterTest do
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Bookings.{Entitlements, MembershipFreeNight}

  setup %{conn: conn} do
    admin = user_fixture(%{role: :admin})
    member = user_fixture()

    {:ok, perk} =
      MembershipFreeNight.grant_for_renewal(member, "in_admin_filter")

    {:ok, grant} =
      Entitlements.create_entitlement(
        %{
          user_id: member.id,
          issued_by_user_id: admin.id,
          benefit_kind: :fixed_amount_off,
          amount_off: Money.new(:USD, 25)
        },
        send_notification: false
      )

    %{conn: log_in_user(conn, admin), member: member, perk: perk, grant: grant}
  end

  test "the outstanding list hides automatic nights until asked", %{
    conn: conn,
    perk: perk,
    grant: grant
  } do
    {:ok, view, _html} = live(conn, ~p"/admin/bookings/entitlements")
    render(view)

    assert has_element?(view, "#revoke-entitlement-org-#{grant.id}")
    refute has_element?(view, "#revoke-entitlement-org-#{perk.id}")

    {:ok, view, _html} =
      live(conn, ~p"/admin/bookings/entitlements?perks=show")

    render(view)

    assert has_element?(view, "#revoke-entitlement-org-#{perk.id}")
  end

  test "the member page hides automatic nights until asked", %{
    conn: conn,
    member: member,
    perk: perk,
    grant: grant
  } do
    {:ok, view, _html} =
      live(conn, ~p"/admin/users/#{member.id}/details/bookings")

    render_async(view)
    view |> element("[phx-click*=booking_benefits]") |> render_click()
    render_async(view)

    assert has_element?(view, "#user-entitlement-#{grant.id}")
    refute has_element?(view, "#user-entitlement-#{perk.id}")

    view |> element("#toggle-membership-perks") |> render_click()

    assert has_element?(view, "#user-entitlement-#{perk.id}")
  end
end
