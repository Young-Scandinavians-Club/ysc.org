defmodule QueryConsole.PhoenixLiveViewUpgradeTest do
  @moduledoc """
  Guards the phoenix_live_view 1.2.16 → 1.2.17 upgrade.

  1.2.17 patches EEF-CVE-2026-147458 (MEDIUM / GHSA-2q9v-377w-w77r):
  session and static tokens used the same signature, so a swapped
  `phx_join` pair skipped `live_session` `on_mount` hooks. Session
  tokens now require `:view` and reject `:assign_new`; static tokens
  require `:assign_new`, reject `:view`, and cannot override
  view/router/live_session. Lotus dashboard mounts through
  `live_session` in `QueryConsoleWeb.LotusMount`. Also:
  EEF-CVE-2026-144882 (LOW / GHSA-f9gv-6744-g3xg) `sticky?` comes
  from the signed session, not the client join payload;
  EEF-CVE-2026-134907 caps retained upload entries at
  `max(max_entries * 2, 100)`. Do not add these CVEs to any ignore
  list.

  1.2.16 still applies: EEF-CVE-2026-144442 (MEDIUM / GHSA-j3px-pm98-mpw3):
  `Phoenix.Component.dynamic_tag/1` used to accept a tag name when
  `Phoenix.HTML.html_escape/1` left it unchanged. Escaping does not
  change whitespace, `/`, or `=`, so a crafted name could inject
  attributes (including `onerror`) into the rendered tag. Tag names
  must now start with an ASCII letter and cannot contain whitespace,
  controls, DEL, or `" ' < > & / =`. Query Console does not call
  `dynamic_tag` (`CoreComponents.header/1` uses a literal `<h1>`).
  Do not add this CVE to any ignore list.

  1.2.15 is the same Elixir/JS as 1.2.14 plus generated client TS
  decls. 1.2.14 still applies: EEF-CVE-2026-126334 (MEDIUM /
  GHSA-v4p7-3pm2-wq6c) — a router-mounted LiveView joined without
  `"url"` or `"redirect"` used to skip its `live_session` `on_mount`
  hooks. Lotus dashboard mounts through `live_session` in
  `QueryConsoleWeb.LotusMount`. Nested LiveViews still join without
  a URL.

  lotus_web 1.4 allows LiveView `>= 1.1.0 and < 1.3.0`. The floor
  keeps the fix for EEF-CVE-2026-64941 (LOW / GHSA-36m4-rm57-3prf,
  1.1.33 / 1.2.9): `validate_local_url!/2` rejects ASCII tab, LF, CR,
  and encoded tab (`/%09`) in `redirect/2`, `push_navigate/2`, and
  `push_patch/2` `:to` paths. We only pass compile-time `~p` paths
  (`/auth/ysc`, `/`, `/workbooks/:id`) and do not forward user input
  to `Phoenix.LiveView.redirect/2`. `phoenix_template` stays 1.1.0.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/phoenix_live_view/CHANGELOG.md", __DIR__)
  @live_view_ex Path.expand(
                  "../../deps/phoenix_live_view/lib/phoenix_live_view.ex",
                  __DIR__
                )
  @channel_ex Path.expand(
                "../../deps/phoenix_live_view/lib/phoenix_live_view/channel.ex",
                __DIR__
              )
  @static_ex Path.expand(
               "../../deps/phoenix_live_view/lib/phoenix_live_view/static.ex",
               __DIR__
             )
  @session_ex Path.expand(
                "../../deps/phoenix_live_view/lib/phoenix_live_view/session.ex",
                __DIR__
              )
  @upload_config_ex Path.expand(
                      "../../deps/phoenix_live_view/lib/phoenix_live_view/upload_config.ex",
                      __DIR__
                    )
  @component_ex Path.expand(
                  "../../deps/phoenix_live_view/lib/phoenix_component.ex",
                  __DIR__
                )
  @lotus_web_mix Path.expand("../../deps/lotus_web/mix.exs", __DIR__)
  @lotus_mount_ex Path.expand(
                    "../../lib/query_console_web/lotus_mount.ex",
                    __DIR__
                  )
  @user_auth_ex Path.expand("../../lib/query_console_web/user_auth.ex", __DIR__)
  @console_live_ex Path.expand(
                     "../../lib/query_console_web/live/console_live.ex",
                     __DIR__
                   )
  @auth_controller_ex Path.expand(
                        "../../lib/query_console_web/controllers/auth_controller.ex",
                        __DIR__
                      )
  @endpoint_ex Path.expand("../../lib/query_console_web/endpoint.ex", __DIR__)
  @header_ex Path.expand(
               "../../lib/query_console_web/components/core_components.ex",
               __DIR__
             )

  setup_all do
    {:ok, _} = Application.ensure_all_started(:phoenix_live_view)
    {:module, Phoenix.LiveView} = Code.ensure_loaded(Phoenix.LiveView)

    {:module, Phoenix.LiveView.Socket} =
      Code.ensure_loaded(Phoenix.LiveView.Socket)

    :ok
  end

  describe "1.2.17 Hex lock and public APIs" do
    test "locks the Hex package to 1.2.17" do
      assert to_string(Application.spec(:phoenix_live_view, :vsn)) == "1.2.17"
    end

    test "mix.exs pins the patched 1.2.x floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:phoenix_live_view, "~> 1.2.17"})
      refute mix_exs =~ ~s({:phoenix_live_view, "~> 1.2.16"})
      refute mix_exs =~ ~s({:phoenix_live_view, "~> 1.2.14"})
      refute mix_exs =~ ~s({:phoenix_live_view, "~> 1.2.13"})
      refute mix_exs =~ ~s({:phoenix_live_view, "~> 1.1.33"})
    end

    test "companion lock is 1.2.17 with phoenix_template 1.1.0" do
      lock = File.read!(@mix_lock)

      assert lock =~
               ~s|"phoenix_live_view": {:hex, :phoenix_live_view, "1.2.17"|

      refute lock =~
               ~s|"phoenix_live_view": {:hex, :phoenix_live_view, "1.2.16"|

      refute lock =~
               ~s|"phoenix_live_view": {:hex, :phoenix_live_view, "1.2.14"|

      refute lock =~
               ~s|"phoenix_live_view": {:hex, :phoenix_live_view, "1.2.13"|

      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|

      assert to_string(Application.spec(:phoenix_template, :vsn)) == "1.1.0"
    end

    test "lotus_web allows LiveView 1.2" do
      assert File.read!(@lotus_web_mix) =~
               ~s({:phoenix_live_view, ">= 1.1.0 and < 1.3.0"})
    end

    test "redirect, push_navigate, and push_patch still exist" do
      {:module, Phoenix.LiveView} = Code.ensure_loaded(Phoenix.LiveView)
      assert function_exported?(Phoenix.LiveView, :redirect, 1)
      assert function_exported?(Phoenix.LiveView, :redirect, 2)
      assert function_exported?(Phoenix.LiveView, :push_navigate, 2)
      assert function_exported?(Phoenix.LiveView, :push_patch, 2)
    end
  end

  describe "1.2.x changelog" do
    test "documents the 1.2.17 token-swap, sticky, and upload CVEs" do
      changelog = File.read!(@changelog)
      heading = changelog_section(changelog, "v1.2.17")

      assert heading
      assert heading =~ "(2026-12-14)"
      assert heading =~ "CVE-2026-147458"
      assert heading =~ "CVE-2026-144882"
      assert heading =~ "CVE-2026-134907"
      refute heading =~ "v1.2.16"
    end

    test "documents CVE-2026-144442 under the v1.2.16 heading" do
      changelog = File.read!(@changelog)
      heading = changelog_section(changelog, "v1.2.16")

      assert heading
      assert heading =~ "(2026-12-09)"
      assert heading =~ "CVE-2026-144442"
      assert heading =~ "dynamic_tag/1"
      refute heading =~ "v1.2.15"
    end

    test "documents 1.2.15 as the same Elixir/JS as 1.2.14" do
      changelog = File.read!(@changelog)
      heading = changelog_section(changelog, "v1.2.15")

      assert heading
      assert heading =~ "(2026-11-21)"
      assert heading =~ "same code as 1.2.14"
    end

    test "documents CVE-2026-126334 under the v1.2.14 heading" do
      changelog = File.read!(@changelog)
      heading = changelog_section(changelog, "v1.2.14")

      assert heading
      assert heading =~ "CVE-2026-126334"
      assert heading =~ "live_session"
      assert heading =~ "on_mount"
      refute heading =~ "v1.2.13"
    end

    test "documents CVE-2026-64941 under the v1.2.9 heading" do
      changelog = File.read!(@changelog)
      heading = changelog_section(changelog, "v1.2.9")

      assert heading
      assert heading =~ "CVE-2026-64941"
      assert heading =~ "open redirect"
      assert heading =~ "ASCII tab, LF and CR"
      refute heading =~ "v1.2.8"
    end
  end

  describe "EEF-CVE-2026-144442 dynamic_tag tag-name validation" do
    test "rejects names that html_escape would have left unchanged" do
      source = File.read!(@component_ex)

      assert source =~ "@invalid_tag_name_chars"
      assert source =~ "<>&/="
      assert source =~ "defp valid_tag_name?(<<c, rest::binary>>)"
      assert source =~ "when c in ?a..?z or c in ?A..?Z"
      assert source =~ "defp valid_tag_name?(_), do: false"

      assert source =~
               "c > 0x1F and c != 0x7F and c not in @invalid_tag_name_chars"

      refute source =~ "Phoenix.HTML.html_escape(tag_name) == {:safe, tag_name}"

      assert source =~
               "expected dynamic_tag name to be safe HTML, got:"
    end

    test "raises ArgumentError on attribute-injection tag names" do
      for invalid <- [
            "img src=x onerror=alert(1) x",
            "svg/onload=alert(1)",
            "p class",
            "p\tclass",
            "p=",
            "p/",
            "p>",
            "/p",
            "1p",
            ""
          ] do
        assigns = %{tag_name: invalid}

        assert_raise ArgumentError,
                     ~r/expected dynamic_tag name to be safe HTML/,
                     fn ->
                       Phoenix.LiveViewTest.rendered_to_string(
                         ~H|<.dynamic_tag tag_name={@tag_name}>content</.dynamic_tag>|
                       )
                     end
      end
    end

    test "still renders a literal heading tag" do
      assigns = %{tag_name: "h1"}

      html =
        Phoenix.LiveViewTest.rendered_to_string(
          ~H|<.dynamic_tag tag_name={@tag_name} class="font-semibold">title</.dynamic_tag>|
        )

      assert html == ~s|<h1 class="font-semibold">title</h1>|
    end

    test "Query Console does not call dynamic_tag" do
      source = File.read!(@header_ex)
      assert source =~ ~s|<h1 class="text-lg font-semibold leading-8">|
      refute source =~ "dynamic_tag"

      lib_files =
        Path.wildcard(Path.expand("../../lib/**/*.{ex,heex}", __DIR__))

      other_dynamic_tag =
        Enum.filter(lib_files, fn path -> File.read!(path) =~ "dynamic_tag" end)

      assert other_dynamic_tag == [],
             "unexpected dynamic_tag usage: #{inspect(other_dynamic_tag)}"
    end
  end

  describe "EEF-CVE-2026-147458 swapped session and static tokens" do
    test "session tokens require view and reject assign_new; static tokens are the inverse" do
      source = File.read!(@session_ex)

      assert source =~
               "{:ok, %{id: _, view: _} = session} when not is_map_key(session, :assign_new)"

      assert source =~
               "{:ok, %{id: ^id, assign_new: _} = static} when not is_map_key(static, :view)"

      assert source =~ "Map.take(static, [:flash, :assign_new])"
    end

    test "correct token order still verifies a routed root session" do
      {session_token, static_token} = signed_join_tokens()

      assert {:ok, session} =
               Phoenix.LiveView.Session.verify_session(
                 QueryConsoleWeb.Endpoint,
                 "lv:phx-upgrade-test",
                 session_token,
                 static_token
               )

      assert session.route_required? == true
      assert session.view == QueryConsoleWeb.ConsoleLive
      assert session.live_session_name == :require_authenticated_user
      assert session.sticky? == false
    end

    test "swapping the session and static tokens is invalid" do
      {session_token, static_token} = signed_join_tokens()

      assert {:error, :invalid} =
               Phoenix.LiveView.Session.verify_session(
                 QueryConsoleWeb.Endpoint,
                 "lv:phx-upgrade-test",
                 static_token,
                 session_token
               )
    end
  end

  describe "EEF-CVE-2026-144882 client-supplied sticky join flag" do
    test "mount takes sticky? from the signed session, not the join payload" do
      channel = File.read!(@channel_ex)
      session = File.read!(@session_ex)

      assert channel =~ "sticky?: sticky?"
      refute channel =~ ~s|sticky?: params["sticky"]|
      assert session =~ "sticky?: sticky?(session),"
    end
  end

  describe "EEF-CVE-2026-134907 unbounded upload entries" do
    test "put_entries retains at most max(max_entries * 2, 100) client entries" do
      source = File.read!(@upload_config_ex)

      assert source =~
               "defp max_retained_entries(%UploadConfig{max_entries: max}), do: max(max * 2, 100)"

      conf =
        Phoenix.LiveView.UploadConfig.build(:avatar, "up-ref",
          accept: :any,
          max_entries: 2
        )

      entries =
        for i <- 1..250 do
          %{
            "ref" => "e#{i}",
            "name" => "f#{i}.jpg",
            "size" => 10,
            "type" => "image/jpeg"
          }
        end

      assert {:error, new_conf} = Phoenix.LiveView.UploadConfig.put_entries(conf, entries)
      assert length(new_conf.entries) == 100
    end
  end

  describe "EEF-CVE-2026-126334 live_session on_mount skip" do
    test "router-mounted joins without url or redirect are unauthorized" do
      source = File.read!(@channel_ex)

      assert source =~
               "defp authorize_session(%Session{route_required?: true}, _endpoint, %{}) do"

      assert source =~
               "Router-mounted LiveViews need a route to load the live_session hooks"

      assert source =~ "{:error, :unauthorized}"
    end

    test "root session tokens mark route_required; nested tokens do not" do
      static = File.read!(@static_ex)
      assert static =~ "route_required?: not is_nil(router),"
      assert static =~ "route_required?: false,"
    end

    test "Lotus dashboard still mounts through live_session" do
      source = File.read!(@lotus_mount_ex)
      assert source =~ ~S|live_session :"#{session_name}_public", public_session_opts do|
      assert source =~ "live_session session_name, session_opts do"
    end
  end

  describe "EEF-CVE-2026-64941 local URL guard" do
    test "source rejects tab, encoded tab, LF, CR, and backslash" do
      source = File.read!(@live_view_ex)
      assert source =~ ~S|@invalid_local_url_chars ["\\", "/%09", "/\t", "\n", "\r"]|
    end

    test "valid local paths still redirect" do
      socket = Phoenix.LiveView.redirect(new_socket(), to: "/auth/ysc")
      assert socket.redirected == {:redirect, %{to: "/auth/ysc", status: 302}}
    end

    test "leading // still raises as a non-path" do
      assert_raise ArgumentError, ~r/expects a path/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "//example.com")
      end
    end

    test "tab after the leading slash raises as unsafe" do
      assert_raise ArgumentError, ~r/unsafe characters detected for redirect\/2/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "/\t/example.com")
      end
    end

    test "encoded tab /%09 after the leading slash raises as unsafe" do
      assert_raise ArgumentError, ~r/unsafe characters detected for redirect\/2/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "/%09/example.com")
      end
    end

    test "LF and CR in the path raise as unsafe" do
      assert_raise ArgumentError, ~r/unsafe characters detected for redirect\/2/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "/\n/example.com")
      end

      assert_raise ArgumentError, ~r/unsafe characters detected for redirect\/2/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "/\r/example.com")
      end
    end

    test "backslash in the path still raises as unsafe" do
      assert_raise ArgumentError, ~r/unsafe characters detected for redirect\/2/, fn ->
        Phoenix.LiveView.redirect(new_socket(), to: "/\\/example.com")
      end
    end

    test "push_navigate and push_patch share the same guard" do
      assert_raise ArgumentError, ~r/unsafe characters detected for push_navigate\/2/, fn ->
        Phoenix.LiveView.push_navigate(new_socket(), to: "/\t/example.com")
      end

      assert_raise ArgumentError, ~r/unsafe characters detected for push_patch\/2/, fn ->
        Phoenix.LiveView.push_patch(new_socket(), to: "/%09/example.com")
      end
    end

    test "push_patch still accepts a local workbook path" do
      socket = Phoenix.LiveView.push_patch(new_socket(), to: "/workbooks/1")
      assert socket.redirected == {:live, :patch, %{to: "/workbooks/1", kind: :push}}
    end
  end

  describe "Query Console still uses compile-time local paths" do
    test "LiveView auth gate redirects to ~p /auth/ysc" do
      source = File.read!(@user_auth_ex)

      assert source =~
               ~s|Phoenix.LiveView.redirect(socket, to: ~p"/auth/ysc")|
    end

    test "console live navigation uses ~p paths" do
      source = File.read!(@console_live_ex)
      assert source =~ ~S|push_patch(socket, to: ~p"/workbooks/#{first.id}")|
      assert source =~ ~s|push_navigate(to: ~p"/")|
      refute source =~ "redirect(socket, to: params"
      refute source =~ "redirect(socket, to: %{"
    end

    test "controller SSO redirects stay on Phoenix.Controller, not LiveView" do
      source = File.read!(@auth_controller_ex)
      assert source =~ ~s|redirect(to: ~p"/auth/ysc")|
      assert source =~ "redirect(external: url)"
      assert source =~ "redirect(external: SSO.build_logout_url())"
      refute source =~ "Phoenix.LiveView.redirect"
    end

    test "endpoint still mounts LiveView over websocket and longpoll" do
      source = File.read!(@endpoint_ex)
      assert source =~ ~s|socket "/live", Phoenix.LiveView.Socket,|
      assert source =~ "websocket: [connect_info: [session: @session_options]]"
      assert source =~ "longpoll: [connect_info: [session: @session_options]]"
    end
  end

  defp signed_join_tokens do
    id = "phx-upgrade-test"

    session_token =
      Phoenix.LiveView.Static.sign_token(QueryConsoleWeb.Endpoint, %{
        id: id,
        view: QueryConsoleWeb.ConsoleLive,
        root_view: QueryConsoleWeb.ConsoleLive,
        router: QueryConsoleWeb.Router,
        route_required?: true,
        sticky?: false,
        live_session_name: :require_authenticated_user,
        parent_pid: nil,
        root_pid: nil,
        session: %{}
      })

    static_token =
      Phoenix.LiveView.Static.sign_token(QueryConsoleWeb.Endpoint, %{
        id: id,
        flash: %{},
        assign_new: []
      })

    {session_token, static_token}
  end

  defp new_socket do
    %Phoenix.LiveView.Socket{}
  end

  defp changelog_section(changelog, version) do
    changelog
    |> String.split("\n## ")
    |> Enum.find_value(fn section ->
      heading = String.replace_prefix(section, "## ", "")

      if String.starts_with?(heading, version) do
        heading
      end
    end)
  end
end
