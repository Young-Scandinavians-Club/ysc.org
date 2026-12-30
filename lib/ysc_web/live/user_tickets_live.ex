defmodule YscWeb.UserTicketsLive do
  use YscWeb, :live_view
  require Ysc.Logging

  import YscWeb.Live.AsyncHelpers
  import YscWeb.OfferTicketsComponents
  import Ysc.MoneyHelper, only: [format_price: 1]

  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Tickets
  alias Ysc.Tickets.Display
  alias Ysc.Tickets.DonationDisplay
  alias Ysc.Waitlist

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-8 lg:py-12 bg-zinc-50/50 min-h-screen">
      <div class="max-w-(--breakpoint-xl) mx-auto px-4">
        <.page_header
          id="user-tickets-header"
          eyebrow="Your account"
          title="Your Tickets"
          class="mb-12"
        >
          <:actions>
            <.link
              href={~p"/events"}
              class="inline-flex items-center gap-2 px-6 py-3 bg-zinc-900 text-white font-bold rounded-xl hover:bg-zinc-700 transition"
            >
              <.icon name="hero-plus" class="w-4 h-4" /> Find More Events
            </.link>
          </:actions>
        </.page_header>

        <div
          :if={@loading_user_tickets}
          id="user-tickets-loading"
          class="grid grid-cols-1 lg:grid-cols-2 gap-8"
          role="status"
          aria-live="polite"
        >
          <span class="sr-only">Loading your tickets…</span>
          <.ticket_order_card_skeleton :for={_ <- 1..2} announce?={false} />
        </div>

        <div
          :if={not @loading_user_tickets}
          class="grid grid-cols-1 lg:grid-cols-2 gap-8"
          id="ticket-orders-list"
          phx-update="stream"
        >
          <%!-- Empty state --%>
          <div
            id="ticket-orders-empty"
            class="only:block hidden lg:col-span-2 text-center py-16"
          >
            <div class="text-zinc-500 mb-4">
              <.icon name="hero-ticket" class="w-16 h-16 mx-auto" />
            </div>
            <h3 class="text-lg text-zinc-900 mb-2 type-subhead">
              No upcoming tickets
            </h3>
            <p class="text-zinc-600 mb-6">
              You don't have any upcoming event tickets.
            </p>
            <.link
              href={~p"/events"}
              class="inline-flex items-center gap-2 px-6 py-3 bg-zinc-900 text-white font-bold rounded-xl hover:bg-zinc-700 transition"
            >
              <.icon name="hero-plus" class="w-4 h-4" /> Browse Events
            </.link>
          </div>

          <%= for {id, ticket_order} <- @streams.ticket_orders do %>
            <div
              id={id}
              class="relative group bg-white border border-zinc-200 rounded-2xl hover:ring-2 hover:ring-zinc-300 transition duration-200"
            >
              <%!-- Event Header Section --%>
              <div class="p-8">
                <div class="flex justify-between items-start mb-6">
                  <.status_badge
                    id={"order-status-#{ticket_order.id}"}
                    status={ticket_order.status}
                    complimentary?={Display.complimentary_order?(ticket_order)}
                  />
                  <p
                    class="text-xs text-zinc-500 text-right type-eyebrow"
                    title="Use this order number if you contact us about this purchase"
                  >
                    Order {ticket_order.reference_id}
                  </p>
                </div>

                <.link
                  href={~p"/events/#{ticket_order.event_id}"}
                  class="block group-hover:text-teal-600 transition-colors"
                >
                  <h2 class="text-3xl text-zinc-900 mb-2 type-title">
                    {ticket_order.event.title}
                  </h2>
                </.link>

                <div class="flex flex-wrap gap-4 text-sm text-zinc-500 font-medium">
                  <div class="flex items-center gap-1.5">
                    <.icon name="hero-calendar" class="w-4 h-4 text-teal-600" />
                    {format_date(ticket_order.event.start_date)}
                  </div>
                  <div
                    id={"order-item-count-#{ticket_order.id}"}
                    class="flex items-center gap-1.5"
                  >
                    <.icon name="hero-ticket" class="w-4 h-4 text-teal-600" />
                    {Display.order_item_count_label(ticket_order.tickets)}
                  </div>
                </div>

                <%!-- Pending Order Actions --%>
                <%= if ticket_order.status == :pending do %>
                  <div class="mt-6 pt-6 border-t border-zinc-100">
                    <div class="flex items-center gap-2 mb-4 text-sm text-amber-600">
                      <.icon name="hero-clock" class="w-4 h-4" />
                      <span
                        id={"pending-order-deadline-#{ticket_order.id}"}
                        class="font-semibold"
                      >
                        {payment_deadline_copy(
                          ticket_order.expires_at,
                          Display.complimentary_order?(ticket_order)
                        )}
                      </span>
                    </div>
                    <div class="flex gap-2">
                      <.button
                        id={"resume-order-#{ticket_order.id}"}
                        phx-click="resume-order"
                        phx-value-order-id={ticket_order.id}
                        class="flex-1"
                      >
                        {if Display.complimentary_order?(ticket_order),
                          do: "Confirm free tickets",
                          else: "Finish payment"}
                      </.button>
                      <.button
                        phx-click="cancel-order"
                        phx-value-order-id={ticket_order.id}
                        color="red"
                        class="flex-1"
                        data-confirm="Cancel this checkout? Your selected tickets will go back on sale so others can buy them. You can buy them again later if any are still available."
                      >
                        Cancel checkout
                      </.button>
                    </div>
                  </div>
                <% end %>
              </div>

              <%!-- Perforation Line (only for completed orders) --%>
              <%= if ticket_order.status == :completed do %>
                <div class="relative h-px border-t-2 border-dashed border-zinc-100 mx-4">
                  <div class="absolute -left-6 -top-3 w-6 h-6 bg-zinc-50 rounded-full border-r border-zinc-200">
                  </div>
                  <div class="absolute -right-6 -top-3 w-6 h-6 bg-zinc-50 rounded-full border-l border-zinc-200">
                  </div>
                </div>

                <%!-- Ticket Manifest Section --%>
                <div class="p-8 bg-zinc-50/50 rounded-b-3xl">
                  <% donation_amounts =
                    DonationDisplay.amounts_by_ticket_id(ticket_order) %>
                  <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
                    <%= for ticket <- ticket_order.tickets do %>
                      <div class="bg-white p-4 rounded-2xl border border-zinc-200">
                        <p class="text-xs font-bold text-zinc-900">
                          {ticket.ticket_tier.name}
                        </p>
                        <p class="text-xs font-mono text-zinc-500 mt-1">
                          {ticket.reference_id}
                        </p>
                        <div class="mt-3 pt-3 border-t border-zinc-50 flex justify-between items-center">
                          <span class="text-xs text-teal-600 type-eyebrow">
                            {Display.ticket_status_label(ticket.status)}
                          </span>
                          <span class="text-xs font-bold text-zinc-900">
                            <%= case ticket.ticket_tier.type do %>
                              <% :free -> %>
                                Free
                              <% "donation" -> %>
                                {Map.get(donation_amounts, ticket.id, "Donation")}
                              <% :donation -> %>
                                {Map.get(donation_amounts, ticket.id, "Donation")}
                              <% _ -> %>
                                {format_price(Ticket.list_price(ticket))}
                            <% end %>
                          </span>
                        </div>
                      </div>
                    <% end %>
                  </div>

                  <.sale_note
                    id={"sell-tickets-note-#{ticket_order.id}"}
                    sale={@sales[ticket_order.id]}
                    class="mt-6"
                  />

                  <div class="mt-8 flex flex-wrap gap-4 justify-between items-center">
                    <div class="text-right">
                      <p
                        id={"order-total-label-#{ticket_order.id}"}
                        class="text-xs text-zinc-500 type-eyebrow"
                      >
                        {if Display.complimentary_order?(ticket_order),
                          do: "Total",
                          else: "Total Paid"}
                      </p>
                      <p
                        id={"order-total-amount-#{ticket_order.id}"}
                        class="text-2xl text-zinc-900 type-title"
                      >
                        {if Display.complimentary_order?(ticket_order),
                          do: "Free",
                          else: format_price(ticket_order.total_amount)}
                      </p>
                    </div>
                    <div class="flex flex-wrap items-center gap-2">
                      <.link
                        :if={
                          TicketTierHelpers.has_check_in_tickets?(
                            ticket_order.tickets
                          )
                        }
                        id={"show-checkin-tickets-#{ticket_order.id}"}
                        navigate={
                          ~p"/tickets/#{ticket_order.id}/qr?return_to=/users/tickets"
                        }
                        class="inline-flex items-center gap-1.5 px-4 py-2.5 text-sm font-semibold text-zinc-100 bg-zinc-900 hover:bg-zinc-800 rounded-sm transition-colors"
                      >
                        <.icon name="hero-qr-code" class="w-4 h-4" />
                        Show tickets for check-in
                      </.link>
                      <.sell_tickets_button
                        id={"sell-tickets-#{ticket_order.id}"}
                        event_id={ticket_order.event_id}
                        sale={@sales[ticket_order.id]}
                      />
                      <.link
                        navigate={~p"/orders/#{ticket_order.id}/confirmation"}
                        class="px-4 py-2.5 bg-white border border-zinc-200 text-zinc-700 text-sm font-semibold rounded-sm hover:bg-zinc-50 transition"
                      >
                        View order & receipt
                      </.link>
                    </div>
                  </div>
                </div>
              <% end %>
            </div>
          <% end %>
        </div>

        <%!-- Past ticket purchases whose event date has passed --%>
        <%= if !Enum.empty?(@past_items) do %>
          <section id="memory-gallery" class="mt-24 border-t border-zinc-200 pt-16">
            <div class="mb-10">
              <h3
                id="past-events-heading"
                class="text-2xl text-zinc-500 italic type-subhead"
              >
                Past events
              </h3>
              <p class="text-sm text-zinc-500">
                Ticket purchases for events that have already happened. Open a
                receipt for details.
              </p>
            </div>

            <div class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6">
              <%= for item <- @past_items do %>
                <div
                  id={"memory-gallery-item-#{item.reference_id}"}
                  class="relative group bg-zinc-50/50 border border-zinc-200 rounded-2xl p-6 grayscale hover:grayscale-0 transition duration-500 hover:bg-white hover:ring-2 hover:ring-zinc-300"
                >
                  <div class="flex justify-between items-start mb-4">
                    <span
                      id={"past-event-date-#{item.reference_id}"}
                      class="text-xs text-zinc-600 border border-zinc-200 px-2 py-0.5 rounded-sm type-eyebrow"
                    >
                      {format_past_event_date(item)}
                    </span>
                    <.icon name="hero-check-badge" class="w-5 h-5 text-zinc-300" />
                  </div>

                  <h4 class="text-xl text-zinc-900 mb-1 type-subhead">
                    {item.title}
                  </h4>
                  <p class="text-xs font-medium text-zinc-600 flex items-center gap-1 mb-4">
                    <.icon name="hero-map-pin" class="w-3 h-3" />
                    {item.location}
                  </p>

                  <div class="pt-4 border-t border-zinc-100 flex justify-between items-center">
                    <p class="text-xs font-mono text-zinc-600">
                      #{item.reference_id}
                    </p>
                    <.link
                      navigate={item.receipt_path}
                      class="text-xs text-zinc-600 hover:text-teal-600 underline type-eyebrow"
                    >
                      View Receipt
                    </.link>
                  </div>
                </div>
              <% end %>
            </div>
          </section>
        <% end %>
      </div>
    </div>
    """
  end

  # The sales are read while a card renders, so they are set with the orders.
  defp stream_ticket_orders(socket, orders) do
    socket
    |> assign(:sales, sales_by_order(socket.assigns.current_user, orders))
    |> stream(:ticket_orders, orders, reset: true, limit: -50)
  end

  defp sales_by_order(user, orders) do
    event_ids =
      for %{status: :completed} = order <- orders,
          uniq: true,
          do: order.event_id

    user
    |> Waitlist.list_sellable_rows(event_ids)
    |> Enum.flat_map(fn {_event_id, rows} -> rows end)
    |> Enum.group_by(& &1.ticket.ticket_order_id)
    |> Map.new(fn {order_id, rows} ->
      {order_id, Waitlist.sale_summary(rows)}
    end)
  end

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      # Subscribe to ticket order updates
      # Phoenix.PubSub.subscribe(Ysc.PubSub, "ticket_orders:#{socket.assigns.current_user.id}")
      send(self(), :load_user_tickets_data)
    end

    {:ok,
     socket
     |> assign(:page_title, "My Tickets")
     |> assign(
       :meta_description,
       "View and manage your event tickets with Young Scandinavians Club."
     )
     |> assign(:past_items, [])
     |> assign(:sales, %{})
     |> assign(:loading_user_tickets, true)
     |> stream(:ticket_orders, [], limit: -50)}
  end

  @impl true
  def handle_info(:load_user_tickets_data, socket) do
    user_id = socket.assigns.current_user.id

    socket =
      try do
        parallel =
          [
            {:upcoming,
             fn -> Tickets.list_user_upcoming_ticket_orders(user_id) end},
            {:past, fn -> memory_gallery_items(user_id) end}
          ]
          |> async_stream_with_repo(fn {key, fun} -> {key, fun.()} end,
            max_concurrency: 2,
            timeout: :infinity
          )
          |> Enum.reduce(%{}, fn
            {:ok, {key, value}}, acc -> Map.put(acc, key, value)
            {:exit, _reason}, acc -> acc
          end)

        upcoming = Map.get(parallel, :upcoming, [])
        past_items = Map.get(parallel, :past, [])

        socket
        |> assign(:past_items, past_items)
        |> stream_ticket_orders(upcoming)
      rescue
        error ->
          Ysc.Logging.warning("Failed to load user tickets data",
            error: Exception.message(error)
          )

          socket
      end

    {:noreply, assign(socket, :loading_user_tickets, false)}
  end

  @impl true
  def handle_event("cancel-order", %{"order-id" => order_id}, socket) do
    user = socket.assigns.current_user

    case Tickets.get_user_ticket_order(user.id, order_id) do
      nil ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "We couldn't find that ticket purchase.",
           title: "Tickets"
         )}

      ticket_order ->
        case Tickets.cancel_ticket_order(ticket_order, "User cancelled") do
          # The payment actually succeeded just before the cancel reached Stripe -
          # cancel_ticket_order/3 fulfills the order instead of orphaning the
          # charge. See Ysc.Tickets.CheckoutCancel.cancel_payment_intent_for_abandoned_checkout/2.
          {:ok, %{status: :completed} = completed_order} ->
            ticket_orders =
              Tickets.list_user_upcoming_ticket_orders(
                socket.assigns.current_user.id
              )

            {:noreply,
             socket
             |> stream_ticket_orders(ticket_orders)
             |> YscWeb.Flash.put_toast(
               :info,
               "Your payment had already gone through, so we confirmed your tickets instead of cancelling.",
               title: "Order"
             )
             |> push_navigate(
               to: ~p"/orders/#{completed_order.id}/confirmation"
             )}

          {:ok, _cancelled_order} ->
            ticket_orders =
              Tickets.list_user_upcoming_ticket_orders(
                socket.assigns.current_user.id
              )

            {:noreply,
             socket
             |> stream_ticket_orders(ticket_orders)
             |> YscWeb.Flash.put_toast(
               :info,
               "Ticket checkout cancelled. Your selected tickets are available for others to buy.",
               title: "Order"
             )}

          {:error, reason} ->
            {:noreply,
             YscWeb.Flash.put_toast(
               socket,
               :error,
               cancel_order_error_message(reason),
               title: "Order"
             )}
        end
    end
  end

  @impl true
  def handle_event("resume-order", %{"order-id" => order_id}, socket) do
    user = socket.assigns.current_user

    case Tickets.get_user_ticket_order(user.id, order_id) do
      nil ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "We couldn't find that ticket purchase.",
           title: "Tickets"
         )}

      ticket_order ->
        # Verify the order status is pending
        if ticket_order.status == :pending do
          # Redirect to event page with resume_order query parameter
          {:noreply,
           push_navigate(socket,
             to: ~p"/events/#{ticket_order.event_id}?resume_order=#{order_id}"
           )}
        else
          {:noreply,
           YscWeb.Flash.put_toast(
             socket,
             :error,
             "This ticket purchase has expired or was already completed. Browse events to buy tickets again. If you see a charge, email info@ysc.org with the date and amount.",
             title: "Tickets"
           )}
        end
    end
  end

  @impl true
  def handle_event("view-tickets", %{"order-id" => order_id}, socket) do
    # Redirect to the order confirmation page
    {:noreply, push_navigate(socket, to: ~p"/orders/#{order_id}/confirmation")}
  end

  ## Helper Functions

  attr :id, :string, required: true
  attr :status, :atom, required: true
  attr :complimentary?, :boolean, default: false

  defp status_badge(assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "px-3 py-1 text-xs rounded-full ring-1 type-eyebrow",
        case @status do
          :pending -> "bg-amber-50 text-amber-700 ring-amber-100"
          :completed -> "bg-green-50 text-green-700 ring-green-100"
          :cancelled -> "bg-red-50 text-red-700 ring-red-100"
          :expired -> "bg-zinc-50 text-zinc-700 ring-zinc-100"
          _ -> "bg-zinc-50 text-zinc-700 ring-zinc-100"
        end
      ]}
    >
      {Display.order_status_label(@status, complimentary: @complimentary?)}
    </span>
    """
  end

  defp format_date(datetime) do
    Timex.format!(datetime, "{Mshort} {D}, {YYYY}")
  end

  defp payment_deadline_copy(expires_at, complimentary?) do
    now = DateTime.utc_now()

    if DateTime.compare(now, expires_at) == :gt do
      "This checkout has expired. Start again if tickets are still available."
    else
      duration = format_duration_remaining(DateTime.diff(expires_at, now))

      if complimentary? do
        "Confirm your tickets in #{duration}"
      else
        "Complete payment in #{duration}"
      end
    end
  end

  defp format_duration_remaining(diff_seconds) when diff_seconds < 60 do
    "#{diff_seconds} second#{if diff_seconds == 1, do: "", else: "s"}"
  end

  defp format_duration_remaining(diff_seconds) when diff_seconds < 3600 do
    minutes = div(diff_seconds, 60)
    "#{minutes} minute#{if minutes == 1, do: "", else: "s"}"
  end

  defp format_duration_remaining(diff_seconds) do
    hours = div(diff_seconds, 3600)
    "#{hours} hour#{if hours == 1, do: "", else: "s"}"
  end

  defp memory_gallery_items(user_id) do
    user_id
    |> Tickets.list_user_past_memory_gallery_ticket_orders()
    |> Enum.map(fn ticket_order ->
      %{
        title: ticket_order.event.title,
        location: ticket_order.event.location_name || "YSC Event",
        reference_id: ticket_order.reference_id,
        date: ticket_order.event.start_date,
        receipt_path: ~p"/orders/#{ticket_order.id}/confirmation"
      }
    end)
  end

  defp format_past_event_date(%{date: date})
       when is_struct(date, Date) or is_struct(date, DateTime) do
    case Timex.format(date, "{Mshort} {YYYY}") do
      {:ok, formatted} -> "Event date #{formatted}"
      _ -> "Event date"
    end
  end

  defp format_past_event_date(_), do: "Event date"

  defp cancel_order_error_message(:not_found),
    do:
      "We couldn't find this ticket purchase. It may have already been cancelled."

  defp cancel_order_error_message(:checkout_payment_in_progress),
    do:
      "Your payment is still processing. If you were charged, your tickets will appear shortly or we'll email you a confirmation."

  defp cancel_order_error_message({:payment_succeeded_fulfillment_failed, _}),
    do:
      "Your payment went through, but we hit a snag finishing your order. We're on it - you'll get a confirmation email shortly, or contact info@ysc.org if you don't hear from us soon."

  defp cancel_order_error_message(_reason),
    do:
      "We couldn't cancel these tickets. Please try again, or contact info@ysc.org for help."
end
