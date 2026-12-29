defmodule YscWeb.FamilyInviteAcceptanceLiveTest do
  @moduledoc """
  Tests for FamilyInviteAcceptanceLive.

  This LiveView handles the family invitation acceptance flow, allowing invited
  family members to create their sub-account and join the primary user's membership.

  ## Test Coverage

  - Mount scenarios (valid/invalid/expired tokens)
  - Form pre-filling (email, most_connected_country)
  - Form validation
  - Invite acceptance (success and error cases)
  - Security (expired invites, already used invites)
  """
  use YscWeb.ConnCase, async: true

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Accounts
  alias Ysc.Accounts.FamilyInvite
  alias Ysc.Accounts.FamilyInvites
  alias Ysc.Accounts.User
  alias Ysc.Repo
  alias Ysc.Subscriptions

  defp child_birth_date, do: Date.shift(Date.utc_today(), year: -10)

  defp create_user_with_family_membership(attrs \\ %{}) do
    user = user_fixture(attrs)

    membership_plans = Application.get_env(:ysc, :membership_plans, [])
    family_plan = Enum.find(membership_plans, &(&1.id == :family))

    assert family_plan,
           "membership_plans must include :family (another test may have cleared Application env)"

    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_test_#{System.unique_integer()}",
        stripe_status: "active",
        name: "Family Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    {:ok, _subscription_item} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: family_plan.stripe_price_id,
        stripe_product_id: "prod_test_#{System.unique_integer()}",
        stripe_id: "si_test_#{System.unique_integer()}",
        quantity: 1
      })

    Accounts.get_user!(user.id, [:subscriptions])
  end

  defp create_user_with_single_membership(attrs \\ %{}) do
    user = user_fixture(attrs)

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

    {:ok, _subscription_item} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: single_plan.stripe_price_id,
        stripe_product_id: "prod_single_#{System.unique_integer()}",
        stripe_id: "si_single_#{System.unique_integer()}",
        quantity: 1
      })

    Accounts.get_user!(user.id, [:subscriptions])
  end

  # Stale invite left over after the primary switched Family → Single.
  # create_invite/2 refuses Single-plan hosts, so insert the row directly.
  defp create_stale_single_plan_invite(attrs \\ %{}) do
    primary_user = create_user_with_single_membership()
    token = FamilyInvite.build_token()

    invite_attrs =
      Enum.into(attrs, %{
        email: unique_user_email(),
        token: token,
        primary_user_id: primary_user.id,
        created_by_user_id: primary_user.id
      })

    {:ok, invite} =
      %FamilyInvite{}
      |> FamilyInvite.changeset(invite_attrs)
      |> Repo.insert()

    invite = Repo.preload(invite, [:primary_user, :created_by_user])
    {invite, primary_user}
  end

  # Helper to create a valid family invite
  defp create_family_invite(attrs \\ %{}) do
    primary_user = create_user_with_family_membership()
    token = FamilyInvite.build_token()

    invite_attrs =
      Enum.into(attrs, %{
        email: unique_user_email(),
        token: token,
        primary_user_id: primary_user.id,
        created_by_user_id: primary_user.id
      })

    {:ok, invite} =
      %FamilyInvite{}
      |> FamilyInvite.changeset(invite_attrs)
      |> Repo.insert()

    # Preload associations like the LiveView does
    invite = Repo.preload(invite, [:primary_user, :created_by_user])
    {invite, primary_user}
  end

  describe "mount/3 - invalid token" do
    test "redirects to home with error when token is invalid", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/family-invite/invalid_token_123/accept")

      assert flash["error"] == FamilyInvites.missing_invite_message()
    end

    test "redirects to home with error when token is nil", %{conn: conn} do
      # This shouldn't happen in practice, but tests the nil guard
      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/family-invite/nonexistent_token/accept")

      assert flash["error"] == FamilyInvites.missing_invite_message()
    end

    test "redirects after the invitation is cancelled", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()
      Repo.delete!(invite)

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert flash["error"] == FamilyInvites.missing_invite_message()
    end
  end

  describe "mount/3 - expired invite" do
    test "redirects to home with error when invite is expired", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      # Manually set expires_at to past date
      expired_at =
        DateTime.add(DateTime.utc_now(), -31, :day)
        |> DateTime.truncate(:second)

      Repo.update!(Ecto.Changeset.change(invite, expires_at: expired_at))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert flash["error"] ==
               "This invitation has expired or has already been used."
    end

    test "redirects to home with error when invite is already accepted", %{
      conn: conn
    } do
      {invite, _primary_user} = create_family_invite()

      # Mark invite as accepted
      accepted_at = DateTime.truncate(DateTime.utc_now(), :second)

      Repo.update!(Ecto.Changeset.change(invite, accepted_at: accepted_at))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert flash["error"] ==
               "This invitation has expired or has already been used."
    end
  end

  describe "mount/3 - valid invite" do
    test "renders form with pre-filled email", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert html =~ "Accept Family Invitation"
      assert html =~ "You&#39;ve been invited by"
      assert html =~ invite.primary_user.first_name
      assert html =~ "Young Scandinavians Club"

      # Verify form is present
      assert has_element?(view, "form#accept-invite-form")

      # Verify email is pre-filled
      assert has_element?(
               view,
               "input[name='user[email]'][value='#{invite.email}']"
             )
    end

    test "pre-fills most_connected_country when primary user has one", %{
      conn: conn
    } do
      primary_user = user_fixture(%{most_connected_country: "US"})
      token = FamilyInvite.build_token()

      {:ok, invite} =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: unique_user_email(),
          token: token,
          primary_user_id: primary_user.id,
          created_by_user_id: primary_user.id
        })
        |> Repo.insert()

      invite = Repo.preload(invite, [:primary_user, :created_by_user])

      {:ok, _view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Verify the form rendered successfully
      # The most_connected_country is pre-filled in the changeset internally
      # We just verify the form loads without error
      assert html =~ "Accept Family Invitation"
      assert html =~ invite.email
    end

    test "does not pre-fill most_connected_country when primary user doesn't have one",
         %{conn: conn} do
      primary_user = user_fixture(%{most_connected_country: nil})
      token = FamilyInvite.build_token()

      {:ok, invite} =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: unique_user_email(),
          token: token,
          primary_user_id: primary_user.id,
          created_by_user_id: primary_user.id
        })
        |> Repo.insert()

      invite = Repo.preload(invite, [:primary_user, :created_by_user])

      {:ok, _view, _html} =
        live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Form renders successfully even without most_connected_country
      # No assertion needed beyond successful mount
    end

    test "assigns page title", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, _view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Verify page title is set in the HTML head
      assert html =~ "<title"
      assert html =~ "Accept Family Invitation"
    end
  end

  describe "handle_event validate" do
    test "validates form on change", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Trigger validation with valid data
      view
      |> form("#accept-invite-form",
        user: %{
          email: "test@example.com",
          first_name: "John",
          last_name: "Doe",
          password: "password123456"
        }
      )
      |> render_change()

      # Form should still be rendered (not redirected)
      assert has_element?(view, "form#accept-invite-form")
    end

    test "shows validation errors for invalid data", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Trigger validation with invalid email
      html =
        view
        |> form("#accept-invite-form",
          user: %{
            email: "invalid-email",
            first_name: "",
            last_name: ""
          }
        )
        |> render_change()

      # Should show validation errors
      assert html =~ "must have the @ sign and no spaces" or
               html =~ "can&#39;t be blank"
    end
  end

  describe "adult accepting a child invite" do
    test "shows a date of birth error and does not create the account", %{
      conn: conn
    } do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      params = %{
        email: invite.email,
        first_name: "Grown",
        last_name: "Up",
        date_of_birth:
          Date.utc_today() |> Date.shift(year: -18) |> Date.to_iso8601(),
        password: "securepassword123",
        password_confirmation: "securepassword123"
      }

      html =
        view
        |> form("#accept-invite-form", user: params)
        |> render_change()

      assert html =~ "under 18"

      html =
        view
        |> form("#accept-invite-form", user: params)
        |> render_submit()

      assert html =~ "under 18"
      assert has_element?(view, "form#accept-invite-form")
      assert Ysc.Accounts.get_user_by_email(invite.email) == nil
    end

    test "logged-in adult sees a notice instead of the join button", %{
      conn: conn
    } do
      {invite, _primary} = create_family_invite()

      invited_user =
        user_fixture(%{email: invite.email})
        |> Ecto.Changeset.change(date_of_birth: ~D[1990-01-01])
        |> Repo.update!()

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert has_element?(view, "#adult-child-blocked-notice")
      refute has_element?(view, "button", "Join Family Membership")

      # A crafted link_existing event (button is hidden) is still refused.
      render_hook(view, "link_existing", %{})

      assert is_nil(
               Repo.get!(Ysc.Accounts.User, invited_user.id).primary_user_id
             )
    end
  end

  describe "handle_event save - success" do
    test "accepts invite and creates user account", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Submit form with valid data
      view
      |> form("#accept-invite-form",
        user: %{
          email: invite.email,
          first_name: "John",
          last_name: "Doe",
          date_of_birth:
            Date.utc_today() |> Date.shift(year: -10) |> Date.to_iso8601(),
          password: "securepassword123",
          password_confirmation: "securepassword123"
        }
      )
      |> render_submit()

      # Check for redirect to login with a toast that confirms they joined the family
      flash = assert_redirected(view, "/users/log-in")
      assert flash["info"] =~ "joined the family membership"
      assert flash["info"] =~ "Sign in"
    end
  end

  describe "handle_event save - errors" do
    test "handles invite not found error", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Delete the invite to simulate not found
      Repo.delete!(invite)

      view
      |> form("#accept-invite-form",
        user: %{
          email: "test@example.com",
          first_name: "John",
          last_name: "Doe",
          password: "password123"
        }
      )
      |> render_submit()

      # Check for redirect to home (flash content tested via integration)
      assert_redirected(view, "/")
    end

    test "handles expired invite error", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Expire the invite
      expired_at =
        DateTime.add(DateTime.utc_now(), -31, :day)
        |> DateTime.truncate(:second)

      Repo.update!(Ecto.Changeset.change(invite, expires_at: expired_at))

      view
      |> form("#accept-invite-form",
        user: %{
          email: invite.email,
          first_name: "John",
          last_name: "Doe",
          password: "password123"
        }
      )
      |> render_submit()

      # Check for redirect to home (flash content tested via integration)
      assert_redirected(view, "/")
    end

    test "shows form errors for invalid user data", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Submit with invalid data (mismatched passwords)
      html =
        view
        |> form("#accept-invite-form",
          user: %{
            email: invite.email,
            first_name: "John",
            last_name: "Doe",
            password: "password123",
            password_confirmation: "different_password"
          }
        )
        |> render_submit()

      # Form should show error and not redirect
      # Check for password confirmation error (various possible wordings)
      assert html =~ "password" and
               (html =~ "does not match" or html =~ "must match" or
                  html =~ "confirmation")

      assert has_element?(view, "form#accept-invite-form")
    end

    test "shows form errors for missing required fields", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Submit with missing fields
      html =
        view
        |> form("#accept-invite-form",
          user: %{
            email: invite.email,
            first_name: "",
            last_name: ""
          }
        )
        |> render_submit()

      # Form should show errors (check for blank/required errors)
      assert html =~ "can&#39;t be blank" or html =~ "can't be blank" or
               html =~ "required"

      assert has_element?(view, "form#accept-invite-form")
    end

    test "refuses new-account signup when the inviter only has a Single plan",
         %{conn: conn} do
      {invite, _primary} = create_stale_single_plan_invite()

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      view
      |> form("#accept-invite-form",
        user: %{
          email: invite.email,
          first_name: "Orphan",
          last_name: "Invitee",
          date_of_birth: Date.to_iso8601(child_birth_date()),
          password: "securepassword123",
          password_confirmation: "securepassword123"
        }
      )
      |> render_submit()

      flash = assert_redirected(view, "/")
      assert flash["error"] =~ "not a family or lifetime plan"
      refute Accounts.get_user_by_email(invite.email)
    end
  end

  describe "mount/3 — wrong account logged in" do
    test "navigates to logout-required when a different user is logged in", %{
      conn: conn
    } do
      {invite, _primary} = create_family_invite()
      other_user = user_fixture()

      conn = log_in_user(conn, other_user)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert to == ~p"/family-invite/#{invite.token}/logout-required"
    end
  end

  describe "mount/3 — already on a family membership" do
    test "stays on the invite page and explains how to leave", %{conn: conn} do
      {invite, _primary} = create_family_invite()
      other_primary = user_fixture()

      invited_user =
        user_fixture(%{email: invite.email})
        |> Ecto.Changeset.change(%{primary_user_id: other_primary.id})
        |> Repo.update!()

      conn = log_in_user(conn, invited_user)

      {:ok, view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert has_element?(view, "#already-on-family-notice")

      assert has_element?(
               view,
               "#open-membership-from-invite",
               "Go to Membership"
             )

      refute has_element?(view, "#link-existing-button")
      refute has_element?(view, "#accept-invite-form")
      assert html =~ "Leave family membership"
      assert html =~ "Go to Membership"
      refute html =~ "Open Membership"
      refute html =~ "Settings &gt; Family"
      refute html =~ "signed in as a different account"

      assert {:error, {:live_redirect, %{to: "/users/membership"}}} =
               view
               |> element("#open-membership-from-invite")
               |> render_click()
    end
  end

  describe "mount/3 — existing account, not logged in" do
    test "prompts sign in when invite email already has an account", %{
      conn: conn
    } do
      existing = user_fixture()
      primary = user_fixture()
      token = FamilyInvite.build_token()

      {:ok, invite} =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: existing.email,
          token: token,
          primary_user_id: primary.id,
          created_by_user_id: primary.id
        })
        |> Repo.insert()

      invite = Repo.preload(invite, [:primary_user, :created_by_user])

      {:ok, view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert html =~ "Sign in to accept"
      assert has_element?(view, "a", "Sign in to accept")
    end
  end

  describe "mount/3 — matching Gmail alias" do
    test "treats a Gmail alias on a legacy invite row as the invited mailbox",
         %{
           conn: conn
         } do
      n = System.unique_integer([:positive])
      canonical = "invitee#{n}@gmail.com"
      dotted = "in.vite.e#{n}+ysc@gmail.com"

      {invite, _primary} = create_family_invite(%{email: canonical})

      invite
      |> Ecto.Changeset.change(%{email: dotted})
      |> Repo.update!()

      invited_user =
        user_fixture(%{email: canonical, date_of_birth: child_birth_date()})

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert has_element?(view, "#link-existing-button")
      refute has_element?(view, "#accept-invite-form")
    end
  end

  describe "handle_event link_existing" do
    test "links matching user and redirects home", %{conn: conn} do
      {invite, _primary} = create_family_invite()

      invited_user =
        user_fixture(%{email: invite.email, date_of_birth: child_birth_date()})

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      view
      |> element("#link-existing-button")
      |> render_click()

      assert_redirected(view, "/")

      assert Repo.get!(User, invited_user.id).primary_user_id ==
               invite.primary_user_id
    end

    test "shows error when invite was deleted before link", %{conn: conn} do
      {invite, _primary} = create_family_invite()

      invited_user =
        user_fixture(%{email: invite.email, date_of_birth: child_birth_date()})

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      Repo.delete!(invite)

      assert {:error, {:redirect, %{to: "/"}}} =
               view
               |> element("#link-existing-button")
               |> render_click()
    end

    test "shows error when invite email no longer matches logged-in user", %{
      conn: conn
    } do
      {invite, _primary} = create_family_invite()

      invited_user =
        user_fixture(%{email: invite.email, date_of_birth: child_birth_date()})

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      Repo.update!(Ecto.Changeset.change(invite, email: unique_user_email()))

      html =
        view
        |> element("#link-existing-button")
        |> render_click()

      assert html =~ "sign in with the email address that was invited"
    end

    test "shows error when the invite is for the logged-in primary's own account",
         %{conn: conn} do
      primary = user_fixture()
      token = FamilyInvite.build_token()

      {:ok, invite} =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: primary.email,
          token: token,
          primary_user_id: primary.id,
          created_by_user_id: primary.id
        })
        |> Repo.insert()

      conn = log_in_user(conn, primary)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      html = render_hook(view, "link_existing", %{})

      assert html =~ "because you sent it"
      assert html =~ "Ask your family member"
    end

    test "shows error when the logged-in user is already on a family membership" do
      {invite, _primary} = create_family_invite()
      other_primary = user_fixture()

      invited_user =
        user_fixture(%{email: invite.email})
        |> Ecto.Changeset.change(%{primary_user_id: other_primary.id})
        |> Repo.update!()

      socket = %Phoenix.LiveView.Socket{
        endpoint: YscWeb.Endpoint,
        assigns: %{
          __changed__: %{},
          flash: %{},
          invite: invite,
          current_user: invited_user
        }
      }

      assert {:noreply, socket} =
               YscWeb.FamilyInviteAcceptanceLive.handle_event(
                 "link_existing",
                 %{},
                 socket
               )

      assert Phoenix.Flash.get(socket.assigns.flash, :error) ==
               FamilyInvites.already_on_family_message()

      assert socket.assigns.already_on_family?
    end

    test "shows Family directions when the invitee already manages members", %{
      conn: conn
    } do
      {invite, _primary} = create_family_invite(%{relationship: :spouse})

      holder = user_fixture(%{email: invite.email})

      %User{}
      |> User.sub_account_registration_changeset(
        %{
          email: unique_user_email(),
          password: "password1234",
          first_name: "Dep",
          last_name: "Child",
          phone_number: "+14159098268",
          date_of_birth: child_birth_date()
        },
        holder.id,
        hash_password: true,
        validate_email: true
      )
      |> Repo.insert!()

      conn = log_in_user(conn, holder)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      html =
        view
        |> element("#link-existing-button")
        |> render_click()

      assert has_element?(view, "#has-dependent-family-notice")
      assert has_element?(view, "#open-family-from-invite")
      refute has_element?(view, "#link-existing-button")
      assert html =~ "Go to Your Family"
      refute html =~ "Settings &gt; Family"
    end

    test "asks an account with no date of birth for one before linking", %{
      conn: conn
    } do
      {invite, _primary} = create_family_invite()
      invited_user = user_fixture(%{email: invite.email})
      assert is_nil(invited_user.date_of_birth)

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      assert has_element?(view, "#link-existing-form")
      refute has_element?(view, "#link-existing-button")

      html =
        view
        |> form("#link-existing-form", link: %{date_of_birth: ""})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert is_nil(Repo.get!(User, invited_user.id).primary_user_id)

      adult_dob = Date.utc_today() |> Date.shift(year: -18) |> Date.to_iso8601()

      assert view
             |> form("#link-existing-form", link: %{date_of_birth: adult_dob})
             |> render_change() =~ "under 18"

      assert view
             |> form("#link-existing-form", link: %{date_of_birth: adult_dob})
             |> render_submit() =~ "under 18"

      assert is_nil(Repo.get!(User, invited_user.id).primary_user_id)

      child_dob = child_birth_date()

      view
      |> form("#link-existing-form",
        link: %{date_of_birth: Date.to_iso8601(child_dob)}
      )
      |> render_submit()

      assert_redirected(view, "/")

      linked = Repo.get!(User, invited_user.id)
      assert linked.primary_user_id == invite.primary_user_id
      assert linked.date_of_birth == child_dob
    end

    test "does not ask for a date of birth on a spouse invite", %{conn: conn} do
      {invite, _primary} = create_family_invite(%{relationship: :spouse})
      invited_user = user_fixture(%{email: invite.email})
      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      refute has_element?(view, "#link-existing-form")

      view
      |> element("#link-existing-button")
      |> render_click()

      assert_redirected(view, "/")

      assert Repo.get!(User, invited_user.id).primary_user_id ==
               invite.primary_user_id
    end

    test "refuses to link when the inviter only has a Single plan", %{
      conn: conn
    } do
      {invite, _primary} = create_stale_single_plan_invite()

      invited_user =
        user_fixture(%{email: invite.email, date_of_birth: child_birth_date()})

      conn = log_in_user(conn, invited_user)

      {:ok, view, _html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      view
      |> element("#link-existing-button")
      |> render_click()

      flash = assert_redirected(view, "/")
      assert flash["error"] =~ "not a family or lifetime plan"

      assert is_nil(Repo.get!(User, invited_user.id).primary_user_id)
    end
  end

  describe "render/1" do
    test "renders all form fields", %{conn: conn} do
      {invite, _primary_user} = create_family_invite()

      {:ok, _view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Verify all expected fields are present
      assert html =~ "Email"
      assert html =~ "First Name"
      assert html =~ "Last Name"
      assert html =~ "Date of Birth"
      assert html =~ "Phone Number"
      assert html =~ "Password"
      assert html =~ "Confirm Password"
      assert html =~ "Join Family Membership"
    end

    test "renders invitation details", %{conn: conn} do
      {invite, primary_user} = create_family_invite()

      {:ok, _view, html} = live(conn, ~p"/family-invite/#{invite.token}/accept")

      # Verify invitation-specific content
      assert html =~ primary_user.first_name
      assert html =~ "You&#39;ve been invited by"
      assert html =~ "cabin bookings"
      assert html =~ "event ticket purchases"
    end
  end
end
