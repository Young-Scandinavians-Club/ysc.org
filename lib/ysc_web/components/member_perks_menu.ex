defmodule YscWeb.Components.MemberPerksMenu do
  @moduledoc """
  Navbar indicator for free nights, discounts and held tickets. Renders
  nothing when the member has none.
  """
  use YscWeb, :html

  alias Ysc.MemberPerks

  attr :perks, :map, default: nil

  def member_perks_menu(assigns) do
    assigns =
      assign(
        assigns,
        :count,
        if(assigns.perks, do: MemberPerks.count(assigns.perks), else: 0)
      )

    ~H"""
    <div
      :if={@count > 0}
      id="member-perks"
      class="relative"
      phx-click-away={hide_dropdown("#member-perks-menu")}
    >
      <button
        type="button"
        id="member-perks-menuLink"
        data-dropdown-toggle="member-perks-menu"
        aria-expanded="false"
        aria-label={"Waiting for you: #{@count}"}
        class="nav-link relative inline-flex items-center justify-center h-10 w-10 rounded-sm text-zinc-900 hover:bg-zinc-100 transition-colors"
        phx-click={toggle_dropdown("#member-perks-menu")}
      >
        <.icon name="hero-gift" class="w-6 h-6" />
        <span
          id="member-perks-count"
          class="absolute top-0.5 right-0 min-w-4.5 h-4.5 px-1 inline-flex items-center justify-center rounded-full bg-rose-600 text-white text-xs font-bold leading-none"
        >
          {@count}
        </span>
      </button>

      <div
        id="member-perks-menu"
        class="dropdown-panel absolute z-110 hidden right-0 mt-1 w-80 max-w-[calc(100vw-2rem)] max-h-[70vh] overflow-y-auto font-normal bg-white text-zinc-900 divide-y divide-zinc-100 rounded-sm shadow-lg border border-zinc-100 origin-top-right"
      >
        <p class="px-4 py-3 type-eyebrow text-xs text-zinc-500">Waiting for you</p>
        <ul class="divide-y divide-zinc-100">
          <li :for={ent <- @perks.entitlements} id={"perk-entitlement-#{ent.id}"}>
            <.perk_row
              icon={entitlement_icon(ent)}
              title={entitlement_title(ent)}
              details={entitlement_details(ent)}
              links={entitlement_links(ent)}
            />
          </li>
          <li :for={hold <- @perks.ticket_holds} id={"perk-ticket-hold-#{hold.id}"}>
            <.perk_row
              icon="hero-ticket"
              title={hold_title(hold)}
              details={hold_details(hold)}
              links={[{"Get tickets", ~p"/events/#{hold.ticket_tier.event.id}"}]}
            />
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :details, :list, required: true
  attr :links, :list, required: true

  defp perk_row(assigns) do
    ~H"""
    <div class="flex gap-3 px-4 py-3">
      <.icon name={@icon} class="w-5 h-5 shrink-0 mt-0.5 text-blue-700" />
      <div class="min-w-0">
        <p class="text-sm font-bold">{@title}</p>
        <p :for={detail <- @details} class="text-xs text-zinc-600">{detail}</p>
        <div class="mt-1 flex flex-wrap gap-x-3">
          <.link
            :for={{label, href} <- @links}
            navigate={href}
            phx-click={hide_dropdown("#member-perks-menu")}
            class="text-sm font-bold text-blue-700 hover:text-blue-900 underline"
          >
            {label}
          </.link>
        </div>
      </div>
    </div>
    """
  end

  defp entitlement_icon(%{benefit_kind: :free_nights}), do: "hero-moon"
  defp entitlement_icon(_ent), do: "hero-receipt-percent"

  defp entitlement_title(%{benefit_kind: :free_nights, free_nights: n} = ent) do
    "#{n} free #{if n == 1, do: "night", else: "nights"} #{place(ent.property)}"
  end

  defp entitlement_title(%{benefit_kind: :percent_off} = ent) do
    percent =
      ent.percent_off |> Decimal.normalize() |> Decimal.to_string(:normal)

    "#{percent}% off a stay #{place(ent.property)}"
  end

  defp entitlement_title(%{benefit_kind: :fixed_amount_off} = ent) do
    "#{Ysc.MoneyHelper.format_money!(ent.amount_off)} off a stay #{place(ent.property)}"
  end

  defp place(:clear_lake), do: "at Clear Lake"
  defp place(:tahoe), do: "at Tahoe"
  defp place(nil), do: "at either cabin"

  defp entitlement_details(ent) do
    [
      ent.max_guests && ent.max_guests == 1 && "For one guest",
      ent.expires_at && "Book by #{pacific_date(ent.expires_at)}",
      "Applied automatically at checkout"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp entitlement_links(%{property: :clear_lake}),
    do: [{"Book Clear Lake", ~p"/bookings/clear-lake"}]

  defp entitlement_links(%{property: :tahoe}),
    do: [{"Book Tahoe", ~p"/bookings/tahoe"}]

  defp entitlement_links(_ent),
    do: [
      {"Book Clear Lake", ~p"/bookings/clear-lake"},
      {"Book Tahoe", ~p"/bookings/tahoe"}
    ]

  defp hold_title(%{quantity: 1}), do: "1 ticket held for you"
  defp hold_title(%{quantity: n}), do: "#{n} tickets held for you"

  defp hold_details(hold) do
    discount = hold.discount_percentage

    [
      "#{hold.ticket_tier.event.title} · #{hold.ticket_tier.name}",
      discount && Decimal.positive?(discount) &&
        "#{discount |> Decimal.normalize() |> Decimal.to_string(:normal)}% off",
      hold.expires_at && "Held until #{pacific_date(hold.expires_at)}"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp pacific_date(%DateTime{} = at) do
    at
    |> DateTime.shift_zone!("America/Los_Angeles")
    |> Calendar.strftime("%b %-d, %Y")
  end
end
