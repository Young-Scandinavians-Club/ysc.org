defmodule YscWeb.AdminEventsLive.WaitlistTab do
  @moduledoc """
  The Waitlist tab of the admin event page: who is in line, tickets on offer,
  open offers, tickets sold and their refunds.

  Everyone who can open the event sees it. Changing something needs the same
  permission as refunds.
  """
  use YscWeb, :live_component

  import YscWeb.AdminComponents

  alias Ysc.MoneyHelper
  alias Ysc.Tickets.PricePaid
  alias Ysc.Waitlist.Admin
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listings
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.Refunds
  alias YscWeb.Admin.DateTimeDisplay
  alias YscWeb.WaitlistMessages

  @impl true
  def render(assigns) do
    ~H"""
    <div id="event-waitlist-tab">
      <.callout
        :if={!@event.waitlist_enabled}
        id="event-waitlist-off"
        type="neutral"
        icon="hero-pause-circle"
        class="mb-6"
      >
        <:title>The waitlist is off for this event</:title>
        Turn on "Offer a waitlist" under Event Details to let members join it.
      </.callout>

      <.admin_table_card
        :if={@unknown_prices != []}
        id="waitlist-unknown-prices"
        title="Tickets to check"
        subtitle="We couldn't work out what was paid for these older tickets, so they can't be sold to the waitlist until you enter it. Look the order up under Money."
      >
        <table class="min-w-full divide-y divide-zinc-200">
          <thead class="bg-zinc-50">
            <tr>
              <.admin_th>Ticket</.admin_th>
              <.admin_th>Order</.admin_th>
              <.admin_th align={:right}>Order total</.admin_th>
              <.admin_th>Paid for this ticket</.admin_th>
            </tr>
          </thead>
          <tbody class="divide-y divide-zinc-200">
            <tr :for={ticket <- @unknown_prices} id={"unknown-price-#{ticket.id}"}>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                {ticket.reference_id}, {ticket.ticket_tier.name}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                {ticket.ticket_order.reference_id}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                {MoneyHelper.format_money!(ticket.ticket_order.total_amount)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                <.form
                  :if={@can_change?}
                  for={@price_form}
                  id={"unknown-price-form-#{ticket.id}"}
                  phx-submit="set-price"
                  phx-target={@myself}
                  class="flex items-center gap-2"
                >
                  <input type="hidden" name="ticket_id" value={ticket.id} />
                  <.input
                    type="number"
                    field={@price_form[:amount]}
                    id={"unknown-price-amount-#{ticket.id}"}
                    aria-label={"Paid for ticket #{ticket.reference_id}"}
                    min="0"
                    step="0.01"
                    required
                  />
                  <.button type="submit" variant="outline" color="zinc">
                    Save
                  </.button>
                </.form>
              </td>
            </tr>
          </tbody>
        </table>
      </.admin_table_card>

      <.admin_table_card
        id="waitlist-line"
        title="In line"
        subtitle="Members are served in this order. The one who gets a ticket picks its type."
      >
        <table class="min-w-full divide-y divide-zinc-200">
          <thead class="bg-zinc-50">
            <tr>
              <.admin_th>Place</.admin_th>
              <.admin_th>User</.admin_th>
              <.admin_th>Wants</.admin_th>
              <.admin_th>Created</.admin_th>
              <.admin_th align={:right}>Actions</.admin_th>
            </tr>
          </thead>
          <tbody class="divide-y divide-zinc-200">
            <.admin_table_empty_row :if={@overview.line == []} colspan={5}>
              Nobody is on the waitlist.
            </.admin_table_empty_row>
            <tr
              :for={%{entry: entry, position: position} <- @overview.line}
              id={"waitlist-line-#{entry.id}"}
            >
              <td class="px-6 py-4 whitespace-nowrap text-sm font-semibold text-zinc-900">
                {position}
              </td>
              <td class="px-6 py-4 whitespace-nowrap">
                <.member user={entry.user} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                {wants(entry)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-600">
                {DateTimeDisplay.format_pacific_datetime_at(entry.joined_at)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                <.button
                  :if={@can_change?}
                  id={"waitlist-remove-#{entry.id}"}
                  type="button"
                  variant="outline"
                  color="red"
                  phx-click="remove-entry"
                  phx-value-id={entry.id}
                  phx-target={@myself}
                  data-confirm="Take this member off the waitlist? They don't get an email about it."
                >
                  Remove
                </.button>
              </td>
            </tr>
          </tbody>
        </table>
      </.admin_table_card>

      <.admin_table_card
        id="waitlist-offers"
        title="Open offers"
        subtitle="Members who can buy now. If they don't, the ticket goes to the next in line."
      >
        <table class="min-w-full divide-y divide-zinc-200">
          <thead class="bg-zinc-50">
            <tr>
              <.admin_th>User</.admin_th>
              <.admin_th>Tickets</.admin_th>
              <.admin_th>Expires</.admin_th>
              <.admin_th>Status</.admin_th>
              <.admin_th>Created</.admin_th>
              <.admin_th align={:right}>Actions</.admin_th>
            </tr>
          </thead>
          <tbody class="divide-y divide-zinc-200">
            <.admin_table_empty_row :if={@overview.offers == []} colspan={6}>
              No open offers.
            </.admin_table_empty_row>
            <tr
              :for={offer <- @overview.offers}
              id={"waitlist-open-offer-#{offer.id}"}
            >
              <td class="px-6 py-4 whitespace-nowrap">
                <.member user={offer.user} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                {offer.quantity}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                {DateTimeDisplay.format_pacific_datetime_at(offer.expires_at)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                <.badge type={
                  if Offer.in_checkout?(offer), do: "yellow", else: "zinc"
                }>
                  {if Offer.in_checkout?(offer), do: "Paying now", else: "Waiting"}
                </.badge>
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-600">
                {DateTimeDisplay.format_pacific_datetime_at(offer.inserted_at)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                <.button
                  :if={@can_change? && !Offer.in_checkout?(offer)}
                  id={"waitlist-end-offer-#{offer.id}"}
                  type="button"
                  variant="outline"
                  color="red"
                  phx-click="end-offer"
                  phx-value-id={offer.id}
                  phx-target={@myself}
                  data-confirm="End this offer? The member gets an email and keeps their place. The ticket goes to the next in line."
                >
                  End offer
                </.button>
              </td>
            </tr>
          </tbody>
        </table>
      </.admin_table_card>

      <.admin_table_card
        id="waitlist-listings"
        title="Tickets for sale"
        subtitle="Still valid for their owner until someone buys them."
      >
        <table class="min-w-full divide-y divide-zinc-200">
          <thead class="bg-zinc-50">
            <tr>
              <.admin_th>Ticket</.admin_th>
              <.admin_th>User</.admin_th>
              <.admin_th align={:right}>Refund if sold</.admin_th>
              <.admin_th>Created</.admin_th>
              <.admin_th align={:right}>Actions</.admin_th>
            </tr>
          </thead>
          <tbody class="divide-y divide-zinc-200">
            <.admin_table_empty_row :if={@overview.listings == []} colspan={5}>
              No tickets for sale.
            </.admin_table_empty_row>
            <tr
              :for={listing <- @overview.listings}
              id={"waitlist-listing-#{listing.id}"}
            >
              <td class="px-6 py-4 whitespace-nowrap">
                <.ticket ticket={listing.ticket} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap">
                <.member user={listing.user} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                {MoneyHelper.format_money!(listing.refund_amount)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-600">
                {DateTimeDisplay.format_pacific_datetime_at(listing.listed_at)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                <.button
                  :if={@can_change?}
                  id={"waitlist-withdraw-#{listing.id}"}
                  type="button"
                  variant="outline"
                  color="red"
                  phx-click="withdraw-listing"
                  phx-value-id={listing.id}
                  phx-target={@myself}
                  data-confirm="Take this ticket off the waitlist? The owner keeps it and doesn't get an email about it."
                >
                  Withdraw
                </.button>
              </td>
            </tr>
          </tbody>
        </table>
      </.admin_table_card>

      <.admin_table_card
        id="waitlist-sales"
        title="Sold through the waitlist"
        subtitle="The refund is what the first buyer paid, minus the credit card transaction fee."
      >
        <table class="min-w-full divide-y divide-zinc-200">
          <thead class="bg-zinc-50">
            <tr>
              <.admin_th>Ticket</.admin_th>
              <.admin_th>From</.admin_th>
              <.admin_th>To</.admin_th>
              <.admin_th align={:right}>Refund</.admin_th>
              <.admin_th>Refund status</.admin_th>
              <.admin_th>Sold</.admin_th>
              <.admin_th align={:right}>Actions</.admin_th>
            </tr>
          </thead>
          <tbody class="divide-y divide-zinc-200">
            <.admin_table_empty_row :if={@overview.sales == []} colspan={7}>
              No tickets have been sold through the waitlist yet.
            </.admin_table_empty_row>
            <tr :for={sale <- @overview.sales} id={"waitlist-sale-#{sale.id}"}>
              <td class="px-6 py-4 whitespace-nowrap">
                <.ticket ticket={sale.ticket} />
                <p class="mt-1 flex items-center gap-1 text-xs text-zinc-500">
                  <.icon name="hero-arrow-right" class="h-3 w-3" />
                  {sale.new_ticket.reference_id}, {sale.new_ticket.ticket_tier.name}
                </p>
              </td>
              <td class="px-6 py-4 whitespace-nowrap">
                <.member user={sale.user} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap">
                <.member user={sale.new_ticket.user} />
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                {MoneyHelper.format_money!(sale.refund_amount)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-900">
                <.badge type={refund_color(sale.refund_status)}>
                  {refund_label(sale.refund_status)}
                </.badge>
                <p
                  :if={sale.refund_status == "failed"}
                  class="mt-1 max-w-xs whitespace-normal text-xs text-red-700"
                >
                  {sale.refund_error}
                </p>
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-zinc-600">
                {DateTimeDisplay.format_pacific_datetime_at(sale.ended_at)}
              </td>
              <td class="px-6 py-4 whitespace-nowrap text-sm text-right text-zinc-900">
                <.button
                  :if={@can_change? && sale.refund_status == "failed"}
                  id={"waitlist-retry-refund-#{sale.id}"}
                  type="button"
                  variant="outline"
                  color="zinc"
                  phx-click="retry-refund"
                  phx-value-id={sale.id}
                  phx-target={@myself}
                >
                  Try again
                </.button>
              </td>
            </tr>
          </tbody>
        </table>
      </.admin_table_card>
    </div>
    """
  end

  attr :user, :map, default: nil

  defp member(assigns) do
    ~H"""
    <.link
      :if={@user}
      navigate={~p"/admin/users/#{@user.id}/details"}
      class="block rounded-sm hover:opacity-80"
    >
      <.admin_user_chip
        user={@user}
        size={:md}
        subtitle={:email}
        class="max-w-52"
      />
    </.link>
    <.admin_user_chip :if={!@user} user={nil} />
    """
  end

  attr :ticket, :map, required: true

  defp ticket(assigns) do
    ~H"""
    <p class="text-sm font-medium text-zinc-900">{@ticket.ticket_tier.name}</p>
    <p class="text-xs text-zinc-500">{@ticket.reference_id}</p>
    """
  end

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign(:can_change?, can?(assigns.admin_role, :refund_create))
     |> load()}
  end

  defp load(socket) do
    event_id = socket.assigns.event.id

    socket
    |> assign(:overview, Admin.overview(event_id))
    |> assign(:unknown_prices, PricePaid.list_unknown_for_event(event_id))
    |> assign(:price_form, to_form(%{"amount" => ""}, as: :price))
  end

  @impl true
  def handle_event(event, params, %{assigns: %{can_change?: true}} = socket) do
    {result, message} = change(event, params, socket)

    socket =
      case result do
        :ok -> toast(socket, :info, message)
        {:ok, _} -> toast(socket, :info, message)
        {:error, reason} -> toast(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event(_event, _params, socket) do
    {:noreply,
     toast(
       socket,
       :error,
       "You do not have permission to perform this action."
     )}
  end

  defp change("remove-entry", %{"id" => id}, _socket),
    do: {Admin.remove_entry(id), "Removed from the waitlist."}

  defp change("end-offer", %{"id" => id}, _socket),
    do: {Offers.end_as_admin(id), "The offer has ended."}

  defp change("withdraw-listing", %{"id" => id}, _socket),
    do: {Listings.withdraw_as_admin(id), "The ticket is no longer for sale."}

  defp change("retry-refund", %{"id" => id}, _socket),
    do: {Refunds.retry(id), "Trying the refund again."}

  defp change(
         "set-price",
         %{"ticket_id" => id, "price" => %{"amount" => amount}},
         socket
       ) do
    ticket = Enum.find(socket.assigns.unknown_prices, &(&1.id == id))

    result =
      with %{} <- ticket,
           {amount, ""} <- Decimal.parse(amount) do
        PricePaid.set_by_admin(ticket, Money.new(amount, :USD))
      else
        nil -> {:error, :already_recorded}
        _ -> {:error, :invalid_price}
      end

    {result, "Saved what was paid for the ticket."}
  end

  defp error_message(:settle_in_stripe),
    do:
      "Stripe accepted this refund and then couldn't pay it out. Settle it in the Stripe dashboard."

  defp error_message(:not_failed),
    do: "This refund isn't marked as failed any more."

  defp error_message(:not_waiting),
    do: "This member is no longer on the waitlist."

  defp error_message(:invalid_price),
    do: "Enter an amount between $0 and the order total."

  defp error_message(:already_recorded), do: "The price is already recorded."
  defp error_message(reason), do: WaitlistMessages.error(reason)

  defp toast(socket, kind, message),
    do: YscWeb.Flash.put_toast(socket, kind, message, title: "Waitlist")

  defp wants(entry) do
    needed = Entry.needed(entry)

    cond do
      needed == 1 -> "1"
      entry.accept_fewer -> "#{needed}, or fewer"
      true -> "#{needed}, all together"
    end
  end

  defp refund_label("pending"), do: "In progress"
  defp refund_label("refunded"), do: "Refunded"
  defp refund_label("failed"), do: "Failed"
  defp refund_label(_status), do: "None"

  defp refund_color("refunded"), do: "green"
  defp refund_color("failed"), do: "red"
  defp refund_color(_status), do: "yellow"
end
