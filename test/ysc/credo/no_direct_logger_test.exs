defmodule Ysc.Credo.NoDirectLoggerTest do
  use Credo.Test.Case

  alias Ysc.Credo.NoDirectLogger

  # credo is a `runtime: false` dependency, so its services are not running.
  setup_all do
    {:ok, _} = Application.ensure_all_started(:credo)
    :ok
  end

  describe "calls that bypass Ysc.Logging" do
    for level <- ~w(error warning warn info debug notice)a do
      test "flags Logger.#{level}/1" do
        """
        defmodule Sample do
          def run, do: Logger.#{unquote(level)}("something happened")
        end
        """
        |> to_source_file()
        |> run_check(NoDirectLogger)
        |> assert_issue()
      end
    end

    test "flags Logger.error/2 with metadata" do
      """
      defmodule Sample do
        def run(id), do: Logger.error("failed", id: id)
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> assert_issue()
    end

    test "flags `require Logger`, which only exists to call it" do
      """
      defmodule Sample do
        require Logger
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> assert_issue()
    end

    test "reports every offence in a file" do
      """
      defmodule Sample do
        require Logger

        def run do
          Logger.info("a")
          Logger.error("b")
        end
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> assert_issues(fn issues -> length(issues) == 3 end)
    end
  end

  describe "code that is fine" do
    test "does not flag Ysc.Logging" do
      """
      defmodule Sample do
        require Ysc.Logging

        def run(id) do
          Ysc.Logging.info("started", id: id)
          Ysc.Logging.error("failed", id: id)
        end
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> refute_issues()
    end

    test "does not flag Logger functions that are not log calls" do
      """
      defmodule Sample do
        def run, do: Logger.metadata(request_id: "abc")
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> refute_issues()
    end

    test "does not flag a different module whose name ends in Logger" do
      """
      defmodule Sample do
        def run, do: AuditLogger.info("hello")
      end
      """
      |> to_source_file()
      |> run_check(NoDirectLogger)
      |> refute_issues()
    end
  end
end
