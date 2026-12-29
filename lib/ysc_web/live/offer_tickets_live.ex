defmodule YscWeb.OfferTicketsLive do
  @moduledoc """
  Where a member who can't go offers their tickets to the event's waitlist, and
  takes them back.
  """
  use YscWeb, :live_view

  import YscWeb.OfferTicketsComponents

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

        <.offer_tickets_form
          :if={@open?}
          rows={@rows}
          selected={@selected}
          reviewing?={@reviewing?}
          form={@form}
        />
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
         |> load(event)}
    end
  end

  defp load(socket, event \\ nil) do
    event = event || Waitlist.get_event(socket.assigns.event.id)
    rows = Listings.list_for_owner(socket.assigns.current_user, event)

    selected =
      MapSet.intersection(socket.assigns.selected, offerable_ids(rows))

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
    {:noreply,
     socket
     |> assign(:selected, selected_ids(params))
     |> assign(:reviewing?, false)}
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

  defp closed_reason(%{state: :cancelled}), do: "The event has been cancelled."
  defp closed_reason(%{waitlist_enabled: false}), do: "It has no waitlist."

  defp closed_reason(_event),
    do: "The waitlist closes one hour before the event starts."
end
