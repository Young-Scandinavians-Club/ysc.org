defmodule YscWeb.FamilyManagementLiveTest do
  # async: false — reload regression enables :process_caches_enabled
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Accounts
  alias Ysc.Accounts.FamilyInvites
  alias Ysc.Accounts.FamilyMembers
  alias Ysc.Repo

  defp unique_phone, do: unique_user_phone()

  defp lifetime_member(attrs \\ %{}) do
    user_fixture(attrs)
    |> Ecto.Changeset.change(
      lifetime_membership_awarded_at:
        DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()
  end

  # Family data loads after WebSocket connect; use render/1 not the initial live/2 HTML.
  defp render_loaded(view), do: render(view)

  defp with_process_caches(fun) do
    previous = Application.get_env(:ysc, :process_caches_enabled, false)
    Application.put_env(:ysc, :process_caches_enabled, true)
    Cachex.clear(:ysc_cache)

    try do
      fun.()
    after
      Application.put_env(:ysc, :process_caches_enabled, previous)
      Cachex.clear(:ysc_cache)
    end
  end

  defp primary_with_linked_sub do
    primary = lifetime_member(%{phone_number: unique_phone()})
    sub = user_fixture(%{phone_number: unique_phone()})

    sub =
      sub
      |> Ecto.Changeset.change(%{})
      |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
      |> Repo.update!()

    {primary, sub}
  end

  defp add_roster_member(user, attrs \\ %{}) do
    params =
      Map.merge(
        %{
          "id" => "",
          "first_name" => "Alex",
          "last_name" => "Wong",
          "birth_date" =>
            Date.utc_today() |> Date.shift(year: -10) |> Date.to_iso8601(),
          "relationship" => "child"
        },
        attrs
      )

    assert {:ok, member} = FamilyMembers.upsert_family_member(user, params)
    member
  end

  describe "primary account holder" do
    test "renders family management heading and add member CTA for eligible user",
         %{
           conn: conn
         } do
      user = lifetime_member()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      _ = render_loaded(view)

      assert has_element?(
               view,
               "#family-management-heading",
               "Your Family"
             )

      html = render_loaded(view)

      assert html =~ "Manage your family members"
      assert html =~ "Add their details first"
      assert html =~ "People on your family membership"
      assert html =~ "No family members yet. Add someone to get started."

      assert has_element?(
               view,
               "#family-member-limit",
               "Limit: 1 spouse or partner, up to 9 children"
             )

      assert has_element?(view, "#add-family-member-button")
      assert has_element?(view, "#pending-invites-empty")
      refute has_element?(view, "#invite-form")
      refute has_element?(view, "#family-invite-blocked-notice")
    end

    test "shows warning when user cannot send invites", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      html = render_loaded(view)

      assert has_element?(view, "#family-invite-blocked-notice")

      assert has_element?(
               view,
               "#family-invite-blocked-notice .hero-exclamation-triangle"
             )

      assert html =~ "send family invites right now"
      assert html =~ "Invites you send will appear here"
    end

    test "connect load omits hashed_password and bios of household members", %{
      conn: conn
    } do
      user =
        lifetime_member(%{
          board_bio: "family page must not reload this bio"
        })

      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)
            render(view)
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self(), view.pid]
        )

      assert has_element?(view, "#family-member-row-#{member.id}")
      assert password_cols == 0
    end

    test "saving a roster member does not re-SELECT hashed_password", %{
      conn: conn
    } do
      user =
        lifetime_member(%{
          board_bio: "family save must not reload this bio"
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#add-family-member-button")
      |> render_click()

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)

            view
            |> form("#family-member-form",
              family_member: %{
                first_name: "Riley",
                last_name: "Ng",
                birth_date: "2014-03-02",
                relationship: "child"
              }
            )
            |> render_submit()
          end,
          pattern: ~r/SELECT.*hashed_password|SELECT.*board_bio/is,
          caller_pids: [self(), view.pid]
        )

      assert render(view) =~ "Riley Ng"
      assert password_cols == 0
    end

    test "opens add family member modal and saves roster member", %{conn: conn} do
      user = lifetime_member()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#add-family-member-button")
      |> render_click()

      assert has_element?(view, "#family-member-modal")
      assert has_element?(view, "#family-member-form")
      assert has_element?(view, "#family-member-form-actions")

      view
      |> form("#family-member-form",
        family_member: %{
          first_name: "Casey",
          last_name: "Lee",
          birth_date: "2012-06-01",
          relationship: "child"
        }
      )
      |> render_submit()

      html = render(view)
      refute has_element?(view, "#family-member-modal")
      assert html =~ "Casey Lee"
      assert html =~ "No account yet"
      assert html =~ "Date of birth: June 01, 2012"
      refute html =~ "DOB:"
      assert has_element?(view, "#active-family-members-table")
      assert has_element?(view, "#active-family-members-table th", "Member")
      assert has_element?(view, "#family-members-help", "18 or older")
    end

    test "adult child roster row explains they need their own membership", %{
      conn: conn
    } do
      user = lifetime_member()

      member =
        add_roster_member(user, %{
          "first_name" => "Jordan",
          "last_name" => "Berg",
          "birth_date" => "2000-03-15",
          "relationship" => "child"
        })

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      row = "#family-member-row-#{member.id}"

      assert has_element?(view, row, "Jordan Berg")
      assert has_element?(view, row, "Needs their own membership")

      assert has_element?(
               view,
               row,
               "Family memberships cover children under 18"
             )

      assert has_element?(view, row, "Date of birth: March 15, 2000")
      refute has_element?(view, row, "No account yet")
      refute has_element?(view, row, "18+")
      refute has_element?(view, "#invite-family-member-button-#{member.id}")

      assert has_element?(
               view,
               "#family-members-help",
               "Children who are 18 or older need their own membership and cannot be invited"
             )
    end

    test "shows details saved subtitle for roster member without birth date", %{
      conn: conn
    } do
      user = lifetime_member()
      conn = log_in_user(conn, user)

      assert {:ok, member} =
               %Ysc.Accounts.FamilyMember{}
               |> Ecto.Changeset.change(%{
                 user_id: user.id,
                 first_name: "Robin",
                 last_name: "Nguyen",
                 type: :child,
                 birth_date: nil
               })
               |> Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      html = render_loaded(view)

      assert html =~ "Robin Nguyen"
      assert html =~ "Details saved"
      refute html =~ "DOB:"
      assert member.birth_date == nil
    end

    test "saved family member remains after page reload", %{conn: conn} do
      with_process_caches(fn ->
        user = lifetime_member()

        # Prime the same profile-cache key used by FamilyManagementLive load.
        _ =
          Accounts.get_user!(user.id, [
            :sub_accounts,
            :family_members,
            subscriptions: :subscription_items
          ])

        conn = log_in_user(conn, user)

        {:ok, view, _html} = live(conn, ~p"/users/settings/family")
        _ = render_loaded(view)

        view
        |> element("#add-family-member-button")
        |> render_click()

        view
        |> form("#family-member-form",
          family_member: %{
            first_name: "Pelle",
            last_name: "Svans",
            birth_date: "2020-07-02",
            relationship: "child"
          }
        )
        |> render_submit()

        assert render(view) =~ "Pelle Svans"

        {:ok, reloaded, _html} = live(conn, ~p"/users/settings/family")
        assert render_loaded(reloaded) =~ "Pelle Svans"
        assert has_element?(reloaded, "#active-family-members-table")
      end)
    end

    test "cancels add family member modal", %{conn: conn} do
      user = lifetime_member()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#add-family-member-button")
      |> render_click()

      assert has_element?(view, "#family-member-modal")

      view
      |> element("button[phx-click='cancel_family_member_form']")
      |> render_click()

      refute has_element?(view, "#family-member-modal")
    end

    test "edits an existing roster member from the unified table", %{conn: conn} do
      user = lifetime_member()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      assert has_element?(view, "#family-member-row-#{member.id}")

      view
      |> element(
        "#family-member-row-#{member.id} button[phx-click='edit_family_member']"
      )
      |> render_click()

      assert has_element?(view, "#family-member-modal")

      view
      |> form("#family-member-form",
        family_member: %{
          id: member.id,
          first_name: "Alexandra",
          last_name: "Wong",
          birth_date: "1990-04-07",
          relationship: "child"
        }
      )
      |> render_submit()

      html = render(view)
      assert html =~ "Alexandra Wong"
      refute has_element?(view, "#family-member-modal")
    end

    test "adult child cannot be invited to the family membership", %{
      conn: conn
    } do
      user = lifetime_member()

      member =
        add_roster_member(user, %{
          "birth_date" =>
            Date.utc_today() |> Date.shift(year: -18) |> Date.to_iso8601()
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      assert has_element?(view, "#family-member-row-#{member.id}")
      refute has_element?(view, "#invite-family-member-button-#{member.id}")

      render_hook(view, "open_invite_modal", %{"id" => member.id})

      refute has_element?(view, "#invite-family-member-modal")

      # A crafted submit (button is hidden) is still refused by the context.
      render_hook(view, "invite_family_member", %{
        "invite" => %{
          "email" => unique_user_email(),
          "family_member_id" => member.id
        }
      })

      refute has_element?(view, "#pending-invites-table")
      assert FamilyInvites.list_invites(user) == []
    end

    test "adult spouse can still be invited", %{conn: conn} do
      user = lifetime_member()

      member =
        add_roster_member(user, %{
          "birth_date" => "1990-04-07",
          "relationship" => "spouse"
        })

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      assert has_element?(view, "#invite-family-member-button-#{member.id}")
    end

    test "validate_invite updates invite modal email field", %{conn: conn} do
      user = lifetime_member()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)
      email = unique_user_email()

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#invite-family-member-button-#{member.id}")
      |> render_click()

      assert has_element?(view, "#invite-family-member-modal")
      assert has_element?(view, "#invite-family-member-form-actions")

      view
      |> form("#invite-family-member-form",
        invite: %{"email" => email, "family_member_id" => member.id}
      )
      |> render_change()

      assert render(view) =~ email
    end

    test "invite_family_member from modal succeeds and lists pending invitation",
         %{
           conn: conn
         } do
      user = lifetime_member()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)
      email = unique_user_email()

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#invite-family-member-button-#{member.id}")
      |> render_click()

      view
      |> form("#invite-family-member-form",
        invite: %{"email" => email, "family_member_id" => member.id}
      )
      |> render_submit()

      html = render(view)
      assert html =~ email
      assert has_element?(view, "#pending-invites-table")
      refute has_element?(view, "#invite-family-member-modal")
    end

    test "invite_family_member shows error for user without family or lifetime membership",
         %{
           conn: conn
         } do
      user = user_fixture()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#invite-family-member-button-#{member.id}")
      |> render_click()

      assert has_element?(view, "#invite-family-member-modal")
      assert has_element?(view, "#invite-family-member-disabled-notice")

      # Email input is disabled when ineligible; exercise the server error path via hook.
      view
      |> render_hook("invite_family_member", %{
        "invite" => %{
          "email" => unique_user_email(),
          "family_member_id" => member.id
        }
      })

      assert render(view) =~
               "You must have a family or lifetime membership to send invites."
    end

    test "invite_family_member shows error when account is not active", %{
      conn: conn
    } do
      user =
        user_fixture()
        |> Ecto.Changeset.change(
          state: :pending_approval,
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        )
        |> Repo.update!()

      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#invite-family-member-button-#{member.id}")
      |> render_click()

      assert has_element?(view, "#invite-family-member-modal")

      view
      |> render_hook("invite_family_member", %{
        "invite" => %{
          "email" => unique_user_email(),
          "family_member_id" => member.id
        }
      })

      assert render(view) =~
               "Your account must be approved by the board before you can send family invitations."
    end

    test "invite_family_member shows error when a pending invite already exists for email",
         %{
           conn: conn
         } do
      user = lifetime_member()
      member = add_roster_member(user)
      email = unique_user_email()
      assert {:ok, _} = FamilyInvites.create_invite(user, email)

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> element("#invite-family-member-button-#{member.id}")
      |> render_click()

      view
      |> form("#invite-family-member-form",
        invite: %{"email" => email, "family_member_id" => member.id}
      )
      |> render_submit()

      assert render(view) =~
               "A pending invitation already exists for this email."
    end

    test "invite_family_member shows error when email is blank", %{conn: conn} do
      user = lifetime_member()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      view
      |> render_hook("invite_family_member", %{
        "invite" => %{
          "email" => "   ",
          "family_member_id" => member.id
        }
      })

      assert render(view) =~ "Please enter an email address."
    end

    test "revoke_invite removes invite from list", %{conn: conn} do
      user = lifetime_member()
      email = unique_user_email()
      {:ok, invite} = FamilyInvites.create_invite(user, email)

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      html = render(view)
      assert html =~ email

      cancel_button =
        element(
          view,
          "button[phx-click='revoke_invite'][phx-value-invite_id='#{invite.id}']"
        )

      assert has_element?(cancel_button)

      cancel_html = render(cancel_button)

      assert cancel_html =~ "Cancel this invitation?"
      assert cancel_html =~ "email the person you invited"
      refute cancel_html =~ "invitee"

      cancel_button |> render_click()

      refute render(view) =~ email
    end

    test "revoke_invite shows error for unknown invite id", %{conn: conn} do
      user = lifetime_member()
      conn = log_in_user(conn, user)
      bogus = Ecto.ULID.generate()

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      view |> render_hook("revoke_invite", %{"invite_id" => bogus})

      assert render(view) =~ "not found" or render(view) =~ "Invitation"
    end

    test "remove_sub_account removes linked row from unified table", %{
      conn: conn
    } do
      {primary, sub} = primary_with_linked_sub()
      assert length(Accounts.get_sub_accounts(primary)) == 1

      conn = log_in_user(conn, primary)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      html = render(view)
      assert html =~ sub.email
      assert html =~ "Can sign in"
      assert has_element?(view, "#linked-family-member-row-#{sub.id}")

      view
      |> element(
        "button[phx-click='remove_sub_account'][phx-value-user_id='#{sub.id}']"
      )
      |> render_click()

      refute render(view) =~ sub.email
    end

    test "remove_sub_account from the loaded list does not re-SELECT hashed_password",
         %{
           conn: conn
         } do
      {primary, sub} = primary_with_linked_sub()

      primary =
        primary
        |> Ecto.Changeset.change(%{
          board_bio: "family unlink must not reload this bio"
        })
        |> Repo.update!()

      conn = log_in_user(conn, primary)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)

            view
            |> element(
              "button[phx-click='remove_sub_account'][phx-value-user_id='#{sub.id}']"
            )
            |> render_click()
          end,
          pattern: ~r/SELECT.*hashed_password|SELECT.*board_bio/is,
          caller_pids: [self(), view.pid]
        )

      refute render(view) =~ sub.email
      assert password_cols == 0
    end

    test "falls back to loading a sub-account who is not in the household list",
         %{
           conn: conn
         } do
      primary = lifetime_member(%{phone_number: unique_phone()})
      conn = log_in_user(conn, primary)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      sub = user_fixture(%{phone_number: unique_phone()})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      html =
        render_click(view, "remove_sub_account", %{"user_id" => sub.id})

      refute html =~ sub.email
      assert is_nil(Accounts.get_user!(sub.id).primary_user_id)
    end

    test "remove_sub_account refuses stale list row after member joins another household",
         %{
           conn: conn
         } do
      {primary_a, sub} = primary_with_linked_sub()
      primary_b = lifetime_member(%{phone_number: unique_phone()})

      conn = log_in_user(conn, primary_a)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)
      assert has_element?(view, "#linked-family-member-row-#{sub.id}")

      sub
      |> Ecto.Changeset.change(%{
        primary_user_id: primary_b.id,
        family_relationship: "spouse"
      })
      |> Repo.update!()

      view
      |> element(
        "button[phx-click='remove_sub_account'][phx-value-user_id='#{sub.id}']"
      )
      |> render_click()

      # Success reloads the list and drops the row. Refuse must leave the
      # member linked to the other household.
      assert has_element?(view, "#linked-family-member-row-#{sub.id}")
      refreshed = Accounts.get_user!(sub.id)
      assert refreshed.primary_user_id == primary_b.id
    end

    test "deletes roster member from unified table", %{conn: conn} do
      user = lifetime_member()
      member = add_roster_member(user)
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      assert has_element?(view, "#family-member-row-#{member.id}")

      remove_button =
        "#family-member-actions-roster-#{member.id}-remove"

      assert has_element?(
               view,
               remove_button,
               "Remove"
             )

      assert has_element?(
               view,
               "#{remove_button}[data-confirm*='saved name and details']"
             )

      assert has_element?(
               view,
               "#{remove_button}[data-confirm*='can already sign in stays on your membership']"
             )

      html = render(view)
      refute html =~ "unlink"
      refute html =~ "does not unlink"

      view
      |> element(
        "#family-member-row-#{member.id} button[phx-click='delete_family_member']"
      )
      |> render_click()

      refute has_element?(view, "#family-member-row-#{member.id}")
    end
  end

  describe "sub-account view" do
    test "connect load omits hashed_password of the primary holder", %{
      conn: conn
    } do
      {primary, sub} = primary_with_linked_sub()

      primary =
        primary
        |> Ecto.Changeset.change(%{
          board_bio: "sub-account family page must not load this bio"
        })
        |> Repo.update!()

      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Ysc.QueryCounter.track_caller_pid(view.pid)
            render(view)
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self(), view.pid]
        )

      assert has_element?(
               view,
               "#family-membership-manager-notice",
               primary.email
             )

      assert password_cols == 0
    end

    test "shows primary holder section and leave button", %{conn: conn} do
      {primary, sub} = primary_with_linked_sub()
      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      html = render_loaded(view)

      assert has_element?(
               view,
               "#family-membership-manager",
               "Who manages your membership"
             )

      refute html =~ "Family membership manager"
      assert has_element?(view, "#family-membership-manager-notice")
      assert has_element?(view, "#family-membership-manager-notice .hero-star")

      assert has_element?(
               view,
               "#family-membership-manager-notice",
               primary.email
             )

      assert has_element?(view, "button[phx-click='leave-family-membership']")
    end

    test "leave-family-membership redirects sub-account to membership page", %{
      conn: conn
    } do
      {_primary, sub} = primary_with_linked_sub()
      conn = log_in_user(conn, sub)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      result =
        view
        |> element("button[phx-click='leave-family-membership']")
        |> render_click()

      assert {:error, {:redirect, %{to: path}}} = result
      assert path == ~p"/users/membership"
    end

    test "lifetime sub-account cannot mint nested invites via hidden event", %{
      conn: conn
    } do
      primary = lifetime_member(%{phone_number: unique_phone()})
      lifetime_sub = lifetime_member(%{phone_number: unique_phone()})

      assert {:ok, lifetime_sub} =
               Accounts.admin_link_user_to_family(primary, lifetime_sub,
                 relationship: :spouse
               )

      conn = log_in_user(conn, lifetime_sub)
      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render_loaded(view)

      refute has_element?(view, "#add-family-member-button")
      refute has_element?(view, "#invite-form")

      html =
        render_hook(view, "invite_family_member", %{
          "invite" => %{"email" => unique_user_email()}
        })

      assert html =~ "Only the family membership holder can send invites."
      assert FamilyInvites.list_invites(lifetime_sub) == []
    end

    test "leave-family-membership as primary shows error via hook", %{
      conn: conn
    } do
      user = lifetime_member()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings/family")

      view |> render_hook("leave-family-membership", %{})

      assert render(view) =~ "not linked" or render(view) =~ "family membership"
    end
  end
end
