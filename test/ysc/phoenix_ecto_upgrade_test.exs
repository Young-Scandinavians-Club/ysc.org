defmodule Ysc.PhoenixEctoUpgradeTest do
  @moduledoc """
  Guards the phoenix_ecto 4.7.0 → 4.7.1 upgrade.

  4.7.1 is a patch: the package mix.exs uses `elixirc_options:
  [no_warn_undefined: ...]` instead of the removed `xref: [exclude: ...]`
  so compiling as a dependency on Elixir 1.20 no longer warns.
  `Phoenix.Ecto.CheckRepoStatus` still defaults `:migration_lock` to
  `false` (`Keyword.put_new/3`; 4.7.0 already disabled the lock).
  `Phoenix.Ecto.SQL.Sandbox.decode_metadata/1` validates `repo` /
  `owner` / `trap_exit` types so a client-supplied header cannot pass a
  non-pid owner. Public CheckRepoStatus and FormData APIs are unchanged.

  We plug `CheckRepoStatus` in the code-reloader block only (`otp_app:
  :ysc`, no `:migration_lock`). We do not use
  `Phoenix.Ecto.SQL.Sandbox` (tests use `Ecto.Adapters.SQL.Sandbox`
  behind our own `:sql_sandbox` flag). extras: none (ecto 3.15.0,
  phoenix_html 4.4.0, plug 1.20.6, phoenix_template 1.1.0, telemetry
  1.4.3).
  """
  use YscWeb.ConnCase, async: false

  alias Phoenix.Ecto.CheckRepoStatus
  alias Phoenix.Ecto.SQL.Sandbox

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/phoenix_ecto/CHANGELOG.md", __DIR__)
  @package_mix Path.expand("../../deps/phoenix_ecto/mix.exs", __DIR__)
  @check_repo Path.expand(
                "../../deps/phoenix_ecto/lib/phoenix_ecto/check_repo_status.ex",
                __DIR__
              )
  @sandbox Path.expand(
             "../../deps/phoenix_ecto/lib/phoenix_ecto/sql/sandbox.ex",
             __DIR__
           )
  @endpoint Path.expand("../../lib/ysc_web/endpoint.ex", __DIR__)
  @lib_root Path.expand("../../lib", __DIR__)
  @async_helpers Path.expand(
                   "../../lib/ysc_web/live/async_helpers.ex",
                   __DIR__
                 )
  @test_config Path.expand("../../config/test.exs", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:phoenix_ecto)
    {:module, CheckRepoStatus} = Code.ensure_loaded(CheckRepoStatus)
    {:module, Sandbox} = Code.ensure_loaded(Sandbox)

    {:module, Phoenix.HTML.FormData.Ecto.Changeset} =
      Code.ensure_loaded(Phoenix.HTML.FormData.Ecto.Changeset)

    :ok
  end

  describe "4.7.1 Hex lock and public APIs" do
    test "locks the Hex package to 4.7.1" do
      assert to_string(Application.spec(:phoenix_ecto, :vsn)) == "4.7.1"
    end

    test "mix.exs pins the patched floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:phoenix_ecto, "~> 4.7.1"})
      refute mix_exs =~ ~s({:phoenix_ecto, "~> 4.7"},)
    end

    test "companion lock is 4.7.1 with extras unchanged" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"phoenix_ecto": {:hex, :phoenix_ecto, "4.7.1"|
      refute lock =~ ~s|"phoenix_ecto": {:hex, :phoenix_ecto, "4.7.0"|
      assert lock =~ ~s|"ecto": {:hex, :ecto, "3.15.0"|
      assert lock =~ ~s|"ecto_sql": {:hex, :ecto_sql, "3.15.0"|
      assert lock =~ ~s|"phoenix_html": {:hex, :phoenix_html, "4.4.0"|
      assert lock =~ ~s|"plug": {:hex, :plug, "1.20.6"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"cowboy": {:hex, :cowboy, "2.23.0"|
      assert lock =~ ~s|"ranch": {:hex, :ranch, "2.5.0"|
    end

    test "CheckRepoStatus and Sandbox APIs we use still exist" do
      assert function_exported?(CheckRepoStatus, :init, 1)
      assert function_exported?(CheckRepoStatus, :call, 2)
      assert function_exported?(Sandbox, :encode_metadata, 1)
      assert function_exported?(Sandbox, :decode_metadata, 1)
      assert function_exported?(Sandbox, :metadata_for, 2)
      assert function_exported?(Sandbox, :metadata_for, 3)
      assert function_exported?(Sandbox, :allow, 2)
    end

    test "package elixir requirement is ~> 1.11 which we satisfy" do
      mix_exs = File.read!(@package_mix)
      assert mix_exs =~ ~s(elixir: "~> 1.11")
      assert mix_exs =~ ~s(@version "4.7.1")
      assert Version.match?(System.version(), "~> 1.20")
    end
  end

  describe "4.7.1 changelog and Elixir 1.20 warning fix" do
    test "documents the Elixir warning fix and not a breaking change" do
      changelog = File.read!(@changelog)

      v471 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v4.7.1"))

      assert v471
      assert v471 =~ "Fix warnings in more recent Elixir versions"
      refute v471 =~ "Breaking"
    end

    test "package mix.exs uses elixirc_options no_warn_undefined, not xref" do
      mix_exs = File.read!(@package_mix)
      assert mix_exs =~ "elixirc_options:"
      assert mix_exs =~ "no_warn_undefined:"
      assert mix_exs =~ "{Ecto.Migrator, :migrations, 3}"
      assert mix_exs =~ "{Ecto.Migrator, :migrations_path, 1}"
      refute mix_exs =~ "xref:"
    end
  end

  describe "CheckRepoStatus migration_lock default" do
    test "source defaults migration_lock to false via put_new" do
      source = File.read!(@check_repo)
      assert source =~ "Defaults to `false`"
      assert source =~ "Keyword.put_new(:migration_lock, false)"
    end

    test "passes through when Ysc.Repo is up and migrated" do
      opts = CheckRepoStatus.init(otp_app: :ysc)
      conn = CheckRepoStatus.call(build_conn(), opts)
      assert conn.status == nil
      refute conn.halted
    end

    test "default migration_lock is false and can be overridden" do
      parent = self()

      mock = fn repo, _dirs, migration_opts ->
        send(parent, {:migration_check, repo, migration_opts})
        []
      end

      conn = build_conn()

      CheckRepoStatus.call(conn,
        otp_app: :ysc,
        mock_migrations_fn: mock
      )

      assert_received {:migration_check, Ysc.Repo, default_opts}
      assert Keyword.get(default_opts, :migration_lock) == false

      CheckRepoStatus.call(conn,
        otp_app: :ysc,
        mock_migrations_fn: mock,
        migration_lock: true
      )

      assert_received {:migration_check, Ysc.Repo, override_opts}
      assert Keyword.get(override_opts, :migration_lock) == true
    end

    test "prefix is kept and migration_lock still defaults false" do
      parent = self()

      mock = fn _repo, _dirs, migration_opts ->
        send(parent, {:migration_opts, migration_opts})
        []
      end

      CheckRepoStatus.call(build_conn(),
        otp_app: :ysc,
        mock_migrations_fn: mock,
        prefix: "tenant_1"
      )

      assert_received {:migration_opts, opts}
      assert Keyword.get(opts, :prefix) == "tenant_1"
      assert Keyword.get(opts, :migration_lock) == false
    end
  end

  describe "Sandbox.decode_metadata/1 validates the shape of each key" do
    test "source validates repo, owner pid, and boolean trap_exit" do
      source = File.read!(@sandbox)

      assert source =~
               "defp validate_metadata(%{repo: repo, owner: owner} = metadata)"

      assert source =~ "when is_pid(owner)"
      assert source =~ "is_boolean(trap_exit)"
      assert source =~ "defp validate_metadata(_), do: %{}"
    end

    test "round-trips metadata_for/2 and drops extra keys" do
      encoded = Sandbox.encode_metadata(Sandbox.metadata_for(Ysc.Repo, self()))

      assert Sandbox.decode_metadata(encoded) == %{
               repo: Ysc.Repo,
               owner: self(),
               trap_exit: true
             }

      extra =
        Sandbox.encode_metadata(%{
          repo: Ysc.Repo,
          owner: self(),
          extra: :dropped
        })

      assert Sandbox.decode_metadata(extra) == %{
               repo: Ysc.Repo,
               owner: self(),
               trap_exit: false
             }
    end

    test "rejects unexpected types for repo, owner, and trap_exit" do
      struct_repo =
        Sandbox.encode_metadata(%{repo: %{__struct__: Foo}, owner: self()})

      assert Sandbox.decode_metadata(struct_repo) == %{}

      non_pid =
        Sandbox.encode_metadata(%{repo: Ysc.Repo, owner: "nope"})

      assert Sandbox.decode_metadata(non_pid) == %{}

      bad_trap =
        Sandbox.encode_metadata(%{
          repo: Ysc.Repo,
          owner: self(),
          trap_exit: "nope"
        })

      assert Sandbox.decode_metadata(bad_trap) == %{}
    end
  end

  describe "app usage is unchanged" do
    test "endpoint plugs CheckRepoStatus only in the code-reloader block" do
      endpoint = File.read!(@endpoint)
      assert endpoint =~ "if code_reloading? do"
      assert endpoint =~ "plug Phoenix.Ecto.CheckRepoStatus, otp_app: :ysc"
      refute endpoint =~ "migration_lock"
      refute endpoint =~ "Phoenix.Ecto.SQL.Sandbox"
    end

    test "lib does not call Phoenix.Ecto.SQL.Sandbox or allow_ecto_sandbox" do
      files =
        Path.wildcard(Path.join(@lib_root, "**/*.{ex,heex}"))

      Enum.each(files, fn path ->
        source = File.read!(path)
        refute source =~ "Phoenix.Ecto.SQL.Sandbox"
        refute source =~ "allow_ecto_sandbox"
      end)
    end

    test "sql_sandbox is our Ecto.Adapters.SQL.Sandbox flag, not Phoenix.Ecto" do
      test_config = File.read!(@test_config)
      assert test_config =~ "config :ysc, sql_sandbox: true"

      helpers = File.read!(@async_helpers)
      assert helpers =~ "Application.get_env(:ysc, :sql_sandbox)"
      assert helpers =~ "Ecto.Adapters.SQL.Sandbox.allow"
      refute helpers =~ "Phoenix.Ecto.SQL.Sandbox"
    end
  end
end
