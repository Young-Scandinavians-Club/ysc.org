defmodule YscWeb.Emails.NonmemberIncomeBoardAlert do
  @moduledoc """
  Email to the board when the estimated share of income from non-members
  reaches the warning or critical threshold of the 501(c)(7) 15% limit.

  Sent by `Ysc.NonmemberIncome.ThresholdCheckWorker`, at most once per level
  (warning, critical) per calendar year. See `Ysc.NonmemberIncome` for how
  the estimate is made.
  """
  use MjmlEEx,
    mjml_template: "templates/nonmember_income_board_alert.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers, only: [absolute_url: 1, format_money: 1]

  alias Ysc.NonmemberIncome

  def get_template_name, do: "nonmember_income_board_alert"

  @doc """
  Subject line, quoting the higher of the two estimated shares. Accepts the
  `Ysc.NonmemberIncome.check/1` result or the assigns from `build_assigns/1`.
  """
  def get_subject(%{highest_share: share, limit_pct: limit}),
    do: "501(c)(7): non-member income at #{share} (limit #{limit})"

  def get_subject(%{year_to_date: _, trailing_12_months: _} = result),
    do: result |> build_assigns() |> get_subject()

  @doc "Builds template assigns from `Ysc.NonmemberIncome.check/1`."
  def build_assigns(result) do
    %{
      headline: headline(result.status),
      highest_share: highest_share(result),
      limit_pct: "#{NonmemberIncome.limit_pct()}%",
      warning_pct: "#{NonmemberIncome.setting(:warning_pct)}%",
      critical_pct: "#{NonmemberIncome.setting(:critical_pct)}%",
      periods: [
        period_row("Year to date", result.year_to_date),
        period_row("Last 12 months", result.trailing_12_months)
      ],
      admin_money_url: absolute_url("/admin/money")
    }
  end

  defp headline(:critical), do: "Non-member income is close to the limit"
  defp headline(_status), do: "Non-member income is approaching the limit"

  defp period_row(name, period) do
    %{
      name: name,
      share: format_pct(period.share_pct),
      public_revenue: money(period.public_revenue),
      gross_receipts: money(period.gross_receipts),
      enough_data: period.status != :insufficient_data
    }
  end

  defp highest_share(result) do
    [result.year_to_date, result.trailing_12_months]
    |> Enum.reject(&(&1.status == :insufficient_data))
    |> Enum.map(& &1.share_pct)
    |> Enum.max(Decimal, fn -> nil end)
    |> format_pct()
  end

  defp money(%Decimal{} = amount), do: format_money(Money.new(:USD, amount))

  defp format_pct(nil), do: "n/a"
  defp format_pct(%Decimal{} = pct), do: "#{Decimal.to_string(pct)}%"
end
