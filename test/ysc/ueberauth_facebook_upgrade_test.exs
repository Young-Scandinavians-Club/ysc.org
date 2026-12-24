defmodule Ysc.UeberauthFacebookUpgradeTest do
  @moduledoc """
  Guards the ueberauth_facebook 0.10.0 → 0.11.0 upgrade.

  0.11.0 is a minor with two breaking changes: `?scope=` is ignored by
  default (even when `allowed_request_params` lists `:scope`), and
  `default_scope` (`"email,public_profile"` unless configured) is always
  sent to Facebook. Set `allowed_scopes: [...]` to let requests pick, or
  `:any` for the old behavior. Tokens are requested with POST; a 401
  Graph call reports `"unauthorized"`; token errors use
  `Exception.message/1`. extras: none (oauth2 stays 2.1.1).

  0.10.1 (included): stop pinning Graph API v2.8 (`token_url` is
  `/oauth/access_token`) and prefer `picture.data.url` for
  `info.image`.

  We already set `default_scope: "email,public_profile"` and
  `profile_fields` including `picture.type(large)`. Login/reauth URLs
  never pass `?scope=`. We do not set `allowed_scopes`,
  `allowed_request_params`, `uid_field`, or `token_url`. Public
  `handle_request!/1`, `handle_callback!/1`, `info/1`, and
  `OAuth.client/1` APIs are unchanged.
  """
  use ExUnit.Case, async: true

  alias Ueberauth.Strategy.Facebook
  alias Ueberauth.Strategy.Facebook.OAuth

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand(
               "../../deps/ueberauth_facebook/CHANGELOG.md",
               __DIR__
             )
  @readme Path.expand("../../deps/ueberauth_facebook/README.md", __DIR__)
  @strategy Path.expand(
              "../../deps/ueberauth_facebook/lib/ueberauth/strategy/facebook.ex",
              __DIR__
            )
  @oauth Path.expand(
           "../../deps/ueberauth_facebook/lib/ueberauth/strategy/facebook/oauth.ex",
           __DIR__
         )
  @package_mix Path.expand("../../deps/ueberauth_facebook/mix.exs", __DIR__)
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
    {:ok, _} = Application.ensure_all_started(:ueberauth_facebook)
    {:module, Facebook} = Code.ensure_loaded(Facebook)
    {:module, OAuth} = Code.ensure_loaded(OAuth)

    {:module, Ueberauth.Strategy.Helpers} =
      Code.ensure_loaded(Ueberauth.Strategy.Helpers)

    :ok
  end

  describe "0.11.0 Hex lock and public APIs" do
    test "locks the Hex package to 0.11.0" do
      assert to_string(Application.spec(:ueberauth_facebook, :vsn)) == "0.11.0"
    end

    test "mix.exs pins the 0.11.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s|{:ueberauth_facebook, "~> 0.11.0"}|
      refute mix_exs =~ ~s|{:ueberauth_facebook, "~> 0.10"}|
    end

    test "companion lock is 0.11.0 and oauth2 stays 2.1.1" do
      lock = File.read!(@mix_lock)

      assert lock =~
               ~s|"ueberauth_facebook": {:hex, :ueberauth_facebook, "0.11.0"|

      refute lock =~
               ~s|"ueberauth_facebook": {:hex, :ueberauth_facebook, "0.10.0"|

      refute lock =~
               ~s|"ueberauth_facebook": {:hex, :ueberauth_facebook, "0.10.1"|

      assert lock =~ ~s|"oauth2": {:hex, :oauth2, "2.1.1"|
      assert lock =~ ~s|"ueberauth": {:hex, :ueberauth, "0.12.0"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"cowboy": {:hex, :cowboy, "2.23.0"|
      assert lock =~ ~s|"ranch": {:hex, :ranch, "2.5.0"|
    end

    test "public strategy and OAuth APIs still load" do
      assert function_exported?(Facebook, :handle_request!, 1)
      assert function_exported?(Facebook, :handle_callback!, 1)
      assert function_exported?(Facebook, :handle_cleanup!, 1)
      assert function_exported?(Facebook, :info, 1)
      assert function_exported?(Facebook, :credentials, 1)
      assert function_exported?(Facebook, :uid, 1)
      assert function_exported?(Facebook, :extra, 1)
      assert function_exported?(Facebook, :default_options, 0)
      assert function_exported?(OAuth, :client, 0)
      assert function_exported?(OAuth, :client, 1)
      assert function_exported?(OAuth, :authorize_url!, 0)
      assert function_exported?(OAuth, :get_token!, 0)
    end

    test "default_options keep email,public_profile and omit :scope" do
      opts = Facebook.default_options()
      assert opts[:default_scope] == "email,public_profile"
      assert opts[:uid_field] == :id
      assert opts[:allowed_request_params] == [:auth_type, :locale, :display]
      refute :scope in opts[:allowed_request_params]
      assert opts[:profile_fields] =~ "picture.type(large)"
    end
  end

  describe "0.11.0 changelog" do
    test "documents ignored ?scope= and always-sent default_scope" do
      changelog = File.read!(@changelog)

      v011 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "[0.11.0]"))

      assert v011
      assert v011 =~ "BREAKING CHANGES"
      assert v011 =~ "?scope="
      assert v011 =~ "ignored by default"
      assert v011 =~ "default_scope"
      assert v011 =~ "always sent"
      assert v011 =~ "allowed_scopes"
      assert v011 =~ "request tokens with POST"
      assert v011 =~ "expired tokens as unauthorized"
    end

    test "0.10.1 documents Graph API unpin and profile images" do
      changelog = File.read!(@changelog)

      v0101 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "[0.10.1]"))

      assert v0101
      assert v0101 =~ "Graph API v2.8"
      assert v0101 =~ "profile images"
    end
  end

  describe "0.11.0 source: ignored ?scope= and POST tokens" do
    test "handle_request! drops the scope param before allowed_request_params" do
      source = File.read!(@strategy)
      assert source =~ ~s|Map.delete("scope")|
      assert source =~ "with_scope(conn)"
      assert source =~ "request_scope_or_default"
      assert source =~ "helpers.request_scope(conn, default, separator)"
    end

    test "401 Graph responses become token/unauthorized" do
      source = File.read!(@strategy)
      assert source =~ ~s|error("token", "unauthorized")|
      assert source =~ ~s|error("get_token_error", Exception.message(e))|
    end

    test "OAuth client posts to unversioned /oauth/access_token" do
      source = File.read!(@oauth)
      assert source =~ "token_url: \"/oauth/access_token\""
      assert source =~ "token_method: :post"
      refute source =~ "v2.8"
    end

    test "fetch_image prefers picture.data.url over the public graph URL" do
      source = File.read!(@strategy)

      assert source =~
               ~s|defp fetch_image(%{"picture" => %{"data" => %{"url" => url}}}) when is_binary(url), do: url|

      assert source =~
               ~s|defp fetch_image(%{"id" => uid}), do: "https://graph.facebook.com/\#{uid}/picture?type=large"|
    end

    test "README documents ignored scope and picture.type(large)" do
      readme = File.read!(@readme)
      assert readme =~ "is ignored unless you allow it"
      assert readme =~ "allowed_scopes: :any"
      assert readme =~ "Keep `picture.type(large)`"
      assert readme =~ "From 0.10"
    end

    test "package still requires Elixir ~> 1.14, oauth2 ~> 2.1, ueberauth ~> 0.11" do
      mix = File.read!(@package_mix)
      assert mix =~ ~s|elixir: "~> 1.14"|
      assert mix =~ ~s|{:oauth2, "~> 2.1"}|
      assert mix =~ ~s|{:ueberauth, "~> 0.11"}|
    end
  end

  describe "0.11.0 runtime: OAuth client, info.image, missing code" do
    test "OAuth.client/0 uses POST and an unversioned token URL" do
      client = OAuth.client()
      assert client.token_method == :post
      assert client.token_url == "/oauth/access_token"
      assert client.site == "https://graph.facebook.com"
      assert client.authorize_url == "https://www.facebook.com/dialog/oauth"
      refute client.token_url =~ "v2.8"
    end

    test "info/1 uses picture.data.url when present" do
      conn = %Plug.Conn{
        private: %{
          facebook_user: %{
            "id" => "123",
            "email" => "member@example.com",
            "name" => "Member",
            "picture" => %{
              "data" => %{"url" => "https://cdn.example/photo.jpg"}
            }
          }
        }
      }

      info = Facebook.info(conn)
      assert info.email == "member@example.com"
      assert info.image == "https://cdn.example/photo.jpg"
    end

    test "info/1 falls back to the public graph picture URL" do
      conn = %Plug.Conn{
        private: %{
          facebook_user: %{
            "id" => "123",
            "email" => "member@example.com",
            "name" => "Member"
          }
        }
      }

      info = Facebook.info(conn)
      assert info.image == "https://graph.facebook.com/123/picture?type=large"
    end

    test "handle_callback! without a code is missing_code" do
      conn =
        Plug.Test.conn(:get, "/auth/facebook/callback")
        |> Map.put(:params, %{})

      result = Facebook.handle_callback!(conn)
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
    test "provider config sets default_scope and picture.type(large), not allowed_scopes" do
      providers = Application.get_env(:ueberauth, Ueberauth)[:providers]
      {Facebook, opts} = providers[:facebook]
      assert opts[:default_scope] == "email,public_profile"
      assert opts[:profile_fields] == "id,name,email,picture.type(large)"
      refute Keyword.has_key?(opts, :allowed_scopes)
      refute Keyword.has_key?(opts, :allowed_request_params)
      refute Keyword.has_key?(opts, :uid_field)
      refute Keyword.has_key?(opts, :token_url)

      config = File.read!(@config)
      assert config =~ ~s|default_scope: "email,public_profile"|
      assert config =~ "picture.type(large)"
      refute config =~ "allowed_scopes"
    end

    test "login and reauth URLs never pass a scope query param" do
      login = File.read!(@login)
      reauth = File.read!(@reauth)

      assert login =~ ~s|oauth_start_url("/auth/facebook", socket.assigns)|

      assert reauth =~
               ~s|~p"/auth/facebook?\#{[reauth: "true", return_to: oauth_return_to(socket)]}"|

      refute login =~ ~s|"scope"|
      refute reauth =~ "scope:"
      refute reauth =~ ~s|"scope"|
    end

    test "AuthController still treats Facebook as a verified-email provider" do
      source = File.read!(@auth_controller)
      assert source =~ "Facebook only"
      assert source =~ "releases confirmed email addresses"
      assert source =~ "defp provider_email_verified?(_auth), do: true"
    end
  end
end
