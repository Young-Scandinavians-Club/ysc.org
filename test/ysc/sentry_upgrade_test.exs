defmodule Ysc.SentryUpgradeTest do
  @moduledoc """
  Guards the sentry 14.2.0 → 14.3.0 upgrade.

  14.3.0 restores Bandit crash reporting: `Sentry.LoggerHandler` default
  `:capture_excluded_domains` is `[:cowboy]` (was `[:cowboy, :bandit]`).
  Bandit apps that also plug `Sentry.PlugCapture` can double-report;
  Cowboy apps should keep `PlugCapture`. We serve HTTP via
  `Phoenix.Endpoint.Cowboy2Adapter`, use `PlugCapture` in
  `YscWeb.Endpoint`, and register `LoggerHandler` in `Ysc.Application`
  without a custom excluded-domains list. extras: none.

  Also in 14.3.0: default header denylist matches by substring
  (`"auth"` covers `Authorization` / `X-Auth-Token`); `%{key}`
  placeholders without params stay in logs; W3C baggage whitespace;
  Quantum 5-field crons (unused). SDK diagnostics for unnamed Quantum
  jobs and LiveView `on_mount` errors no longer include
  `event_source: :logger`. We do not use `Sentry.LiveViewHook` or
  Quantum.

  14.2 sends dynamic sampling context as the envelope trace header;
  fixes log formatting for non-ASCII / :logger binary formats / `%s`
  markers; respects W3C sampling continuation and inherits incoming
  sampling; reports Oban `@midnight` as a daily interval.

  14.0 removed the `:enable_logs` and `:enable_metrics` options
  (structured logs are now opt-in via `logs: [level: ...]`), and
  replaced scrubbed values with `[Filtered]`. We set neither option
  and only use the public Scrubber/PlugContext APIs. 14.1 adds
  opt-in runtime metrics (disabled unless
  `metrics: [runtime: [enabled: true]]`).

  The 13.5.1 behaviours below still hold in 14.x. 13.5.1 was a patch:
  rate-limit windows log once at `:log_level`, and per-event 429 drops
  move to `:debug` so host logs are not flooded. HTTP 429 no longer
  records a client report (Sentry counts those upstream). Capture,
  PlugCapture, PlugContext, and Scrubber APIs are unchanged. We do
  not enable Sentry.Integrations.Oban or OpenTelemetry.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Sentry.Transport.RateLimiter

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/sentry/CHANGELOG.md", __DIR__)
  @logger_handler Path.expand(
                    "../../deps/sentry/lib/sentry/logger_handler.ex",
                    __DIR__
                  )
  @scrubber Path.expand("../../deps/sentry/lib/sentry/scrubber.ex", __DIR__)
  @log_event Path.expand("../../deps/sentry/lib/sentry/log_event.ex", __DIR__)
  @application Path.expand("../../lib/ysc/application.ex", __DIR__)
  @endpoint Path.expand("../../lib/ysc_web/endpoint.ex", __DIR__)
  @transport Path.expand("../../deps/sentry/lib/sentry/transport.ex", __DIR__)
  @rate_limiter Path.expand(
                  "../../deps/sentry/lib/sentry/transport/rate_limiter.ex",
                  __DIR__
                )
  @config Path.expand("../../deps/sentry/lib/sentry/config.ex", __DIR__)

  describe "14.3.0 Hex lock and public APIs" do
    test "locks the Hex package to 14.3.0" do
      assert to_string(Application.spec(:sentry, :vsn)) == "14.3.0"
    end

    test "mix.exs pins the 14.3.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:sentry, "~> 14.3.0"})
      refute mix_exs =~ ~s({:sentry, "~> 14.2.0"})
    end

    test "companion lock is 14.3.0 with no extras" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"sentry": {:hex, :sentry, "14.3.0"|
      refute lock =~ ~s|"sentry": {:hex, :sentry, "14.2.0"|
      assert lock =~ ~s|"nimble_options": {:hex, :nimble_options, "1.2.0"|
      assert lock =~ ~s|"nimble_ownership": {:hex, :nimble_ownership, "1.0.3"|
      assert lock =~ ~s|"jason": {:hex, :jason, "1.4.5"|
      assert lock =~ ~s|"finch": {:hex, :finch, "0.25.0"|
      assert lock =~ ~s|"hackney": {:hex, :hackney, "4.15.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
    end

    test "app config does not use options removed in 14.0" do
      env = Application.get_all_env(:sentry)
      refute Keyword.has_key?(env, :enable_logs)
      refute Keyword.has_key?(env, :enable_metrics)
    end

    test "capture_exception and capture_message still exist and no-op without a DSN" do
      exception = RuntimeError.exception("sentry upgrade probe")

      assert Sentry.capture_exception(exception, extra: %{probe: true}) ==
               :ignored

      assert Sentry.capture_message("sentry upgrade probe", level: :error) ==
               :ignored
    end

    test "LoggerHandler, PlugCapture, PlugContext, and Scrubber modules still load" do
      assert {:module, Sentry.LoggerHandler} =
               Code.ensure_loaded(Sentry.LoggerHandler)

      assert {:module, Sentry.PlugCapture} =
               Code.ensure_loaded(Sentry.PlugCapture)

      assert {:module, Sentry.PlugContext} =
               Code.ensure_loaded(Sentry.PlugContext)

      assert function_exported?(Sentry.PlugContext, :default_body_scrubber, 1)
      assert function_exported?(Sentry.PlugContext, :default_header_scrubber, 1)
      assert is_list(Sentry.Scrubber.default_param_keys())
      assert is_list(Sentry.Scrubber.default_header_keys())
      assert is_binary(Sentry.Scrubber.scrubbed_value())
    end
  end

  describe "14.3.0 changelog and Cowboy PlugCapture" do
    test "documents Bandit domain default, Cowboy PlugCapture, and header substring denylist" do
      changelog = File.read!(@changelog)

      v143 =
        changelog
        |> String.split("\n## ")
        |> Enum.map(&String.replace_prefix(&1, "## ", ""))
        |> Enum.find(&String.starts_with?(&1, "14.3.0"))

      assert v143
      assert v143 =~ "Stop excluding the `:bandit` domain"
      assert v143 =~ "Cowboy apps should keep `Sentry.PlugCapture`"

      assert v143 =~
               "Apply the default sensitive denylist to headers by substring"

      refute v143 =~ "Breaking"
    end

    test "LoggerHandler default capture_excluded_domains is cowboy only" do
      handler = File.read!(@logger_handler)
      assert handler =~ "capture_excluded_domains: ["
      assert handler =~ "default: [:cowboy]"
      refute handler =~ "default: [:cowboy, :bandit]"
    end

    test "Cowboy endpoint still uses PlugCapture and PlugContext" do
      endpoint = File.read!(@endpoint)
      assert endpoint =~ "use Sentry.PlugCapture"
      assert endpoint =~ "plug Sentry.PlugContext"
      assert YscWeb.Endpoint.config(:adapter) == Phoenix.Endpoint.Cowboy2Adapter
    end

    test "LoggerHandler registration does not override excluded domains" do
      application = File.read!(@application)
      assert application =~ "Sentry.LoggerHandler"
      refute application =~ "capture_excluded_domains"
      refute application =~ "excluded_domains"
    end

    test "does not use LiveViewHook" do
      refute File.read!(@endpoint) =~ "Sentry.LiveViewHook"
      refute File.read!(@application) =~ "Sentry.LiveViewHook"
    end
  end

  describe "14.3.0 header substring denylist" do
    test "default_header_keys include authorization, cookie, and param terms" do
      keys = Sentry.Scrubber.default_header_keys()
      assert "authorization" in keys
      assert "authentication" in keys
      assert "cookie" in keys
      assert "auth" in keys
      assert "token" in keys
      assert "csrf" in keys
    end

    test "default_header_scrubber drops Authorization, X-Auth-Token, and Cookie by substring" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Conn.put_req_header("authorization", "Bearer secret-token")
        |> Plug.Conn.put_req_header("x-auth-token", "header-secret")
        |> Plug.Conn.put_req_header("cookie", "session=abc")
        |> Plug.Conn.put_req_header("x-csrf-token", "csrf-secret")
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> Plug.Conn.put_req_header("x-request-id", "req-1")

      headers = Sentry.PlugContext.default_header_scrubber(conn)

      refute Map.has_key?(headers, "authorization")
      refute Map.has_key?(headers, "x-auth-token")
      refute Map.has_key?(headers, "cookie")
      refute Map.has_key?(headers, "x-csrf-token")
      assert headers["content-type"] == "application/json"
      assert headers["x-request-id"] == "req-1"
    end

    test "scrubber matches header keys as case-insensitive substrings" do
      scrubber = File.read!(@scrubber)
      assert scrubber =~ "case-insensitive substring"
      assert scrubber =~ ~s("authorization")
      assert scrubber =~ ~s("cookie" | @default_scrubbed_param_keys)
      assert scrubber =~ "defp sensitive_key?"
    end
  end

  describe "14.3.0 log placeholders" do
    test "keeps named placeholders that have no matching parameter" do
      log_event = File.read!(@log_event)
      assert log_event =~ "Named parameters: %{key} placeholders"

      assert log_event =~
               "placeholder = binary_part(message, match_start, match_len)"
    end
  end

  describe "13.5.1 Oban cron check-in callback" do
    test "is unused because we do not enable Sentry.Integrations.Oban" do
      integrations = Sentry.Config.integrations()
      oban_config = Keyword.get(integrations, :oban)

      # The 13.5.0 callback only runs when the Oban cron integration is configured.
      assert oban_config in [nil, []] or
               Keyword.get(oban_config, :should_report_error_check_in_callback) ==
                 nil

      refute Keyword.has_key?(Application.get_all_env(:sentry), :integrations)
    end
  end

  describe "13.5.1 trace context on events" do
    test "omits contexts.trace when OpenTelemetry is not on the process" do
      event =
        Sentry.Event.create_event(
          exception: RuntimeError.exception("no otel span"),
          extra: %{source: "sentry-upgrade"}
        )

      refute Map.has_key?(event.contexts, :trace)
      assert event.original_exception == %RuntimeError{message: "no otel span"}
      assert event.extra.source == "sentry-upgrade"
    end
  end

  describe "13.5.1 rate-limit logging" do
    test "announces a category limit once and treats a repeat as an extension" do
      table = :"sentry_rate_limiter_#{System.unique_integer([:positive])}"
      start_supervised!({RateLimiter, name: table})
      Process.put(:rate_limiter_table_name, table)
      on_exit(fn -> Process.delete(:rate_limiter_table_name) end)

      first =
        capture_log(fn ->
          assert :ok = RateLimiter.update_rate_limits("60:error")
        end)

      assert first =~ "rate-limiting"
      assert first =~ ~s(the "error" data category)
      assert RateLimiter.rate_limited?("error")

      second =
        capture_log(fn ->
          assert :ok = RateLimiter.update_rate_limits("60:error")
        end)

      refute second =~ "rate-limiting"
      assert RateLimiter.rate_limited?("error")
    end

    test "transport skips client reports on HTTP 429 and debugs per-event drops" do
      transport = File.read!(@transport)
      rate_limiter = File.read!(@rate_limiter)
      config = File.read!(@config)

      assert transport =~ "A 429 is counted upstream"
      refute transport =~ ~r/\{:error, :rate_limited\} ->\s+ClientReport/

      assert transport =~
               "defp log_send_result({:error, %ClientError{reason: :rate_limited}"

      assert transport =~ "LoggerUtils.debug"

      assert rate_limiter =~ "defp log_new_limits"
      assert rate_limiter =~ "Sentry is rate-limiting "

      assert config =~ "Rate limits are the exception"
      assert config =~ "domain: [:sentry]"
    end
  end
end
