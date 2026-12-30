defmodule YscWeb.OfferTicketsComponents do
  @moduledoc """
  Selling tickets to an event's waitlist: choosing which ones, shared by the
  selling page and the order confirmation page, and the button that leads there
  from the dashboard and Your Tickets.

  The LiveView that renders `offer_tickets_form/1` handles the `select`,
  `review`, `cancel-review`, `offer` and `withdraw` events and passes the rows
  from `Ysc.Waitlist.Listings.list_for_owner/2`.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents
  import Ysc.MoneyHelper, only: [format_price: 1]

  attr :id, :string, required: true
  attr :event_id, :string, required: true

  attr :sale, :map,
    required: true,
    doc: "from `Ysc.Waitlist.sale_summary/1`, or nil"

  attr :class, :any, default: nil

  @doc "Opens the selling page. Nothing while there is nothing to do there."
  def sell_tickets_button(assigns) do
    ~H"""
    <.button
      :if={@sale && @sale.status != :being_bought}
      id={@id}
      navigate={"/events/#{@event_id}/waitlist/offer-tickets"}
      color="zinc"
      variant="outline"
      class={@class}
    >
      <%= if @sale.status == :can_sell do %>
        <.icon name="hero-arrows-right-left" class="w-4 h-4" /> Sell to waitlist
      <% else %>
        <.icon name="hero-pencil-square" class="w-4 h-4" /> Manage sale
      <% end %>
    </.button>
    """
  end

  attr :id, :string, required: true
  attr :sale, :map, required: true

  @doc "Where the sale stands, in a few words."
  def sale_badge(assigns) do
    ~H"""
    <span
      :if={@sale}
      id={@id}
      class={[
        "inline-block px-2 py-1 text-xs font-bold rounded-sm",
        if(@sale.status == :can_sell,
          do: "bg-amber-100 text-amber-800",
          else: "bg-blue-100 text-blue-800"
        )
      ]}
    >
      {sale_badge_text(@sale)}
    </span>
    """
  end

  attr :id, :string, required: true
  attr :sale, :map, required: true
  attr :class, :any, default: nil

  @doc "One or two sentences on what selling means at this point."
  def sale_note(assigns) do
    ~H"""
    <p :if={@sale} id={@id} class={["text-sm text-zinc-600", @class]}>
      {sale_note_text(@sale)}
    </p>
    """
  end

  defp sale_badge_text(%{status: :can_sell}), do: "Sold out · Waitlist open"

  defp sale_badge_text(%{status: :being_bought, for_sale: 1}),
    do: "Someone is buying your ticket"

  defp sale_badge_text(%{status: :being_bought}),
    do: "Your tickets are being bought"

  defp sale_badge_text(%{for_sale: count, total: count}),
    do: "For sale to the waitlist"

  defp sale_badge_text(%{for_sale: count, total: total}),
    do: "#{count} of #{total} for sale to the waitlist"

  defp sale_note_text(%{status: :can_sell}),
    do:
      "Can't make it? Sell your ticket to a member on the waitlist. When it sells, we refund you, minus the credit card transaction fee."

  defp sale_note_text(%{status: :for_sale}),
    do: "Your ticket stays valid until someone pays for it."

  defp sale_note_text(%{status: :being_bought}),
    do: "We'll email you if the sale goes through."

  attr :rows, :list, required: true
  attr :selected, :any, required: true, doc: "a MapSet of ticket ids"
  attr :reviewing?, :boolean, default: false
  attr :form, :any, required: true

  @doc "The tickets to choose from, and the confirmation once some are chosen."
  def offer_tickets_form(assigns) do
    ~H"""
    <.form
      :if={@rows != []}
      for={@form}
      id="offer-tickets-form"
      phx-change="select"
      phx-submit="review"
      class="rounded-xl border border-zinc-200 bg-white divide-y divide-zinc-200"
    >
      <div
        :for={row <- @rows}
        id={"offer-ticket-#{row.ticket.id}"}
        class="flex flex-wrap items-center justify-between gap-4 p-5"
      >
        <div class="min-w-0">
          <.input
            :if={row.state == :offerable}
            type="checkbox"
            id={"offer-ticket-checkbox-#{row.ticket.id}"}
            name={"tickets[#{row.ticket.id}]"}
            value={MapSet.member?(@selected, row.ticket.id)}
            label={ticket_label(row.ticket)}
            checked={MapSet.member?(@selected, row.ticket.id)}
          />
          <p :if={row.state != :offerable} class="font-medium text-zinc-900">
            {ticket_label(row.ticket)}
          </p>
          <p class="mt-1 text-sm text-zinc-600">{state_text(row)}</p>
        </div>
        <.button
          :if={row.state == :listed}
          id={"offer-ticket-withdraw-#{row.ticket.id}"}
          type="button"
          variant="outline"
          color="zinc"
          phx-click="withdraw"
          phx-value-id={row.listing.id}
        >
          Take it back
        </.button>
      </div>

      <div :if={Enum.any?(@rows, &(&1.state == :offerable))} class="p-5">
        <.button
          id="offer-tickets-review"
          type="submit"
          disabled={MapSet.size(@selected) == 0}
        >
          Continue
        </.button>
      </div>
    </.form>

    <section
      :if={@reviewing?}
      id="offer-tickets-confirm"
      class="rounded-xl border-2 border-blue-600 bg-white p-6"
    >
      <h2 class="text-xl text-zinc-900 type-subhead">
        Sell {tickets(MapSet.size(@selected))} to the waitlist?
      </h2>
      <ul class="mt-3 list-disc space-y-2 pl-5 text-sm text-zinc-700">
        <li id="offer-tickets-refund">
          If {if MapSet.size(@selected) == 1,
            do: "it sells",
            else: "they all sell"}, we refund you about {format_price(
            selected_refund(@rows, @selected)
          )}. That is what you paid, minus the credit card transaction fee of {format_price(
            selected_fee(@rows, @selected)
          )}.
        </li>
        <li>
          Your ticket stays yours and stays valid until someone has paid for it. We can't promise it will sell.
        </li>
        <li>
          <strong>Once it's sold, you can't get it back.</strong>
          You can change your mind any time before that.
        </li>
      </ul>
      <div class="mt-5 flex flex-wrap gap-3">
        <.button id="offer-tickets-submit" type="button" phx-click="offer">
          Sell to the waitlist
        </.button>
        <.button
          id="offer-tickets-cancel"
          type="button"
          variant="outline"
          color="zinc"
          phx-click="cancel-review"
        >
          Go back
        </.button>
      </div>
    </section>
    """
  end

  @doc "The ids ticked in the form's `select` event."
  def selected_ids(params) do
    for {ticket_id, "true"} <- Map.get(params, "tickets", %{}),
        into: MapSet.new(),
        do: ticket_id
  end

  @doc "What `selected` can still be: the ids of tickets that can be offered."
  def offerable_ids(rows) do
    for %{state: :offerable, ticket: ticket} <- rows,
        into: MapSet.new(),
        do: ticket.id
  end

  defp ticket_label(ticket) do
    name = ticket.registration && ticket.registration.first_name

    [ticket.ticket_tier.name, name && "for #{name}", ticket.reference_id]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(" · ")
  end

  defp state_text(%{state: :offerable} = row),
    do: "You'd get back about #{format_price(row.refund_amount)}."

  defp state_text(%{state: :listed} = row),
    do:
      "For sale to the waitlist. If it sells, we refund you #{format_price(row.refund_amount)}."

  defp state_text(%{state: :in_checkout}),
    do: "Someone is buying this ticket right now."

  defp state_text(%{state: :not_open}), do: "You can't sell it yet."

  defp state_text(%{state: {:unavailable, reason}}), do: unavailable(reason)

  defp unavailable(:checked_in), do: "This ticket has been used at the door."

  defp unavailable(:nothing_paid),
    do: "This ticket was free, so there is nothing to refund."

  defp unavailable(:paid_in_person),
    do:
      "This ticket was paid for in person, so we can't refund it here. Write to info@ysc.org if you can't make it."

  defp unavailable(:price_unknown),
    do:
      "We need to check what you paid for this ticket first. Write to info@ysc.org and we'll help."

  defp unavailable(:not_the_buyer),
    do: "Only the member who bought this ticket can sell it."

  defp unavailable(_event_reason), do: "This ticket can't be sold."

  defp selected_refund(rows, selected), do: sum(rows, selected, :refund_amount)
  defp selected_fee(rows, selected), do: sum(rows, selected, :fee_withheld)

  defp sum(rows, selected, key) do
    rows
    |> Enum.filter(&MapSet.member?(selected, &1.ticket.id))
    |> Enum.reduce(Money.new(0, :USD), &Money.add!(&2, Map.fetch!(&1, key)))
  end

  defp tickets(1), do: "1 ticket"
  defp tickets(count), do: "#{count} tickets"
end
