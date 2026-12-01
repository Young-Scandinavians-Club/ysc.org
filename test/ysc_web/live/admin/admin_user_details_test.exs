defmodule YscWeb.AdminUserDetailsLiveTest do
  use YscWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures
  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.Accounts.AuthEvent
  alias Ysc.Accounts.FamilyInvites
  alias Ysc.Ledgers
  alias Ysc.Messages.MessageIdempotency
  alias Ysc.Newsletter
  alias Ysc.Repo
  alias Ysc.Subscriptions

  setup :register_and_log_in_admin

  describe "mount" do
    test "loads user details for viewing", %{conn: conn} do
      user = user_fixture(%{first_name: "John", last_name: "Doe"})

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "John"
      assert html =~ "Doe"
    end

    test "falls back to Pacific time instead of crashing on an invalid browser timezone",
         %{conn: conn} do
      user = user_fixture(%{first_name: "Timezone", last_name: "Fallback"})
      conn = put_connect_params(conn, %{"timezone" => "Not/A/Real/Zone"})

      {:ok, view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Timezone"
      assert html =~ "Fallback"

      today_max = Date.to_iso8601(YscWeb.TimeZone.today())
      assert has_element?(view, ~s|#user_date_of_birth[max="#{today_max}"]|)
    end

    test "ignores the legacy email preview handshake", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert is_binary(render_hook(view, "preview-ready", %{}))
    end

    test "static HTML shows loading shell before websocket connects", %{
      conn: conn
    } do
      user = user_fixture(%{first_name: "Deferred", last_name: "LoadUser"})

      conn = get(conn, ~p"/admin/users/#{user.id}/details")
      html = html_response(conn, 200)

      assert html =~ ~s|id="admin-user-detail-loading"|
      refute html =~ "Deferred"
      refute html =~ "LoadUser"
      refute html =~ "Sign in as User"
    end

    test "displays user avatar", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert has_element?(view, "[class*='w-24 h-24 rounded-full']")
    end

    test "displays back button", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Back"
    end

    test "capitalizes user name", %{conn: conn} do
      user = user_fixture(%{first_name: "jane", last_name: "smith"})

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Jane"
      assert html =~ "Smith"
    end

    test "shows application country flags and labels", %{conn: conn} do
      user = user_fixture()

      signup_application_fixture(user, %{
        place_of_birth: "SE",
        citizenship: "US",
        most_connected_nordic_country: "DK"
      })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      assert has_element?(view, "#admin-application-header", "Application")

      assert has_element?(view, "#application-place-of-birth", "Sweden")
      assert has_element?(view, "#application-place-of-birth .fi-se")
      assert has_element?(view, "#application-citizenship", "United States")
      assert has_element?(view, "#application-citizenship .fi-us")

      assert has_element?(
               view,
               "#application-most-connected-nordic-country",
               "Denmark"
             )

      assert has_element?(
               view,
               "#application-most-connected-nordic-country .fi-dk"
             )
    end
  end

  describe "navigation tabs" do
    test "displays profile tab", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Profile"
    end

    test "displays tickets tab", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Tickets"
    end

    test "displays bookings tab", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Bookings"
    end

    test "displays application tab", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Application"
    end

    test "profile tab is active by default", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert has_element?(
               view,
               "#user-detail-tabs a.border-blue-500",
               "Profile"
             )
    end

    test "can navigate to orders tab", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      orders_html =
        view
        |> element("a[href$='/details/orders']")
        |> render_click()

      assert orders_html =~ "Tickets"
    end

    test "orders tab still shows reference, event, ticket count, and amount after slim load",
         %{conn: conn} do
      data = Ysc.TestDataFactory.complete_ticket_order()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{data.user.id}/details/orders")

      render_async(view)

      table = "#user_ticket_orders_list"
      formatted_total = Ysc.MoneyHelper.format_money!(data.order.total_amount)

      assert has_element?(view, table)
      assert has_element?(view, table, data.order.reference_id)
      assert has_element?(view, table, data.event.title)
      assert has_element?(view, table, "2 ticket(s)")
      assert has_element?(view, table, formatted_total)
      assert has_element?(view, table, "Completed")
    end

    test "can navigate to bookings tab", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      bookings_html =
        view
        |> element("a[href$='/details/bookings']")
        |> render_click()

      assert bookings_html =~ "Bookings"
    end

    test "bookings tab still shows reference, room, and category after slim load",
         %{conn: conn} do
      user = user_fixture()

      {:ok, category} =
        %Ysc.Bookings.RoomCategory{}
        |> Ysc.Bookings.RoomCategory.changeset(%{
          name: "user-detail-cat-#{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      room_name = "User Detail Slim Room #{System.unique_integer([:positive])}"

      {:ok, room} =
        %Ysc.Bookings.Room{}
        |> Ysc.Bookings.Room.changeset(%{
          name: room_name,
          description: "user-detail bookings table must not need this copy",
          property: :tahoe,
          capacity_max: 2,
          is_active: true,
          room_category_id: category.id
        })
        |> Repo.insert()

      booking =
        booking_fixture(%{
          user_id: user.id,
          property: :tahoe,
          status: :complete,
          rooms: [room]
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/bookings")

      render_async(view)

      assert has_element?(view, "#user_bookings_list")
      assert has_element?(view, "#user_bookings_list", booking.reference_id)
      assert has_element?(view, "#user_bookings_list", room_name)

      assert has_element?(
               view,
               "#user_bookings_list",
               String.capitalize(category.name)
             )
    end

    test "legacy booking-benefits route redirects and expands benefits on bookings tab",
         %{
           conn: conn
         } do
      user = user_fixture()

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               live(conn, ~p"/admin/users/#{user.id}/details/booking-benefits")

      assert redirect_to =~ "/details/bookings"
      assert redirect_to =~ "benefits=open"

      {:ok, view, _html} = live(conn, redirect_to)

      assert has_element?(view, "#grant-entitlement-card")
      assert has_element?(view, "#grant-entitlement-form")
      assert has_element?(view, "#user-booking-entitlements-table th", "Status")

      assert has_element?(
               view,
               "button#toggle-booking-benefits[aria-expanded=\"true\"]"
             )
    end

    test "can navigate to application tab", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      application_html =
        view
        |> element("a[href$='/details/application']")
        |> render_click()

      assert application_html =~ "Application"
    end

    test "application tab loads signup data after a profile-only first paint",
         %{conn: conn} do
      user = user_fixture()
      signup_application_fixture(user, %{occupation: "Cartographer"})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> element("a[href$='/details/application']")
      |> render_click()

      html = render(view)
      refute html =~ "No application found"
      assert html =~ "Cartographer"
    end

    test "notes tab shows the author's name and email", %{
      conn: conn,
      user: admin
    } do
      subject = user_fixture()

      {:ok, _} =
        Accounts.create_user_note(
          subject,
          %{"note" => "Called about dues", "category" => "general"},
          admin
        )

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{subject.id}/details/logs")

      render_async(view)

      assert has_element?(view, "#admin-user-notes-timeline", admin.email)

      assert has_element?(
               view,
               "#admin-user-notes-timeline",
               "Called about dues"
             )
    end
  end

  describe "tab highlighting" do
    test "highlights active tab with correct styles", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "border-blue-500 text-blue-600 bg-white"
    end

    test "non-active tabs have hover styles", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "hover:text-zinc-700 hover:border-zinc-300"
    end
  end

  describe "back navigation" do
    test "back button links to users list", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert view
             |> element("a", "Back")
             |> render()
             |> then(&(&1 =~ "/admin/users"))
    end
  end

  describe "user avatar" do
    test "displays user avatar with email", %{conn: conn} do
      user = user_fixture(%{email: "test@example.com"})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      # Avatar component should be rendered
      assert has_element?(view, "[class*='rounded-full']")
    end

    test "displays avatar with correct size", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "w-24 h-24"
    end
  end

  describe "account activity" do
    test "shows N/A when user has no auth events", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert has_element?(view, "details summary", "View Account Activity")
      assert has_element?(view, "#account-activity")
      assert has_element?(view, "#last-login-at", "N/A")
      assert has_element?(view, "#last-activity-at", "N/A")
    end

    test "shows last login and activity from auth events", %{conn: conn} do
      user = user_fixture()

      # Use fixed past timestamps so Timex.from_now/1 is stable between setup and render.
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      login_inserted_at = DateTime.add(now, -7200, :second)
      logout_inserted_at = DateTime.add(now, -3600, :second)

      {:ok, login_event} =
        AuthEvent.login_success_changeset(user, %{
          ip_address: "127.0.0.1",
          browser: "Chrome",
          operating_system: "macOS"
        })
        |> Ecto.Changeset.put_change(:inserted_at, login_inserted_at)
        |> Repo.insert()

      {:ok, logout_event} =
        AuthEvent.logout_changeset(user, %{
          ip_address: "127.0.0.1",
          browser: "Chrome",
          operating_system: "macOS"
        })
        |> Ecto.Changeset.put_change(:inserted_at, logout_inserted_at)
        |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      login_absolute =
        login_event.inserted_at
        |> DateTime.shift_zone!("America/Los_Angeles")
        |> Timex.format!("{YYYY}-{0M}-{0D} {h12}:{m} {AM} {Zabbr}")

      login_relative = Timex.from_now(login_event.inserted_at)

      logout_absolute =
        logout_event.inserted_at
        |> DateTime.shift_zone!("America/Los_Angeles")
        |> Timex.format!("{YYYY}-{0M}-{0D} {h12}:{m} {AM} {Zabbr}")

      logout_relative = Timex.from_now(logout_event.inserted_at)

      assert has_element?(view, "#account-activity")
      assert has_element?(view, "#last-login-at", login_relative)
      assert has_element?(view, "#last-login-at", login_absolute)
      refute has_element?(view, "#last-login-at", logout_relative)
      assert has_element?(view, "#last-activity-at", logout_relative)
      assert has_element?(view, "#last-activity-at", logout_absolute)
      refute has_element?(view, "#last-activity-at", login_relative)
    end
  end

  describe "page title" do
    test "displays user name as page title", %{conn: conn} do
      user = user_fixture(%{first_name: "Alice", last_name: "Johnson"})

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert html =~ "Alice Johnson"
      assert html =~ "text-2xl text-zinc-800 type-display"
    end
  end

  describe "layout" do
    test "uses admin app layout", %{conn: conn} do
      user = user_fixture()

      {:ok, _view, html} = live(conn, ~p"/admin/users/#{user.id}/details")

      # Should have admin layout elements
      assert html =~ "YSC.org Admin"
    end

    test "displays current user info in navigation", %{
      conn: conn,
      user: admin_user
    } do
      viewed_user = user_fixture()

      {:ok, _view, html} =
        live(conn, ~p"/admin/users/#{viewed_user.id}/details")

      # Admin user info should be displayed
      assert html =~ admin_user.email
    end
  end

  describe "membership tab - create paid membership" do
    test "shows create membership (paid elsewhere) form when user has no subscription and no lifetime",
         %{conn: conn} do
      user = user_fixture()
      # Ensure no lifetime
      user = Repo.get!(Ysc.Accounts.User, user.id)
      assert is_nil(Subscriptions.get_active_subscription(user))

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> element("a[href$='/details/membership']")
      |> render_click()

      html = render(view)

      assert html =~ "Create membership (paid elsewhere)"
      assert html =~ "create-paid-membership-form"
      assert has_element?(view, "#create-paid-membership-card")
      assert has_element?(view, "#create-paid-membership-form")
      assert html =~ "Create membership (paid elsewhere)"
    end

    test "does not show create paid membership form when user has active subscription",
         %{conn: conn} do
      user = user_fixture()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      if single_plan do
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: single_plan.stripe_price_id,
          stripe_product_id: "prod_1",
          stripe_id: "si_#{System.unique_integer()}",
          quantity: 1
        })
      end

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      html =
        view
        |> element("a[href$='/details/membership']")
        |> render_click()

      refute html =~ "Create membership (paid elsewhere)"
      assert html =~ "Current Membership"
    end

    test "links real Stripe subscription IDs to the Stripe dashboard", %{
      conn: conn
    } do
      user = user_fixture()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      stripe_id = "sub_#{System.unique_integer()}"

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_id,
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      if single_plan do
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: single_plan.stripe_price_id,
          stripe_product_id: "prod_1",
          stripe_id: "si_#{System.unique_integer()}",
          quantity: 1
        })
      end

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      html =
        view
        |> element("a[href$='/details/membership']")
        |> render_click()

      assert html =~
               ~s|href="https://dashboard.stripe.com/subscriptions/#{stripe_id}"|

      assert html =~ stripe_id
    end

    test "shows migrated Stripe subscription IDs as plain text without dashboard link",
         %{conn: conn} do
      user = user_fixture()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      migrated_id = "migrated_#{Ecto.ULID.generate()}"

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: migrated_id,
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      if single_plan do
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: single_plan.stripe_price_id,
          stripe_product_id: "prod_1",
          stripe_id: "si_#{System.unique_integer()}",
          quantity: 1
        })
      end

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      html =
        view
        |> element("a[href$='/details/membership']")
        |> render_click()

      assert html =~ migrated_id
      refute html =~ "dashboard.stripe.com/subscriptions/#{migrated_id}"
    end

    test "does not show create paid membership form when user has lifetime membership",
         %{conn: conn} do
      user =
        user_fixture()
        |> Ysc.Accounts.User.update_user_changeset(%{
          lifetime_membership_awarded_at: DateTime.utc_now()
        })
        |> Repo.update!()

      {:ok, _view, html} =
        live(conn, ~p"/admin/users/#{user.id}/details/membership")

      refute html =~ "Create membership (paid elsewhere)"
      assert html =~ "Lifetime Membership"
    end

    test "submitting create paid membership creates subscription and updates UI",
         %{conn: conn} do
      user = user_fixture()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      assert single_plan != nil

      now_unix = System.system_time(:second)
      fake_stripe_sub = build_fake_stripe_subscription(single_plan, now_unix)
      callback = fn _user, _plan -> {:ok, fake_stripe_sub} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

        view
        |> element("a[href$='/details/membership']")
        |> render_click()

        assert has_element?(view, "#create-paid-membership-form")

        view
        |> form("#create-paid-membership-form", %{
          "create_paid_membership" => %{"plan_id" => "single"}
        })
        |> render_submit()

        assert render(view) =~ "Membership subscription created"
        assert render(view) =~ "Current Membership"
        assert render(view) =~ single_plan.name
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "shows error when create paid membership fails (callback returns error)",
         %{conn: conn} do
      user = user_fixture()
      callback = fn _user, _plan -> {:error, :stripe_api_error} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        {:ok, view, _html} =
          live(conn, ~p"/admin/users/#{user.id}/details/membership")

        view
        |> form("#create-paid-membership-form", %{
          "create_paid_membership" => %{"plan_id" => "single"}
        })
        |> render_submit()

        assert render(view) =~ "Failed to create subscription"
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end
  end

  defp build_fake_stripe_subscription(plan, now_unix) do
    period_end = now_unix + 365 * 24 * 60 * 60

    Ysc.Stripe.SubscriptionFixtures.subscription(
      id: "sub_fake_#{System.unique_integer()}",
      status: "active",
      start_date: now_unix,
      current_period_start: now_unix,
      current_period_end: period_end,
      price_id: plan.stripe_price_id,
      product_id: "prod_fake",
      subscription_item_id: "si_fake_#{System.unique_integer()}"
    )
  end

  describe "impersonation" do
    test "displays Sign in as User button linking to impersonate URL", %{
      conn: conn
    } do
      target = user_fixture(%{first_name: "Alice", last_name: "Target"})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{target.id}/details")

      assert has_element?(
               view,
               "form#admin-impersonate-form[action='/admin/impersonate/#{target.id}']"
             )

      assert has_element?(
               view,
               "#admin-impersonate-form button",
               "Sign in as User"
             )
    end

    test "Sign in as User button is not shown to non-admin", %{conn: conn} do
      member = user_fixture(%{role: "member"})
      target = user_fixture()
      conn = log_in_user(conn, member)

      # Member cannot access admin user details; they get redirected
      conn = get(conn, ~p"/admin/users/#{target.id}/details")
      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "profile form - save fields with incomplete billing address" do
    test "admin can change role when user has no billing address", %{conn: conn} do
      user = user_fixture(%{role: :member})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert has_element?(view, "#user-profile-form")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "role" => "admin",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      updated = Ysc.Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.role == :admin
    end

    test "admin can change state when user has no billing address", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "suspended",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      updated = Ysc.Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :suspended
    end

    test "admin can change first name when user has no billing address", %{
      conn: conn
    } do
      user = user_fixture(%{first_name: "Alice"})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "first_name" => "Alicia",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      updated = Ysc.Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.first_name == "Alicia"
    end

    test "admin can set board position and bio on admin user via profile form",
         %{
           conn: conn
         } do
      user = user_fixture(%{role: :admin})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      assert has_element?(view, "#user-profile-form")

      empty_billing = %{
        "address" => "",
        "city" => "",
        "region" => "",
        "postal_code" => "",
        "country" => ""
      }

      board_bio = "Treasurer bio for the public board page."

      # Board bio is only rendered after a board position is selected (phx-change).
      view
      |> form("#user-profile-form", %{
        "user" => %{
          "role" => "admin",
          "board_position" => "treasurer",
          "billing_address" => empty_billing
        }
      })
      |> render_change()

      assert has_element?(view, "#board_bio")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "role" => "admin",
          "board_position" => "treasurer",
          "board_bio" => board_bio,
          "billing_address" => empty_billing
        }
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.board_position == :treasurer
      assert updated.board_bio == board_bio

      history = Accounts.list_board_position_history(updated)
      assert length(history) == 1
      assert hd(history).position == :treasurer
    end
  end

  describe "rejection override - save intercepted" do
    test "saving active state for a rejected user with a rejected application shows the override modal",
         %{conn: conn, user: admin} do
      user = user_fixture(%{state: :rejected})

      application =
        signup_application_fixture(user, %{
          review_outcome: "rejected",
          reviewed_at: DateTime.utc_now(),
          reviewed_by_user_id: admin.id
        })

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "active",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      assert has_element?(view, "#rejection-override-modal")
      assert has_element?(view, "#override-rejection-form")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :rejected

      _ = application
    end

    test "normal save still works for non-rejected users", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "suspended",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :suspended
      refute has_element?(view, "#rejection-override-modal")
    end

    test "normal save still works for rejected user without a rejected application",
         %{conn: conn} do
      user = user_fixture(%{state: :rejected})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "active",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :active
      refute has_element?(view, "#rejection-override-modal")
    end
  end

  describe "rejection override - confirm flow" do
    setup %{conn: conn, user: admin} do
      user = user_fixture(%{state: :rejected})

      application =
        signup_application_fixture(user, %{
          review_outcome: "rejected",
          reviewed_at: DateTime.utc_now(),
          reviewed_by_user_id: admin.id
        })

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "active",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      %{view: view, user: user, admin: admin, application: application}
    end

    test "confirming with a valid note activates the user", %{
      view: view,
      user: user
    } do
      view
      |> form("#override-rejection-form", %{
        "override" => %{
          "note" => "Spoke with the applicant and confirmed eligibility."
        }
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :active
    end

    test "confirming with a valid note creates a rejection-category note", %{
      view: view,
      user: user,
      admin: admin
    } do
      view
      |> form("#override-rejection-form", %{
        "override" => %{
          "note" => "Spoke with the applicant and confirmed eligibility."
        }
      })
      |> render_submit()

      notes = Ysc.Accounts.list_user_notes_by_category(user.id, :rejection)
      assert length(notes) == 1
      [note] = notes
      assert note.note == "Spoke with the applicant and confirmed eligibility."
      assert note.created_by_user_id == admin.id
    end

    test "submitting with a blank note shows a validation error and does not save",
         %{view: view, user: user} do
      view
      |> form("#override-rejection-form", %{
        "override" => %{"note" => ""}
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :rejected
      assert has_element?(view, "#override-rejection-form")
    end

    test "submitting with a too-short note shows a validation error and does not save",
         %{view: view, user: user} do
      view
      |> form("#override-rejection-form", %{
        "override" => %{"note" => "Short"}
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :rejected
      assert has_element?(view, "#override-rejection-form")
    end

    test "cancelling the override dismisses the modal and does not save",
         %{view: view, user: user} do
      render_click(view, "cancel_activation_override")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :rejected
      refute has_element?(view, "#rejection-override-modal")
    end

    test "live validation in the override form updates errors",
         %{view: view} do
      view
      |> form("#override-rejection-form", %{"override" => %{"note" => "Hi"}})
      |> render_change()

      assert has_element?(view, "#override-rejection-form .field-error")
    end
  end

  describe "application tab reviewed by" do
    test "shows the reviewer with a link to their user page",
         %{conn: conn, user: admin} do
      user = user_fixture(%{state: :active})

      signup_application_fixture(user, %{
        review_outcome: "approved",
        reviewed_at: DateTime.utc_now(),
        reviewed_by_user_id: admin.id
      })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      assert has_element?(view, "#admin-application-header", "Approved")
      assert has_element?(view, "#admin-application-reviewed-by", admin.email)

      assert has_element?(
               view,
               ~s|#admin-application-reviewed-by-link[href="/admin/users/#{admin.id}/details"]|
             )
    end

    test "hides the reviewer section for unreviewed applications",
         %{conn: conn} do
      user = user_fixture(%{state: :pending_approval})
      signup_application_fixture(user)

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      assert has_element?(view, "#admin-application-header", "Pending Review")
      refute has_element?(view, "#admin-application-reviewed-by")
    end
  end

  describe "rejection override - application tab display" do
    test "shows override banner on application tab when rejection was overridden",
         %{conn: conn, user: admin} do
      user = user_fixture(%{state: :active})

      application =
        signup_application_fixture(user, %{
          review_outcome: "rejected",
          reviewed_at: DateTime.utc_now(),
          reviewed_by_user_id: admin.id
        })

      {:ok, _note} =
        Ysc.Accounts.create_user_note(
          user,
          %{
            "note" => "Override reason: eligibility confirmed.",
            "category" => "rejection"
          },
          admin
        )

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      assert has_element?(view, "#admin-application-rejection-override-banner")
      assert has_element?(view, "[data-testid='rejection-note-text']")

      _ = application
    end

    test "does not show override banner for a still-rejected user with rejection notes",
         %{conn: conn, user: admin} do
      user = user_fixture(%{state: :rejected})

      application =
        signup_application_fixture(user, %{
          review_outcome: "rejected",
          reviewed_at: DateTime.utc_now(),
          reviewed_by_user_id: admin.id
        })

      {:ok, _note} =
        Ysc.Accounts.create_user_note(
          user,
          %{
            "note" => "Application did not meet eligibility criteria.",
            "category" => "rejection"
          },
          admin
        )

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      assert has_element?(view, "#admin-application-rejection-notes")
      assert has_element?(view, "[data-testid='rejection-note-text']")
      refute has_element?(view, "#admin-application-rejection-override-banner")

      _ = application
    end

    test "does not show rejection notes section when there are no rejection notes",
         %{conn: conn, user: admin} do
      user = user_fixture(%{state: :rejected})

      application =
        signup_application_fixture(user, %{
          review_outcome: "rejected",
          reviewed_at: DateTime.utc_now(),
          reviewed_by_user_id: admin.id
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/application")

      render_async(view)

      refute has_element?(view, "section", "Rejection notes")

      _ = application
    end
  end

  describe "soft-delete confirmation" do
    test "saving deleted state shows confirm modal and does not persist yet", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "deleted",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      assert has_element?(view, "#confirm-delete-user-modal")
      assert has_element?(view, "#confirm-delete-user-button")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :active
    end

    test "confirming delete soft-deletes the user", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "deleted",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      render_click(view, "confirm_delete_user")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :deleted
      refute has_element?(view, "#confirm-delete-user-modal")
    end

    test "cancelling delete dismisses modal and leaves user unchanged", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{
        "user" => %{
          "state" => "deleted",
          "billing_address" => %{
            "address" => "",
            "city" => "",
            "region" => "",
            "postal_code" => "",
            "country" => ""
          }
        }
      })
      |> render_submit()

      render_click(view, "cancel_delete_user")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.state == :active
      refute has_element?(view, "#confirm-delete-user-modal")
    end
  end

  describe "admin sent notifications panel" do
    setup do
      user = user_fixture()

      {:ok, message} =
        %Ysc.Messages.MessageIdempotency{user_id: user.id}
        |> Ysc.Messages.MessageIdempotency.changeset(%{
          message_type: :email,
          idempotency_key: "panel_test_#{System.unique_integer([:positive])}",
          message_template: "booking_checkout_reminder",
          email: user.email,
          params: %{"first_name" => "Stian"},
          rendered_message: "<html><body><p>Hello</p></body></html>"
        })
        |> Ysc.Repo.insert()

      %{user: user, message: message}
    end

    test "detail panel is sticky and keeps its header outside the scroll body",
         %{conn: conn, user: user, message: message} do
      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/notifications")

      render_async(view)

      refute has_element?(view, "#resizable-right-panel")

      view
      |> element("tr[phx-value-id='#{message.id}']")
      |> render_click()

      assert has_element?(view, "#resizable-right-panel.sticky")

      assert has_element?(
               view,
               "#resizable-right-panel #close-notification-panel"
             )

      assert has_element?(
               view,
               "#notification-body #email-preview-#{message.id}"
             )

      refute has_element?(
               view,
               "#notification-body #close-notification-panel"
             )
    end

    test "close button and Escape both dismiss the panel", %{
      conn: conn,
      user: user,
      message: message
    } do
      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/notifications")

      render_async(view)

      view |> element("tr[phx-value-id='#{message.id}']") |> render_click()
      assert has_element?(view, "#resizable-right-panel")

      view |> element("#close-notification-panel") |> render_click()
      refute has_element?(view, "#resizable-right-panel")

      view |> element("tr[phx-value-id='#{message.id}']") |> render_click()
      assert has_element?(view, "#resizable-right-panel")

      view
      |> element("#resizable-right-panel")
      |> render_keydown(%{"key" => "Escape"})

      refute has_element?(view, "#resizable-right-panel")
    end
  end

  describe "admin notification preferences" do
    test "notifications tab shows preferences form collapsed by default", %{
      conn: conn
    } do
      user = user_fixture()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/notifications")

      render_async(view)

      assert has_element?(view, "details#admin-user-notification-preferences")

      refute has_element?(
               view,
               "details#admin-user-notification-preferences[open]"
             )

      assert has_element?(view, "#admin-notification-form")
    end

    test "admin can update notification preferences and newsletter sync", %{
      conn: conn
    } do
      user =
        user_fixture(%{
          event_notifications: true,
          event_notifications_sms: true,
          account_notifications_sms: true
        })

      Newsletter.sync_user_preference(user, newsletter_subscribed: true)

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/notifications")

      render_async(view)

      view
      |> form("#admin-notification-form", %{
        "user" => %{
          "newsletter_notifications" => "false",
          "event_notifications" => "false",
          "event_notifications_sms" => "false",
          "account_notifications_sms" => "false",
          "account_notifications" => "true"
        }
      })
      |> render_submit()

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      refute updated.event_notifications
      refute updated.event_notifications_sms
      refute updated.account_notifications_sms

      sub = Newsletter.get_subscriber_by_email(user.email)
      assert sub != nil
      refute sub.subscribed
    end
  end

  describe "family tab" do
    defp lifetime_member(attrs \\ %{}) do
      user_fixture(attrs)
      |> Ecto.Changeset.change(%{
        lifetime_membership_awarded_at:
          DateTime.utc_now() |> DateTime.truncate(:second)
      })
      |> Repo.update!()
    end

    test "loads family management UI for lifetime primary users", %{conn: conn} do
      user = lifetime_member()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/family")

      render_async(view)

      assert render(view) =~ "Associated Users"
      assert has_element?(view, "#add-family-user-search-form")
    end

    test "lists linked household members without re-fetching the primary row",
         %{conn: conn} do
      unique = System.unique_integer([:positive])
      primary = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamListed#{unique}",
          last_name: "Member",
          board_bio: "family tab household list must not load this bio"
        })

      assert {:ok, member} =
               Accounts.admin_link_user_to_family(primary, member,
                 relationship: :child
               )

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      html = render(view)
      assert html =~ member.first_name
      assert html =~ member.email
      assert has_element?(view, "#add-family-user-search-form")
    end

    test "sends a family invite after the deferred family tab load", %{
      conn: conn
    } do
      user = lifetime_member()
      email = unique_user_email()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{user.id}/details/family")

      render_async(view)

      view
      |> form("#add-family-user-search-form", %{query: email})
      |> render_change()

      html =
        view
        |> element("button[phx-click='admin_invite_family_user']")
        |> render_click()

      assert html =~ "Invitation sent to #{email}."
      assert [invite] = FamilyInvites.list_invites(user)
      assert invite.email == email
      assert invite.primary_user_id == user.id
    end

    test "invite from a sub-account family tab attaches to the primary holder",
         %{conn: conn} do
      primary = lifetime_member()
      sub = lifetime_member()

      assert {:ok, sub} =
               Accounts.admin_link_user_to_family(primary, sub,
                 relationship: :spouse
               )

      email = unique_user_email()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{sub.id}/details/family")

      render_async(view)

      html =
        render_click(view, "admin_invite_family_user", %{
          "email" => email,
          "relationship" => "child"
        })

      assert html =~ "Invitation sent to #{email}."
      assert [invite] = FamilyInvites.list_invites(primary)
      assert invite.email == email
      assert invite.primary_user_id == primary.id
      assert FamilyInvites.list_invites(sub) == []
    end

    test "refuses nested invite when family data is not loaded for a sub-account",
         %{conn: conn} do
      primary = lifetime_member()
      sub = lifetime_member()

      assert {:ok, sub} =
               Accounts.admin_link_user_to_family(primary, sub,
                 relationship: :spouse
               )

      email = unique_user_email()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{sub.id}/details")

      html = render_click(view, "admin_invite_family_user", %{"email" => email})

      assert html =~ "Only the family membership holder can send invites."
      assert FamilyInvites.list_invites(sub) == []
      assert FamilyInvites.list_invites(primary) == []
    end

    test "refuses linking when family data is not loaded for a sub-account", %{
      conn: conn
    } do
      primary = lifetime_member()
      sub = lifetime_member()

      assert {:ok, sub} =
               Accounts.admin_link_user_to_family(primary, sub,
                 relationship: :spouse
               )

      victim = user_fixture()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{sub.id}/details")

      html =
        render_click(view, "admin_link_family_user", %{"user_id" => victim.id})

      assert html =~ "Primary user must not be a sub-account."
      assert is_nil(Accounts.get_user!(victim.id).primary_user_id)
    end

    test "refuses linking a user who already has dependents", %{conn: conn} do
      primary = lifetime_member()
      holder = lifetime_member()

      _dependent =
        user_fixture()
        |> Ecto.Changeset.change(%{
          primary_user_id: holder.id,
          family_relationship: :child
        })
        |> Repo.update!()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      html =
        render_click(view, "admin_link_family_user", %{"user_id" => holder.id})

      assert html =~
               "That user already has linked family members. Remove them first, or link each member individually."

      assert is_nil(Accounts.get_user!(holder.id).primary_user_id)
    end

    test "family-link search omits hashed_password and avatars", %{conn: conn} do
      unique = System.unique_integer([:positive])
      primary = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamSearch#{unique}",
          last_name: "Member",
          board_bio: "family-link typeahead must not load this bio"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)

            view
            |> form("#add-family-user-search-form", %{
              query: "FamSearch#{unique}"
            })
            |> render_change()
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self(), view.pid]
        )

      assert has_element?(view, "#add-family-user-#{member.id}")

      assert password_cols == 0

      {_html, avatar_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)

            view
            |> form("#add-family-user-search-form", %{
              query: "FamSearch#{unique}"
            })
            |> render_change()
          end,
          pattern: ~r/FROM "avatars"/i,
          caller_pids: [self(), view.pid]
        )

      assert avatar_cols == 0
    end

    test "links a member selected from family-link search results", %{
      conn: conn
    } do
      unique = System.unique_integer([:positive])
      primary = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamLink#{unique}",
          last_name: "Member"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      view
      |> form("#add-family-user-search-form", %{query: "FamLink#{unique}"})
      |> render_change()

      html =
        view
        |> element("#add-family-user-#{member.id}")
        |> render_click()

      assert html =~
               "#{member.first_name} #{member.last_name} has been added to the family membership."

      assert html =~ member.email
      assert Accounts.get_user!(member.id).primary_user_id == primary.id
    end

    test "family-link does not re-SELECT hashed_password of the primary", %{
      conn: conn
    } do
      unique = System.unique_integer([:positive])

      primary =
        lifetime_member(%{
          board_bio: "family tab reload must not load this bio"
        })

      member =
        user_fixture(%{
          first_name: "FamReload#{unique}",
          last_name: "Member"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      view
      |> form("#add-family-user-search-form", %{query: "FamReload#{unique}"})
      |> render_change()

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)

            view
            |> element("#add-family-user-#{member.id}")
            |> render_click()
          end,
          pattern: ~r/SELECT.*hashed_password|SELECT.*board_bio/is,
          caller_pids: [self(), view.pid]
        )

      assert has_element?(view, "#add-family-user-search-form")
      assert render(view) =~ member.email
      assert password_cols == 0
    end

    test "stale family-link search result cannot steal a user already linked elsewhere",
         %{conn: conn} do
      unique = System.unique_integer([:positive])
      primary = lifetime_member()
      other_primary = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamSteal#{unique}",
          last_name: "Member"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      view
      |> form("#add-family-user-search-form", %{query: "FamSteal#{unique}"})
      |> render_change()

      assert {:ok, _} =
               Accounts.admin_link_user_to_family(other_primary, member,
                 relationship: :child
               )

      html =
        view
        |> element("#add-family-user-#{member.id}")
        |> render_click()

      assert html =~ "That user is already linked to another family membership."
      assert Accounts.get_user!(member.id).primary_user_id == other_primary.id
    end

    test "stale family-tab row cannot unlink a user already linked elsewhere",
         %{conn: conn} do
      unique = System.unique_integer([:positive])
      primary_a = lifetime_member()
      primary_b = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamUnlink#{unique}",
          last_name: "Member"
        })

      assert {:ok, _} =
               Accounts.admin_link_user_to_family(primary_a, member,
                 relationship: :child
               )

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary_a.id}/details/family")

      render_async(view)

      member
      |> Ecto.Changeset.change(%{
        primary_user_id: primary_b.id,
        family_relationship: "spouse"
      })
      |> Repo.update!()

      view
      |> element(
        "button[phx-click='admin_remove_family_user'][phx-value-user_id='#{member.id}']"
      )
      |> render_click()

      assert render(view) =~ member.email
      assert Accounts.get_user!(member.id).primary_user_id == primary_b.id
    end

    test "falls back to loading a user who is not in search results", %{
      conn: conn
    } do
      unique = System.unique_integer([:positive])
      primary = lifetime_member()

      member =
        user_fixture(%{
          first_name: "FamFallback#{unique}",
          last_name: "Member"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      html =
        render_click(view, "admin_link_family_user", %{"user_id" => member.id})

      assert html =~
               "#{member.first_name} #{member.last_name} has been added to the family membership."

      assert Accounts.get_user!(member.id).primary_user_id == primary.id
    end

    test "shows an error when the family-link user id does not exist", %{
      conn: conn
    } do
      primary = lifetime_member()

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{primary.id}/details/family")

      render_async(view)

      html =
        render_click(view, "admin_link_family_user", %{
          "user_id" => Ecto.ULID.generate()
        })

      assert html =~ "User not found."
    end
  end

  defp register_and_log_in_admin(%{conn: conn}) do
    user = user_fixture(%{role: :admin})
    %{conn: log_in_user(conn, user), user: user}
  end

  describe "membership tab - cancel and refund" do
    defp active_subscription_for(user) do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      subscription
    end

    defp add_membership_payment(user, subscription, attrs) do
      Ledgers.ensure_basic_accounts()

      {:ok, payment} =
        Ledgers.create_payment(
          Map.merge(
            %{
              user_id: user.id,
              external_provider: :stripe,
              external_payment_id:
                "in_test_#{System.unique_integer([:positive])}",
              amount: Money.new(:USD, 100),
              status: :completed,
              payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
            },
            attrs
          )
        )

      for {account, debit_credit} <- [
            {"stripe_account", :debit},
            {"membership_revenue", :credit}
          ] do
        {:ok, _} =
          Ledgers.create_entry(%{
            account_id: Ledgers.get_account_by_name(account).id,
            payment_id: payment.id,
            related_entity_type: :membership,
            related_entity_id: subscription.id,
            amount: payment.amount,
            debit_credit: debit_credit
          })
      end

      payment
    end

    defp open_membership_tab(conn, user) do
      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> element("a[href$='/details/membership']")
      |> render_click()

      view
    end

    test "shows an enabled button and the refund preview for a refundable payment",
         %{conn: conn} do
      user = user_fixture()
      subscription = active_subscription_for(user)
      add_membership_payment(user, subscription, %{})

      view = open_membership_tab(conn, user)

      assert has_element?(view, "#cancel-refund-membership-section")
      assert has_element?(view, "#cancel-refund-preview", "$100.00")

      assert has_element?(
               view,
               "#cancel-and-refund-membership-button:not([disabled])"
             )
    end

    test "disables the button when there is no refundable payment", %{
      conn: conn
    } do
      user = user_fixture()
      active_subscription_for(user)

      view = open_membership_tab(conn, user)

      assert has_element?(view, "#cancel-refund-unavailable")
      refute has_element?(view, "#cancel-refund-preview")

      assert has_element?(
               view,
               "#cancel-and-refund-membership-button[disabled]"
             )
    end

    test "server refuses to cancel when the payment is already refunded",
         %{conn: conn} do
      user = user_fixture()
      subscription = active_subscription_for(user)

      add_membership_payment(user, subscription, %{status: :refunded})

      view = open_membership_tab(conn, user)

      # The button is disabled in the UI; the server must still refuse.
      render_hook(view, "cancel_and_refund_membership", %{})

      assert Repo.get!(Subscriptions.Subscription, subscription.id).stripe_status ==
               "active"
    end
  end

  describe "profile form - changing email" do
    defp submit_email(conn, user, email) do
      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      html =
        view
        |> form("#user-profile-form", %{"user" => %{"email" => email}})
        |> render_submit()

      {view, html}
    end

    defp email_changed_notices(user) do
      Repo.all(
        from m in MessageIdempotency,
          where: m.user_id == ^user.id and m.message_template == "email_changed"
      )
    end

    test "saves the new email and notifies the old address", %{conn: conn} do
      user = user_fixture()
      new_email = unique_user_email()

      submit_email(conn, user, new_email)

      assert Repo.reload!(user).email == new_email
      assert [notice] = email_changed_notices(user)
      assert notice.email == user.email
    end

    test "keeps the email verification date", %{conn: conn} do
      user =
        user_fixture()
        |> Ecto.Changeset.change(email_verified_at: ~U[2020-01-01 00:00:00Z])
        |> Repo.update!()

      submit_email(conn, user, unique_user_email())

      assert Repo.reload!(user).email_verified_at == ~U[2020-01-01 00:00:00Z]
    end

    test "moves the newsletter subscription to the new email", %{conn: conn} do
      user = user_fixture()
      new_email = unique_user_email()
      {:ok, _} = Newsletter.subscribe(user.email, user_id: user.id)

      submit_email(conn, user, new_email)

      refute Newsletter.get_subscriber_by_email(user.email).subscribed
      assert Newsletter.get_subscriber_by_email(new_email).subscribed
    end

    test "leaves the new email unsubscribed when the account is deleted in the same save",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      new_email = unique_user_email()
      {:ok, _} = Newsletter.subscribe(user.email, user_id: user.id)
      admin = user_fixture(%{role: :admin})

      assert {:ok, _} =
               Accounts.update_user_with_address(
                 user,
                 %{"email" => new_email, "state" => "deleted"},
                 admin
               )

      refute Newsletter.get_subscriber_by_email(new_email).subscribed

      assert {:ok, _view, _html} =
               live(conn, ~p"/admin/users/#{user.id}/details")
    end

    test "rejects an email that belongs to another account", %{conn: conn} do
      user = user_fixture()
      other = user_fixture()

      {view, _html} = submit_email(conn, user, other.email)

      assert Repo.reload!(user).email == user.email
      assert has_element?(view, "#user-profile-form", "has already been taken")
      assert email_changed_notices(user) == []
    end

    test "rejects a Gmail alias of another account's email", %{conn: conn} do
      user = user_fixture()
      user_fixture(%{email: "taken.alias@gmail.com"})

      submit_email(conn, user, "takenalias+ysc@gmail.com")

      assert Repo.reload!(user).email == user.email
    end

    test "rejects an invalid email", %{conn: conn} do
      user = user_fixture()

      {view, _html} = submit_email(conn, user, "not-an-email")

      assert Repo.reload!(user).email == user.email

      assert has_element?(
               view,
               "#user-profile-form",
               "must have the @ sign and no spaces"
             )
    end

    test "rejects a blank email", %{conn: conn} do
      user = user_fixture()

      submit_email(conn, user, "")

      assert Repo.reload!(user).email == user.email
    end

    test "saving other fields sends no email notice", %{conn: conn} do
      user = user_fixture()

      {:ok, view, _html} = live(conn, ~p"/admin/users/#{user.id}/details")

      view
      |> form("#user-profile-form", %{"user" => %{"first_name" => "Renamed"}})
      |> render_submit()

      assert Repo.reload!(user).first_name == "Renamed"
      assert Repo.reload!(user).email == user.email
      assert email_changed_notices(user) == []
    end

    test "a second save on the same page starts from the saved email", %{
      conn: conn
    } do
      user = user_fixture()
      second_email = unique_user_email()
      third_email = unique_user_email()
      {:ok, _} = Newsletter.subscribe(user.email, user_id: user.id)

      {view, _html} = submit_email(conn, user, second_email)

      view
      |> form("#user-profile-form", %{"user" => %{"email" => third_email}})
      |> render_submit()

      assert Repo.reload!(user).email == third_email
      refute Newsletter.get_subscriber_by_email(second_email).subscribed
      assert Newsletter.get_subscriber_by_email(third_email).subscribed

      assert user
             |> email_changed_notices()
             |> Enum.map(& &1.email)
             |> Enum.sort() ==
               Enum.sort([user.email, second_email])
    end

    test "a rejected email leaves the board position unchanged" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture()
      other = user_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_user_with_address(
                 user,
                 %{"email" => other.email, "board_position" => "secretary"},
                 admin
               )

      assert Repo.reload!(user).board_position == nil
      assert Accounts.list_board_position_history(user) == []
    end

    test "a rejected email leaves the board position unchanged on override" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture()
      other = user_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 user,
                 %{"email" => other.email, "board_position" => "secretary"},
                 "Approved after follow-up",
                 admin
               )

      assert Repo.reload!(user).board_position == nil
      assert Accounts.list_board_position_history(user) == []
    end

    test "changes the email when overriding a rejected application" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture(%{state: :active})
      new_email = unique_user_email()

      assert {:ok, updated} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 user,
                 %{"email" => new_email},
                 "Approved after follow-up",
                 admin
               )

      assert updated.email == new_email
      assert [_notice] = email_changed_notices(user)
    end
  end
end
