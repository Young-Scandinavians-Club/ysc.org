defmodule Ysc.NonmemberIncome.ThresholdCheckWorker do
  @moduledoc """
  Weekly check that public (non-member) income stays clear of the 501(c)(7)
  15% limit. See `Ysc.NonmemberIncome` for how the share is estimated.

  While either the year to date or the trailing 12 months is at or above the
  warning threshold it posts a Discord alert every week, and emails the board
  once per level (warning, critical) per calendar year. Quiet otherwise.

  Scheduled to run: 0 17 * * 1 (Mondays 17:00 UTC, 9:00 AM PST)

  An optional `"now"` arg (ISO 8601) evaluates the windows as of that instant
  instead of the current time.
  """

  use Oban.Worker, queue: :maintenance, max_attempts: 3

  require Ysc.Logging

  alias Ysc.Alerts.Discord
  alias Ysc.NonmemberIncome
  alias Ysc.ReportingPeriods
  alias YscWeb.Emails.NonmemberIncomeBoardAlert
  alias YscWeb.Emails.Notifier

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    now = job_now(args)
    result = NonmemberIncome.check(now)

    log_metadata = [
      status: result.status,
      year_to_date_pct: format_pct(result.year_to_date.share_pct),
      trailing_12_months_pct: format_pct(result.trailing_12_months.share_pct)
    ]

    Ysc.Logging.info("Non-member income check completed", log_metadata)

    if result.status in [:warning, :critical] do
      # Attempt both, then fail the job if either failed so Oban retries. A
      # retry may repost to Discord; the board email's idempotency key keeps
      # an already scheduled email from going out twice.
      job_result(send_alert(result), email_board(result, now), result.status)
    else
      {:ok, result.status}
    end
  end

  defp job_now(%{"now" => iso}) when is_binary(iso) do
    {:ok, now, _offset} = DateTime.from_iso8601(iso)
    now
  end

  defp job_now(_args), do: DateTime.utc_now()

  @doc false
  # Combines the Discord and board-email outcomes into the job result. A
  # missing webhook URL is configuration (e.g. sandbox), not a transient
  # failure, so it is not retried.
  def job_result(discord, board, status) do
    case {discord, board} do
      {{:error, reason}, _} when reason != :no_webhook_url ->
        {:error, {:discord, reason}}

      {_, {:error, reason}} ->
        Ysc.Logging.warning("Failed to schedule non-member income board email",
          reason: inspect(reason)
        )

        {:error, {:board_email, reason}}

      _ ->
        {:ok, status}
    end
  end

  defp send_alert(result) do
    limit = NonmemberIncome.limit_pct()

    Discord.send_alert(
      title: title(result.status, limit),
      description:
        "YSC may take no more than #{limit}% of gross receipts from " <>
          "non-members (501(c)(7) safe harbor). This estimate counts " <>
          "non-member event tickets against all revenue in the app; " <>
          "interest and other QuickBooks-only income are left out, so the " <>
          "true share is somewhat lower. Consider making upcoming public " <>
          "tiers member-guest only, and confirm against QuickBooks.",
      color: result.status,
      fields: [
        period_field("Year to date", result.year_to_date),
        period_field("Trailing 12 months", result.trailing_12_months),
        %{
          name: "Thresholds",
          value:
            "warning #{NonmemberIncome.setting(:warning_pct)}% · " <>
              "critical #{NonmemberIncome.setting(:critical_pct)}% · " <>
              "limit #{limit}%",
          inline: false
        }
      ],
      timestamp: DateTime.utc_now()
    )
  end

  # One email per level per club-local calendar year; the idempotency key makes
  # later weekly runs at the same level a no-op.
  defp email_board(result, now) do
    year = ReportingPeriods.local_date(now).year

    Notifier.schedule_email(
      Ysc.EmailConfig.board_email(),
      "nonmember_income_#{result.status}_#{year}",
      NonmemberIncomeBoardAlert.get_subject(result),
      NonmemberIncomeBoardAlert.get_template_name(),
      NonmemberIncomeBoardAlert.build_assigns(result),
      "",
      nil
    )
  end

  defp title(:critical, limit),
    do: "🚨 Non-member income close to the #{limit}% limit"

  defp title(_status, limit),
    do: "⚠️ Non-member income approaching the #{limit}% limit"

  defp period_field(name, period) do
    value =
      case period.status do
        :insufficient_data ->
          "Not enough revenue yet (#{money(period.gross_receipts)})"

        _ ->
          "**#{format_pct(period.share_pct)}** — " <>
            "#{money(period.public_revenue)} public of " <>
            "#{money(period.gross_receipts)}"
      end

    %{name: name, value: value, inline: true}
  end

  defp money(%Decimal{} = amount) do
    Money.new(:USD, amount) |> Money.to_string!(fractional_digits: 0)
  end

  defp format_pct(nil), do: "n/a"
  defp format_pct(%Decimal{} = pct), do: "#{Decimal.to_string(pct)}%"
end
