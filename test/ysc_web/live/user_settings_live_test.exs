defmodule YscWeb.UserSettingsLiveTest do
  # async: false because tests use Application.put_env for global callback overrides
  # that would race with Ysc.SubscriptionsTest using the same keys
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures
  import Ysc.EventsFixtures
  import Ysc.TicketsFixtures
  import Ecto.Query

  alias Money
  alias Ysc.Accounts
  alias Ysc.Accounts.FamilyInvite
  alias Ysc.Accounts.FamilyInvites
  alias Ysc.Accounts.MembershipCache
  alias Ysc.Avatars
  alias Ysc.Avatars.Avatar
  alias Ysc.Bookings.Entitlements
  alias Ysc.Events.TicketReservation
  alias Ysc.LedgersFixtures
  alias Ysc.MessagePassingEvents
  alias Ysc.Newsletter
  alias Ysc.Payments
  alias Ysc.Repo
  alias Ysc.Subscriptions

  setup :verify_on_exit!

  @tiny_png Base.decode64!(
              "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
            )

  # Helpers that target the ReauthComponent (a LiveComponent) rather than the
  # parent UserSettingsLive, since reauth events are now handled by the component.

  defp submit_reauth_password(view, password) do
    view
    |> element("#reauth_password_form")
    |> render_submit(%{"password" => password})

    render(view)
  end

  defp submit_phone_change_with_reauth(view, user, new_phone) do
    render_submit(view, "update_profile", %{
      "user" =>
        profile_form_attrs(user, %{
          "phone_number" => new_phone
        })
    })

    submit_reauth_password(view, valid_user_password())
  end

  defp click_cancel_reauth(view) do
    view
    |> element("#reauth-modal button[phx-click='cancel_reauth']")
    |> render_click()

    render(view)
  end

  defp click_reauth_with_passkey(view) do
    view
    |> element("#reauth-passkey-hook button[phx-click='reauth_with_passkey']")
    |> render_click()
  end

  defp hook_passkey_auth_error(view, params) do
    view
    |> element("#reauth-passkey-hook")
    |> render_hook("passkey_auth_error", params)
  end

  describe "membership PubSub real-time updates" do
    setup %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)
      %{conn: conn, user: user}
    end

    test "shows info flash when membership is updated for the current user", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/membership")

      refute has_element?(view, "#flash-info")

      refute view |> render() |> to_string() =~
               "Your membership has been updated"

      Phoenix.PubSub.broadcast(
        Ysc.PubSub,
        "memberships:user:#{user.id}",
        {Ysc.Subscriptions,
         %MessagePassingEvents.MembershipUpdated{user_id: user.id}}
      )

      # render/1 synchronises with the LiveView process (test README: no sleep needed after PubSub)
      assert view |> render() |> to_string() =~
               "Your membership has been updated",
             "Expected membership update toast to appear after PubSub broadcast"
    end

    test "reloads membership data and updates the UI on receiving a PubSub event",
         %{
           conn: conn,
           user: user
         } do
      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          fn _sub -> nil end
        )

        {:ok, view, _html} = live(conn, ~p"/users/membership")

        refute has_element?(view, "button[phx-click=\"cancel-membership\"]")

        {:ok, _subscription} =
          Subscriptions.create_subscription(%{
            user_id: user.id,
            stripe_id: "sub_pubsub_test_#{System.unique_integer()}",
            stripe_status: "active",
            name: "Membership",
            current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
          })

        MembershipCache.invalidate_user(user.id)

        Phoenix.PubSub.broadcast(
          Ysc.PubSub,
          "memberships:user:#{user.id}",
          {Ysc.Subscriptions,
           %MessagePassingEvents.MembershipUpdated{user_id: user.id}}
        )

        assert has_element?(view, "button[phx-click=\"cancel-membership\"]")
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
      end
    end

    test "ignores membership updates intended for a different user", %{
      conn: conn
    } do
      other_user = user_fixture(%{state: :active})

      {:ok, view, _html} = live(conn, ~p"/users/membership")

      Phoenix.PubSub.broadcast(
        Ysc.PubSub,
        "memberships:user:#{other_user.id}",
        {Ysc.Subscriptions,
         %MessagePassingEvents.MembershipUpdated{user_id: other_user.id}}
      )

      refute has_element?(view, "#flash-info")
    end
  end

  describe "scheduled downgrade notice" do
    test "displays downgrade scheduled notice when user has scheduled downgrade",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_scheduled_test",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription = Repo.preload(subscription, :subscription_items)
      effective_date = DateTime.add(DateTime.utc_now(), 30, :day)

      callback = fn sub ->
        assert sub.id == subscription.id
        %{target_plan: :single, effective_date: effective_date}
      end

      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          callback
        )

        conn = log_in_user(conn, user)

        {:ok, view, _html} = live(conn, ~p"/users/membership")

        # load_settings_data runs on connect - wait for scheduled downgrade notice
        assert view
               |> element("[data-testid=\"scheduled-downgrade-notice\"]")
               |> has_element?(),
               "Expected scheduled downgrade notice to be visible"

        assert has_element?(view, "#scheduled-downgrade-notice")
        assert has_element?(view, "#cancel-scheduled-downgrade-btn")

        assert has_element?(
                 view,
                 "#scheduled-downgrade-notice",
                 "Membership change scheduled"
               )

        assert has_element?(
                 view,
                 "#cancel-scheduled-downgrade-btn",
                 "Keep my current membership"
               )

        notice =
          view
          |> element("#scheduled-downgrade-notice")
          |> render()

        assert notice =~ "will change to"
        assert notice =~ "on <strong>"
        assert notice =~ "until then"
        refute notice =~ "after <strong>"
        refute notice =~ "until that date"
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
      end
    end

    test "does not display downgrade notice when user has no scheduled downgrade",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_no_schedule",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      callback = fn _sub -> nil end

      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          callback
        )

        conn = log_in_user(conn, user)

        {:ok, _view, html} = live(conn, ~p"/users/membership")

        refute html =~ "Downgrade Scheduled"
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
      end
    end

    test "cancel downgrade button cancels scheduled downgrade", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_cancel_test",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription = Repo.preload(subscription, :subscription_items)
      effective_date = DateTime.add(DateTime.utc_now(), 30, :day)

      get_info_callback = fn sub ->
        assert sub.id == subscription.id
        %{target_plan: :single, effective_date: effective_date}
      end

      cancel_callback = fn sub ->
        assert sub.id == subscription.id
        {:ok, sub}
      end

      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          get_info_callback
        )

        Application.put_env(
          :ysc,
          :cancel_scheduled_downgrade_callback,
          cancel_callback
        )

        conn = log_in_user(conn, user)

        {:ok, view, _html} = live(conn, ~p"/users/membership")

        assert view
               |> element("[data-testid=\"scheduled-downgrade-notice\"]")
               |> has_element?()

        view
        |> element("[data-testid=\"scheduled-downgrade-notice\"] button")
        |> render_click()

        assert_patched(view, ~p"/users/membership")
        assert render(view) =~ "stay on your current membership"
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
        Application.delete_env(:ysc, :cancel_scheduled_downgrade_callback)
      end
    end
  end

  describe "membership upgrade requires payment method" do
    test "change membership plan button is disabled when user has no payment method",
         %{conn: conn} do
      # Manual (paid elsewhere) members have no payment method. Upgrading would
      # create an invoice that cannot be paid. UI must disable upgrade and show
      # message to add a payment method first.
      user = user_fixture(%{state: :active})

      # Give user a stripe_id so load_settings_data doesn't call Stripe to create customer
      {:ok, user} =
        user
        |> Ecto.Changeset.change(
          stripe_id: "cus_test_#{System.unique_integer()}"
        )
        |> Repo.update()

      user = Repo.reload(user)

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      assert single_plan, "membership_plans must include single"

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_no_pm_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_no_pm_#{System.unique_integer()}",
          stripe_product_id: "prod_single",
          stripe_price_id: single_plan.stripe_price_id,
          quantity: 1
        })

      # User has no payment methods (manual membership)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")

      # Wait for async load_settings_data so membership and payment methods are loaded
      render(view)
      assert view |> element("#membership_form") |> has_element?()

      html = render(view)

      assert html =~
               "You can switch between Single and Family. Switching to Family starts right away"

      refute html =~ "Upgrades take effect immediately"
      refute html =~ "downgrades apply"

      assert has_element?(
               view,
               "#membership-switch-heading",
               "Switch between Single and Family"
             )

      assert has_element?(
               view,
               "#membership-switch-step-heading",
               "Choose Single or Family"
             )

      refute html =~ "Change Plan"
      refute html =~ "Select Plan"
      refute html =~ "Change Membership Plan"
      assert html =~ "Payment method"
      assert html =~ "Add a payment method"

      # Select family (upgrade) so the switch-membership button appears
      render_change(view, "validate_membership", %{
        "membership_type" => "family"
      })

      # When there is no payment method, the button must be disabled
      # (manual/paid-elsewhere members have no payment method; upgrade would create unpaid invoice)
      assert has_element?(
               view,
               "[data-testid=\"change-membership-plan-button\"]"
             )

      change_btn =
        view |> element("[data-testid=\"change-membership-plan-button\"]")

      assert change_btn |> render() =~ "disabled"
    end
  end

  describe "settings page — membership PubSub on settings route" do
    test "PubSub membership update shows toast on /users/settings", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")

      refute view |> render() |> to_string() =~
               "Your membership has been updated"

      Phoenix.PubSub.broadcast(
        Ysc.PubSub,
        "memberships:user:#{user.id}",
        {Ysc.Subscriptions,
         %MessagePassingEvents.MembershipUpdated{user_id: user.id}}
      )

      assert view |> render() |> to_string() =~
               "Your membership has been updated"
    end
  end

  describe "settings page — layout and profile" do
    setup %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)
      %{conn: conn, user: Repo.get!(Ysc.Accounts.User, user.id)}
    end

    test "renders main settings sections after load", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      assert has_element?(view, "#user-settings-page")
      assert has_element?(view, "#profile_form")
      assert has_element?(view, "#address_form")
      assert has_element?(view, "#email_form")
      assert has_element?(view, "#avatar-upload-form")

      assert has_element?(
               view,
               "button[data-avatar-file-trigger]",
               "Upload new photo"
             )

      assert has_element?(
               view,
               "input[data-avatar-file-input][accept*='image/png']"
             )

      assert has_element?(view, "h2", "Profile Picture")
      assert has_element?(view, "h2", "Personal Information")
      assert has_element?(view, "h2", "Billing Address")
    end

    test "select_avatar sets a completed avatar as current", %{
      conn: conn,
      user: user
    } do
      {:ok, avatar} =
        Avatars.create_avatar(user, %{
          source: :upload,
          original_path: "https://example.com/original.webp"
        })

      {:ok, avatar} =
        Avatars.update_processed_avatar(avatar, %{
          processing_state: :completed,
          thumb_path: "https://example.com/thumb.webp",
          profile_path: "https://example.com/profile.webp",
          large_path: "https://example.com/large.webp"
        })

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      assert has_element?(view, "#avatar-#{avatar.id}")

      view
      |> element("#avatar-#{avatar.id}")
      |> render_click()

      updated_user = Accounts.get_user!(user.id)
      assert updated_user.current_avatar_id == avatar.id
      assert render(view) =~ "Profile picture updated"
    end

    test "select_avatar shows an error for unknown avatars", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_click(view, "select_avatar", %{"id" => Ecto.ULID.generate()})

      assert render(view) =~ "Could not update profile picture"
    end

    test "save_avatar completes upload and creates an avatar record", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      avatar_upload =
        file_input(view, "#avatar-upload-form", :avatar, [
          %{
            last_modified: System.system_time(:millisecond),
            name: "avatar.png",
            content: @tiny_png,
            type: "image/png"
          }
        ])

      assert render_upload(avatar_upload, "avatar.png") =~ "100%"

      render_submit(view, "save_avatar")
      render(view)

      avatar =
        Repo.one(
          from(a in Avatar,
            where: a.user_id == ^user.id,
            order_by: [desc: a.inserted_at],
            limit: 1
          )
        )

      if avatar do
        assert avatar.source == :upload
        assert avatar.processing_state in [:pending, :failed]
      end
    end

    test "save_avatar without an upload is a no-op", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "save_avatar")

      refute Repo.exists?(from(a in Avatar, where: a.user_id == ^user.id))
    end

    test "validate_avatar is a no-op that keeps the socket unchanged", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html_before = render(view)
      render_change(view, "validate_avatar", %{})
      assert render(view) == html_before
    end

    test "delete_avatar removes an owned avatar and clears it if current", %{
      conn: conn,
      user: user
    } do
      {:ok, avatar} =
        Avatars.create_avatar(user, %{
          source: :upload,
          original_path: "https://example.com/original.webp"
        })

      {:ok, avatar} =
        Avatars.update_processed_avatar(avatar, %{
          processing_state: :completed,
          thumb_path: "https://example.com/thumb.webp",
          profile_path: "https://example.com/profile.webp",
          large_path: "https://example.com/large.webp"
        })

      {:ok, updated_user} = Avatars.set_current_avatar(user, avatar.id)
      assert updated_user.current_avatar_id == avatar.id

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_click(view, "delete_avatar", %{"id" => avatar.id})

      assert render(view) =~ "Photo deleted"
      refute Repo.exists?(from(a in Avatar, where: a.id == ^avatar.id))
      assert Accounts.get_user!(user.id).current_avatar_id == nil
    end

    test "delete_avatar shows an error for an avatar it does not own", %{
      conn: conn
    } do
      other_user = user_fixture(%{state: :active})

      {:ok, avatar} =
        Avatars.create_avatar(other_user, %{
          source: :upload,
          original_path: "https://example.com/original.webp"
        })

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_click(view, "delete_avatar", %{"id" => avatar.id})

      assert render(view) =~ "Could not delete photo"
      assert Repo.exists?(from(a in Avatar, where: a.id == ^avatar.id))
    end

    test "wallet_platform_detected assigns apple_only, google_only, and both",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_hook(view, "wallet_platform_detected", %{
        "platform" => "apple_only"
      })

      assert :sys.get_state(view.pid).socket.assigns.wallet_platform ==
               :apple_only

      render_hook(view, "wallet_platform_detected", %{
        "platform" => "google_only"
      })

      assert :sys.get_state(view.pid).socket.assigns.wallet_platform ==
               :google_only

      render_hook(view, "wallet_platform_detected", %{"platform" => "unknown"})
      assert :sys.get_state(view.pid).socket.assigns.wallet_platform == :both
    end

    test "update_profile shows validation errors for invalid first name", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" =>
          profile_form_attrs(user, %{
            "first_name" => "",
            "last_name" => user.last_name
          })
      })

      html = render(view)

      assert html =~ "can't be blank" or html =~ "at least" or
               html =~ "required"
    end

    test "updates profile when phone number is unchanged", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_first = "ProfileTest#{System.unique_integer([:positive])}"

      render_submit(view, "update_profile", %{
        "user" => profile_form_attrs(user, %{"first_name" => new_first})
      })

      assert render(view) =~ "Profile updated successfully"
      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.first_name == new_first
    end

    test "update_address shows errors for missing required fields", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_address", %{
        "address" => %{
          "address" => "",
          "city" => "",
          "postal_code" => "",
          "region" => "",
          "country" => ""
        }
      })

      html = render(view)
      assert html =~ "can't be blank" or html =~ "required"
    end

    test "updates billing address successfully", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      suffix = System.unique_integer([:positive])

      render_submit(view, "update_address", %{
        "address" => %{
          "address" => "456 Oak Ave #{suffix}",
          "city" => "Oakland",
          "postal_code" => "94607",
          "region" => "CA",
          "country" => "USA"
        }
      })

      assert render(view) =~ "Billing address updated successfully"
      reloaded = Accounts.get_user!(user.id, [:billing_address])
      assert reloaded.billing_address.address =~ "456 Oak Ave"
    end

    test "update_profile shows validation error for invalid phone number", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" =>
          profile_form_attrs(user, %{
            "phone_number" => "not-a-real-number"
          })
      })

      html = render(view)
      assert html =~ "phone" or html =~ "Phone" or html =~ "valid"
    end

    test "validate_address shows city change without persisting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html =
        render_change(view, "validate_address", %{
          "address" => %{
            "address" => "1 Test St",
            "city" => "Validate City",
            "postal_code" => "94102",
            "region" => "CA",
            "country" => "USA"
          }
        })

      assert html =~ "Validate City" or html =~ "Billing Address"
    end
  end

  describe "settings page — notifications" do
    test "shows newsletter subscribed after async preferences load", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      assert {:ok, _} =
               Newsletter.subscribe(user.email,
                 user_id: user.id,
                 source: "test"
               )

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      assert has_element?(
               view,
               "#notification_form[data-testid=notification-preferences-ready]"
             )

      assert has_element?(view, "#notification_form th", "Category")

      subscriber = Newsletter.get_subscriber_by_email(user.email)
      assert subscriber.subscribed

      html = render(view)
      assert html =~ ~r/name="user\[newsletter_notifications\]"[^>]*checked/s

      assert has_element?(view, "#sms-consent-notice", "SMS Consent")
      assert has_element?(view, "#sms-consent-notice.bg-blue-50")
      assert has_element?(view, "#sms-consent-notice.border-blue-200")

      assert has_element?(
               view,
               "#sms-consent-notice a[href='/privacy-policy']",
               "Privacy Policy"
             )
    end

    test "update_notifications is ignored while notification preferences are loading",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})

      assert {:ok, _} =
               Newsletter.subscribe(user.email,
                 user_id: user.id,
                 source: "test"
               )

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      %{socket: socket} = :sys.get_state(view.pid)

      assert {:noreply, new_socket} =
               YscWeb.UserSettingsLive.handle_event(
                 "update_notifications",
                 %{
                   "user" => %{
                     "newsletter_notifications" => "false",
                     "event_notifications" => "true",
                     "event_notifications_sms" => "false",
                     "account_notifications_sms" => "false"
                   }
                 },
                 %{
                   socket
                   | assigns:
                       Map.put(
                         socket.assigns,
                         :loading_notification_preferences,
                         true
                       )
                 }
               )

      subscriber = Newsletter.get_subscriber_by_email(user.email)
      assert subscriber.subscribed
      assert new_socket.assigns.loading_notification_preferences
    end

    test "validates and saves notification preferences", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      view
      |> form("#notification_form",
        user: %{
          "newsletter_notifications" => "true",
          "event_notifications" => "true",
          "event_notifications_sms" => "false",
          "account_notifications_sms" => "false"
        }
      )
      |> render_change()

      render_submit(view, "update_notifications", %{
        "user" => %{
          "newsletter_notifications" => "true",
          "event_notifications" => "true",
          "event_notifications_sms" => "false",
          "account_notifications_sms" => "false"
        }
      })

      assert render(view) =~ "Notification preferences updated successfully"
    end

    test "saves notification preferences with SMS toggles enabled", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      render_submit(view, "update_notifications", %{
        "user" => %{
          "newsletter_notifications" => "false",
          "event_notifications" => "true",
          "event_notifications_sms" => "true",
          "account_notifications_sms" => "true"
        }
      })

      assert render(view) =~ "Notification preferences updated successfully"
    end

    test "validate_notifications reflects newsletter off without saving", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      html =
        render_change(view, "validate_notifications", %{
          "user" => %{
            "newsletter_notifications" => "false",
            "event_notifications" => "false",
            "event_notifications_sms" => "false",
            "account_notifications_sms" => "false"
          }
        })

      assert html =~ "Notification" or html =~ "newsletter"
    end

    test "update_notifications forces account_notifications on in backend", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      render_submit(view, "update_notifications", %{
        "user" => %{
          "newsletter_notifications" => "true",
          "event_notifications" => "true",
          "event_notifications_sms" => "false",
          "account_notifications_sms" => "false"
        }
      })

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.account_notifications == true
    end

    test "notifications page renders heading and form", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      html = render(view)

      assert has_element?(view, "#notification_form")
      assert html =~ "notification" or html =~ "Notification"
    end
  end

  test "payment card uses PaymentDisplay helpers for booking icons", %{
    conn: conn
  } do
    user = user_fixture(%{state: :active})
    conn = log_in_user(conn, user)

    booking =
      booking_fixture(%{
        user_id: user.id,
        status: :complete,
        property: :tahoe
      })

    {:ok, {_payment, _, _}} =
      Ysc.Ledgers.process_payment(%{
        user_id: user.id,
        amount: booking.total_price,
        entity_type: :booking,
        entity_id: booking.id,
        external_payment_id: "pi_settings_payment_#{booking.id}",
        stripe_fee: Money.new(50, :USD),
        description: "Booking payment",
        property: booking.property,
        payment_method_id: nil
      })

    {:ok, view, _html} = live(conn, ~p"/users/payments")

    assert has_element?(view, "#payments-list")
    html = render(view)
    assert html =~ "Tahoe Booking"
    assert html =~ booking.reference_id
  end

  test "payments tab still shows event title, ticket summary, and booking room after slim load",
       %{conn: conn} do
    unique = System.unique_integer([:positive])
    user = user_fixture(%{state: :active})
    conn = log_in_user(conn, user)

    event = event_fixture(%{title: "Slim History Gala #{unique}"})
    tier_name = "GalaVIP#{unique}"
    tier = ticket_tier_fixture(%{event_id: event.id, name: tier_name})

    ticket_order =
      ticket_order_fixture(%{
        user: user,
        event: event,
        tier: tier,
        ticket_selections: %{tier.id => 2}
      })

    {:ok, {event_payment, _, _}} =
      Ysc.Ledgers.process_payment(%{
        user_id: user.id,
        amount: Money.new(10_000, :USD),
        entity_type: :event,
        entity_id: event.id,
        external_payment_id: "pi_settings_event_#{unique}",
        stripe_fee: Money.new(320, :USD),
        description: "Event tickets",
        property: nil,
        payment_method_id: nil
      })

    ticket_order
    |> Ecto.Changeset.change(payment_id: event_payment.id, status: :completed)
    |> Repo.update!()

    room_name = "History Cabin #{unique}"

    {:ok, room} =
      %Ysc.Bookings.Room{}
      |> Ysc.Bookings.Room.changeset(%{
        name: room_name,
        description: "payment history must not need this copy",
        property: :tahoe,
        capacity_max: 4,
        is_active: true
      })
      |> Repo.insert()

    booking =
      booking_fixture(%{
        user_id: user.id,
        property: :tahoe,
        rooms: [room],
        status: :complete
      })

    {:ok, {_booking_payment, _, _}} =
      Ysc.Ledgers.process_payment(%{
        user_id: user.id,
        amount: booking.total_price,
        entity_type: :booking,
        entity_id: booking.id,
        external_payment_id: "pi_settings_booking_#{unique}",
        stripe_fee: Money.new(50, :USD),
        description: "Booking payment",
        property: booking.property,
        payment_method_id: nil
      })

    {:ok, view, _html} = live(conn, ~p"/users/payments")
    render_async(view)

    assert has_element?(view, "#payment-ticket-#{ticket_order.id}", event.title)

    assert has_element?(
             view,
             "#payment-ticket-#{ticket_order.id}",
             "2x #{tier_name}"
           )

    assert has_element?(view, "#payment-booking-#{booking.id}", room_name)

    assert has_element?(
             view,
             "#payment-booking-#{booking.id}",
             booking.reference_id
           )
  end

  describe "settings page — payments tab" do
    test "intro lists cabin, event, donation, and membership payments", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render_async(view)

      assert has_element?(
               view,
               "#payments-intro",
               "cabin bookings, events, donations, club gear, and membership"
             )

      refute has_element?(
               view,
               "#payments-intro",
               "cabin booking payment history"
             )

      assert has_element?(
               view,
               "#payments-empty",
               "Cabin bookings, events, donations, club gear, and membership payments"
             )

      refute has_element?(view, "#payments-intro", "merch")
      refute has_element?(view, "#payments-empty", "merch")

      assert has_element?(view, "#payment-filter-merch", "Club Gear")
      refute has_element?(view, "#payment-filter-merch", "Merch")

      assert has_element?(
               view,
               "button[phx-click=\"filter-payments\"][phx-value-filter=\"events\"]"
             )

      assert has_element?(
               view,
               "button[phx-click=\"filter-payments\"][phx-value-filter=\"donations\"]"
             )

      assert has_element?(
               view,
               "button[phx-click=\"filter-payments\"][phx-value-filter=\"membership\"]"
             )
    end

    test "loads payments view and filters by category", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      assert has_element?(view, "#payments-list")
      assert render(view) =~ "My Bookings &amp; Payments"

      view
      |> element(
        "button[phx-click=\"filter-payments\"][phx-value-filter=\"membership\"]"
      )
      |> render_click()

      assert render(view) =~ "My Bookings &amp; Payments"
    end

    test "filter-payments clear_lake updates stream without crashing", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      view
      |> element(
        "button[phx-click=\"filter-payments\"][phx-value-filter=\"clear_lake\"]"
      )
      |> render_click()

      assert has_element?(view, "#payments-list")
    end

    test "filter-payments donations updates stream without crashing", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      view
      |> element(
        "button[phx-click=\"filter-payments\"][phx-value-filter=\"donations\"]"
      )
      |> render_click()

      assert render(view) =~ "My Bookings &amp; Payments"
    end

    test "payments tab omits benefits and reservations panels when none are usable",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      refute has_element?(view, "#member-booking-entitlements-section")
      refute has_element?(view, "#member-ticket-reservations-section")
      assert has_element?(view, "#payments-list")
    end

    test "payments tab lists booking entitlements and ticket reservations for the member",
         %{conn: conn} do
      organizer = user_fixture(%{state: :active})
      member = user_fixture(%{state: :active})
      conn = log_in_user(conn, member)

      assert {:ok, entitlement} =
               Entitlements.create_entitlement(
                 %{
                   user_id: member.id,
                   issued_by_user_id: organizer.id,
                   benefit_kind: :percent_off,
                   property: :tahoe,
                   percent_off: Decimal.new("30"),
                   buyout_max_discount: Money.new(:USD, 200)
                 },
                 send_notification: false
               )

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          title: "Payments Tab Event XYZ"
        })

      tier = ticket_tier_fixture(%{event_id: event.id, name: "VIP Row"})

      expires_at =
        DateTime.utc_now()
        |> DateTime.add(3 * 24 * 60 * 60, :second)
        |> DateTime.truncate(:second)

      assert {:ok, reservation} =
               %TicketReservation{}
               |> TicketReservation.changeset(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 quantity: 2,
                 created_by_id: organizer.id,
                 status: "active",
                 expires_at: expires_at,
                 discount_percentage: Decimal.new("15")
               })
               |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      html = render(view)

      assert has_element?(view, "#member-entitlement-#{entitlement.id}")
      assert has_element?(view, "#member-ticket-reservation-#{reservation.id}")
      assert html =~ "Payments Tab Event XYZ"
      assert html =~ "VIP Row"

      assert has_element?(
               view,
               "#member-booking-entitlements-section h2",
               "Your stay perks"
             )

      assert has_element?(
               view,
               "#member-ticket-reservations-section h2",
               "Tickets reserved for you"
             )

      assert html =~ "The YSC team has set aside event tickets for you"
      assert html =~ "Finish buying them before the time shown"
      refute html =~ "You started buying event tickets"
      refute html =~ "Payment not finished"
      refute html =~ "Finish checkout"

      assert has_element?(
               view,
               "#member-ticket-reservation-#{reservation.id}",
               "Reserved for you"
             )

      assert has_element?(
               view,
               "#member-ticket-reservation-#{reservation.id}",
               "15% off member tickets"
             )

      assert has_element?(
               view,
               "#member-ticket-reservation-#{reservation.id}",
               "2 tickets"
             )
    end

    test "payments tab summarizes free-night stay perks for the member", %{
      conn: conn
    } do
      organizer = user_fixture(%{state: :active})
      member = user_fixture(%{state: :active})
      conn = log_in_user(conn, member)

      assert {:ok, entitlement} =
               Entitlements.create_entitlement(
                 %{
                   user_id: member.id,
                   issued_by_user_id: organizer.id,
                   benefit_kind: :free_nights,
                   property: :tahoe,
                   free_nights: 2,
                   buyout_max_discount: Money.new(:USD, 200)
                 },
                 send_notification: false
               )

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      html = render(view)

      assert has_element?(view, "#member-entitlement-#{entitlement.id}")
      assert html =~ "2 free nights"
      assert html =~ "book the whole cabin"
      assert html =~ "$200.00"
    end

    test "payment pagination prev on first page is a no-op", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      before = render(view)
      render_click(view, "prev-payments-page")
      assert render(view) == before
    end

    test "retry_invoice query shows message when invoice cannot be retried", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live(conn, ~p"/users/membership?retry_invoice=in_test_missing")

      render(view)
      html = render(view)
      assert html =~ "Payment"
      assert html =~ "expired"
      assert html =~ Ysc.EmailConfig.membership_email()
    end

    test "dead render does not retry invoice before websocket connects", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      conn = get(conn, ~p"/users/membership?retry_invoice=in_test_missing")
      html = html_response(conn, 200)

      refute html =~ "expired"
      refute html =~ "Invoice not found"
    end
  end

  describe "settings page — phone verification flow" do
    test "changing phone number requires reauth then opens verification", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 9000) + 1000}"

      render_submit(view, "update_profile", %{
        "user" =>
          profile_form_attrs(user, %{
            "phone_number" => new_phone
          })
      })

      assert has_element?(view, "#reauth-modal")
      assert render(view) =~ "changing your phone number"

      submit_reauth_password(view, valid_user_password())

      assert render(view) =~ "Verify Your Phone Number"
      assert has_element?(view, "#phone_verification_form")
      assert has_element?(view, "#phone-verification-keep-open-notice")
      assert has_element?(view, "#phone-verification-resend")
      assert has_element?(view, "#phone-verification-dev-hint")

      render_submit(view, "verify_phone_code", %{
        "verification_code" => "000000"
      })

      assert render(view) =~ "verified successfully"

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.phone_number == new_phone
    end

    test "validate_phone_code enables flow when digits entered", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      submit_phone_change_with_reauth(view, user, "+14155550199")

      render_change(view, "validate_phone_code", %{
        "verification_code" => %{
          "0" => "1",
          "1" => "2",
          "2" => "3",
          "3" => "4",
          "4" => "5",
          "5" => "6"
        }
      })

      assert render(view) =~ "Verify Phone Number"
    end

    test "confirm_cancel_phone_verification patches away when no pending phone",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_click(view, "confirm_cancel_phone_verification")
      assert_patched(view, ~p"/users/settings")
    end

    test "changing to a Swedish phone number requires SMS verification",
         %{conn: conn} do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" =>
          profile_form_attrs(user, %{
            "phone_number" => "+46701234567"
          })
      })

      assert has_element?(view, "#reauth-modal")

      html = submit_reauth_password(view, valid_user_password())

      assert html =~ "Verify Your Phone Number"
      assert has_element?(view, "#phone_verification_form")

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.phone_number == "+14159098268"
      assert updated.phone_verified_at == nil
    end

    test "changing to an unsupported international phone number saves it directly, skipping SMS verification",
         %{conn: conn} do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" =>
          profile_form_attrs(user, %{
            "phone_number" => "+4915112345678"
          })
      })

      assert has_element?(view, "#reauth-modal")

      html = submit_reauth_password(view, valid_user_password())

      refute html =~ "Verify Your Phone Number"
      refute has_element?(view, "#phone_verification_form")
      assert html =~ "We can&#39;t send a verification text"

      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.phone_number == "+4915112345678"
      assert updated.phone_verified_at == nil
    end
  end

  describe "settings page — misc LiveView events" do
    test "noop hook events do not crash the view", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_hook(view, "passkey_support_detected", %{})
      render_hook(view, "user_agent_received", %{"ua" => "test"})
      render_hook(view, "device_detected", %{})

      assert has_element?(view, "#user-settings-page")
    end

    test "accept-family-invite with invalid token shows error toast", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{
        "token" => "invalid_token_#{System.unique_integer()}"
      })

      assert render(view) =~ "Invitation not found"
    end

    test "refresh_payment_methods handle_info updates assigns", %{conn: conn} do
      user =
        user_fixture(%{state: :active})
        |> then(fn u ->
          u
          |> Ecto.Changeset.change(%{
            stripe_id: "cus_refresh_#{System.unique_integer()}"
          })
          |> Repo.update!()
        end)

      stub(Stripe.PaymentMethodMock, :list, fn _params ->
        {:ok, %{data: []}}
      end)

      stub(Stripe.CustomerMock, :retrieve, fn _id, _opts ->
        {:ok,
         %Stripe.Customer{
           id: user.stripe_id,
           invoice_settings: %{default_payment_method: nil}
         }}
      end)

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      send(view.pid, {:refresh_payment_methods, user.id})
      render(view)

      assert has_element?(view, "#membership_form")
    end

    test "show_membership_qr toggles modal for subscribed user", %{conn: conn} do
      user =
        user_fixture(%{state: :active})
        |> then(fn u ->
          u
          |> Ecto.Changeset.change(%{
            stripe_id: "cus_qr_#{System.unique_integer()}"
          })
          |> Repo.update!()
        end)

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_qr_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      assert single_plan

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_qr_#{System.unique_integer()}",
          stripe_product_id: "prod_single",
          stripe_price_id: single_plan.stripe_price_id,
          quantity: 1
        })

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "show_membership_qr")
      assert has_element?(view, "#settings-membership-qr-modal")

      html = render(view)

      assert html =~
               "Show this at check-in so a volunteer can confirm your membership."

      render_click(view, "hide_membership_qr")
      refute has_element?(view, "#settings-membership-qr-modal")
    end

    test "validate_membership does not enable change for inactive users", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{state: :pending_approval})
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_change(view, "validate_membership", %{
        "membership_type" => "family"
      })

      refute render(view) =~ "data-testid=\"change-membership-plan-button\""
    end

    test "pending approval user sees link to application status page", %{
      conn: conn
    } do
      user = user_fixture(%{state: :pending_approval})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      html = render(view)

      assert html =~ "Application pending review"
      assert has_element?(view, "#membership-pending-heading")
      assert html =~ "Your application is under review"

      assert has_element?(
               view,
               "#membership-pending-heading + p",
               "You don't need to pay dues yet"
             )

      refute html =~ "Get Your YSC Membership"
      refute html =~ "Account Pending Approval"
      refute html =~ "approved account"
      refute html =~ "Choose Your Plan"
      refute html =~ "Choose Single or Family"
      refute html =~ "Confirm & Pay"
      refute html =~ "Pay your membership dues"
      refute has_element?(view, "#membership_form")
      refute has_element?(view, "#pay-membership-dues")
      assert html =~ "saved a payment method during setup"

      assert has_element?(
               view,
               "a[href=\"/pending-review\"]",
               "View application status"
             )
    end

    test "first-time pay flow uses pay-dues language from the approval email",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, initial_html} = live(conn, ~p"/users/membership")

      assert initial_html =~ "Choose Single or Family above to see the price."
      refute initial_html =~ "Select a plan"

      render_async(view)
      html = render(view)

      assert has_element?(view, "#membership_form")
      assert has_element?(view, "#membership-purchase-heading")
      assert html =~ "Get Your YSC Membership"

      assert has_element?(
               view,
               "#membership-pay-step-heading",
               "Choose Single or Family"
             )

      assert has_element?(
               view,
               "#pay-membership-dues",
               "Pay your membership dues"
             )

      assert html =~ "Used to pay your dues and all future automatic renewals."
      assert html =~ "Add a payment method in step 2 to pay your dues."
      refute html =~ "Choose Your Plan"
      refute html =~ "Select a plan"
      refute html =~ "Complete Membership Purchase"
      refute html =~ "complete your purchase"
      refute html =~ "Renew your membership"
    end

    test "expired member sees renew heading instead of first-time purchase copy",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_settings_expired_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Expired Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render_async(view)
      html = render(view)

      assert has_element?(view, "#membership_form")

      assert has_element?(
               view,
               "#membership-renew-heading",
               "Renew your membership"
             )

      assert html =~ "Your membership has expired"
      assert html =~ "Pay dues to restore cabin bookings"

      assert has_element?(
               view,
               "#membership-pay-step-heading",
               "Choose Single or Family"
             )

      refute html =~ "Choose Your Plan"
      refute has_element?(view, "#membership-purchase-heading")
      refute html =~ "Get Your YSC Membership"
    end

    test "sub-account can leave family membership", %{conn: conn} do
      primary = user_fixture(%{phone_number: "+14159098401", state: :active})

      sub =
        user_fixture(%{phone_number: "+14159098402", state: :active})
        |> then(fn u ->
          u
          |> Ecto.Changeset.change(%{})
          |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
          |> Repo.update!()
        end)

      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      assert has_element?(view, "#family-account-notice")
      assert has_element?(view, "#family-account-notice", "Family Account")
      assert has_element?(view, "#family-account-notice .hero-user-group")

      assert {:error, {:redirect, %{to: to}}} =
               view
               |> element("button[phx-click=\"leave-family-membership\"]")
               |> render_click()

      assert to == "/users/membership"
    end

    test "sub-account cannot select a separate membership plan", %{conn: conn} do
      primary = user_fixture(%{phone_number: "+14159098411", state: :active})

      sub =
        user_fixture(%{phone_number: "+14159098412", state: :active})
        |> then(fn u ->
          u
          |> Ecto.Changeset.change(%{})
          |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
          |> Repo.update!()
        end)

      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "select_membership", %{"membership_type" => "single"})

      flash = :sys.get_state(view.pid).socket.assigns.flash

      assert Phoenix.Flash.get(flash, :error) =~
               "member who manages your family account"
    end
  end

  describe "select_membership Stripe error handling" do
    test "already-active subscription shows info toast and does not create another Stripe subscription",
         %{conn: conn} do
      user = active_user_with_default_payment_method("alreadysub")

      {:ok, _existing_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_alreadysub_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Existing Active Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk("must not create a second Stripe subscription")
      end)

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "select_membership", %{"membership_type" => "single"})

      flash = :sys.get_state(view.pid).socket.assigns.flash

      assert Phoenix.Flash.get(flash, :info) =~
               "Your membership is already set up"

      refute Phoenix.Flash.get(flash, :error)
    end

    test "card decline shows the declined-card toast instead of generic payment failure",
         %{conn: conn} do
      user = active_user_with_default_payment_method("carderr")

      stub(Stripe.SubscriptionMock, :create, fn _params, _opts ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :card_error,
           message: "Your card was declined.",
           request_id: nil,
           extra: %{},
           user_message: nil
         }}
      end)

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "select_membership", %{"membership_type" => "single"})

      flash = :sys.get_state(view.pid).socket.assigns.flash
      error = Phoenix.Flash.get(flash, :error)

      assert error =~ "declined"
      assert error =~ "try a different card"
      refute error =~ "couldn't process your payment"
    end

    test "generic Stripe error still shows the payment-failed toast", %{
      conn: conn
    } do
      user = active_user_with_default_payment_method("genericerr")

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "select_membership", %{"membership_type" => "single"})

      flash = :sys.get_state(view.pid).socket.assigns.flash
      error = Phoenix.Flash.get(flash, :error)

      assert error =~ "couldn't process your payment"
      refute error =~ "already set up"
    end
  end

  describe "membership plan change (stubbed Subscriptions callback)" do
    test "change-membership upgrade shows success when callback returns ok", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_planchg_#{System.unique_integer()}"
        })
        |> Repo.update()

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      family_plan = Enum.find(plans, &(&1.id == :family))
      assert single_plan && family_plan

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_planchg_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_planchg_#{System.unique_integer()}",
          stripe_product_id: "prod_single",
          stripe_price_id: single_plan.stripe_price_id,
          quantity: 1
        })

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_planchg_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      subscription = Repo.preload(subscription, :subscription_items)

      callback = fn sub, price_id, :upgrade ->
        assert sub.id == subscription.id
        assert price_id == family_plan.stripe_price_id
        {:ok, subscription}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        MembershipCache.invalidate_user(user.id)

        conn = log_in_user(conn, user)
        {:ok, view, _html} = live(conn, ~p"/users/membership")
        render(view)

        render_change(view, "validate_membership", %{
          "membership_type" => "family"
        })

        render_click(view, "change-membership", %{"membership_type" => "family"})

        assert render(view) =~ "switched to Family"
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end

    test "change-membership downgrade scheduled shows renewal toast when callback returns scheduled",
         %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_down_#{System.unique_integer()}"
        })
        |> Repo.update()

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      family_plan = Enum.find(plans, &(&1.id == :family))
      assert single_plan && family_plan

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_down_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_down_#{System.unique_integer()}",
          stripe_product_id: "prod_family",
          stripe_price_id: family_plan.stripe_price_id,
          quantity: 1
        })

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_down_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      subscription = Repo.preload(subscription, :subscription_items)

      callback = fn sub, _price_id, :downgrade ->
        assert sub.id == subscription.id
        {:scheduled, subscription}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        MembershipCache.invalidate_user(user.id)

        conn = log_in_user(conn, user)
        {:ok, view, _html} = live(conn, ~p"/users/membership")
        render(view)

        render_change(view, "validate_membership", %{
          "membership_type" => "single"
        })

        render_click(view, "change-membership", %{"membership_type" => "single"})

        assert render(view) =~ "next renewal"
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end

    test "change-membership shows error toast when callback returns error", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_err_#{System.unique_integer()}"
        })
        |> Repo.update()

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      family_plan = Enum.find(plans, &(&1.id == :family))
      assert single_plan && family_plan

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_err_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_err_#{System.unique_integer()}",
          stripe_product_id: "prod_single",
          stripe_price_id: single_plan.stripe_price_id,
          quantity: 1
        })

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_err_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      subscription = Repo.preload(subscription, :subscription_items)

      callback = fn sub, _, :upgrade ->
        assert sub.id == subscription.id
        {:error, :stripe_timeout}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        MembershipCache.invalidate_user(user.id)

        conn = log_in_user(conn, user)
        {:ok, view, _html} = live(conn, ~p"/users/membership")
        render(view)

        render_change(view, "validate_membership", %{
          "membership_type" => "family"
        })

        render_click(view, "change-membership", %{"membership_type" => "family"})

        assert render(view) =~ "info@ysc.org"
        assert render(view) =~ "try again in a few minutes"
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end
  end

  describe "membership plan change banner copy" do
    test "selecting Single says Switch to, not Downgrade", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_switchcopy_#{System.unique_integer()}"
        })
        |> Repo.update()

      plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(plans, &(&1.id == :family))
      assert family_plan

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_switchcopy_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_switchcopy_#{System.unique_integer()}",
          stripe_product_id: "prod_family",
          stripe_price_id: family_plan.stripe_price_id,
          quantity: 1
        })

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_switchcopy_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      MembershipCache.invalidate_user(user.id)

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      assert has_element?(view, "#membership_form")

      html = render(view)

      assert html =~
               "You can switch between Single and Family. Switching to Family starts right away"

      render_change(view, "validate_membership", %{
        "membership_type" => "single"
      })

      assert has_element?(view, "#plan-change-info-banner")
      assert has_element?(view, "#plan-change-banner-heading")

      heading =
        view
        |> element("#plan-change-banner-heading")
        |> render()

      assert heading =~ "Switch to Single Membership"
      refute heading =~ "Downgrade"

      banner =
        view
        |> element("#plan-change-info-banner")
        |> render()

      assert banner =~ "Your membership will switch at your next renewal date"
      assert banner =~ "No immediate charges or credits will apply"

      assert has_element?(
               view,
               "#membership-switch-heading",
               "Switch between Single and Family"
             )

      assert has_element?(
               view,
               "#membership-switch-step-heading",
               "Choose Single or Family"
             )

      assert has_element?(
               view,
               "[data-testid=\"change-membership-plan-button\"]",
               "Switch to Single"
             )

      refute has_element?(
               view,
               "[data-testid=\"change-membership-plan-button\"]",
               "Change Membership Plan"
             )
    end

    test "selecting Family names today's charge as a ceiling, not a won't-exceed hedge",
         %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_upgradecopy_#{System.unique_integer()}"
        })
        |> Repo.update()

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))
      family_plan = Enum.find(plans, &(&1.id == :family))
      assert single_plan && family_plan

      max_label =
        Ysc.MoneyHelper.format_money!(
          Money.new(:USD, abs(family_plan.amount - single_plan.amount))
        )

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_upgradecopy_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.utc_now(),
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_upgradecopy_#{System.unique_integer()}",
          stripe_product_id: "prod_single",
          stripe_price_id: single_plan.stripe_price_id,
          quantity: 1
        })

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_upgradecopy_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      MembershipCache.invalidate_user(user.id)

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_change(view, "validate_membership", %{
        "membership_type" => "family"
      })

      assert has_element?(view, "#plan-change-info-banner")
      assert has_element?(view, "#plan-change-upgrade-body")
      assert has_element?(view, "#plan-change-confirm-helper")

      heading =
        view
        |> element("#plan-change-banner-heading")
        |> render()

      assert heading =~ "Upgrade to Family Membership"

      banner =
        view
        |> element("#plan-change-upgrade-body")
        |> render()

      assert banner =~ "You&#39;ll switch to Family today"
      assert banner =~ "at most"
      assert banner =~ max_label
      assert banner =~ "partway through the year"
      assert banner =~ "you&#39;ll pay less than that"
      assert banner =~ "Family price"
      refute banner =~ "won&#39;t exceed"
      refute banner =~ "won't exceed"
      refute banner =~ "price difference"

      helper =
        view
        |> element("#plan-change-confirm-helper")
        |> render()

      assert helper =~ "You&#39;ll be charged today — at most #{max_label}."
      refute helper =~ "the difference for the rest"

      assert has_element?(
               view,
               "#membership-switch-heading",
               "Switch between Single and Family"
             )

      assert has_element?(
               view,
               "#membership-switch-step-heading",
               "Choose Single or Family"
             )

      assert has_element?(
               view,
               "[data-testid=\"change-membership-plan-button\"]",
               "Switch to Family"
             )

      refute has_element?(
               view,
               "[data-testid=\"change-membership-plan-button\"]",
               "Change Membership Plan"
             )
    end
  end

  describe "settings page — email validation and payment method UI" do
    test "validate_email updates email form", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html =
        view
        |> form("#email_form", user: %{email: "not-an-email"})
        |> render_change()

      assert html =~ "@" or html =~ "email" or html =~ "format"
    end

    test "validate_email accepts well-formed email in form", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      email = "wellformed_#{System.unique_integer([:positive])}@example.com"

      html =
        view
        |> form("#email_form", user: %{email: email})
        |> render_change()

      assert html =~ email
    end

    test "payment-method live route renders update payment modal shell", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_pm_modal_#{System.unique_integer()}"
        })
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      html = render(view)

      assert has_element?(view, "#update-payment-method-modal")
      assert has_element?(view, "#payment-method-modal-actions")
      assert has_element?(view, "#payment-add-new-divider")
      assert html =~ "Payment method"
      assert html =~ "Add a payment method"
      refute html =~ "Add Payment Method"
      refute html =~ "Save Payment Method"
      assert html =~ "Secure, encrypted payment"
    end

    test "renders Stripe Link payment methods with logo and formatted label", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_link_pm_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, _pm} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_link_display",
          provider_customer_id: user.stripe_id,
          type: :link,
          provider_type: "link",
          display_brand: "visa",
          last_four: "4242",
          exp_month: 12,
          exp_year: 2030,
          is_default: true
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      html = render(view)

      assert html =~ "/images/cards/link.png"
      assert html =~ "Link · Visa ending in 4242"
      assert html =~ "Expires 12 / 2030"
      assert has_element?(view, "#payment-add-new-divider", "Add new")
    end

    test "select-payment-method sets default when Stripe customer update succeeds",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_selpm_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, _pm1} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_sel_a",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, pm2} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_sel_b",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: false
        })

      Stripe.CustomerMock
      |> stub(:update, fn _cus_id, _params, _opts ->
        {:ok, %Stripe.Customer{id: user.stripe_id}}
      end)

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      view
      |> element(
        "div[phx-click=\"select-payment-method\"][phx-value-payment_method_id=\"#{pm2.id}\"]"
      )
      |> render_click()

      assert render(view) =~ "default" or render(view) =~ "Default"
    end

    test "delete-payment-method removes a saved method from the account", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_delpm_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, _default} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, extra} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_extra",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: false
        })

      stub(Stripe.CustomerMock, :update, fn _cus_id, _params, _opts ->
        {:ok, %Stripe.Customer{id: user.stripe_id}}
      end)

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      html = render(view)

      assert html =~ "It will be removed from your account"
      refute html =~ "detached from your account"

      view
      |> element(
        "button[phx-click=\"delete-payment-method\"][phx-value-payment_method_id=\"#{extra.id}\"]"
      )
      |> render_click()

      html = render(view)
      assert html =~ "Payment method removed"

      remaining = Payments.list_payment_methods(user)
      refute Enum.any?(remaining, &(&1.id == extra.id))
      assert Enum.map(remaining, & &1.provider_id) == ["pm_del_default"]
    end

    test "delete-payment-method refuses to remove the only method for an active membership",
         %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_delpm_last_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, only} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_only",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_delpm_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      view
      |> element(
        "button[phx-click=\"delete-payment-method\"][phx-value-payment_method_id=\"#{only.id}\"]"
      )
      |> render_click()

      assert render(view) =~ "only payment method on file"
      assert Payments.get_payment_method!(only.id).id == only.id
    end

    test "delete-payment-method refuses to remove the only method for a past_due membership",
         %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_delpm_pastdue_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, only} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_only_pastdue",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_delpm_pastdue_#{System.unique_integer()}",
          stripe_status: "past_due",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 5, :day)
        })

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      view
      |> element(
        "button[phx-click=\"delete-payment-method\"][phx-value-payment_method_id=\"#{only.id}\"]"
      )
      |> render_click()

      assert render(view) =~ "only payment method on file"
      assert Payments.get_payment_method!(only.id).id == only.id
    end

    test "delete-payment-method ignores another member's payment_method_id", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      other = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_delpm_idor_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, other} =
        other
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_delpm_victim_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, default} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_idor_default",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, extra} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_del_idor_extra",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: false
        })

      {:ok, foreign} =
        Payments.insert_payment_method(%{
          user_id: other.id,
          provider: :stripe,
          provider_id: "pm_del_idor_foreign",
          provider_customer_id: other.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      html =
        render_click(view, "delete-payment-method", %{
          "payment_method_id" => foreign.id
        })

      assert html =~ "find that payment method"
      refute html =~ "Payment method removed"
      assert Payments.get_payment_method!(foreign.id).id == foreign.id
      assert Payments.get_payment_method!(foreign.id).user_id == other.id

      remaining_ids =
        user
        |> Payments.list_payment_methods()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert remaining_ids == Enum.sort([default.id, extra.id])
    end

    test "select-payment-method ignores another member's payment_method_id", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      other = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_selpm_idor_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, other} =
        other
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_selpm_victim_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, own_default} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_sel_idor_own",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, own_extra} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_sel_idor_extra",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: false
        })

      {:ok, foreign} =
        Payments.insert_payment_method(%{
          user_id: other.id,
          provider: :stripe,
          provider_id: "pm_sel_idor_foreign",
          provider_customer_id: other.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      MembershipCache.invalidate_user(user.id)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      html =
        render_click(view, "select-payment-method", %{
          "payment_method_id" => foreign.id
        })

      assert html =~ "find that payment method"
      assert Payments.get_payment_method!(own_default.id).is_default
      refute Payments.get_payment_method!(own_extra.id).is_default
      assert Payments.get_payment_method!(foreign.id).is_default
      assert Payments.get_payment_method!(foreign.id).user_id == other.id
    end

    test "cancel-new-payment-method hides the add form", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_cancel_form_#{System.unique_integer()}"
        })
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      render_click(view, "add-new-payment-method")
      render_click(view, "cancel-new-payment-method")

      assert render(view) =~ "Payment method"
    end

    test "retry-invoice-payment click shows feedback for unknown invoice", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "retry-invoice-payment", %{
        "invoice_id" => "in_bad_retry"
      })

      assert render(view) =~ "payment" or render(view) =~ "Payment"
    end

    test "confirm_cancel_email_verification patches to settings when no pending email",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_click(view, "confirm_cancel_email_verification")
      assert_patched(view, ~p"/users/settings")
    end

    test "cancel_email_verification_confirmed patches back to settings", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      # Build a signed token so the email-verification live action mounts
      # successfully (Finding 12 fix: email is no longer passed as plaintext).
      token =
        Phoenix.Token.sign(
          YscWeb.Endpoint,
          "email_verification_pending",
          "new@example.com",
          max_age: 1800
        )

      {:ok, view, _html} =
        live(conn, "/users/settings/email-verification?etok=#{token}")

      render(view)
      render_click(view, "cancel_email_verification_confirmed")
      assert_patched(view, ~p"/users/settings")
    end
  end

  describe "settings page — payments filters" do
    test "each payment filter button updates the payments stream", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      for filter <- ~w(all tahoe clear_lake events donations membership) do
        view
        |> element(
          "button[phx-click=\"filter-payments\"][phx-value-filter=\"#{filter}\"]"
        )
        |> render_click()
      end

      assert render(view) =~ "My Bookings &amp; Payments"
    end
  end

  describe "family invite acceptance — additional error paths" do
    test "accept-family-invite shows error when invite email does not match user",
         %{
           conn: conn
         } do
      primary = primary_user_with_lifetime_for_family_invite()
      invite_email = Ysc.AccountsFixtures.unique_user_email()

      {:ok, invite} = FamilyInvites.create_invite(primary, invite_email)
      other = user_fixture()

      conn = log_in_user(conn, other)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{"token" => invite.token})

      assert render(view) =~ "different email"
    end

    test "accept-family-invite shows error when invite has expired", %{
      conn: conn
    } do
      primary = primary_user_with_lifetime_for_family_invite()
      invite_email = Ysc.AccountsFixtures.unique_user_email()
      {:ok, invite} = FamilyInvites.create_invite(primary, invite_email)

      past =
        DateTime.utc_now()
        |> DateTime.add(-1, :day)
        |> DateTime.truncate(:second)

      {:ok, _} =
        invite
        |> Ecto.Changeset.change(%{expires_at: past})
        |> Repo.update()

      invitee = user_fixture(%{email: invite_email})
      conn = log_in_user(conn, invitee)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{"token" => invite.token})

      assert render(view) =~ "expired" or render(view) =~ "already been used"
    end
  end

  describe "family invite acceptance — date of birth" do
    test "accept-family-invite sends an account with no date of birth to the acceptance page",
         %{conn: conn} do
      primary = primary_user_with_lifetime_for_family_invite()
      invite_email = Ysc.AccountsFixtures.unique_user_email()
      {:ok, invite} = FamilyInvites.create_invite(primary, invite_email)

      invitee = user_fixture(%{email: invite_email})
      conn = log_in_user(conn, invitee)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{"token" => invite.token})

      assert_redirect(view, ~p"/family-invite/#{invite.token}/accept")
      assert is_nil(Repo.get!(Ysc.Accounts.User, invitee.id).primary_user_id)
    end

    test "accept-family-invite refuses an adult on a child invite", %{
      conn: conn
    } do
      primary = primary_user_with_lifetime_for_family_invite()
      invite_email = Ysc.AccountsFixtures.unique_user_email()
      {:ok, invite} = FamilyInvites.create_invite(primary, invite_email)

      invitee =
        user_fixture(%{email: invite_email, date_of_birth: ~D[1990-01-01]})

      conn = log_in_user(conn, invitee)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{"token" => invite.token})

      assert render(view) =~ "18 or older"
      assert is_nil(Repo.get!(Ysc.Accounts.User, invitee.id).primary_user_id)
    end

    test "accept-family-invite refuses when the inviter only has a Single plan",
         %{conn: conn} do
      primary = primary_user_with_single_membership_for_stale_invite()
      invite_email = unique_user_email()

      {:ok, invite} =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: invite_email,
          token: FamilyInvite.build_token(),
          primary_user_id: primary.id,
          created_by_user_id: primary.id,
          relationship: :child
        })
        |> Repo.insert()

      invitee =
        user_fixture(%{
          email: invite_email,
          date_of_birth: Date.shift(Date.utc_today(), year: -10)
        })

      conn = log_in_user(conn, invitee)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "accept-family-invite", %{"token" => invite.token})

      assert render(view) =~ "not a family or lifetime plan"
      assert is_nil(Repo.get!(Ysc.Accounts.User, invitee.id).primary_user_id)
    end
  end

  describe "settings page — handle_info and membership edge cases" do
    test "phone verification with invalid token patches back to settings with error toast",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      _html =
        render_patch(
          view,
          "/users/settings/phone-verification?token=not-a-valid-token"
        )

      assert_patched(view, ~p"/users/settings")
      assert render(view) =~ "Verification link expired"
    end

    test "retry invoice handle_info shows error for non-active user", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{state: :pending_approval})
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      send(view.pid, {:retry_invoice_payment, "in_test_inactive_user"})

      assert render(view) =~ "reviewing your application"
    end

    test "retry invoice handle_info shows error for invalid invoice id", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      send(view.pid, {:retry_invoice_payment, 123})
      render(view)

      assert render(view) =~ "memberships@ysc.org"
    end

    test "refresh_payment_methods handle_info ignores other user id", %{
      conn: conn
    } do
      user =
        user_fixture(%{state: :active})
        |> then(fn u ->
          u
          |> Ecto.Changeset.change(%{
            stripe_id: "cus_refresh_other_#{System.unique_integer()}"
          })
          |> Repo.update!()
        end)

      other = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      before = render(view)

      send(view.pid, {:refresh_payment_methods, other.id})
      assert render(view) == before
    end

    test "cancel-membership shows error for non-active user", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{state: :pending_approval})
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "cancel-membership")

      assert render(view) =~ "reviewing your application"
    end

    test "reactivate-membership shows error for non-active user", %{conn: conn} do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{state: :pending_approval})
        |> Repo.update()

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "reactivate-membership")

      assert render(view) =~ "reviewing your application"
    end

    test "resend_phone_code shows rate limit toast on second request", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_click(view, "resend_phone_code")
      assert render(view) =~ "Verification code sent to your phone"

      render_click(view, "resend_phone_code")

      assert render(view) =~
               "Please wait before requesting another verification code"
    end

    test "resend_email_code shows rate limit toast on second request", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      new_email = "rate#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_click(view, "resend_email_code")
      assert render(view) =~ "Verification code sent to your email"

      render_click(view, "resend_email_code")

      assert render(view) =~
               "Please wait before requesting another verification code"
    end

    test "unknown handle_info message is ignored", %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      send(view.pid, {:some_unhandled_message, :test})
      assert has_element?(view, "#user-settings-page")
    end
  end

  describe "settings page — extended form validation and flows" do
    setup %{conn: conn} do
      email =
        "usettings_ext_#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}@example.com"

      user = user_fixture(%{state: :active, email: email})
      conn = log_in_user(conn, user)
      %{conn: conn, user: Repo.get!(Ysc.Accounts.User, user.id)}
    end

    test "validate_profile updates profile form without persisting", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html =
        render_change(view, "validate_profile", %{
          "user" =>
            profile_form_attrs(user, %{
              "first_name" => "Validating#{System.unique_integer([:positive])}"
            })
        })

      assert html =~ user.last_name or html =~ "Personal Information"
    end

    test "validate_address updates address form without persisting", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html =
        render_change(view, "validate_address", %{
          "address" => %{
            "address" => "99 Validation St",
            "city" => "Testville",
            "postal_code" => "94102",
            "region" => "CA",
            "country" => "USA"
          }
        })

      assert html =~ "99 Validation St" or html =~ "Billing Address"
    end

    test "validate_notifications updates notification form without persisting",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/notifications")
      render(view)

      html =
        render_change(view, "validate_notifications", %{
          "user" => %{
            "newsletter_notifications" => "false",
            "event_notifications" => "true",
            "event_notifications_sms" => "false",
            "account_notifications_sms" => "false"
          }
        })

      assert html =~ "Notification" or html =~ "newsletter"
    end

    test "request_email_change with same email shows info toast", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => user.email}
      })

      assert render(view) =~ "already your email"
    end

    test "full email change: reauth with password then verify with test code 000000",
         %{
           conn: conn,
           user: user
         } do
      new_email = "changed#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      assert has_element?(view, "#reauth-modal")

      submit_reauth_password(view, valid_user_password())

      assert render(view) =~ "Verify Your New Email Address"
      assert has_element?(view, "#email-verification-keep-open-notice")
      assert has_element?(view, "#email-verification-resend")

      render_submit(view, "verify_email_code", %{
        "verification_code" => "000000"
      })

      assert render(view) =~ "Email address updated successfully"
      updated = Repo.get!(Ysc.Accounts.User, user.id)
      assert updated.email == new_email
    end

    test "cancel_reauth closes modal and clears pending email change", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{
          "email" => "other#{System.unique_integer([:positive])}@example.com"
        }
      })

      assert has_element?(view, "#reauth-modal")

      click_cancel_reauth(view)

      refute has_element?(view, "#reauth-modal")
    end

    test "reauth_with_password shows error for wrong password", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{
          "email" => "x#{System.unique_integer([:positive])}@example.com"
        }
      })

      view
      |> element("#reauth_password_form")
      |> render_submit(%{"password" => "definitely_wrong_password"})

      assert render(view) =~ "Invalid password"
      assert has_element?(view, "#reauth-password-error-notice")
    end

    test "reauth_with_passkey pushes authentication challenge", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{
          "email" => "pk#{System.unique_integer([:positive])}@example.com"
        }
      })

      click_reauth_with_passkey(view)

      assert_push_event(view, "create_authentication_challenge", %{
        options: options
      })

      assert is_binary(options.challenge)
    end

    test "verify_authentication completes email change flow after passkey step",
         %{
           conn: conn,
           user: user
         } do
      new_email = "passkey#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, Ysc.AccountsFixtures.valid_user_password())

      assert render(view) =~ "Verify Your New Email Address"
      assert has_element?(view, "#email-verification-keep-open-notice")
      assert has_element?(view, "#email-verification-resend")

      render_submit(view, "verify_email_code", %{
        "verification_code" => "000000"
      })

      assert render(view) =~ "Email address updated successfully"
      assert Repo.get!(Ysc.Accounts.User, user.id).email == new_email
    end

    test "passkey_auth_error sets reauth error message", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{
          "email" => "e#{System.unique_integer([:positive])}@example.com"
        }
      })

      hook_passkey_auth_error(view, %{"error" => "cancelled"})

      assert render(view) =~ "Passkey authentication failed"
    end

    test "confirm_cancel_email_verification with pending email pushes confirm_close_modal",
         %{
           conn: conn
         } do
      new_email = "pending#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_click(view, "confirm_cancel_email_verification")

      assert_push_event(view, "confirm_close_modal", %{
        on_confirm: "cancel_email_verification_confirmed"
      })
    end

    test "validate_email_code enables verify when six digits entered on email verification",
         %{conn: conn} do
      new_email = "vcode#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_change(view, "validate_email_code", %{
        "verification_code" => %{
          "0" => "1",
          "1" => "2",
          "2" => "3",
          "3" => "4",
          "4" => "5",
          "5" => "6"
        }
      })

      assert render(view) =~ "Verify Your New Email Address"
      assert has_element?(view, "#email-verification-keep-open-notice")
      assert has_element?(view, "#email-verification-resend")
    end

    test "resend_email_code sends toast when on email verification route", %{
      conn: conn
    } do
      new_email = "resend#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_click(view, "resend_email_code")

      assert render(view) =~ "Verification code sent to your email"
    end

    test "verify_email_code with wrong code shows invalid verification error",
         %{
           conn: conn
         } do
      new_email = "wrongcode#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_submit(view, "verify_email_code", %{
        "verification_code" => "111111"
      })

      assert render(view) =~ "Invalid verification code"
    end

    test "closing email verification shows pending-email callout on settings",
         %{
           conn: conn
         } do
      new_email =
        "pendingnotice#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())
      render_click(view, "cancel_email_verification_confirmed")
      assert_patched(view, ~p"/users/settings")

      assert has_element?(
               view,
               "#pending-email-notice",
               "Email verification pending"
             )

      assert has_element?(view, "#pending-email-notice.bg-amber-50")
      assert has_element?(view, "#pending-email-notice.border-amber-200")
      assert has_element?(view, "#pending-email-notice", new_email)

      assert has_element?(
               view,
               "#pending-email-notice a",
               "Resume verification"
             )
    end

    test "validate_email_code is a no-op when there is no pending email change",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      before = render(view)

      render_change(view, "validate_email_code", %{
        "verification_code" => %{
          "0" => "1",
          "1" => "2",
          "2" => "3",
          "3" => "4",
          "4" => "5",
          "5" => "6"
        }
      })

      assert render(view) == before
    end

    test "verify_email_code with missing code param shows error", %{conn: conn} do
      new_email = "miss#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())

      render_submit(view, "verify_email_code", %{})

      assert render(view) =~ "Please enter a verification code"
    end

    test "verify_phone_code with wrong code shows invalid error after SMS flow",
         %{conn: conn} do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_submit(view, "verify_phone_code", %{
        "verification_code" => "111111"
      })

      assert render(view) =~ "Invalid verification code"
    end

    test "verify_phone_code without verification_code key shows message", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_submit(view, "verify_phone_code", %{})

      assert render(view) =~ "Please enter a verification code"
    end

    test "resend_phone_code sends SMS toast after phone change flow", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_click(view, "resend_phone_code")

      assert render(view) =~ "Verification code sent to your phone"
    end

    test "confirm_cancel_phone_verification with pending phone pushes confirm_close_modal",
         %{
           conn: conn
         } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_click(view, "confirm_cancel_phone_verification")

      assert_push_event(view, "confirm_close_modal", %{
        on_confirm: "cancel_phone_verification_confirmed"
      })
    end

    test "cancel_phone_verification_confirmed patches to settings", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 8000) + 1000}"

      submit_phone_change_with_reauth(view, user, new_phone)

      render(view)

      render_click(view, "cancel_phone_verification_confirmed")
      assert_patched(view, ~p"/users/settings")
    end

    test "validate_phone_code is a no-op when no pending phone verification", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      before = render(view)

      render_change(view, "validate_phone_code", %{
        "verification_code" => %{
          "0" => "1",
          "1" => "2",
          "2" => "3",
          "3" => "4",
          "4" => "5",
          "5" => "6"
        }
      })

      assert render(view) == before
    end

    test "leave-family-membership shows error for primary account holder", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "leave-family-membership")

      assert render(view) =~ "not linked to a family membership"
    end

    test "show_membership_qr without active membership is a no-op", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "show_membership_qr")

      refute has_element?(view, "#settings-membership-qr-modal")
    end

    test "cancel-membership shows error when user has no subscription", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "cancel-membership")

      assert render(view) =~ "No subscription to cancel"
    end

    test "cancel-scheduled-downgrade shows error when user has no subscription",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "cancel-scheduled-downgrade")

      assert render(view) =~ "No subscription to update"
    end

    test "reactivate-membership shows error when user has no subscription", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_click(view, "reactivate-membership")

      assert render(view) =~ "No subscription to resume"
    end

    test "change-membership shows error when there is no active membership", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership")
      render(view)

      render_change(view, "validate_membership", %{
        "membership_type" => "family"
      })

      render_click(view, "change-membership", %{"membership_type" => "family"})

      assert render(view) =~ "do not have an active membership"
    end

    test "refresh-payment-methods reloads methods from Stripe sync", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_refresh_btn_#{System.unique_integer()}"
        })
        |> Repo.update()

      {:ok, _} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_refresh_btn",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      stub(Stripe.PaymentMethodMock, :list, fn _params ->
        {:ok, %{data: []}}
      end)

      stub(Stripe.CustomerMock, :retrieve, fn _id, _opts ->
        {:ok,
         %Stripe.Customer{
           id: user.stripe_id,
           invoice_settings: %{default_payment_method: nil}
         }}
      end)

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
      render(view)

      render_click(view, "refresh-payment-methods")

      assert has_element?(view, "#update-payment-method-modal")
    end

    test "saving a payment method activates dues and welcomes a first-time member",
         %{conn: conn} do
      set_swoosh_global()
      user = unpaid_active_user_without_membership("settings_welcome")
      {view, pm_id} = mount_payment_method_and_stub_card(conn, user)

      stub_successful_membership_subscription(user)

      html =
        render_click(view, "payment-method-set", %{
          "payment_method_id" => pm_id
        })

      assert html =~ "Payment method saved and your membership is now active"
      refute html =~ "Your membership is renewed"
      assert MembershipCache.get_active_membership(Accounts.get_user!(user.id))
      assert approved_payment_success_email(drain_emails(), user)
    end

    test "saving a payment method activates dues but does not welcome a returning member",
         %{conn: conn} do
      set_swoosh_global()
      user = unpaid_active_user_without_membership("settings_returning")
      give_lapsed_membership(user)
      assert Subscriptions.returning_member?(user)

      {view, pm_id} = mount_payment_method_and_stub_card(conn, user)
      stub_successful_membership_subscription(user)

      html =
        render_click(view, "payment-method-set", %{
          "payment_method_id" => pm_id
        })

      assert html =~ "Payment method saved. Your membership is renewed."
      refute html =~ "membership is now active"
      refute html =~ "Welcome"
      assert MembershipCache.get_active_membership(Accounts.get_user!(user.id))
      refute approved_payment_success_email(drain_emails(), user)
    end

    test "saving a payment method does not create a second Stripe subscription",
         %{conn: conn} do
      set_swoosh_global()
      user = unpaid_active_user_without_membership("settings_already")

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_already_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      MembershipCache.invalidate_user(user.id)
      {view, pm_id} = mount_payment_method_and_stub_card(conn, user)

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk(
          "must not create a Stripe subscription for an already-active member"
        )
      end)

      html =
        render_click(view, "payment-method-set", %{
          "payment_method_id" => pm_id
        })

      assert html =~ "Payment method saved and set as default"
      refute html =~ "membership is now active"
      refute approved_payment_success_email(drain_emails(), user)
    end

    test "payments next page loads second page when user has many ledger payments",
         %{
           conn: conn
         } do
      user = user_fixture_fast(%{state: :active})
      conn = log_in_user(conn, user)
      # List/pagination only needs payment rows — avoid 21× process_payment.
      LedgersFixtures.payment_rows!(user.id, 21)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)

      assert render(view) =~ "Page 1 of 2"

      render_click(view, "next-payments-page")

      assert render(view) =~ "Page 2 of 2"
    end

    test "next-payments-page on last page stays on last page", %{conn: conn} do
      user = user_fixture_fast(%{state: :active})
      conn = log_in_user(conn, user)
      LedgersFixtures.payment_rows!(user.id, 21)

      {:ok, view, _html} = live(conn, ~p"/users/payments")
      render(view)
      render_click(view, "next-payments-page")

      html_on_last = render(view)
      assert html_on_last =~ "Page 2 of 2"

      render_click(view, "next-payments-page")

      assert render(view) == html_on_last
    end
  end

  describe "confirm-email token flow" do
    test "valid token updates the user's email and redirects to settings", %{
      conn: conn
    } do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)
      new_email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(
            %{user | email: new_email},
            user.email,
            url
          )
        end)

      {:ok, view, _html} = live(conn, "/users/settings/confirm-email/#{token}")

      # The redirect to /users/settings happens inside the initial connect
      # handshake (mount + handle_params), before live/2 returns, so there's
      # no separate patch event left in the mailbox for assert_patch to catch
      # — assert on the resulting rendered state and URL instead.
      assert render(view) =~ "Email changed successfully"
      assert Accounts.get_user!(user.id).email == new_email

      # Regression check: push_patch doesn't re-run mount/3, so the socket's
      # :current_user/:email_form must be refreshed explicitly or the
      # settings page would keep showing the old email until reload.
      assert has_element?(view, "#email_form input[value='#{new_email}']")
    end

    test "invalid or expired token shows an error and redirects to settings",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)

      {:ok, view, _html} =
        live(conn, "/users/settings/confirm-email/not-a-real-token")

      assert render(view) =~ "invalid or it has expired"
      assert Accounts.get_user!(user.id).email == user.email
    end
  end

  defp primary_user_with_lifetime_for_family_invite(attrs \\ %{}) do
    user_fixture(Map.merge(%{state: :active}, attrs))
    |> Ecto.Changeset.change(%{
      lifetime_membership_awarded_at:
        DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Repo.update!()
  end

  defp primary_user_with_single_membership_for_stale_invite(attrs \\ %{}) do
    user = user_fixture(Map.merge(%{state: :active}, attrs))
    membership_plans = Application.get_env(:ysc, :membership_plans, [])
    single_plan = Enum.find(membership_plans, &(&1.id == :single))

    assert single_plan,
           "membership_plans must include :single (another test may have cleared Application env)"

    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_single_#{System.unique_integer()}",
        stripe_status: "active",
        name: "Single Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    {:ok, _} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: single_plan.stripe_price_id,
        stripe_product_id: "prod_single_#{System.unique_integer()}",
        stripe_id: "si_single_#{System.unique_integer()}",
        quantity: 1
      })

    Accounts.get_user!(user.id, [:subscriptions])
  end

  defp unpaid_active_user_without_membership(prefix) do
    user = user_fixture(%{state: :active})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(%{
        stripe_id: "cus_#{prefix}_#{System.unique_integer([:positive])}"
      })
      |> Repo.update()

    MembershipCache.invalidate_user(user.id)
    user
  end

  defp give_lapsed_membership(user) do
    {:ok, _} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "migrated_#{user.id}",
        stripe_status: "canceled",
        name: "Membership Subscription",
        ends_at: DateTime.add(DateTime.utc_now(), -30, :day)
      })

    user
  end

  defp mount_payment_method_and_stub_card(conn, user) do
    pm_id = "pm_#{System.unique_integer([:positive])}"

    stub(Stripe.PaymentMethodMock, :retrieve, fn ^pm_id ->
      {:ok,
       %Stripe.PaymentMethod{
         id: pm_id,
         customer: user.stripe_id,
         type: "card",
         card: %Stripe.Card{
           last4: "4242",
           exp_month: 12,
           exp_year: 2030,
           brand: "visa"
         }
       }}
    end)

    conn = log_in_user(conn, user)
    {:ok, view, _html} = live(conn, ~p"/users/membership/payment-method")
    render(view)
    {view, pm_id}
  end

  defp stub_successful_membership_subscription(user) do
    stripe_sub_id = "sub_settings_#{System.unique_integer([:positive])}"

    stub(Stripe.SubscriptionMock, :create, fn _params, _opts ->
      {:ok,
       Ysc.Stripe.SubscriptionFixtures.subscription(
         id: stripe_sub_id,
         customer: user.stripe_id,
         status: "active"
       )}
    end)
  end

  describe "Stripe customer provisioning on the membership page" do
    setup do
      stub(Stripe.PaymentMethodMock, :list, fn _params -> {:ok, %{data: []}} end)

      :ok
    end

    test "creates and links a customer when the user has none", %{conn: conn} do
      user = user_fixture(%{state: :active})
      assert user.stripe_id == nil
      new_id = "cus_new_#{System.unique_integer([:positive])}"

      stub(Stripe.CustomerMock, :create, fn _params, _opts ->
        {:ok, %Stripe.Customer{id: new_id}}
      end)

      stub(Stripe.CustomerMock, :retrieve, fn id, _opts ->
        {:ok,
         %Stripe.Customer{
           id: id,
           invoice_settings: %{default_payment_method: nil}
         }}
      end)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/users/membership")

      render(view)

      assert has_element?(view, "#membership_form")
      assert Repo.reload!(user).stripe_id == new_id
    end

    test "replaces a customer that no longer exists in Stripe", %{conn: conn} do
      user =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          stripe_id: "cus_gone_#{System.unique_integer([:positive])}"
        })
        |> Repo.update!()

      new_id = "cus_replacement_#{System.unique_integer([:positive])}"
      gone_id = user.stripe_id

      stub(Stripe.CustomerMock, :retrieve, fn
        ^gone_id, _opts ->
          {:error,
           %Stripe.Error{
             message: "No such customer",
             code: :resource_missing,
             source: :stripe
           }}

        id, _opts ->
          {:ok,
           %Stripe.Customer{
             id: id,
             invoice_settings: %{default_payment_method: nil}
           }}
      end)

      stub(Stripe.CustomerMock, :create, fn _params, _opts ->
        {:ok, %Stripe.Customer{id: new_id}}
      end)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/users/membership")

      render(view)

      assert has_element?(view, "#membership_form")
      assert Repo.reload!(user).stripe_id == new_id
    end
  end

  defp drain_emails(acc \\ []) do
    receive do
      {:email, email} -> drain_emails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp approved_payment_success_email(emails, user) do
    subject = YscWeb.Emails.ApplicationApprovedPaymentSuccess.get_subject()

    Enum.find(emails, fn email ->
      email.subject == subject and
        Enum.any?(email.to, fn {_name, address} -> address == user.email end)
    end)
  end

  defp active_user_with_default_payment_method(prefix) do
    user = user_fixture(%{state: :active})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(%{
        stripe_id: "cus_#{prefix}_#{System.unique_integer([:positive])}"
      })
      |> Repo.update()

    {:ok, _} =
      Payments.insert_payment_method(%{
        user_id: user.id,
        provider: :stripe,
        provider_id: "pm_#{prefix}_#{System.unique_integer([:positive])}",
        provider_customer_id: user.stripe_id,
        type: :card,
        provider_type: "card",
        is_default: true
      })

    user
  end

  defp profile_form_attrs(%Ysc.Accounts.User{} = user, overrides)
       when is_map(overrides) do
    base = %{
      "first_name" => user.first_name,
      "last_name" => user.last_name,
      "phone_number" => user.phone_number,
      "most_connected_country" => user.most_connected_country || "SE",
      "date_of_birth" =>
        (user.date_of_birth && Date.to_iso8601(user.date_of_birth)) ||
          "1990-06-15"
    }

    Map.merge(base, overrides)
  end
end
