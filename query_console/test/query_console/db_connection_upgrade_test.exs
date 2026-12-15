defmodule QueryConsole.DbConnectionUpgradeTest do
  @moduledoc """
  Guards the db_connection 2.10.2 → 2.10.3 upgrade.

  2.10.3 patches EEF-CVE-2026-133555 (HIGH / GHSA-gmmq-fw75-wq46):
  enumerable protocol implementations no longer accept MFArgs, so a
  forged `DBConnection.Stream` cannot execute an arbitrary MFA via the
  `:log` option. `stream/4` and `prepare_stream/4` normalize `:log` to a
  function first. It also lets `:configure` return `{:error, exception}`
  to skip connecting, ignores stale ownership deadline timeouts, rejects
  checkouts after deadline, and wraps user options in a struct so they
  do not leak to logs.

  Query Console reaches db_connection through Ecto SQL / Postgrex
  (`QueryConsole.Repo`, `AnalyticsRepo.query/3`). We match
  `DBConnection.ConnectionError` in `Release` and the runner, and
  `DBConnection.EncodeError` in `QueryConsole.Postgrex.ULID`. We do not
  call `DBConnection.stream/4` or pass `:log` MFArgs. Do not add this
  CVE to `ignore_advisories`. extras: none (telemetry stays 1.4.2,
  phoenix_template stays 1.1.0).
  """
  use QueryConsole.DataCase, async: true

  import ExUnit.CaptureLog

  alias QueryConsole.Repo

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/db_connection/CHANGELOG.md", __DIR__)
  @db_connection_src Path.expand(
                       "../../deps/db_connection/lib/db_connection.ex",
                       __DIR__
                     )
  @worker_src Path.expand("../../lib/query_console/runner/worker.ex", __DIR__)
  @release_src Path.expand("../../lib/query_console/release.ex", __DIR__)
  @ulid_src Path.expand("../../lib/query_console/postgrex/ulid.ex", __DIR__)
  @lib_dir Path.expand("../../lib", __DIR__)

  defmodule LogProbe do
    def mark(entry, pid) do
      send(pid, {:log_probe, entry})
      :ok
    end
  end

  setup_all do
    {:ok, _} = Application.ensure_all_started(:db_connection)
    {:module, DBConnection} = Code.ensure_loaded(DBConnection)
    {:module, DBConnection.ConnectionError} = Code.ensure_loaded(DBConnection.ConnectionError)
    {:module, DBConnection.EncodeError} = Code.ensure_loaded(DBConnection.EncodeError)
    :ok
  end

  describe "2.10.3 Hex lock and public APIs" do
    test "locks the Hex package to 2.10.3" do
      assert to_string(Application.spec(:db_connection, :vsn)) == "2.10.3"
    end

    test "mix.exs pins the patched floor override" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:db_connection, "~> 2.10.3", override: true})
      refute mix_exs =~ ~s({:db_connection, "~> 2.10.2")
    end

    test "companion locks stay put" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"db_connection": {:hex, :db_connection, "2.10.3"|
      refute lock =~ ~s|"db_connection": {:hex, :db_connection, "2.10.2"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.2"|
      refute lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"ecto": {:hex, :ecto, "3.14.3"|
      assert lock =~ ~s|"ecto_sql": {:hex, :ecto_sql, "3.14.0"|
      assert lock =~ ~s|"postgrex": {:hex, :postgrex, "0.22.4"|
      assert lock =~ ~s|"phoenix_ecto": {:hex, :phoenix_ecto, "4.7.0"|
      assert lock =~ ~s|"lotus": {:hex, :lotus, "1.3.2"|
      assert lock =~ ~s|"lotus_web": {:hex, :lotus_web, "1.4.0"|
      assert lock =~ ~s|"decimal": {:hex, :decimal, "3.2.1"|
      assert lock =~ ~s|"finch": {:hex, :finch, "0.24.0"|
      assert lock =~ ~s|"jsv": {:hex, :jsv, "0.26.2"|
    end

    test "checkout, transaction, and exception APIs we use still exist" do
      {:module, DBConnection} = Code.ensure_loaded(DBConnection)

      assert function_exported?(DBConnection, :start_link, 2)
      assert function_exported?(DBConnection, :run, 3)
      assert function_exported?(DBConnection, :transaction, 3)
      assert function_exported?(DBConnection, :stream, 3)
      assert function_exported?(DBConnection, :stream, 4)
      assert function_exported?(DBConnection, :prepare_stream, 4)
      assert function_exported?(DBConnection.ConnectionError, :exception, 1)
      assert function_exported?(DBConnection.EncodeError, :exception, 1)
    end

    test "Query Console still uses ConnectionError and EncodeError, not stream/4" do
      worker = File.read!(@worker_src)
      release = File.read!(@release_src)
      ulid = File.read!(@ulid_src)

      assert worker =~ "%DBConnection.ConnectionError{reason: :timeout}"
      assert release =~ "%DBConnection.ConnectionError{}"
      assert ulid =~ "raise DBConnection.EncodeError"

      sources =
        @lib_dir
        |> Path.join("**/*.ex")
        |> Path.wildcard()
        |> Enum.map(&File.read!/1)
        |> Enum.join("\n")

      refute sources =~ "DBConnection.stream"
      refute sources =~ "DBConnection.prepare_stream"
      refute sources =~ "binary_to_term"
    end
  end

  describe "2.10.3 changelog" do
    test "documents the MFArgs enumerable hardening" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## v2.10.3 (2026-11-24)"
      assert changelog =~ "CVE-2026-133555"
      assert changelog =~ "Do not accept MFArgs"

      v2103 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v2.10.3"))

      assert v2103
      assert v2103 =~ ":configure"
      assert v2103 =~ "stale ownership deadline"
      assert v2103 =~ "Reject checkouts after deadline"
      assert v2103 =~ "Wrap user options"
      refute v2103 =~ "Breaking"
    end
  end

  describe "EEF-CVE-2026-133555 stream log option" do
    test "stream constructors normalize MFArgs log before reduce" do
      source = File.read!(@db_connection_src)
      assert source =~ "def stream(%DBConnection{} = conn, query, params, opts \\\\ []) do"
      assert source =~ "opts = normalize_log(opts)"
      assert source =~ "def reduce(%DBConnection.Stream{}"
      assert source =~ "already_normalized_meter(opts)"
      assert source =~ "defp log(fun, entry), do: fun.(entry)"
      refute source =~ "defp log({mod, fun, args}, entry)"
    end

    test "stream/4 stores a 1-arity log function instead of an MFA tuple" do
      conn = %DBConnection{}
      stream = DBConnection.stream(conn, "SELECT 1", [], log: {LogProbe, :mark, [self()]})

      assert %DBConnection.Stream{conn: ^conn, query: "SELECT 1", params: [], opts: opts} =
               stream

      assert is_function(opts[:log], 1)
      refute match?({_mod, _fun, _args}, opts[:log])
    end

    test "prepare_stream/4 stores a 1-arity log function instead of an MFA tuple" do
      conn = %DBConnection{}

      stream =
        DBConnection.prepare_stream(conn, "SELECT 1", [], log: {LogProbe, :mark, [self()]})

      assert %DBConnection.PrepareStream{
               conn: ^conn,
               query: "SELECT 1",
               params: [],
               opts: opts
             } = stream

      assert is_function(opts[:log], 1)
      refute match?({_mod, _fun, _args}, opts[:log])
    end

    test "enumerating a forged stream with an MFA log does not apply it" do
      forged = %DBConnection.Stream{
        conn: %DBConnection{},
        query: "SELECT 1",
        params: [],
        opts: [log: {LogProbe, :mark, [self()]}]
      }

      log =
        capture_log(fn ->
          assert_raise Protocol.UndefinedError, fn -> Enum.to_list(forged) end
        end)

      # Logging the declare error used to apply `{mod, fun, args}`; 2.10.3
      # treats the stored MFA as the log function itself and raises.
      assert log =~ "BadFunctionError"
      assert log =~ "expected a function, got:"
      refute_received {:log_probe, _}
    end
  end

  describe "ConnectionError and EncodeError still match app usage" do
    test "ConnectionError still exposes reason: :timeout" do
      error = DBConnection.ConnectionError.exception("checkout timed out")
      assert %DBConnection.ConnectionError{} = error
      error = %{error | reason: :timeout}
      assert match?(%DBConnection.ConnectionError{reason: :timeout}, error)
    end

    test "EncodeError is still raisable with a message" do
      assert_raise DBConnection.EncodeError, "bad value", fn ->
        raise DBConnection.EncodeError, "bad value"
      end
    end

    test "Repo checkout still runs a query through db_connection" do
      assert {:ok, %{rows: [[1]]}} = Repo.query("SELECT 1")
    end
  end
end
