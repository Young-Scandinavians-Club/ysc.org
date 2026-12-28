defmodule YscWeb.OfferTicketsLive do
  @moduledoc """
  Where a member who can't go offers their tickets to the event's waitlist, and
  takes them back.
  """
  use YscWeb, :live_view

  import Ysc.MoneyHelper, only: [format_price: 1]

  alias Ysc.Tickets
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Listings
  alias YscWeb.WaitlistMessages

  @impl true
  def render(assigns) do
    ~H"""
    <div id="offer-tickets" class="max-w-3xl mx-auto px-4 py-8">
      <.back
        id="offer-tickets-back"
        navigate={~p"/users/tickets"}
        variant={:inline}
        class="mb-6"
      >
        Your tickets
      </.back>

      <.page_header
        id="offer-tickets-header"
        eyebrow="Can't make it?"
        title="Offer your tickets"
        subtitle={@event.title}
        class="mb-6"
      />

      <div class="space-y-6">
        <.callout
          :if={!@open?}
          id="offer-tickets-closed"
          type="neutral"
          icon="hero-lock-closed"
        >
          <:title>You can't offer tickets for this event</:title>
          {closed_reason(@event)}
        </.callout>

        <.callout
          :if={@open? && @rows == []}
          id="offer-tickets-none"
          type="neutral"
          icon="hero-ticket"
        >
          <:title>You have no tickets for this event</:title>
          Only the member who bought a ticket can offer it.
        </.callout>

        <.callout
          :if={@open? && Enum.any?(@rows, &(&1.state == :not_open))}
          id="offer-tickets-not-open"
          type="info"
          icon="hero-clock"
        >
          <:title>Offering isn't open yet</:title>
          You can offer your tickets once the event sells out, because until then people can buy one directly. Come back to this page later.
        </.callout>

        <.form
          :if={@open? && @rows != []}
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
          :if={@open? && @reviewing?}
          id="offer-tickets-confirm"
          class="rounded-xl border-2 border-blue-600 bg-white p-6"
        >
          <h2 class="text-xl text-zinc-900 type-subhead">
            Offer {tickets(MapSet.size(@selected))} to the waitlist?
          </h2>
          <ul class="mt-3 list-disc space-y-2 pl-5 text-sm text-zinc-700">
            <li id="offer-tickets-refund">
              If {if MapSet.size(@selected) == 1,
                do: "it sells",
                else: "they all sell"}, we refund you about {format_price(
                selected_refund(@rows, @selected)
              )}. That is what you paid, less the card processing fee of {format_price(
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
              Offer to the waitlist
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
      </div>
    </div>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Waitlist.get_event(id) do
      nil ->
        {:ok,
         socket
         |> YscWeb.Flash.put_toast(:error, "We couldn't find that event.",
           title: "Tickets"
         )
         |> redirect(to: ~p"/users/tickets")}

      event ->
        if connected?(socket), do: Tickets.subscribe_event(event.id)

        {:ok,
         socket
         |> assign(:page_title, "Offer your tickets")
         |> assign(:event, event)
         |> assign(:form, to_form(%{}))
         |> assign(:selected, MapSet.new())
         |> assign(:reviewing?, false)
         |> load()}
    end
  end

  defp load(socket) do
    event = Waitlist.get_event(socket.assigns.event.id)
    rows = Listings.list_for_owner(socket.assigns.current_user, event)

    offerable =
      for %{state: :offerable, ticket: ticket} <- rows,
          into: MapSet.new(),
          do: ticket.id

    selected = MapSet.intersection(socket.assigns.selected, offerable)

    socket
    |> assign(:event, event)
    |> assign(:open?, Waitlist.open_for_event?(event))
    |> assign(:rows, rows)
    |> assign(:selected, selected)
    |> assign(
      :reviewing?,
      socket.assigns.reviewing? and MapSet.size(selected) > 0
    )
  end

  @impl true
  def handle_event("select", params, socket) do
    selected =
      for {ticket_id, "true"} <- Map.get(params, "tickets", %{}),
          into: MapSet.new(),
          do: ticket_id

    {:noreply,
     socket |> assign(:selected, selected) |> assign(:reviewing?, false)}
  end

  def handle_event("review", _params, socket) do
    {:noreply,
     assign(socket, :reviewing?, MapSet.size(socket.assigns.selected) > 0)}
  end

  def handle_event("cancel-review", _params, socket),
    do: {:noreply, assign(socket, :reviewing?, false)}

  def handle_event("offer", _params, socket) do
    ids = MapSet.to_list(socket.assigns.selected)

    result =
      Listings.offer_tickets(
        socket.assigns.current_user,
        socket.assigns.event.id,
        ids
      )

    socket = assign(socket, reviewing?: false, selected: MapSet.new())

    case result do
      {:ok, _listings} ->
        {:noreply,
         socket
         |> toast(
           :info,
           "We'll offer #{if length(ids) == 1, do: "it", else: "them"} to the waitlist and email you if someone buys."
         )
         |> load()}

      {:error, reason} ->
        {:noreply,
         socket |> toast(:error, WaitlistMessages.error(reason)) |> load()}
    end
  end

  def handle_event("withdraw", %{"id" => listing_id}, socket) do
    case Listings.withdraw(socket.assigns.current_user, listing_id) do
      {:ok, _listing} ->
        {:noreply,
         socket
         |> toast(:info, "Your ticket is no longer on offer.")
         |> load()}

      {:error, reason} ->
        {:noreply,
         socket |> toast(:error, WaitlistMessages.error(reason)) |> load()}
    end
  end

  @impl true
  def handle_info({Tickets, %{event_id: _event_id}}, socket),
    do: {:noreply, load(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp toast(socket, kind, message),
    do: YscWeb.Flash.put_toast(socket, kind, message, title: "Your tickets")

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
      "On offer to the waitlist. If it sells, we refund you #{format_price(row.refund_amount)}."

  defp state_text(%{state: :in_checkout}),
    do: "Someone is buying this ticket right now."

  defp state_text(%{state: :not_open}), do: "You can't offer it yet."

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
    do: "Only the member who bought this ticket can offer it."

  defp unavailable(_event_reason), do: "This ticket can't be offered."

  defp closed_reason(%{state: :cancelled}), do: "The event has been cancelled."
  defp closed_reason(%{waitlist_enabled: false}), do: "It has no waitlist."

  defp closed_reason(_event),
    do: "The waitlist closes one hour before the event starts."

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
