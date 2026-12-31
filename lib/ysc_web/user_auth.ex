defmodule YscWeb.UserAuth do
  @moduledoc """
  Authentication and authorization functions for web requests.

  Handles user sign-in, sign-out, session management, and authentication plugs.
  """
  use YscWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Ysc.Accounts
  alias Ysc.Accounts.AuthService
  alias Ysc.Accounts.Membership
  alias Ysc.Accounts.MembershipCache
  alias YscWeb.AccountSetupAccess
  alias YscWeb.Authorization

  # Make the remember me cookie valid for 60 days.
  # If you want bump or reduce this value, also change
  # the token expiry itself in UserToken.
  @max_age 60 * 60 * 24 * 60
  @remember_me_cookie "_ysc_web_user_remember_me"

  defp remember_me_options do
    # In production (no code_reloader), use secure cookie; in dev allow HTTP
    secure = Application.get_env(:ysc, YscWeb.Endpoint)[:code_reloader] != true

    [
      sign: true,
      max_age: @max_age,
      same_site: "Lax",
      http_only: true,
      secure: secure
    ]
  end

  @doc """
  Logs the user in.

  It renews the session ID and clears the whole session
  to avoid fixation attacks. See the renew_session
  function to customize this behaviour.

  It also sets a `:live_socket_id` key in the session,
  so LiveView sessions are identified and automatically
  disconnected on sign out. The line can be safely removed
  if you are not using LiveView.
  """
  def log_in_user(
        conn,
        user,
        params \\ %{},
        redirect_to \\ nil,
        mobile_redirect_uri \\ nil,
        code_challenge \\ nil
      ) do
    token = Accounts.generate_user_session_token(user)
    user_return_to = get_session(conn, :user_return_to)

    # Validate redirect_to if provided
    validated_redirect =
      cond do
        redirect_to && valid_internal_redirect?(redirect_to) ->
          redirect_to

        user_return_to && valid_internal_redirect?(user_return_to) ->
          user_return_to

        true ->
          nil
      end

    conn =
      conn
      |> renew_session()
      |> put_token_in_session(token)
      |> put_session(
        verified_at_session_key(params),
        DateTime.utc_now() |> DateTime.to_unix()
      )
      |> maybe_write_remember_me_cookie(token, params)

    # Log sign-in after session is set so auth_events.session_id is populated (for "Current session" on Security page)
    AuthService.log_login_success(user, conn, params)

    if mobile_redirect_uri && valid_mobile_redirect_uri?(mobile_redirect_uri) &&
         valid_code_challenge?(code_challenge) do
      # Hand off to the mobile app instead of the normal web redirect: a
      # one-time code proves to the app's backend that this browser just
      # completed a real login (same rationale as the passkey_login token),
      # rather than handing the app a session cookie or long-lived token
      # directly inside a URL that ends up in browser/OS history. Requiring
      # (and binding the code to) a code_challenge closes the gap a bare
      # code would leave open — see build_mobile_redirect_token/2.
      code = Accounts.generate_mobile_redirect_token(user, code_challenge)
      send_mobile_app_handoff(conn, mobile_redirect_uri, code)
    else
      destination = post_login_redirect(user, conn, validated_redirect)
      {conn, path} = add_first_sign_in_prompts(conn, params, destination)
      redirect(conn, to: path)
    end
  end

  # Puts the pages asking for a passkey and a password in front of `destination`.
  # The passkey comes first: once the account has a password, adding a passkey
  # requires confirming with it.
  #
  # Where each page leads is kept in the session, not the URL: destinations such
  # as /oauth/authorize carry nested URLs that valid_internal_redirect?/1 rejects
  # inside another path's query string.
  defp add_first_sign_in_prompts(conn, params, destination) do
    # Someone already headed for the add-a-passkey page is asked only once.
    destination =
      if params["ask_for_passkey"] &&
           destination == ~p"/users/settings/passkeys/new",
         do: ~p"/users/settings/security",
         else: destination

    # A signed-out visit to a first-sign-in prompt stores that path as
    # redirect_to. Sending skip back there would loop the same prompt.
    destination =
      if URI.parse(destination).path in [
           ~p"/users/add-passkey",
           ~p"/users/set-password"
         ],
         do: ~p"/",
         else: destination

    {conn, next} =
      if params["ask_for_password"],
        do:
          {put_session(conn, :set_password_return_to, destination),
           ~p"/users/set-password"},
        else: {conn, destination}

    if params["ask_for_passkey"],
      do:
        {put_session(conn, :add_passkey_return_to, next),
         ~p"/users/add-passkey"},
      else: {conn, next}
  end

  # An emailed code only proves inbox access, so it does not start the step-up
  # window that a password, passkey or OAuth sign-in does. It gets its own
  # timestamp, honoured only by recent_email_code_sign_in?/1 callers.
  defp verified_at_session_key(%{"method" => "email_code"}),
    do: :email_code_verified_at

  defp verified_at_session_key(_params), do: :reauth_verified_at

  # Post-login destination: onboarding wins over redirect_to / return_to, then account setup, etc.
  defp post_login_redirect(user, conn, validated_redirect) do
    cond do
      Accounts.needs_post_migration_onboarding?(user) ->
        ~p"/onboarding"

      validated_redirect ->
        validated_redirect

      true ->
        signed_in_path_for_user(user, conn)
    end
  end

  @doc """
  Renders the browser→native-app sign-in handoff page.

  Its only job is to deliver the one-time `code` to the app via
  `mobile_redirect_uri` (`ysc-admin://auth-callback` or an
  `https://…/app/auth-callback` App Link).

  Deliberately an HTML page, not `redirect(conn, external: …)`:

    * Chrome for Android silently drops an HTTP 3xx whose `Location` is a
      private-use scheme and never fires the intent.
    * It only hands *any* navigation (custom scheme or `https://` App Link)
      to the app when that navigation carries a real user activation — a
      server redirect has none.

  So the page tries `location.replace` on load (honoured on some browsers /
  once the App Link is verified) and, failing that, arms the very next tap
  or keypress anywhere on the page — a genuine user gesture Chrome *does*
  hand off — as well as offering a visible button.

  The inline `<script>` carries the request's CSP nonce; without it
  `script-src-elem` (no `'unsafe-inline'`) blocks it.

  `code` is interpolated into an `href` and a JS string literal unescaped,
  so **callers must pass only a real one-time code** (unpadded URL-safe
  Base64 — `[A-Za-z0-9_-]`). The minted-token call sites satisfy this
  inherently; `UserSessionController.app_auth_callback/2`, which forwards a
  query-string value, validates the charset first. `mobile_redirect_uri` is
  a `valid_mobile_redirect_uri?/1` allowlist entry and `nonce` is Base64 —
  neither can break out of the markup.
  """
  # sobelow_skip ["XSS.SendResp"]
  def send_mobile_app_handoff(conn, mobile_redirect_uri, code) do
    app_url = "#{mobile_redirect_uri}?code=#{code}"
    nonce = conn.assigns[:csp_nonce] || ""

    body = """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="robots" content="noindex, nofollow" />
        <title>Opening the YSC Admin app…</title>
        <style>
          body {
            font-family: system-ui, -apple-system, sans-serif;
            margin: 0;
            padding: 2.5rem 1.5rem;
            text-align: center;
            color: #18181b;
          }
          p { font-size: 1rem; line-height: 1.5; }
          a.button {
            display: inline-block;
            margin-top: 1.25rem;
            padding: 0.85rem 1.4rem;
            min-height: 44px;
            background: #1d4ed8;
            color: #fff;
            font-weight: 600;
            border-radius: 0.375rem;
            text-decoration: none;
          }
        </style>
      </head>
      <body>
        <p>Opening the YSC Admin app…</p>
        <p>
          <a class="button" id="open-app" href="#{app_url}">
            Open the YSC Admin app
          </a>
        </p>
        <script nonce="#{nonce}">
          (function () {
            var url = "#{app_url}";
            function go() { window.location.replace(url); }
            // Best effort on load — most mobile browsers gate an external
            // app launch behind a user gesture and ignore this.
            go();
            // The next tap / keypress anywhere is a real gesture the
            // browser will hand off to the app.
            document.addEventListener("click", go, { once: true, capture: true });
            document.addEventListener("keydown", go, { once: true, capture: true });
          })();
        </script>
      </body>
    </html>
    """

    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("referrer-policy", "no-referrer")
    # The body embeds a live one-time code — keep it out of the browser
    # (and any shared/back-forward) cache.
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, body)
    |> halt()
  end

  # Default signed-in path when no explicit redirect_to / user_return_to is provided.
  defp signed_in_path_for_user(user, conn) do
    cond do
      Accounts.needs_post_migration_onboarding?(user) ->
        ~p"/onboarding"

      is_nil(user.email_verified_at) ->
        AccountSetupAccess.setup_path(user.id)

      user.state == :pending_approval ->
        ~p"/pending-review"

      true ->
        signed_in_path(conn)
    end
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, remember_me_options())
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after sign in/sign out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn) do
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn) do
    # Preserve just_logged_in flag through session renewal
    just_logged_in = get_session(conn, :just_logged_in)

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> then(fn conn ->
      if just_logged_in do
        put_session(conn, :just_logged_in, just_logged_in)
      else
        conn
      end
    end)
  end

  @doc """
  Returns the LiveView socket topic ID for a session given its encoded session ID
  (Base64, as stored in auth_events). Used when revoking a session so we can
  broadcast "disconnect" and close any persistent LiveView connections for that session.
  """
  def live_socket_id_from_encoded_session(encoded_session_id)
      when is_binary(encoded_session_id) do
    case Base.decode64(encoded_session_id) do
      {:ok, token} -> "users_sessions:#{Base.url_encode64(token)}"
      :error -> nil
    end
  end

  def live_socket_id_from_encoded_session(_), do: nil

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn, redirect_to \\ nil) do
    redirect_path =
      if redirect_to && valid_internal_redirect?(redirect_to) do
        redirect_to
      else
        ~p"/"
      end

    conn
    |> drop_user_session()
    |> redirect(to: redirect_path)
  end

  @doc """
  Clears the authenticated session and remember-me cookie without redirecting.

  Used by first-party OAuth logout where the browser is then sent to an
  allowlisted external `post_logout_redirect_uri`.
  """
  def drop_user_session(conn) do
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      YscWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session()
    |> delete_resp_cookie(@remember_me_cookie)
  end

  @doc """
  Authenticates the user by looking into the session
  and remember me token.
  """
  def fetch_current_user(conn, _opts) do
    {user_token, conn} = ensure_user_token(conn)

    user_from_token =
      user_token && Accounts.get_user_by_session_token(user_token)

    impersonated_user_id = get_session(conn, :impersonated_user_id)
    original_admin_id = get_session(conn, :original_admin_id)

    {current_user, impersonating?, conn} =
      apply_impersonation(
        conn,
        user_from_token,
        impersonated_user_id,
        original_admin_id
      )

    conn =
      conn
      |> assign(:impersonating?, impersonating?)
      |> assign(
        :original_admin_id,
        if(impersonating?, do: get_session(conn, :original_admin_id))
      )

    if current_user do
      active_membership = MembershipCache.get_active_membership(current_user)

      conn
      |> assign(:current_membership, active_membership)
      |> assign(:active_membership?, active_membership != nil)
      |> assign(
        :had_membership?,
        lapsed_membership?(current_user, active_membership)
      )
      |> assign(
        :member_perks,
        member_perks(current_user, List.first(conn.path_info) == "admin")
      )
    else
      conn
      |> assign(:current_membership, nil)
      |> assign(:active_membership?, false)
      |> assign(:had_membership?, false)
      |> assign(:member_perks, nil)
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, put_token_in_session(conn, token)}
      else
        {nil, conn}
      end
    end
  end

  @doc """
  Handles mounting and authenticating the current_user in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_user` - Assigns current_user
      to socket assigns based on user_token, or nil if
      there's no user_token or no matching user.

    * `:ensure_authenticated` - Authenticates the user from the session,
      and assigns the current_user to socket assigns based
      on user_token.
      Redirects to sign-in page if there's no signed-in user.

    * `:redirect_if_user_is_authenticated` - Authenticates the user from the session.
      Redirects to signed_in_path if there's a signed-in user.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the current_user:

      defmodule YscWeb.PageLive do
        use YscWeb, :live_view

        on_mount {YscWeb.UserAuth, :mount_current_user}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{YscWeb.UserAuth, :ensure_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_user, _params, session, socket) do
    socket = mount_current_user(socket, session)
    {:cont, mount_current_membership(socket, session)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)
    socket = mount_current_membership(socket, session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "You must sign in to access this page.",
          title: "Sign in required"
        )
        |> Phoenix.LiveView.redirect(to: ~p"/users/log-in")

      {:halt, socket}
    end
  end

  def on_mount(:ensure_admin, _params, session, socket) do
    socket = mount_current_user(socket, session)
    socket = mount_current_membership(socket, session)

    admin_user =
      socket.assigns[:real_current_user] || socket.assigns.current_user

    if Authorization.can?(admin_user, :admin_panel_access) do
      {:cont,
       socket
       |> Phoenix.Component.assign(:admin_role, admin_user.role)
       |> Phoenix.Component.assign(:staff_user, admin_user)}
    else
      socket =
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "You do not have permission to access this page",
          title: "Access denied"
        )
        |> Phoenix.LiveView.redirect(to: ~p"/")

      {:halt, socket}
    end
  end

  def on_mount(:ensure_full_admin, _params, _session, socket) do
    admin_user =
      socket.assigns[:real_current_user] || socket.assigns.current_user

    if Authorization.can?(admin_user, :admin_panel_manage) do
      {:cont, socket}
    else
      socket =
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "You do not have permission to access this page",
          title: "Access denied"
        )
        |> Phoenix.LiveView.redirect(to: ~p"/admin")

      {:halt, socket}
    end
  end

  def on_mount(:ensure_active, _params, session, socket) do
    socket = mount_current_user(socket, session)
    socket = mount_current_membership(socket, session)

    user = socket.assigns.current_user

    if user && user.state == :active do
      {:cont, socket}
    else
      socket =
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "Your membership application is still under review. We'll email you when the board has made a decision.",
          title: "Account"
        )
        |> Phoenix.LiveView.redirect(to: ~p"/pending-review")

      {:halt, socket}
    end
  end

  def on_mount(:ensure_onboarding_complete, _params, _session, socket) do
    user = socket.assigns[:current_user]

    if user && Accounts.needs_post_migration_onboarding?(user) do
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/onboarding")}
    else
      {:cont, socket}
    end
  end

  @reauth_ttl_seconds 300

  def on_mount(:mount_reauth_session, _params, session, socket) do
    timestamp = session["reauth_verified_at"]

    # Compute the absolute expiry so handlers can re-check at action time
    # rather than relying on a boolean that was frozen at mount.
    expires_at =
      case timestamp do
        ts when is_integer(ts) -> ts + @reauth_ttl_seconds
        _ -> nil
      end

    verified =
      case expires_at do
        ts when is_integer(ts) -> ts > DateTime.utc_now() |> DateTime.to_unix()
        _ -> false
      end

    {:cont,
     socket
     |> Phoenix.Component.assign_new(:session_reauth_verified, fn ->
       verified
     end)
     |> Phoenix.Component.assign_new(:session_reauth_expires_at, fn ->
       expires_at
     end)
     |> Phoenix.Component.assign(
       :session_email_code_expires_at,
       email_code_expires_at(session)
     )}
  end

  # Note: unlike the redirect_if_user_is_authenticated/2 plug above, this
  # on_mount hook deliberately does NOT hand off to the mobile app —
  # Phoenix.LiveView.redirect/2 only allows http(s) external destinations
  # (raises ArgumentError for a custom scheme like ysc-admin://...), unlike
  # Phoenix.Controller.redirect/2 which the plug uses. In practice this
  # doesn't matter: on a fresh page load the plug (part of the router
  # pipeline) always runs first and halts before the LiveView ever mounts,
  # so this hook only fires the plain path here on a live socket reconnect
  # while already sitting on the login page — a rare case where falling
  # back to the normal signed-in page is an acceptable outcome.
  def on_mount(:redirect_if_user_is_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)
    socket = mount_current_membership(socket, session)

    if socket.assigns.current_user do
      {:halt, Phoenix.LiveView.redirect(socket, to: signed_in_path(socket))}
    else
      {:cont, socket}
    end
  end

  def on_mount(
        :redirect_if_user_is_authenticated_and_pending_approval,
        _params,
        session,
        socket
      ) do
    socket = mount_current_user(socket, session)
    socket = mount_current_membership(socket, session)

    if socket.assigns.current_user do
      if socket.assigns.current_user.state == "pending_approval" do
        {:halt,
         Phoenix.LiveView.redirect(socket, to: not_approved_path(socket))}
      else
        {:cont, socket}
      end
    else
      {:cont, socket}
    end
  end

  defp mount_current_user(socket, session) do
    user_token = session["user_token"]

    user_from_token =
      if user_token, do: Accounts.get_user_by_session_token(user_token)

    # Encode session token for comparison with auth_events.session_id (used on Security page)
    current_session_id =
      if is_binary(user_token), do: Base.encode64(user_token), else: nil

    impersonated_user_id = session["impersonated_user_id"]
    original_admin_id = session["original_admin_id"]

    {current_user, impersonating?} =
      resolve_impersonation(
        user_from_token,
        impersonated_user_id,
        original_admin_id
      )

    socket =
      socket
      |> Phoenix.Component.assign_new(:real_current_user, fn ->
        user_from_token
      end)
      |> Phoenix.Component.assign_new(:current_user, fn ->
        current_user
      end)
      |> Phoenix.Component.assign_new(:current_session_id, fn ->
        current_session_id
      end)
      |> Phoenix.Component.assign_new(:impersonating?, fn ->
        impersonating?
      end)
      |> Phoenix.Component.assign_new(:original_admin_id, fn ->
        if impersonating?, do: original_admin_id
      end)

    socket
  end

  # Finding 87: impersonation keys live in the signed session cookie, not the
  # DB token. After session revoke, suspend, or demotion, `user_from_token` is
  # nil or no longer a full admin — applying `:impersonated_user_id` anyway
  # would keep the cookie acting as the victim with no way to stop.
  defp apply_impersonation(
         conn,
         user_from_token,
         impersonated_user_id,
         original_admin_id
       ) do
    case resolve_impersonation(
           user_from_token,
           impersonated_user_id,
           original_admin_id
         ) do
      {impersonated, true} ->
        conn = assign(conn, :real_current_user, user_from_token)
        {impersonated, true, assign(conn, :current_user, impersonated)}

      {user, false} ->
        conn =
          if impersonated_user_id do
            conn
            |> delete_session(:impersonated_user_id)
            |> delete_session(:original_admin_id)
          else
            conn
          end

        {user, false, assign(conn, :current_user, user)}
    end
  end

  defp resolve_impersonation(real_user, impersonated_user_id, original_admin_id) do
    cond do
      is_nil(impersonated_user_id) ->
        {real_user, false}

      not impersonation_permitted?(real_user, original_admin_id) ->
        {real_user, false}

      true ->
        case Accounts.get_user(impersonated_user_id) do
          %{id: _} = impersonated -> {impersonated, true}
          nil -> {real_user, false}
        end
    end
  end

  defp impersonation_permitted?(
         %{id: admin_id} = real_user,
         original_admin_id
       )
       when not is_nil(original_admin_id) do
    Authorization.can?(real_user, :user_impersonate) and
      to_string(admin_id) == to_string(original_admin_id)
  end

  defp impersonation_permitted?(_real_user, _original_admin_id), do: false

  defp mount_current_membership(socket, _session) do
    socket =
      Phoenix.Component.assign_new(socket, :current_membership, fn ->
        if socket.assigns.current_user != nil do
          MembershipCache.get_active_membership(socket.assigns.current_user)
        end
      end)

    socket =
      Phoenix.Component.assign_new(socket, :had_membership?, fn ->
        # True when dues have lapsed (any past subscription, no active
        # membership). `get_active_membership/1` already wrote the sidecar, so
        # this is a cache hit — not a second subscriptions query. Used for
        # sitewide Renew vs Choose a membership copy.
        lapsed_membership?(
          socket.assigns.current_user,
          socket.assigns.current_membership
        )
      end)

    socket =
      Phoenix.Component.assign_new(socket, :member_perks, fn ->
        member_perks(socket.assigns.current_user, admin_view?(socket.view))
      end)

    Phoenix.Component.assign_new(socket, :active_membership?, fn ->
      socket.assigns.current_membership != nil
    end)
  end

  @doc """
  Reloads the navbar perks after ticket holds or entitlements change
  without remounting the LiveView.
  """
  def refresh_member_perks(socket) do
    Phoenix.Component.assign(
      socket,
      :member_perks,
      member_perks(socket.assigns[:current_user], admin_view?(socket.view))
    )
  end

  # Only the member navbar shows these, so admin pages skip the queries.
  defp member_perks(_user, true = _admin?), do: nil
  defp member_perks(user, false), do: Ysc.MemberPerks.for_user(user)

  defp admin_view?(view),
    do: view |> inspect() |> String.starts_with?("YscWeb.Admin")

  defp lapsed_membership?(user, active_membership)
       when not is_nil(user) and is_nil(active_membership) do
    MembershipCache.had_any_subscription?(user)
  end

  defp lapsed_membership?(_user, _active_membership), do: false

  @doc """
  Used for routes that require the user to not be authenticated.

  If the mobile app opened this page (mobile_redirect_uri present and valid)
  and the browser already had a signed-in staff session — e.g. a retry after
  an earlier successful login whose redirect back to the app didn't complete —
  we send the user to a CSRF-protected confirmation page instead of minting a
  handoff code on this GET.

  Minting on GET bound the one-time code to a `code_challenge` taken from the
  query string. PKCE only helps when the legitimate app created that
  challenge: `ysc-admin://` is a private-use scheme any installed app can
  register, so an attacker who opened a Custom Tab (Chrome cookie jar) with
  *their* challenge could redeem the handoff `code` themselves (Finding 49).
  Confirmation requires a first-party POST (`SameSite=Lax` session cookie).
  """
  def redirect_if_user_is_authenticated(conn, _opts) do
    user = conn.assigns[:real_current_user] || conn.assigns[:current_user]
    mobile_redirect_uri = valid_mobile_redirect_param(conn.params)
    code_challenge = valid_code_challenge_param(conn.params)

    cond do
      is_nil(user) ->
        conn

      mobile_staff_user?(user) && mobile_redirect_uri && code_challenge ->
        conn
        |> put_session(:mobile_handoff_uri, mobile_redirect_uri)
        |> put_session(:mobile_handoff_challenge, code_challenge)
        |> redirect(to: ~p"/users/log-in/mobile-handoff")
        |> halt()

      true ->
        conn
        |> redirect(to: signed_in_path(conn))
        |> halt()
    end
  end

  @doc """
  Completes the already-authenticated mobile-app handoff after a CSRF POST.

  Reads the redirect URI and PKCE challenge from the session (set by
  `redirect_if_user_is_authenticated/2`), not from the POST body, then mints
  the one-time code bound to that challenge.
  """
  def complete_mobile_handoff(conn) do
    user = conn.assigns[:real_current_user] || conn.assigns[:current_user]
    uri = get_session(conn, :mobile_handoff_uri)
    challenge = get_session(conn, :mobile_handoff_challenge)

    conn =
      conn
      |> delete_session(:mobile_handoff_uri)
      |> delete_session(:mobile_handoff_challenge)

    if mobile_staff_user?(user) && valid_mobile_redirect_uri?(uri) &&
         valid_code_challenge?(challenge) do
      code = Accounts.generate_mobile_redirect_token(user, challenge)
      send_mobile_app_handoff(conn, uri, code)
    else
      redirect(conn, to: signed_in_path(conn))
    end
  end

  @doc """
  Drops a pending mobile-app handoff and returns the user to the signed-in path.
  """
  def cancel_mobile_handoff(conn) do
    conn
    |> delete_session(:mobile_handoff_uri)
    |> delete_session(:mobile_handoff_challenge)
    |> redirect(to: signed_in_path(conn))
  end

  @doc """
  True when the session has a pending staff mobile-app handoff confirmation.
  """
  def mobile_handoff_pending?(conn) do
    user = conn.assigns[:real_current_user] || conn.assigns[:current_user]
    uri = get_session(conn, :mobile_handoff_uri)
    challenge = get_session(conn, :mobile_handoff_challenge)

    mobile_staff_user?(user) && valid_mobile_redirect_uri?(uri) &&
      valid_code_challenge?(challenge)
  end

  defp mobile_staff_user?(user),
    do: Authorization.can?(user, :admin_panel_access)

  # Pattern-matched directly on a plain map (rather than params["key"], which
  # uses the Access behaviour) so this safely returns nil for a
  # %Plug.Conn.Unfetched{} params struct (e.g. a conn built directly in a
  # test without going through the router's query-param-fetching plugs)
  # instead of raising.
  defp valid_mobile_redirect_param(%{"mobile_redirect_uri" => uri})
       when is_binary(uri) and uri != "" do
    if valid_mobile_redirect_uri?(uri), do: uri, else: nil
  end

  defp valid_mobile_redirect_param(_params), do: nil

  defp valid_code_challenge_param(%{"code_challenge" => challenge})
       when is_binary(challenge) and challenge != "" do
    if valid_code_challenge?(challenge), do: challenge, else: nil
  end

  defp valid_code_challenge_param(_params), do: nil

  @doc """
  Used for routes that require the user to be authenticated.

  If you want to enforce the user email is confirmed before
  they use the application at all, here would be a good place.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> YscWeb.Flash.put_toast(:error, "You must sign in to access this page.",
        title: "Sign in required"
      )
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log-in")
      |> halt()
    end
  end

  @doc """
  Used for routes that require the user to have completed post-migration onboarding.
  Redirects to /onboarding if the user still has pending onboarding.
  """
  def require_onboarding_complete(conn, _opts) do
    user = conn.assigns[:current_user]

    if user && Accounts.needs_post_migration_onboarding?(user) do
      conn
      |> redirect(to: ~p"/onboarding")
      |> halt()
    else
      conn
    end
  end

  def require_admin(conn, _opts) do
    user = conn.assigns[:real_current_user] || conn.assigns[:current_user]

    if Authorization.can?(user, :admin_panel_access) do
      conn
    else
      conn
      |> YscWeb.Flash.put_toast(
        :error,
        "You do not have permission to access this page.",
        title: "Access denied"
      )
      |> maybe_store_return_to()
      |> redirect(to: ~p"/")
      |> halt()
    end
  end

  def require_full_admin(conn, _opts) do
    user = conn.assigns[:real_current_user] || conn.assigns[:current_user]

    if Authorization.can?(user, :admin_panel_manage) do
      conn
    else
      conn
      |> YscWeb.Flash.put_toast(
        :error,
        "You do not have permission to access this page.",
        title: "Access denied"
      )
      |> redirect(to: ~p"/admin")
      |> halt()
    end
  end

  def require_approved(conn, _opts) do
    user = conn.assigns[:current_user]

    if user.state == :active do
      conn
    else
      conn
      |> YscWeb.Flash.put_toast(
        :error,
        "Your membership application is still under review. We'll email you when the board has made a decision.",
        title: "Account"
      )
      |> redirect(to: ~p"/pending-review")
      |> halt()
    end
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(
      :live_socket_id,
      "users_sessions:#{Base.url_encode64(token)}"
    )
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  defp signed_in_path(%Plug.Conn{} = conn) do
    if user = conn.assigns[:current_user] do
      cond do
        Accounts.needs_post_migration_onboarding?(user) -> ~p"/onboarding"
        user.state == :pending_approval -> ~p"/pending-review"
        true -> ~p"/"
      end
    else
      ~p"/"
    end
  end

  defp signed_in_path(socket) do
    if user = socket.assigns[:current_user] do
      cond do
        Accounts.needs_post_migration_onboarding?(user) -> ~p"/onboarding"
        user.state == :pending_approval -> ~p"/pending-review"
        true -> ~p"/"
      end
    else
      ~p"/"
    end
  end

  defp not_approved_path(_conn), do: ~p"/pending-review"

  # Paths that may include nested absolute URLs in the query string after login
  # (e.g. OAuth authorize `redirect_uri=https://…`). Everything else still rejects
  # `://` / `//` anywhere in the return_to value.
  @return_to_paths_allowing_nested_urls [
    "/oauth/authorize",
    "/oauth/query-console/authorize"
  ]

  @doc """
  Validates that a redirect URL is an internal path and not an external URL.

  This prevents open redirect vulnerabilities by ensuring redirects only go to
  paths within the application, not to external websites.

  Nested absolute URLs in the query string are rejected by default. A small
  allowlist of first-party OAuth authorize paths may include them (the
  destination still validates `redirect_uri` against its own client allowlist).

  ## Examples

      iex> valid_internal_redirect?("/events/123")
      true

      iex> valid_internal_redirect?("/users/settings")
      true

      iex> valid_internal_redirect?("https://evil.com")
      false

      iex> valid_internal_redirect?("//evil.com")
      false

      iex> valid_internal_redirect?("javascript:alert(1)")
      false
  """
  def valid_internal_redirect?(path) when is_binary(path) do
    normalized = repeatedly_percent_decode_redirect_target(path)

    if local_redirect_path_safe?(path) and local_redirect_path_safe?(normalized) do
      case URI.parse(normalized) do
        %URI{scheme: nil, host: nil, path: path_part} = uri
        when is_binary(path_part) and path_part != "" ->
          cond do
            not String.starts_with?(path_part, "/") ->
              false

            path_part in @return_to_paths_allowing_nested_urls ->
              # Allow nested URLs in the query; still forbid them in path/fragment.
              not dangerous_redirect_path_or_fragment?(path_part, uri.fragment)

            contains_dangerous_redirect_token?(normalized) ->
              false

            true ->
              true
          end

        %URI{scheme: scheme} when not is_nil(scheme) ->
          false

        %URI{host: host} when not is_nil(host) ->
          false

        _ ->
          false
      end
    else
      false
    end
  end

  def valid_internal_redirect?(_), do: false

  # Deep links the admin/volunteer mobile app may ask the web login page to
  # hand a successful login off to (see `log_in_user/6`). Deliberately a
  # strict allowlist of exact values, not a prefix/scheme check —
  # `valid_internal_redirect?/1` above is the wrong tool here since it rejects
  # any URI with a scheme by design (that's what makes it safe for
  # same-origin paths); a mobile deep link needs the opposite treatment.
  #
  # The `https://…/app/auth-callback` entries are Android App Links, verified
  # via `/.well-known/assetlinks.json` on each host — preferred, because a
  # verified App Link opened by a user tap goes straight to the app and
  # degrades to a real web page when the app isn't installed. The
  # `ysc-admin://` custom scheme is the fallback (older installs, iOS, and
  # local dev where the API host isn't https so an App Link is impossible).
  @allowed_mobile_redirect_uris [
    "ysc-admin://auth-callback",
    "https://ysc.org/app/auth-callback",
    "https://ysc-sandbox.fly.dev/app/auth-callback"
  ]

  @doc """
  Validates that a mobile app redirect URI is one of the known, exact deep
  links this app is allowed to hand a login off to.
  """
  def valid_mobile_redirect_uri?(uri) when is_binary(uri),
    do: uri in @allowed_mobile_redirect_uris

  def valid_mobile_redirect_uri?(_), do: false

  # A lowercase-hex SHA-256 digest (64 chars) — the mobile app's PKCE-style
  # code_challenge (see build_mobile_redirect_token/2). Not RFC 7636's
  # base64url encoding: this isn't a spec-compliant OAuth PKCE exchange,
  # just a same-shape verifier/challenge binding between this backend and
  # the one app that consumes it, so hex end-to-end avoids any base64url
  # padding/charset mismatch between the Elixir and JS sides.
  @code_challenge_pattern ~r/^[a-f0-9]{64}$/

  @doc """
  Validates that a mobile app's code_challenge is well-formed (a hex SHA-256
  digest) before it's persisted and bound to a mobile_redirect code.
  """
  def valid_code_challenge?(challenge) when is_binary(challenge),
    do: Regex.match?(@code_challenge_pattern, challenge)

  def valid_code_challenge?(_), do: false

  defp contains_dangerous_redirect_token?(value) do
    String.contains?(value, [
      "//",
      "javascript:",
      "data:",
      "vbscript:",
      "://",
      # Browsers strip ASCII tab/CR/LF when parsing a URL, so "/\t/evil.com"
      # becomes "//evil.com" client-side even though it lacks a literal "//"
      # here (CVE-2026-64941 / EEF-CVE-2026-64941 style bypass).
      "\t",
      "\n",
      "\r",
      # Browsers treat `\` as `/` when parsing special URLs, so "/\evil.com"
      # becomes the protocol-relative "//evil.com". Phoenix.Controller.redirect/2
      # already rejects a raw backslash, but encoded forms (`/%5cevil.com`) and
      # HTML `href` / LiveView `navigate` sinks still reach the browser
      # (Finding 77).
      "\\"
    ])
  end

  # Phoenix.URL.classify_local_path/1 is the same gate Controller.redirect/2
  # uses. Require it on both the caller-supplied string and the percent-decoded
  # form so `/%5cevil.com` cannot slip through as a "local" path.
  defp local_redirect_path_safe?(path) when is_binary(path) do
    Phoenix.URL.classify_local_path(path) == :ok
  end

  defp dangerous_redirect_path_or_fragment?(path_part, fragment) do
    contains_dangerous_redirect_token?(path_part <> (fragment || ""))
  end

  defp email_code_expires_at(%{"email_code_verified_at" => ts})
       when is_integer(ts),
       do: ts + @reauth_ttl_seconds

  defp email_code_expires_at(_session), do: nil

  @doc """
  Returns true when this session signed in with an emailed code in the last
  five minutes. Needs the `:mount_reauth_session` hook.

  This is weaker than step-up re-authentication. Only accept it for adding a
  first password or passkey to an account that has none: whoever controls the
  inbox could already do that through a password reset. Check that at the time of
  the change, not only at mount.
  """
  def recent_email_code_sign_in?(%Phoenix.LiveView.Socket{assigns: assigns}) do
    expires_at = assigns[:session_email_code_expires_at]

    not (assigns[:impersonating?] == true) and is_integer(expires_at) and
      expires_at > System.system_time(:second)
  end

  @doc """
  Clears OAuth re-authentication flags from the plug session.

  Removes keys set during sensitive flows when the user starts a normal OAuth
  sign-in or when a re-authentication attempt finishes or fails, so stale
  flags cannot affect later requests.
  """
  def clear_reauth_session(conn) do
    conn
    |> delete_session(:reauth_mode)
    |> delete_session(:reauth_return_to)
  end

  # Decode percent-encoding repeatedly so "%252f" (encoded "%2f") cannot hide protocol-relative URLs.
  defp repeatedly_percent_decode_redirect_target(path, iterations \\ 0)

  defp repeatedly_percent_decode_redirect_target(path, 12), do: path

  defp repeatedly_percent_decode_redirect_target(path, iterations) do
    decoded =
      try do
        URI.decode(path)
      rescue
        ArgumentError -> path
      end

    if decoded == path do
      path
    else
      repeatedly_percent_decode_redirect_target(decoded, iterations + 1)
    end
  end

  @doc """
  Checks if a membership is active.

  Returns `true` if the membership is active, `false` otherwise.

  ## Examples

      iex> membership_active?(nil)
      false

      iex> membership_active?(%{type: :lifetime})
      true

      iex> membership_active?(%Ysc.Subscriptions.Subscription{stripe_status: "active"})
      true
  """
  defdelegate membership_active?(membership), to: Membership, as: :active?

  @doc """
  Gets the plan type from a membership.

  Returns the plan ID as an atom (`:lifetime`, `:single`, `:family`, etc.) or `nil`.

  ## Examples

      iex> get_membership_plan_type(nil)
      nil

      iex> get_membership_plan_type(%{type: :lifetime})
      :lifetime

      iex> get_membership_plan_type(%Ysc.Subscriptions.Subscription{...})
      :family
  """
  defdelegate get_membership_plan_type(membership),
    to: Membership,
    as: :plan_type

  @doc """
  Gets the renewal or end date for a membership.

  For lifetime memberships, returns `nil` (never expires).
  For subscriptions, returns the `current_period_end` DateTime.

  ## Examples

      iex> get_membership_renewal_date(nil)
      nil

      iex> get_membership_renewal_date(%{type: :lifetime})
      nil

      iex> get_membership_renewal_date(%Ysc.Subscriptions.Subscription{current_period_end: ~U[2026-12-29 15:40:25Z]})
      ~U[2026-12-29 15:40:25Z]
  """
  defdelegate get_membership_renewal_date(membership),
    to: Membership,
    as: :renewal_date

  @doc """
  Gets a formatted display name for the membership.

  Returns a human-readable string like "Lifetime Membership", "Single Membership", "Family Membership", etc.

  ## Examples

      iex> get_membership_plan_display_name(nil)
      "No Membership"

      iex> get_membership_plan_display_name(%{type: :lifetime})
      "Lifetime Membership"

      iex> get_membership_plan_display_name(%Ysc.Subscriptions.Subscription{...})
      "Family Membership"
  """
  def get_membership_plan_display_name(nil), do: "No Membership"

  def get_membership_plan_display_name(%{type: :lifetime}),
    do: "Lifetime Membership"

  def get_membership_plan_display_name(
        %Ysc.Subscriptions.Subscription{} = subscription
      ) do
    case get_membership_plan_type(subscription) do
      nil ->
        "Active Membership"

      plan_id ->
        membership_plan_label(plan_id)
    end
  end

  def get_membership_plan_display_name(%{plan: %{id: plan_id}})
      when not is_nil(plan_id) do
    membership_plan_label(plan_id)
  end

  def get_membership_plan_display_name(_), do: "Active Membership"

  @doc """
  Gets the membership plan type for a user.

  This is a convenience function that gets the active membership for a user
  and returns the plan type. Use this when you have a User object instead
  of a membership struct.

  This function uses caching with a 5-minute TTL to reduce database queries.

  ## Examples

      iex> get_user_membership_plan_type(user)
      :family

      iex> get_user_membership_plan_type(user_with_no_membership)
      nil
  """
  def get_user_membership_plan_type(user) when is_nil(user), do: nil

  def get_user_membership_plan_type(user) do
    MembershipCache.get_membership_plan_type(user)
  end

  @doc """
  Gets a formatted membership type string for display.

  Returns a capitalized string like "Lifetime", "Single", "Family", etc.

  ## Examples

      iex> get_membership_type_display_string(nil)
      "Unknown"

      iex> get_membership_type_display_string(%{type: :lifetime})
      "Lifetime"

      iex> get_membership_type_display_string(%Ysc.Subscriptions.Subscription{...})
      "Family"
  """
  def get_membership_type_display_string(nil), do: "Unknown"

  def get_membership_type_display_string(membership) do
    case get_membership_plan_type(membership) do
      nil ->
        "Unknown"

      plan_id ->
        Ysc.Text.titleize(plan_id)
    end
  end

  @doc """
  Gets the active membership for a user.

  Returns the membership struct (lifetime map or subscription) or nil.
  For sub-accounts, checks the primary user's membership.

  This function uses caching with a 5-minute TTL to reduce database queries.

  ## Examples

      iex> get_active_membership(user)
      %Ysc.Subscriptions.Subscription{...}

      iex> get_active_membership(user_with_lifetime)
      %{type: :lifetime, ...}
  """
  def get_active_membership(user) do
    MembershipCache.get_active_membership(user)
  end

  defp membership_plan_label(plan_id),
    do: "#{Ysc.Text.titleize(plan_id)} Membership"
end
