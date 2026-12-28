defmodule Ysc.Merch.ReturnPolicy do
  @moduledoc """
  Member-facing wording for returns and exchanges, shared by the shop pages and
  emails so they never disagree.

  Items are made to order by Printful, which does not take back a wrong size or
  color or a change of mind. It does replace or refund damaged, misprinted and
  wrong items, but only when the club claims within 30 days of delivery. Members
  get a shorter window so the club has time to file.
  """

  @report_days 14

  @doc "Days after delivery that a member has to report a problem."
  @spec report_days() :: pos_integer()
  def report_days, do: @report_days

  @doc "Why a wrong size, wrong color or change of mind can't be returned."
  @spec no_returns() :: String.t()
  def no_returns do
    "Everything is made to order, so we can't take returns or exchanges " <>
      "for the wrong size or color, or if you change your mind."
  end

  @doc """
  What happens when an item arrives with something wrong. `comp?` is true for
  orders the club paid for, where there is nothing to refund.
  """
  @spec problem(boolean()) :: String.t()
  def problem(comp? \\ false) do
    "If something arrives damaged, misprinted or isn't what you ordered, " <>
      "tell us within #{@report_days} days of delivery and #{remedy(comp?)}."
  end

  defp remedy(true), do: "we'll replace it"
  defp remedy(false), do: "we'll replace it or refund you"
end
