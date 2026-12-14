defmodule Ysc.SaunaTiles.Export do
  @moduledoc """
  Compiles the sauna tile orders into an Excel (.xlsx) workbook. Written with
  `Elixlsx` (pure Elixir). Four sheets:

    * `4x8 Text` and `4x8 Clip`: the engraver's order-sheet layout (the same
      columns as the club's previous tile order). Text tiles allow 23
      characters per line, clip art tiles 19 (with a `Clip Art` column). Each
      has a `LEN` count column per line, then the donor's contact details and
      contribution. Only orders with a submitted design are listed, one brick
      per row, oldest first.
    * `All orders`: every order, including those still waiting for a design,
      with donor, membership, donation and status details for the committee.
      Tiles an admin issued by hand are marked `Manual`, with the admin's note.
    * `Receipt check`: every completed donation to a tile-earning fund (donation
      and Stripe IDs, date, amount, donor, user ID and email, whether the amount
      earns a tile) next to the tile order it produced, plus manual orders with
      no donation, for cross-referencing against receipts.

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
    "Payment reference",
    "Source",
    "Admin note"
  ]

  @doc "Column headers, in order."
  def headers, do: @headers

  @doc """
  Builds the workbook. Returns `{:ok, binary}`.
  """
  def build do
    orders = SaunaTiles.list_orders_for_export()
    donations = SaunaTiles.list_fund_donations_for_export()

    {:ok, {_name, binary}} =
      orders
      |> to_workbook(donations)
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

  defp to_workbook(orders, donations) do
    designed = Enum.filter(orders, &(&1.status in [:submitted, :finalized]))
    {clip, text} = Enum.split_with(designed, &(&1.clip_art != nil))

    %Workbook{
      sheets: [
        engraver_sheet("4x8 Text", text, false),
        engraver_sheet("4x8 Clip", clip, true),
        all_orders_sheet(orders),
        receipts_sheet(orders, donations)
      ]
    }
  end

  defp all_orders_sheet(orders) do
    header_row =
      Enum.map(@headers, &[&1, bold: true, bg_color: "#E5E7EB"])

    %Sheet{
      name: "All orders",
      rows: [header_row | rows(orders)],
      col_widths: Enum.zip(1..length(@headers), widths()) |> Map.new()
    }
    |> Sheet.set_pane_freeze(1, 0)
  end

  # ---- Receipt cross-check -------------------------------------------------

  @receipt_headers [
    "Donation ID",
    "Payment reference",
    "Stripe payment ID",
    "Donation date",
    "Amount",
    "Fund",
    "Donor name",
    "Donor email",
    "User ID",
    "Member name",
    "Member email",
    "Tile earned by amount",
    "Tile order ID",
    "Tile type",
    "Clip art",
    "Tile status",
    "Tile source",
    "Admin note"
  ]

  @doc "Column headers of the receipt cross-check sheet."
  def receipt_headers, do: @receipt_headers

  @doc """
  Rows for the receipt cross-check sheet: every donation to a tile-earning
  fund (with the tile order it produced, if any), then the tile orders that
  have no donation behind them.
  """
  def receipt_rows(orders, donations) do
    by_payment =
      Map.new(Enum.filter(orders, & &1.payment_id), &{&1.payment_id, &1})

    donation_rows =
      Enum.map(donations, fn %{payment: payment} = donation ->
        receipt_row(donation, Map.get(by_payment, payment.id))
      end)

    donation_ids = MapSet.new(donations, & &1.payment.id)

    orphan_rows =
      orders
      |> Enum.reject(
        &(&1.payment_id && MapSet.member?(donation_ids, &1.payment_id))
      )
      |> Enum.map(&receipt_row(order_only_donation(&1), &1))

    donation_rows ++ orphan_rows
  end

  # A manual order with no (tile-fund) donation: only the order's own details.
  defp order_only_donation(order) do
    %{
      payment: order.payment,
      donor_name: order.donor_name,
      donor_email: order.donor_email
    }
  end

  defp receipt_row(%{payment: payment} = donation, order) do
    user = (payment && payment.user) || (order && order.user)

    [
      (payment && payment.id) || "",
      (payment && payment.reference_id) || "",
      (payment && payment.external_payment_id) || "",
      (payment && date(payment.payment_date)) || "",
      contribution_cell(payment),
      (payment && fund_name(payment)) || "",
      donation.donor_name || (order && order.donor_name) || "",
      donation.donor_email || (order && order.donor_email) || "",
      (user && user.id) || (order && order.user_id) || "",
      user_name(user),
      (user && user.email) || "",
      earned_label(payment),
      (order && order.id) || "",
      (order && tile_type(order.tile_tier)) || "No tile order",
      (order && TileOrder.clip_art_label(order.clip_art)) || "",
      (order && status_label(order.status)) || "",
      (order && source_label(order.source)) || "",
      (order && order.admin_note) || ""
    ]
  end

  defp fund_name(payment) do
    case Ysc.Stripe.DonationPaymentLink.payment_link_fund(payment) do
      %{account: account} -> account
      nil -> ""
    end
  end

  defp earned_label(nil), do: ""

  defp earned_label(payment) do
    case SaunaTiles.tile_tier_for_amount(payment.amount) do
      :clip_art -> "Text + clip art"
      :text_only -> "Text only"
      nil -> "None"
    end
  end

  defp receipts_sheet(orders, donations) do
    header_row =
      Enum.map(@receipt_headers, &[&1, bold: true, bg_color: "#E5E7EB"])

    %Sheet{
      name: "Receipt check",
      rows: [header_row | receipt_rows(orders, donations)],
      col_widths:
        [30, 18, 30, 14, 12, 20, 22, 30, 30, 22, 30, 18, 30, 16, 12, 16, 12, 40]
        |> Enum.with_index(1)
        |> Map.new(fn {width, col} -> {col, width} end)
    }
    |> Sheet.set_pane_freeze(1, 0)
  end

  # ---- Engraver sheets -----------------------------------------------------

  @engraver_headers_tail [
    "Last Name",
    "First Name",
    "Street Address",
    "City",
    "State",
    "Zip",
    "Phone",
    "Email",
    "Contribution Amount"
  ]

  # Row 10 is the header, as in the engraver's template; rows 1-8 hold the
  # title and instructions above it.
  defp engraver_sheet(name, orders, clip?) do
    max = TileOrder.max_line_length(if clip?, do: :art, else: nil)
    first_data_row = 11

    header =
      ["Brick", "Line 1", "Line 2", "Line 3"] ++
        if(clip?, do: ["Clip Art"], else: []) ++
        ["1", "2", "3"] ++ @engraver_headers_tail

    bricks =
      orders
      |> Enum.with_index(first_data_row)
      |> Enum.map(fn {order, row_number} ->
        engraver_row(order, row_number, clip?)
      end)

    %Sheet{
      name: name,
      rows:
        [
          ["", ["Donor List - YSC Tahoe Cabin Thank-You Tiles", bold: true]],
          [],
          [
            "",
            "This sheet is for 1, 2 or 3 line 4x8 laser engraved bricks. Each line is exactly as the donor typed it."
          ],
          [
            "",
            "Up to #{max} characters per line (including spaces and punctuation). Leading spaces position the text."
          ],
          [
            "",
            "Only orders with a submitted design are listed. Check spelling and capitalization before sending."
          ],
          [],
          [],
          [],
          [],
          Enum.map(header, &[&1, bold: true, bg_color: "#E5E7EB"])
        ] ++ bricks,
      col_widths: engraver_widths(clip?)
    }
  end

  defp engraver_row(order, row_number, clip?) do
    lines = TileOrder.lines(order)

    counts =
      Enum.map(~w(B C D), fn col -> {:formula, "LEN(#{col}#{row_number})"} end)

    [row_number - 10] ++
      lines ++
      if(clip?, do: [TileOrder.clip_art_label(order.clip_art) || ""], else: []) ++
      counts ++ contact_cells(order)
  end

  defp contact_cells(order) do
    {first, last} = donor_name_parts(order)
    user = order.user
    address = user && user.billing_address
    payment = order.payment

    [
      last,
      first,
      (address && address.address) || "",
      (address && address.city) || "",
      (address && address.region) || "",
      (address && address.postal_code) || "",
      (user && user.phone_number) || "",
      order.donor_email || "",
      contribution_cell(payment)
    ]
  end

  # A member's name comes from the account; otherwise the donor's name as
  # entered at checkout is split at its last space.
  defp donor_name_parts(%TileOrder{user: %{first_name: first, last_name: last}})
       when is_binary(first) and is_binary(last),
       do: {first, last}

  defp donor_name_parts(%TileOrder{donor_name: name}) do
    case name |> to_string() |> String.trim() |> String.split(~r/\s+/) do
      [""] -> {"", ""}
      [only] -> {"", only}
      parts -> {Enum.drop(parts, -1) |> Enum.join(" "), List.last(parts)}
    end
  end

  defp contribution_cell(nil), do: ""

  defp contribution_cell(payment) do
    [
      payment.amount |> Money.to_decimal() |> Decimal.to_float(),
      num_format: "$#,##0.00"
    ]
  end

  defp engraver_widths(false) do
    %{1 => 7, 2 => 28, 3 => 28, 4 => 28, 5 => 5, 6 => 5, 7 => 5}
    |> Map.merge(contact_widths(8))
  end

  defp engraver_widths(true) do
    %{1 => 7, 2 => 28, 3 => 28, 4 => 28, 5 => 14, 6 => 5, 7 => 5, 8 => 5}
    |> Map.merge(contact_widths(9))
  end

  defp contact_widths(start) do
    [18, 18, 28, 16, 8, 10, 16, 30, 18]
    |> Enum.with_index(start)
    |> Map.new(fn {width, col} -> {col, width} end)
  end

  defp widths do
    [24, 30, 10, 24, 14, 12, 12, 14, 14, 12, 26, 26, 26, 14, 20, 20, 18, 10, 40]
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
      (payment && payment.reference_id) || "",
      source_label(order.source),
      order.admin_note || ""
    ]
  end

  defp source_label(:admin), do: "Manual"
  defp source_label(_), do: "Donation"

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
