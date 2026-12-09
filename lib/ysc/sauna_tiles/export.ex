defmodule Ysc.SaunaTiles.Export do
  @moduledoc """
  Compiles every sauna tile order into an Excel (.xlsx) workbook for the
  engraver and the committee. Written with `Elixlsx` (pure Elixir).

  Text cells are written verbatim, spaces included (leading spaces position
  the text on the tile). They are stored as strings, so a line such as `=1+1`
  or `+1 555` is never read as a formula.
  """

  alias Elixlsx.{Sheet, Workbook}
  alias Ysc.Accounts
  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  @headers [
    "Donor name",
    "Donor email",
    "Member account",
    "Member name",
    "Account state",
    "Active membership",
    "Donation amount",
    "Donation date",
    "Tile type",
    "Clip art",
    "Line 1",
    "Line 2",
    "Line 3",
    "Status",
    "Submitted at",
    "Order created",
    "Payment reference"
  ]

  @doc "Column headers, in order."
  def headers, do: @headers

  @doc """
  Builds the workbook. Returns `{:ok, binary}`.
  """
  def build do
    orders = SaunaTiles.list_orders_for_export()

    {:ok, {_name, binary}} =
      orders
      |> to_workbook()
      |> Elixlsx.write_to_memory("sauna_tile_orders.xlsx")

    {:ok, binary}
  end

  @doc "Rows (lists of cell values) for the given orders, without the header."
  def rows(orders) do
    membership = membership_by_user_id(orders)
    Enum.map(orders, &row(&1, membership))
  end

  @doc "Suggested download file name."
  def filename(now \\ DateTime.utc_now()) do
    "sauna-tile-orders-#{Calendar.strftime(now, "%Y-%m-%d")}.xlsx"
  end

  defp to_workbook(orders) do
    header_row =
      Enum.map(@headers, &[&1, bold: true, bg_color: "#E5E7EB"])

    sheet =
      %Sheet{
        name: "Tile orders",
        rows: [header_row | rows(orders)],
        col_widths: Enum.zip(1..length(@headers), widths()) |> Map.new()
      }
      |> Sheet.set_pane_freeze(1, 0)

    %Workbook{sheets: [sheet]}
  end

  defp widths do
    [24, 30, 10, 24, 14, 12, 12, 14, 14, 12, 26, 26, 26, 14, 20, 20, 18]
  end

  defp row(%TileOrder{} = order, membership) do
    user = order.user
    payment = order.payment

    [
      order.donor_name || "",
      order.donor_email || "",
      yes_no(user != nil),
      user_name(user),
      (user && to_string(user.state)) || "",
      active_label(user, membership),
      (payment && Money.to_string!(payment.amount)) || "",
      (payment && date(payment.payment_date)) || "",
      tile_type(order.tile_tier),
      TileOrder.clip_art_label(order.clip_art) || "None",
      order.line_1,
      order.line_2,
      order.line_3,
      status_label(order.status),
      datetime(order.submitted_at),
      datetime(order.inserted_at),
      (payment && payment.reference_id) || "Added by admin"
    ]
  end

  defp tile_type(:clip_art), do: "Text + clip art"
  defp tile_type(:text_only), do: "Text only"

  defp status_label(:pending_design), do: "Pending design"
  defp status_label(:submitted), do: "Submitted"
  defp status_label(:finalized), do: "Finalized"

  defp yes_no(true), do: "Yes"
  defp yes_no(false), do: "No"

  defp user_name(nil), do: ""

  defp user_name(user),
    do: String.trim("#{user.first_name} #{user.last_name}")

  defp active_label(nil, _), do: ""

  defp active_label(user, membership),
    do: yes_no(Map.get(membership, user.id, false))

  defp membership_by_user_id(orders) do
    orders
    |> Enum.map(& &1.user)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> Map.new(fn user -> {user.id, Accounts.has_active_membership?(user)} end)
  end

  defp date(nil), do: ""
  defp date(%DateTime{} = dt), do: dt |> DateTime.to_date() |> Date.to_iso8601()

  defp datetime(nil), do: ""

  defp datetime(%DateTime{} = dt),
    do: Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
end
