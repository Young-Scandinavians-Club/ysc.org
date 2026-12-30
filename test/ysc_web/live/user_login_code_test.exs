defmodule YscWeb.UserLoginCodeTest do
  @moduledoc "Signing in with an emailed code, from the email step to the session."
  use YscWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Accounts
  alias Ysc.Accounts.AuthEvent
  alias Ysc.Repo
  alias Ysc.VerificationCode

  setup do
    {:ok, user} = Accounts.mark_email_verified(user_fixture())
    # Said "Maybe later" recently, so sign-ins lead straight on. The passkey
    # prompt has its own tests below.
    {:ok, user} = Accounts.dismiss_passkey_prompt(user)
    {:ok, user: user}
  end

  defp request_code(conn, email, path \\ ~p"/users/log-in") do
    {:ok, lv, _html} = live(conn, path)

    lv
    |> form("#login_email_form", user: %{email: email})
    |> render_submit()

    lv
  end

  defp code_params(code) do
    digits = code |> String.graphemes() |> Enum.with_index()
    %{"verification_code" => Map.new(digits, fn {d, i} -> {"#{i}", d} end)}
  end

  defp submit_code(lv, code),
    do: lv |> element("#login_code_form") |> render_submit(code_params(code))

  defp stored_code do
    Repo.one!(
      from c in VerificationCode,
        where: like(c.code_type, "login:%"),
        select: c.code
    )
  end

  defp code_failures(email) do
    Repo.all(
      from e in AuthEvent,
        where: e.email_attempted == ^email,
        where: e.event_type == "login_failure"
    )
  end

  defp finish(lv, conn) do
    form = element(lv, "#login_code_complete_form")
    assert render(form) =~ "phx-trigger-action"
    follow_trigger_action(form(lv, "#login_code_complete_form"), conn)
  end

  defp sign_in_with_code(conn, user, path \\ ~p"/users/log-in") do
    lv = request_code(conn, user.email, path)
    submit_code(lv, stored_code())
    finish(lv, conn)
  end

  defp open_set_password(conn) do
    {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")
    lv
  end

  defp save_password(lv, password) do
    lv
    |> form("#set_password_form",
      user: %{password: password, password_confirmation: password}
    )
    |> render_submit()
  end

  defp open_passkey_registration(conn) do
    {:ok, lv, _html} = live(conn, ~p"/users/settings/passkeys/new")
    hook = element(lv, "#passkey-registration")
    render_hook(hook, "passkey_support_detected", %{"supported" => true})
    lv |> element("button[phx-click='create_passkey']") |> render_click()

    assert_push_event(lv, "create_registration_challenge", %{options: options})
    {lv, options}
  end

  defp finish_passkey({lv, options}) do
    lv
    |> element("#passkey-registration")
    |> render_hook("verify_registration", registration_response(options))
  end

  # What a browser sends for a new passkey, without attestation.
  defp registration_response(options) do
    credential_id = :crypto.strong_rand_bytes(16)

    {<<4, x::binary-32, y::binary-32>>, _} =
      :crypto.generate_key(:ecdh, :secp256r1)

    bytes = &%CBOR.Tag{tag: :bytes, value: &1}

    public_key =
      CBOR.encode(%{1 => 2, 3 => -7, -1 => 1, -2 => bytes.(x), -3 => bytes.(y)})

    # Flags: user present, user verified, credential data included.
    auth_data =
      :crypto.hash(:sha256, options[:rp][:id]) <>
        <<0x45, 0::32, 0::128, 16::16>> <> credential_id <> public_key

    attestation =
      CBOR.encode(%{
        "fmt" => "none",
        "attStmt" => %{},
        "authData" => bytes.(auth_data)
      })

    client_data =
      Jason.encode!(%{
        type: "webauthn.create",
        challenge: options[:challenge],
        origin: Application.get_env(:wax_, :origin)
      })

    id = Base.url_encode64(credential_id, padding: false)

    %{
      "id" => id,
      "rawId" => id,
      "type" => "public-key",
      "response" => %{
        "attestationObject" => Base.url_encode64(attestation, padding: false),
        "clientDataJSON" => Base.url_encode64(client_data, padding: false)
      }
    }
  end

  defp never_asked_for_passkey(user) do
    user
    |> Ecto.Changeset.change(passkey_prompt_dismissed_at: nil)
    |> Repo.update!()
  end

  defp needs_onboarding(user) do
    user
    |> Ecto.Changeset.change(post_migration_onboarding_completed_at: nil)
    |> Repo.update!()
  end

  defp open_passkey_prompt(conn) do
    assert redirected_to(conn) == ~p"/users/add-passkey"
    {:ok, lv, _html} = live(recycle(conn), ~p"/users/add-passkey")

    lv
    |> element("#passkey-registration")
    |> render_hook("passkey_support_detected", %{"supported" => true})

    lv
  end

  defp click_create_passkey(lv) do
    lv |> element("button[phx-click='create_passkey']") |> render_click()
  end

  defp without_password(user) do
    user
    |> Ecto.Changeset.change(hashed_password: nil, password_set_at: nil)
    |> Repo.update!()
  end

  describe "email step" do
    test "asks for the email only, with the code as the default action", %{
      conn: conn
    } do
      {:ok, lv, html} = live(conn, ~p"/users/log-in")

      assert has_element?(lv, "#login_email_form #login-email-code-button")
      refute has_element?(lv, "input[type='password']")

      {code_pos, _} = :binary.match(html, ~s(id="login-email-code-button"))

      {password_pos, _} =
        :binary.match(html, ~s(id="login-use-password-button"))

      assert code_pos < password_pos
    end

    test "rejects a malformed email without leaving the step", %{conn: conn} do
      lv = request_code(conn, "not an email")

      assert has_element?(lv, "#login_email_form")
      assert Repo.aggregate(VerificationCode, :count) == 0
    end

    test "'Use password instead' carries the typed email and sends no code", %{
      conn: conn,
      user: user
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      lv
      |> form("#login_email_form", user: %{email: user.email})
      |> render_submit(%{"intent" => "password"})

      assert has_element?(lv, "#login_form #user_email[value='#{user.email}']")
      assert Repo.aggregate(VerificationCode, :count) == 0
    end

    test "'Use password instead' works with no email typed", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      lv
      |> form("#login_email_form", user: %{email: ""})
      |> render_submit(%{"intent" => "password"})

      assert has_element?(lv, "#login_form")
    end
  end

  describe "code step" do
    test "looks the same whether or not the account exists", %{
      conn: conn,
      user: user
    } do
      for email <- [user.email, "nobody@example.com"] do
        lv = request_code(conn, email)
        assert has_element?(lv, "#login_code_form")
        assert has_element?(lv, "#login-use-password-link")

        assert submit_code(lv, "123123") =~ "That code isn&#39;t right"
      end
    end

    test "survives a reload without sending another email", %{
      conn: conn,
      user: user
    } do
      lv = request_code(conn, user.email)
      code = stored_code()

      {:ok, reloaded, _html} = live(conn, assert_patch(lv))

      assert has_element?(reloaded, "#login_code_form")
      assert stored_code() == code
      submit_code(reloaded, code)
      assert redirected_to(finish(reloaded, conn)) == ~p"/"
    end

    test "does not put the email in the URL", %{conn: conn, user: user} do
      path = conn |> request_code(user.email) |> assert_patch()

      refute URI.decode(path) =~ user.email
    end

    test "a tampered attempt falls back to the email step", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in?step=code&attempt=nope")

      assert has_element?(lv, "#login_email_form")
    end

    test "an incomplete code is not counted as a guess", %{
      conn: conn,
      user: user
    } do
      lv = request_code(conn, user.email)
      assert submit_code(lv, "123") =~ "Enter all 6 digits"

      assert Repo.one!(from c in VerificationCode, select: c.failed_attempts) ==
               0
    end

    test "records each wrong code, then cancels it after five", %{
      conn: conn,
      user: user
    } do
      lv = request_code(conn, user.email)
      wrong = if stored_code() == "111111", do: "222222", else: "111111"
      for _ <- 1..4, do: submit_code(lv, wrong)

      assert submit_code(lv, wrong) =~ "Too many wrong codes"

      failures = code_failures(user.email)

      assert Enum.frequencies_by(failures, & &1.failure_reason) == %{
               "invalid_credentials" => 4,
               "too_many_attempts" => 1
             }

      assert Enum.all?(failures, &(&1.metadata["auth_method"] == "email_code"))
    end

    test "records wrong codes the same way for an unknown email", %{conn: conn} do
      lv = request_code(conn, "nobody@example.com")
      submit_code(lv, "111111")

      assert [%{failure_reason: "invalid_credentials"}] =
               code_failures("nobody@example.com")
    end

    test "records an expired code", %{conn: conn, user: user} do
      lv = request_code(conn, user.email)
      code = stored_code()

      Repo.update_all(VerificationCode,
        set: [expires_at: DateTime.add(DateTime.utc_now(:second), -1)]
      )

      assert submit_code(lv, code) =~ "no longer valid"

      assert [%{failure_reason: "code_expired"}] = code_failures(user.email)
    end

    test "records the browser behind a wrong code", %{conn: conn, user: user} do
      agent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " <>
          "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

      lv =
        conn
        |> put_req_header("user-agent", agent)
        |> request_code(user.email)

      submit_code(
        lv,
        if(stored_code() == "111111", do: "222222", else: "111111")
      )

      assert [%{user_agent: ^agent, browser: "Chrome", device_type: "desktop"}] =
               code_failures(user.email)
    end

    test "the resend link waits out the cooldown on the server too", %{
      conn: conn,
      user: user
    } do
      lv = request_code(conn, user.email)
      refute has_element?(lv, "#login-code-resend a")

      render_hook(lv, "resend_timer_expired", %{"type" => "email"})
      assert has_element?(lv, "#login-code-resend a")

      lv |> element("#login-code-resend a") |> render_click()
      refute has_element?(lv, "#login-code-resend a")
    end

    test "'Use password instead' keeps the email", %{conn: conn, user: user} do
      lv = request_code(conn, user.email)
      lv |> element("#login-use-password-link") |> render_click()

      assert has_element?(lv, "#login_form #user_email[value='#{user.email}']")
    end
  end

  describe "signing in" do
    test "logs the member in and records the method", %{conn: conn, user: user} do
      conn = sign_in_with_code(conn, user)

      assert redirected_to(conn) == ~p"/"
      assert get_session(conn, :user_token)

      assert %{metadata: %{"auth_method" => "email_code"}} =
               Repo.get_by!(AuthEvent,
                 user_id: user.id,
                 event_type: "login_success"
               )
    end

    test "returns to where the member was headed", %{conn: conn, user: user} do
      conn =
        sign_in_with_code(
          conn,
          user,
          ~p"/users/log-in?redirect_to=/bookings/tahoe"
        )

      assert redirected_to(conn) == "/bookings/tahoe"
    end

    test "does not start the step-up window", %{conn: conn, user: user} do
      conn = sign_in_with_code(conn, user)

      assert get_session(conn, :email_code_verified_at)
      refute get_session(conn, :reauth_verified_at)
    end

    test "verifies the email and drops a password that was never confirmed", %{
      conn: conn
    } do
      user =
        user_fixture()
        |> Ecto.Changeset.change(email_verified_at: nil, password_set_at: nil)
        |> Repo.update!()

      sign_in_with_code(conn, user)

      user = Accounts.get_user!(user.id)
      assert user.email_verified_at
      refute user.hashed_password
    end

    test "keeps the password of an already verified account with no password_set_at",
         %{conn: conn, user: user} do
      user
      |> Ecto.Changeset.change(password_set_at: nil)
      |> Repo.update!()

      sign_in_with_code(conn, user)

      assert Accounts.user_has_password_in_db?(user)
    end

    test "refuses an account that is not active", %{conn: conn, user: user} do
      user |> Ecto.Changeset.change(state: :suspended) |> Repo.update!()

      conn = sign_in_with_code(conn, user)

      assert redirected_to(conn) == ~p"/users/log-in"
      refute get_session(conn, :user_token)

      assert [
               %{
                 failure_reason: "account_state_restriction",
                 metadata: %{"auth_method" => "email_code"}
               }
             ] = code_failures(user.email)
    end

    test "shows as an email code in the member's login history", %{
      conn: conn,
      user: user
    } do
      conn = sign_in_with_code(conn, user)

      {:ok, lv, _html} = live(recycle(conn), ~p"/users/settings/security")

      assert render_async(lv, 5000) =~ "Email code"
    end

    test "the completion endpoint rejects a used or made-up token", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_email_code_login_token(user)

      first =
        post_token_login(conn, ~p"/users/log-in/code", %{"token" => token})

      assert get_session(first, :user_token)

      for bad <- [token, "nope"] do
        again =
          post_token_login(build_conn(), ~p"/users/log-in/code", %{
            "token" => bad
          })

        assert redirected_to(again) =~ "/users/log-in"
        refute get_session(again, :user_token)
      end
    end
  end

  describe "asking for a password" do
    test "asks on the first code sign-in, then forwards when skipped", %{
      conn: conn,
      user: user
    } do
      conn =
        sign_in_with_code(
          conn,
          without_password(user),
          ~p"/users/log-in?redirect_to=/bookings/tahoe"
        )

      assert redirected_to(conn) == ~p"/users/set-password"

      {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")
      assert has_element?(lv, "#set-password-skip-link[href='/bookings/tahoe']")
    end

    test "does not send skip back to the password prompt", %{
      conn: conn,
      user: user
    } do
      conn =
        sign_in_with_code(
          conn,
          without_password(user),
          ~p"/users/log-in?redirect_to=/users/set-password"
        )

      assert redirected_to(conn) == ~p"/users/set-password"

      {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")
      assert has_element?(lv, "#set-password-skip-link[href='/']")
    end

    test "does not ask again on later code sign-ins", %{conn: conn, user: user} do
      user = without_password(user)
      sign_in_with_code(conn, user)
      Repo.delete_all(VerificationCode)

      conn = sign_in_with_code(build_conn(), user)
      assert redirected_to(conn) == ~p"/"
    end

    test "saves the password, keeps the session and continues", %{
      conn: conn,
      user: user
    } do
      conn = sign_in_with_code(conn, without_password(user))
      {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")
      password = "a brand new password 1"

      lv
      |> form("#set_password_form",
        user: %{password: password, password_confirmation: password}
      )
      |> render_submit()

      assert_redirect(lv, ~p"/")
      assert Accounts.get_user_by_email_and_password(user.email, password)

      assert Accounts.get_user_by_session_token(get_session(conn, :user_token))
    end

    test "does not replace a password added in another tab", %{
      conn: conn,
      user: user
    } do
      conn = sign_in_with_code(conn, without_password(user))
      [tab_a, tab_b] = for _ <- 1..2, do: open_set_password(conn)

      save_password(tab_a, "the first password 1")
      save_password(tab_b, "the second password 2")

      assert_redirect(tab_b, ~p"/")

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "the first password 1"
             )
    end

    test "shows validation errors", %{conn: conn, user: user} do
      conn = sign_in_with_code(conn, without_password(user))
      {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")

      lv
      |> form("#set_password_form",
        user: %{password: "short", password_confirmation: "short"}
      )
      |> render_submit()

      assert has_element?(lv, "#set_password_form")
      refute Accounts.user_has_password_in_db?(user)
    end

    test "is closed to other sign-ins, stale sign-ins and accounts with a password",
         %{conn: conn, user: user} do
      now = System.system_time(:second)
      passwordless = without_password(user_fixture())

      for {member, session} <- [
            {passwordless, %{reauth_verified_at: now}},
            {passwordless, %{email_code_verified_at: now - 301}},
            {user, %{email_code_verified_at: now}}
          ] do
        conn = conn |> log_in_user(member) |> init_test_session(session)

        assert {:error, {:redirect, %{to: "/"}}} =
                 live(conn, ~p"/users/set-password")
      end
    end
  end

  describe "asking for a passkey" do
    setup %{user: user} do
      {:ok, user: never_asked_for_passkey(user)}
    end

    test "asks on the first code sign-in, then forwards when skipped", %{
      conn: conn,
      user: user
    } do
      lv =
        conn
        |> sign_in_with_code(
          user,
          ~p"/users/log-in?redirect_to=/bookings/tahoe"
        )
        |> open_passkey_prompt()

      assert has_element?(lv, "#add-passkey-skip-link[href='/bookings/tahoe']")
      refute has_element?(lv, "#reauth-modal")
    end

    test "does not ask again on later code sign-ins", %{conn: conn, user: user} do
      sign_in_with_code(conn, user)
      Repo.delete_all(VerificationCode)

      conn = sign_in_with_code(build_conn(), user)
      assert redirected_to(conn) == ~p"/"
    end

    test "does not ask a member who has one or said later", %{conn: conn} do
      with_passkey = user_fixture()
      passkey_fixture(with_passkey)
      {:ok, dismissed} = Accounts.dismiss_passkey_prompt(user_fixture())

      for member <- [with_passkey, dismissed] do
        {:ok, member} = Accounts.mark_email_verified(member)
        assert redirected_to(sign_in_with_code(conn, member)) == ~p"/"
        Repo.delete_all(VerificationCode)
      end
    end

    test "comes before the password, so neither needs confirming", %{
      conn: conn,
      user: user
    } do
      conn = sign_in_with_code(conn, without_password(user))
      lv = open_passkey_prompt(conn)

      assert has_element?(
               lv,
               "#add-passkey-skip-link[href='/users/set-password']"
             )

      click_create_passkey(lv)

      assert_push_event(lv, "create_registration_challenge", %{options: options})

      finish_passkey({lv, options})

      assert_redirect(lv, ~p"/users/set-password")
      assert [_passkey] = Accounts.get_user_passkeys(user)

      {:ok, lv, _html} = live(recycle(conn), ~p"/users/set-password")
      assert has_element?(lv, "#set_password_form")
    end

    test "a member with a password confirms with it first", %{
      conn: conn,
      user: user
    } do
      lv = conn |> sign_in_with_code(user) |> open_passkey_prompt()

      click_create_passkey(lv)
      assert has_element?(lv, "#reauth-modal")
      refute_push_event(lv, "create_registration_challenge", %{})

      lv |> element("button[phx-click='cancel_reauth']") |> render_click()
      render(lv)
      refute has_element?(lv, "#reauth-modal")
      assert has_element?(lv, "#add-passkey-skip-link")

      # Cancelling must not count as having confirmed.
      click_create_passkey(lv)
      assert has_element?(lv, "#reauth-modal")

      lv
      |> element("#reauth_password_form")
      |> render_submit(%{"password" => valid_user_password()})

      render(lv)
      click_create_passkey(lv)

      assert_push_event(lv, "create_registration_challenge", %{options: options})

      finish_passkey({lv, options})

      assert_redirect(lv, ~p"/")
      assert [_passkey] = Accounts.get_user_passkeys(user)
    end

    test "a crafted event cannot skip that confirmation", %{
      conn: conn,
      user: user
    } do
      lv = conn |> sign_in_with_code(user) |> open_passkey_prompt()

      lv
      |> element("#passkey-registration")
      |> render_hook("verify_registration", %{})

      assert has_element?(lv, "#reauth-modal")
      assert Accounts.get_user_passkeys(user) == []
    end

    test "moves on when the device has no passkey support", %{
      conn: conn,
      user: user
    } do
      conn = sign_in_with_code(conn, user)
      {:ok, lv, _html} = live(recycle(conn), ~p"/users/add-passkey")

      lv
      |> element("#passkey-registration")
      |> render_hook("passkey_support_detected", %{"supported" => false})

      assert_redirect(lv, ~p"/")
    end

    test "is not asked twice when already on the way to add one", %{
      conn: conn,
      user: user
    } do
      lv =
        conn
        |> sign_in_with_code(
          user,
          ~p"/users/log-in?redirect_to=/users/settings/passkeys/new"
        )
        |> open_passkey_prompt()

      assert has_element?(
               lv,
               "#add-passkey-skip-link[href='/users/settings/security']"
             )
    end

    test "does not send skip back to the passkey prompt", %{
      conn: conn,
      user: user
    } do
      lv =
        conn
        |> sign_in_with_code(
          user,
          ~p"/users/log-in?redirect_to=/users/add-passkey"
        )
        |> open_passkey_prompt()

      assert has_element?(lv, "#add-passkey-skip-link[href='/']")
    end
  end

  describe "post-migration onboarding" do
    setup %{user: user} do
      user = user |> never_asked_for_passkey() |> without_password()
      {:ok, user: needs_onboarding(user)}
    end

    test "comes first, with nothing asked on the way", %{conn: conn, user: user} do
      conn = sign_in_with_code(conn, user)
      assert redirected_to(conn) == ~p"/onboarding"
      refute get_session(conn, :add_passkey_return_to)
      refute get_session(conn, :set_password_return_to)

      for path <- [~p"/users/add-passkey", ~p"/users/set-password"] do
        assert {:error, {:redirect, %{to: "/onboarding"}}} =
                 live(recycle(conn), path)
      end
    end

    test "leaves both questions for the next code sign-in", %{
      conn: conn,
      user: user
    } do
      sign_in_with_code(conn, user)
      Repo.delete_all(VerificationCode)
      # That sign-in was a while ago, and onboarding is now done.
      hour_ago = DateTime.add(DateTime.utc_now(:second), -3600)
      Repo.update_all(AuthEvent, set: [inserted_at: hour_ago])
      {:ok, user} = Accounts.complete_post_migration_onboarding(user)

      conn = sign_in_with_code(build_conn(), user)
      lv = open_passkey_prompt(conn)

      assert has_element?(
               lv,
               "#add-passkey-skip-link[href='/users/set-password']"
             )

      Repo.delete_all(VerificationCode)
      conn = sign_in_with_code(build_conn(), user)
      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "code-only members and sensitive changes" do
    test "may add a first passkey right after signing in with a code", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> log_in_user(without_password(user))
        |> init_test_session(%{
          email_code_verified_at: System.system_time(:second)
        })

      {:ok, lv, _html} = live(conn, ~p"/users/settings/passkeys/new")
      assert has_element?(lv, "#passkey-registration")
    end

    test "can finish only one passkey when two tabs both started", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> log_in_user(without_password(user))
        |> init_test_session(%{
          email_code_verified_at: System.system_time(:second)
        })

      {lv_a, _} = tab_a = open_passkey_registration(conn)
      {lv_b, _} = tab_b = open_passkey_registration(conn)

      finish_passkey(tab_a)
      refute has_element?(lv_a, "#reauth-modal")
      assert [_first] = Accounts.get_user_passkeys(user)

      finish_passkey(tab_b)
      assert has_element?(lv_b, "#reauth-modal")
      assert [_first] = Accounts.get_user_passkeys(user)
    end

    test "can confirm with a password another tab just added", %{
      conn: conn,
      user: user
    } do
      user = without_password(user)

      conn =
        conn
        |> log_in_user(user)
        |> init_test_session(%{
          email_code_verified_at: System.system_time(:second)
        })

      {lv, _} = tab = open_passkey_registration(conn)
      password = "added in another tab 1"

      {:ok, _} =
        Accounts.set_user_initial_password(user, %{"password" => password},
          keep_session_token: get_session(conn, :user_token)
        )

      finish_passkey(tab)
      assert Accounts.get_user_passkeys(user) == []

      lv
      |> element("#reauth_password_form")
      |> render_submit(%{"password" => password})

      render(lv)
      refute has_element?(lv, "#reauth-modal")
      assert has_element?(lv, "#passkey-registration")
    end

    test "are told how to proceed once that window has passed", %{
      conn: conn,
      user: user
    } do
      conn = log_in_user(conn, without_password(user))

      {:ok, lv, _html} = live(conn, ~p"/users/settings/passkeys/new")
      assert has_element?(lv, "#reauth-sign-in-again-link")
      refute has_element?(lv, "button[phx-click='reauth_with_passkey']")
    end

    test "a code does not replace confirmation when there is a password or passkey",
         %{conn: conn, user: user} do
      with_passkey = without_password(user_fixture())
      passkey_fixture(with_passkey)

      for member <- [user, with_passkey] do
        conn =
          conn
          |> log_in_user(member)
          |> init_test_session(%{
            email_code_verified_at: System.system_time(:second)
          })

        {:ok, lv, _html} = live(conn, ~p"/users/settings/passkeys/new")
        assert has_element?(lv, "#reauth-modal")
      end
    end
  end
end
