defmodule Ysc.DebouncerUpgradeTest do
  @moduledoc """
  Guards the debouncer 1.0.1 → 1.1.0 upgrade.

  1.1.0 is a drop-in minor (still `~> 1.0`). Reliability: `cancel/1`
  also clears a queued `repeat?` while a worker is running; `apply/3`
  stall timeout updates on later calls (shadowing fix); negative
  timeouts raise `FunctionClauseError`; Timer starts with
  `:proc_lib.start_link/3`; `Debouncer.init/1` clears stale schedules
  on restart. New helpers: `sync/0`, `await/2`, `cancel_all/0`. Forced
  GC on last worker exit is gone. extras: none.

  `AdminPostEditorLive` is the only caller. It uses `delay/3` for the 2s
  autosave (key is `post_id` or `"new_post"`) with a 0-arity closure
  that captures assigns and broadcasts. Before it suggests captions for
  social media it saves right away instead: `cancel/1`, then `await/2`
  for an autosave that had already started. We do not call
  apply/immediate/cancel_all, use `self()` inside the callback, or pass
  a negative timeout.
  """
  use ExUnit.Case, async: false

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @readme Path.expand("../../deps/debouncer/README.md", __DIR__)
  @package_mix Path.expand("../../deps/debouncer/mix.exs", __DIR__)
  @source Path.expand("../../deps/debouncer/lib/debouncer.ex", __DIR__)
  @timer Path.expand("../../deps/debouncer/lib/debouncer/timer.ex", __DIR__)
  @editor Path.expand(
            "../../lib/ysc_web/live/admin/admin_post_editor.ex",
            __DIR__
          )
  @lib_root Path.expand("../../lib", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:debouncer)
    {:module, Debouncer} = Code.ensure_loaded(Debouncer)
    {:module, Debouncer.Timer} = Code.ensure_loaded(Debouncer.Timer)
    :ok
  end

  setup do
    key = {:debouncer_upgrade, System.unique_integer([:positive])}

    on_exit(fn ->
      Debouncer.cancel(key)
    end)

    {:ok, key: key}
  end

  describe "1.1.0 Hex lock and public APIs" do
    test "locks the Hex package to 1.1.0" do
      assert to_string(Application.spec(:debouncer, :vsn)) == "1.1.0"
    end

    test "mix.exs pins the 1.1.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:debouncer, "~> 1.1.0"})
      refute mix_exs =~ ~s({:debouncer, "~> 1.0"})
    end

    test "companion lock is 1.1.0 with extras unchanged" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"debouncer": {:hex, :debouncer, "1.1.0"|
      refute lock =~ ~s|"debouncer": {:hex, :debouncer, "1.0.1"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"cowboy": {:hex, :cowboy, "2.23.0"|
      assert lock =~ ~s|"ranch": {:hex, :ranch, "2.5.0"|
    end

    test "delay/apply/cancel and 1.1.0 helpers still exist" do
      assert function_exported?(Debouncer, :delay, 3)
      assert function_exported?(Debouncer, :apply, 3)
      assert function_exported?(Debouncer, :immediate, 3)
      assert function_exported?(Debouncer, :immediate2, 3)
      assert function_exported?(Debouncer, :cancel, 1)
      assert function_exported?(Debouncer, :cancel_all, 0)
      assert function_exported?(Debouncer, :sync, 0)
      assert function_exported?(Debouncer, :await, 1)
      assert function_exported?(Debouncer, :await, 2)
      assert function_exported?(Debouncer, :worker, 1)
      assert function_exported?(Debouncer, :workers, 0)
      assert function_exported?(Debouncer, :events, 0)
    end

    test "package elixir requirement is ~> 1.16 which we satisfy" do
      mix_exs = File.read!(@package_mix)
      assert mix_exs =~ ~s(elixir: "~> 1.16")
      assert mix_exs =~ ~s(version: "1.1.0")
      assert Version.match?(System.version(), "~> 1.20")
    end

    test "hex package has no runtime extras" do
      mix_exs = File.read!(@package_mix)
      refute mix_exs =~ "runtime: true"

      hex_meta =
        File.read!(
          Path.expand("../../deps/debouncer/hex_metadata.config", __DIR__)
        )

      assert hex_meta =~ ~s({<<"requirements">>,[]})
    end
  end

  describe "1.1.0 docs and reliability source" do
    test "README documents unlinked workers and sync helpers" do
      readme = File.read!(@readme)
      assert readme =~ "Worker execution model"
      assert readme =~ "`self()` is the worker pid"
      assert readme =~ "Debouncer.sync/0"
      assert readme =~ "Debouncer.await/2"
      assert readme =~ "Debouncer.cancel_all/0"
    end

    test "delay/apply/immediate reject negative timeouts" do
      source = File.read!(@source)

      assert source =~
               "def delay(key, fun \\\\ nil, timeout \\\\ 5000) when is_integer(timeout) and timeout >= 0 do"

      assert source =~
               "def apply(key, fun \\\\ nil, timeout \\\\ 5000) when is_integer(timeout) and timeout >= 0 do"

      assert source =~
               "def immediate(key, fun \\\\ nil, timeout \\\\ 5000) when is_integer(timeout) and timeout >= 0 do"
    end

    test "cancel/1 clears a queued repeat? while a worker is running" do
      source = File.read!(@source)

      assert source =~
               "{pid, _fun, true} -> Map.put(workers, key, {pid, nil, false})"

      assert source =~ "def cancel_all do"
    end

    test "apply/3 stores the new stall timeout instead of shadowing it" do
      source = File.read!(@source)

      apply_clause =
        source
        |> String.split("def apply(key, fun")
        |> Enum.at(1)
        |> String.slice(0, 600)

      assert apply_clause
      assert apply_clause =~ "{calltime, _fun, _timeout} ->"
      assert apply_clause =~ "Map.put(events, key, {calltime, fun, timeout})"
      refute apply_clause =~ "{calltime, _fun, timeout} ->"
    end

    test "Timer starts with proc_lib and Debouncer.init/1 clears stale schedules" do
      timer = File.read!(@timer)
      source = File.read!(@source)
      assert timer =~ ":proc_lib.start_link(__MODULE__, :init"
      assert timer =~ "defp safe_send"
      assert source =~ "Debouncer.Timer.clear()"
      refute source =~ ":erlang.garbage_collect()"
    end
  end

  describe "delay/3 behaviour we use for post autosave" do
    test "later delay calls reset the timer and replace the fun", %{key: key} do
      parent = self()

      Debouncer.delay(key, fn -> send(parent, :first) end, 80)
      Debouncer.delay(key, fn -> send(parent, :second) end, 80)
      Debouncer.sync()
      assert key in Debouncer.events()

      refute_receive :first, 40
      assert_receive :second, 200
      refute_received :first

      Debouncer.sync()
      refute key in Debouncer.events()
    end

    test "cancel/1 before fire prevents the callback", %{key: key} do
      parent = self()

      Debouncer.delay(key, fn -> send(parent, :fired) end, 80)
      Debouncer.sync()
      assert key in Debouncer.events()

      Debouncer.cancel(key)
      Debouncer.sync()
      refute key in Debouncer.events()
      refute_receive :fired, 150
    end

    test "timeout 0 still fires", %{key: key} do
      parent = self()
      Debouncer.delay(key, fn -> send(parent, :done) end, 0)
      Debouncer.sync()
      assert_receive :done, 200
    end

    test "await/2 returns :ok when no worker is active", %{key: key} do
      assert :ok = Debouncer.await(key, 50)
    end

    test "negative timeout raises FunctionClauseError", %{key: key} do
      assert_raise FunctionClauseError, fn ->
        Debouncer.delay(key, fn -> :ok end, -1)
      end
    end

    test "sync/0 is a no-op when idle" do
      assert :ok = Debouncer.sync()
    end
  end

  describe "AdminPostEditorLive usage is compatible with 1.1.0" do
    test "delays by a positive 2s, and only cancels a single post's autosave" do
      editor = File.read!(@editor)
      assert editor =~ "@save_debounce_timeout 2000"
      assert editor =~ "@new_post_debounce_key \"new_post\""
      assert editor =~ "Debouncer.delay("
      assert editor =~ "@save_debounce_timeout"
      refute editor =~ "Debouncer.apply("
      refute editor =~ "Debouncer.immediate("
      refute editor =~ "Debouncer.cancel_all("

      # Waiting after cancelling is what keeps two saves from overlapping.
      assert editor =~
               ~r/Debouncer\.cancel\(post_id\)\s+(#.*\s+)*Debouncer\.await\(post_id\)/

      assert editor |> String.split("Debouncer.cancel(") |> length() == 2
    end

    test "callback captures assigns and broadcasts instead of using self()" do
      editor = File.read!(@editor)
      assert editor =~ "YscWeb.Endpoint.broadcast("
      assert editor =~ "debounce_key = post_id || @new_post_debounce_key"

      delay_block =
        editor
        |> String.split("Debouncer.delay(")
        |> Enum.at(1)
        |> String.split("def handle_event(\"save\"")
        |> hd()

      refute delay_block =~ "send(self()"
      refute delay_block =~ "Process.send("
    end

    test "no other lib module calls Debouncer" do
      lib_files = Path.wildcard(Path.join(@lib_root, "**/*.ex"))

      Enum.each(lib_files, fn path ->
        if path != @editor do
          refute File.read!(path) =~ "Debouncer."
        end
      end)
    end
  end
end
