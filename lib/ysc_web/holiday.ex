defmodule YscWeb.Holiday do
  @moduledoc """
  Seasonal flourishes that switch on by themselves every December: the santa
  hat on the logo, the snowfall on the home page and the "God Jul" dashboard
  greeting.

  There is no config, flag or year in here on purpose. `december?/1` looks at
  the current month in the club's timezone (Pacific by default, via
  `YscWeb.TimeZone.default/0`), so the decorations appear on December 1st and
  disappear on January 1st, every year.
  """

  @december 12

  @doc """
  Whether it is currently December in the club's timezone.

  Accepts any `Date` (or `DateTime`) so tests can pin the calendar without
  touching the clock.
  """
  @spec december?(Date.t() | DateTime.t() | nil) :: boolean()
  def december?(date \\ nil)

  def december?(nil), do: december?(today())
  def december?(%Date{month: month}), do: month == @december
  def december?(%DateTime{month: month}), do: month == @december

  @doc """
  The "Merry Christmas" greeting for a member's most connected country.

  Accepts the same country names and ISO codes as the regular dashboard
  greeting and falls back to the Swedish/Norwegian "God Jul".
  """
  @spec christmas_greeting(String.t() | nil) :: String.t()
  def christmas_greeting(country) when country in ["Denmark", "DK"],
    do: "Glædelig Jul"

  def christmas_greeting(country) when country in ["Finland", "FI"],
    do: "Hyvää joulua"

  def christmas_greeting(country) when country in ["Iceland", "IS"],
    do: "Gleðileg jól"

  def christmas_greeting(_country), do: "God Jul"

  # Tests pin the calendar with `Application.put_env(:ysc, :holiday_today, date)`.
  defp today do
    case Application.get_env(:ysc, :holiday_today) do
      %Date{} = date -> date
      _ -> clock_today()
    end
  end

  defp clock_today do
    case DateTime.now(YscWeb.TimeZone.default()) do
      {:ok, now} -> DateTime.to_date(now)
      {:error, _} -> Date.utc_today()
    end
  end
end
