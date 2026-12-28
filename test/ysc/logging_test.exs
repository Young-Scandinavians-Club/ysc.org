defmodule Ysc.LoggingTest do
  use ExUnit.Case, async: true

  describe "quiet/1" do
    test "downgrades error logs to warnings only while active" do
      require Ysc.Logging

      quiet_log =
        ExUnit.CaptureLog.capture_log(fn ->
          Ysc.Logging.quiet(fn -> Ysc.Logging.error("quiet boom") end)
        end)

      # capture_log is process-global; match this message, not any concurrent [error].
      assert quiet_log =~ "[warning] quiet boom"
      refute quiet_log =~ "[error] quiet boom"

      loud_log =
        ExUnit.CaptureLog.capture_log(fn -> Ysc.Logging.error("loud boom") end)

      assert loud_log =~ "[error] loud boom"
    end

    test "is only active inside the function and restores afterwards" do
      refute Ysc.Logging.quiet?()
      assert Ysc.Logging.quiet(fn -> Ysc.Logging.quiet?() end)
      refute Ysc.Logging.quiet?()
    end

    test "nests and returns the function result" do
      assert :ok =
               Ysc.Logging.quiet(fn ->
                 Ysc.Logging.quiet(fn -> :ok end)
               end)
    end

    test "restores the flag even when the function raises" do
      assert_raise RuntimeError, fn ->
        Ysc.Logging.quiet(fn -> raise "boom" end)
      end

      refute Ysc.Logging.quiet?()
    end
  end

  describe "error/2 Sentry metadata" do
    require Ysc.Logging

    # Forwards this test's log events, as Sentry.LoggerHandler would see them.
    def log(%{meta: meta}, %{config: %{pid: pid}}) do
      if meta.pid == pid, do: send(pid, {:log_meta, meta})
    end

    setup do
      id = :"logging_test_#{System.unique_integer([:positive])}"
      :ok = :logger.add_handler(id, __MODULE__, %{config: %{pid: self()}})
      on_exit(fn -> :logger.remove_handler(id) end)
    end

    test "sends safe extra and tags when there is no :error" do
      ExUnit.CaptureLog.capture_log(fn ->
        Ysc.Logging.error("Printful API error",
          extra: %{method: :get, path: "/orders/1", status: 503, order_id: "o1"},
          tags: %{service: "printful"}
        )
      end)

      assert_received {:log_meta, %{sentry: sentry}}

      assert sentry[:extra] == %{
               method: :get,
               path: "/orders/1",
               status: 503,
               order_id: "o1"
             }

      assert sentry[:tags] == %{service: "printful"}
    end

    test "names unsafe extra without sending its value" do
      {:error, reason} = Jason.decode(~s({"private_key": "s3cret"))

      ExUnit.CaptureLog.capture_log(fn ->
        Ysc.Logging.error("failed to parse credentials",
          extra: %{
            reason: inspect(reason),
            path: String.duplicate("x", 201),
            order_id: %{email: "s3cret"}
          }
        )
      end)

      assert_received {:log_meta, %{sentry: sentry} = meta}
      assert Map.keys(sentry[:extra]) == [:omitted_extra]

      assert Enum.sort(sentry[:extra].omitted_extra) ==
               [:order_id, :path, :reason]

      refute inspect(meta) =~ "s3cret"
    end

    test "leaves metadata alone with an :error or nothing to add" do
      ExUnit.CaptureLog.capture_log(fn ->
        Ysc.Logging.error("boom", error: :bad, extra: %{status: 500})
        Ysc.Logging.error("boom", user_id: 1)
      end)

      assert_received {:log_meta, with_error}
      assert_received {:log_meta, plain}
      refute Map.has_key?(with_error, :sentry)
      refute Map.has_key?(plain, :sentry)
    end

    test "Sentry's log handler puts the details on the event" do
      metadata =
        Ysc.Logging.put_sentry_metadata([], nil, %{status: 503}, %{a: "b"})

      opts =
        Sentry.LoggerUtils.build_sentry_options(
          :error,
          metadata[:sentry],
          Map.new(metadata),
          [],
          []
        )

      assert opts[:extra].status == 503
      assert opts[:tags] == %{a: "b"}
    end
  end

  describe "helpers (unit)" do
    test "normalize_opts/1 converts maps to keyword lists" do
      kw = Ysc.Logging.normalize_opts(%{a: 1, b: 2})
      assert Enum.sort(kw) == [a: 1, b: 2]
    end

    test "normalize_opts/1 passes through keyword lists" do
      assert Ysc.Logging.normalize_opts(foo: :bar) == [foo: :bar]
    end

    test "maybe_put_sentry_opt/3 skips nil values" do
      assert Ysc.Logging.maybe_put_sentry_opt([], :x, nil) == []
    end

    test "maybe_put_sentry_opt/3 puts non-nil values" do
      assert Ysc.Logging.maybe_put_sentry_opt([], :x, :y) == [x: :y]
    end

    test "maybe_merge_extra/2 returns base when extra is nil" do
      assert Ysc.Logging.maybe_merge_extra(%{a: 1}, nil) == %{a: 1}
    end

    test "maybe_merge_extra/2 merges maps" do
      assert Ysc.Logging.maybe_merge_extra(%{a: 1}, %{b: 2}) == %{a: 1, b: 2}
    end

    test "build_error_metadata/3 uses inspect for non-exception errors" do
      opts = [user_id: 1]
      result = Ysc.Logging.build_error_metadata(opts, :bad, nil)
      assert Keyword.get(result, :user_id) == 1
      assert Keyword.get(result, :error) == inspect(:bad)
    end

    test "build_error_metadata/3 uses Exception.message for exceptions" do
      err = ArgumentError.exception("nope")
      opts = [user_id: 1]
      result = Ysc.Logging.build_error_metadata(opts, err, nil)
      assert Keyword.get(result, :user_id) == 1
      assert Keyword.get(result, :error) == "nope"
    end

    test "build_error_metadata/3 adds stacktrace when present" do
      opts = []
      st = [{Test, :fun, 1, []}]
      result = Ysc.Logging.build_error_metadata(opts, :x, st)
      assert Keyword.has_key?(result, :stacktrace)
    end

    test "build_error_metadata/3 preserves pre-formatted stacktrace strings" do
      formatted = "    test/logging_test.exs:1: (test)\n"
      result = Ysc.Logging.build_error_metadata([], :x, formatted)
      assert Keyword.get(result, :stacktrace) == formatted
    end

    test "capture_sentry/6 accepts raw stacktrace lists without error" do
      err = RuntimeError.exception("boom")
      st = [{__MODULE__, :test, 1, []}]

      assert :ignored =
               Ysc.Logging.capture_sentry(err, st, nil, nil, "test message", [])
    end

    test "capture_sentry/6 ignores pre-formatted stacktrace strings" do
      err = RuntimeError.exception("boom")

      assert :ignored =
               Ysc.Logging.capture_sentry(
                 err,
                 "already formatted",
                 nil,
                 nil,
                 "test message",
                 []
               )
    end

    test "build_error_metadata/3 returns opts unchanged when error is nil" do
      opts = [booking_id: "b1"]
      assert Ysc.Logging.build_error_metadata(opts, nil, []) == opts
    end

    test "capture_sentry/6 returns :ok when error is nil" do
      assert :ok ==
               Ysc.Logging.capture_sentry(nil, [], nil, nil, "msg", [])
    end
  end
end
