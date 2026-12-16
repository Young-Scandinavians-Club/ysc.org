defmodule Ysc.Credo.NoDirectLogger do
  use Credo.Check,
    id: "EX9005",
    base_priority: :high,
    category: :warning,
    param_defaults: [
      files: %{
        included: ["lib/**/*.ex"],
        # The wrapper itself has to call Logger.
        excluded: ["lib/ysc/logging.ex"]
      }
    ],
    explanations: [
      check: """
      Log through `Ysc.Logging`, not `Logger`.

      `Ysc.Logging.error/2` reports to Sentry with the error, stacktrace, extra
      data and tags attached. A bare `Logger.error/2` only writes a line to the
      log, so the failure never reaches Sentry and nobody is told about it.
      The other levels go through the same module so every message is shaped
      the same way and is silent in tests.

          require Ysc.Logging

          Ysc.Logging.error("Payment failed",
            error: error,
            stacktrace: __STACKTRACE__,
            extra: %{payment_id: payment.id}
          )

      `require Logger` is flagged too: it only exists to call the macros above.
      """
    ]

  @levels [:error, :warning, :warn, :info, :debug, :notice]

  @impl Credo.Check
  def run(%Credo.SourceFile{} = source_file, params) do
    issue_meta = IssueMeta.for(source_file, params)

    source_file
    |> Credo.Code.prewalk(&traverse(&1, &2, issue_meta))
    |> Enum.reverse()
  end

  # Logger.info("...") and friends
  defp traverse(
         {{:., _, [{:__aliases__, _, [:Logger]}, level]}, meta, _args} = ast,
         issues,
         issue_meta
       )
       when level in @levels do
    {ast, [issue_for(issue_meta, meta[:line], "Logger.#{level}") | issues]}
  end

  # require Logger
  defp traverse(
         {:require, meta, [{:__aliases__, _, [:Logger]} | _]} = ast,
         issues,
         issue_meta
       ) do
    {ast, [issue_for(issue_meta, meta[:line], "require Logger") | issues]}
  end

  defp traverse(ast, issues, _issue_meta), do: {ast, issues}

  defp issue_for(issue_meta, line_no, trigger) do
    format_issue(issue_meta,
      message:
        "Use Ysc.Logging instead of #{trigger}: bare Logger calls never reach " <>
          "Sentry. See `mix credo explain #{id()}` for details.",
      trigger: trigger,
      line_no: line_no
    )
  end
end
