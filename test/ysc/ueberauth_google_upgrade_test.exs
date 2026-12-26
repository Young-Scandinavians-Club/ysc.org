defmodule Ysc.UeberauthGoogleUpgradeTest do
  @moduledoc """
  Guards the ueberauth_google 0.13.0 → 0.14.0 upgrade.

  0.14.0 is a minor with four breaking changes: `info.email` is `nil`
  unless Google reports the address as verified; `hd` is enforced at
  callback when set; `?scope=` is ignored by default (`allowed_scopes`
  restores request-param scopes); `uid_field: :email` fails with
  `missing_email` when there is no verified address. Token and userinfo
  errors fail the callback instead of raising. extras: none (oauth2
  stays 2.1.1).

  We already reject unverified Google emails in AuthController, do not
  set `hd` / `allow_unverified_email` / `allowed_scopes` / `uid_field`,
  and login/reauth URLs never pass `?scope=`. Public `handle_request!/1`,
  `handle_callback!/1`, `info/1`, and `OAuth.client/1` APIs are
  unchanged.
  """
  use ExUnit.Case, async: true

  alias Ueberauth.Strategy.Google
  alias Ueberauth.Strategy.Google.OAuth

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand(
               "../../deps/ueberauth_google/CHANGELOG.md",
               __DIR__
             )
  @strategy Path.expand(
              "../../deps/ueberauth_google/lib/ueberauth/strategy/google.ex",
              __DIR__
            )
  @oauth Path.expand(
           "../../deps/ueberauth_google/lib/ueberauth/strategy/google/oauth.ex",
           __DIR__
         )
  @package_mix Path.expand("../../deps/ueberauth_google/mix.exs", __DIR__)
  @config Path.expand("../../config/config.exs", __DIR__)
  @login Path.expand("../../lib/ysc_web/live/user_login_live.ex", __DIR__)
  @reauth Path.expand("../../lib/ysc_web/live/reauth_component.ex", __DIR__)
  @auth_controller Path.expand(
                     "../../lib/ysc_web/controllers/auth_controller.ex",
                     __DIR__
                   )
  @helpers Path.expand(
             "../../deps/ueberauth/lib/ueberauth/strategies/helpers.ex",
             __DIR__
           )

  setup_all do
    {:ok, _} = Application.ensure_all_started(:ueberauth_google)
    {:module, Google} = Code.ensure_loaded(Google)
    {:module, OAuth} = Code.ensure_loaded(OAuth)

    {:module, Ueberauth.Strategy.Helpers} =
      Code.ensure_loaded(Ueberauth.Strategy.Helpers)

    :ok
  end

  describe "0.14.0 Hex lock and public APIs" do
    test "locks the Hex package to 0.14.0" do
      assert to_string(Application.spec(:ueberauth_google, :vsn)) == "0.14.0"
    end

    test "mix.exs pins the 0.14.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s|{:ueberauth_google, "~> 0.14.0"}|
      refute mix_exs =~ ~s|{:ueberauth_google, "~> 0.10"}|
      refute mix_exs =~ ~s|{:ueberauth_google, "~> 0.13"}|
    end

    test "companion lock is 0.14.0 and oauth2 stays 2.1.1" do
      lock = File.read!(@mix_lock)

      assert lock =~
               ~s|"ueberauth_google": {:hex, :ueberauth_google, "0.14.0"|

      refute lock =~
               ~s|"ueberauth_google": {:hex, :ueberauth_google, "0.13.0"|

      assert lock =~ ~s|"oauth2": {:hex, :oauth2, "2.1.1"|
      assert lock =~ ~s|"ueberauth": {:hex, :ueberauth, "0.12.0"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"cowboy": {:hex, :cowboy, "2.23.0"|
      assert lock =~ ~s|"ranch": {:hex, :ranch, "2.5.0"|
    end

    test "public strategy and OAuth APIs still load" do
      assert function_exported?(Google, :handle_request!, 1)
      assert function_exported?(Google, :handle_callback!, 1)
      assert function_exported?(Google, :handle_cleanup!, 1)
      assert function_exported?(Google, :info, 1)
      assert function_exported?(Google, :credentials, 1)
      assert function_exported?(Google, :uid, 1)
      assert function_exported?(Google, :extra, 1)
      assert function_exported?(Google, :default_options, 0)
      assert function_exported?(OAuth, :client, 0)
      assert function_exported?(OAuth, :client, 1)
      assert function_exported?(OAuth, :authorize_url!, 0)
      assert function_exported?(OAuth, :get_access_token, 0)
    end

    test "default_options keep uid_field :sub and omit allow_unverified_email true" do
      opts = Google.default_options()
      assert opts[:uid_field] == :sub
      assert opts[:default_scope] == "email"
      assert opts[:hd] == nil
      assert opts[:allow_unverified_email] == false
      refute Keyword.has_key?(opts, :allowed_scopes)

      assert opts[:userinfo_endpoint] ==
               "https://www.googleapis.com/oauth2/v3/userinfo"
    end
  end

  describe "0.14.0 changelog" do
    test "documents verified email, hd, ignored ?scope=, and missing_email" do
      changelog = File.read!(@changelog)

      v014 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "[0.14.0]"))

      assert v014
      assert v014 =~ "BREAKING CHANGES"
      assert v014 =~ "info.email"
      assert v014 =~ "allow_unverified_email"
      assert v014 =~ "hd"
      assert v014 =~ "?scope="
      assert v014 =~ "ignored by default"
      assert v014 =~ "allowed_scopes"
      assert v014 =~ "uid_field: :email"
      assert v014 =~ "missing_email"
    end
  end

  describe "0.14.0 source: verified email, hd, ignored ?scope=" do
    test "info.email requires email_verified unless allow_unverified_email" do
      source = File.read!(@strategy)
      assert source =~ "allow_unverified_email: false"
      assert source =~ "defp email(conn, user) do"
      assert source =~ "option(conn, :allow_unverified_email) == true"
      assert source =~ "email_verified?(user[\"email_verified\"])"
    end

    test "hosted domain is enforced at callback" do
      source = File.read!(@strategy)
      assert source =~ "hosted_domain_allowed?"
      assert source =~ ~s|error("invalid_hd"|

      assert source =~
               "uid_field(conn) == \"email\" and is_nil(email(conn, user))"

      assert source =~ ~s|error("missing_email"|
    end

    test "handle_request! ignores ?scope= unless Helpers.request_scope/3 applies" do
      source = File.read!(@strategy)
      assert source =~ "request_scope_or_default"
      assert source =~ "helpers.request_scope(conn, default, separator)"
      refute source =~ ~S{conn.params["scope"] || option(conn, :default_scope)}
    end

    test "token and userinfo errors fail the callback instead of raising" do
      source = File.read!(@strategy)
      assert source =~ ~s|error("token", "unauthorized")|
      assert source =~ ~s|error("OAuth2", "Unexpected userinfo response")|
      assert source =~ ~s|error("invalid_code", "Code must be a string")|
    end

    test "OAuth get/4 no longer attaches client_secret to userinfo requests" do
      source = File.read!(@oauth)

      get_fun =
        source
        |> String.split("def get(token, url, headers \\\\ [], opts \\\\ []) do")
        |> Enum.at(1)
        |> String.split("def get_access_token")
        |> hd()

      assert get_fun =~ "[token: token]"
      refute get_fun =~ "client_secret"
      # Token exchange still sends client_secret (OAuth2 Auth Code).
      assert source =~ ~s|put_param("client_secret", client.client_secret)|
    end

    test "package still requires Elixir ~> 1.14, oauth2 ~> 2.1, ueberauth ~> 0.11" do
      mix = File.read!(@package_mix)
      assert mix =~ ~s|elixir: "~> 1.14"|
      assert mix =~ ~s|{:oauth2, "~> 2.1"}|
      assert mix =~ ~s|{:ueberauth, "~> 0.11"}|
    end
  end

  describe "0.14.0 runtime: info.email, hd, missing code" do
    test "OAuth.client/0 still uses Google authorize and token URLs" do
      client = OAuth.client()
      assert client.site == "https://accounts.google.com"
      assert client.authorize_url == "/o/oauth2/v2/auth"
      assert client.token_url == "https://www.googleapis.com/oauth2/v4/token"
    end

    test "info/1 reports a verified email" do
      conn =
        google_user_conn(%{
          "email" => "member@example.com",
          "email_verified" => true
        })

      info = Google.info(conn)
      assert info.email == "member@example.com"
    end

    test "info/1 omits an unverified email" do
      conn =
        google_user_conn(%{
          "email" => "unverified@example.com",
          "email_verified" => false
        })

      info = Google.info(conn)
      assert info.email == nil
    end

    test "info/1 reports an unverified email when allow_unverified_email is true" do
      conn =
        google_user_conn(%{
          "email" => "unverified@example.com",
          "email_verified" => false
        })
        |> put_google_options(allow_unverified_email: true)

      info = Google.info(conn)
      assert info.email == "unverified@example.com"
    end

    test "handle_callback! without a code is missing_code" do
      conn =
        Plug.Test.conn(:get, "/auth/google/callback")
        |> Map.put(:params, %{})

      result = Google.handle_callback!(conn)
      failure = result.assigns.ueberauth_failure
      assert [%{message_key: "missing_code"}] = failure.errors
    end

    test "ueberauth 0.12 exports request_scope/3 so allowed_scopes can apply" do
      assert function_exported?(Ueberauth.Strategy.Helpers, :request_scope, 3)
      helpers = File.read!(@helpers)
      assert helpers =~ "def request_scope(conn, default, separator)"
      assert helpers =~ "allowed_scopes"
    end
  end

  describe "app usage stays on default_scope without request-param scopes" do
    test "provider config sets default_scope, not hd, allowed_scopes, or allow_unverified_email" do
      providers = Application.get_env(:ueberauth, Ueberauth)[:providers]
      {Google, opts} = providers[:google]
      assert opts[:default_scope] == "email profile"
      refute Keyword.has_key?(opts, :allowed_scopes)
      refute Keyword.has_key?(opts, :allow_unverified_email)
      refute Keyword.has_key?(opts, :hd)
      refute Keyword.has_key?(opts, :uid_field)

      config = File.read!(@config)

      assert config =~
               ~s|google: {Ueberauth.Strategy.Google, [default_scope: "email profile"]}|

      refute config =~ "allowed_scopes"
      refute config =~ "allow_unverified_email"
    end

    test "login and reauth URLs never pass a scope query param" do
      login = File.read!(@login)
      reauth = File.read!(@reauth)

      assert login =~ ~s|oauth_start_url("/auth/google", socket.assigns)|

      assert reauth =~
               ~s|~p"/auth/google?\#{[reauth: "true", return_to: oauth_return_to(socket)]}"|

      refute login =~ ~s|"scope"|
      refute reauth =~ "scope:"
      refute reauth =~ ~s|"scope"|
    end

    test "AuthController extracts email without reading Info.raw" do
      source = File.read!(@auth_controller)

      assert source =~
               "defp extract_email(%Ueberauth.Auth{info: info} = auth) do"

      assert source =~ "extra_user_email"
      assert source =~ "raw_info_email"
      refute source =~ ~s|info.raw["email"]|
      assert source =~ "provider_email_verified?"
      assert source =~ ~s|user["email_verified"]|
    end
  end

  defp google_user_conn(user) do
    %Plug.Conn{
      private: %{
        google_user: user,
        ueberauth_request_options: %{options: []}
      }
    }
  end

  defp put_google_options(%Plug.Conn{} = conn, opts) do
    put_in(conn.private[:ueberauth_request_options], %{options: opts})
  end
end
