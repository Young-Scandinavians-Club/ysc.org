defmodule YscWeb.Components.LayoutSiteComponentsTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias YscWeb.CoreComponents
  alias YscWeb.Layouts

  describe "hide_mobile_menu/1" do
    test "returns JS ops that close the slide-in panel for the given toggle id" do
      js = CoreComponents.hide_mobile_menu("navbar-dropdown")

      assert %Phoenix.LiveView.JS{} = js
      assert js.ops != []
    end
  end

  describe "membership_status_banners/1" do
    test "renders pending approval banner for pending user" do
      user = %{state: :pending_approval}

      html =
        render_component(&Layouts.membership_status_banners/1, %{
          current_user: user,
          active_membership?: false,
          is_fullscreen: false
        })

      assert html =~ "Application Under Review"
      assert html =~ "pending-review"
    end

    test "renders membership required banner for active user without membership" do
      user = %{state: :active}

      html =
        render_component(&Layouts.membership_status_banners/1, %{
          current_user: user,
          active_membership?: false,
          had_membership?: false,
          is_fullscreen: false
        })

      assert html =~ "Membership Required"
      assert html =~ "Choose a membership"
      assert html =~ "choose Single or Family and pay your dues"
      refute html =~ "pick a plan"
      refute html =~ "Membership Expired"
      refute html =~ "Renew membership"
    end

    test "renders expired-membership banner for a lapsed member" do
      user = %{state: :active}

      html =
        render_component(&Layouts.membership_status_banners/1, %{
          current_user: user,
          active_membership?: false,
          had_membership?: true,
          is_fullscreen: false
        })

      assert html =~ "Membership Expired"
      assert html =~ "Renew membership"
      assert html =~ "Your membership has expired"
      refute html =~ "Choose a membership"
      refute html =~ "pick a plan"
    end

    test "renders nothing on fullscreen layout" do
      user = %{state: :pending_approval}

      html =
        render_component(&Layouts.membership_status_banners/1, %{
          current_user: user,
          active_membership?: false,
          is_fullscreen: true
        })

      refute html =~ "Application Under Review"
    end
  end

  describe "footer_section_heading/1" do
    test "renders uppercase section title" do
      html =
        render_component(&Layouts.footer_section_heading/1, %{title: "Policies"})

      assert html =~ "Policies"
      assert html =~ "type-eyebrow"
    end
  end

  describe "footer_dev_links/1" do
    test "links to the public repo and the GitHub releases changelog" do
      html = render_component(&Layouts.footer_dev_links/1, %{version: "2.52.0"})

      assert html =~
               ~s(href="https://github.com/Young-Scandinavians-Club/ysc.org")

      assert html =~
               ~s(href="https://github.com/Young-Scandinavians-Club/ysc.org/releases")

      assert html =~ "(v2.52.0)"
      assert html =~ ~s(rel="noopener noreferrer")
    end

    test "does not double the v prefix when the build version already has one" do
      html =
        render_component(&Layouts.footer_dev_links/1, %{
          version: "v2.53.0-9b4f4e9"
        })

      assert html =~ "(v2.53.0-9b4f4e9)"
      refute html =~ "vv2.53.0"
    end
  end

  describe "footer_nav_link/1" do
    test "renders link with shared footer underline classes" do
      html =
        render_component(&Layouts.footer_nav_link/1, %{
          navigate: "/privacy-policy",
          label: "Privacy Policy"
        })

      assert html =~ "Privacy Policy"
      assert html =~ "underline-offset-4"
      assert html =~ ~s(href="/privacy-policy")
    end
  end
end
