defmodule YscWeb.OrderConfirmationLive do
  use YscWeb, :live_view

  require Ysc.Logging

  alias Ysc.Ledgers
  alias Ysc.Events.DateTimeFormatter
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTierHelpers
  alias YscWeb.DateDisplay
  alias YscWeb.PaymentMethodFormatter
  alias YscWeb.PaymentMethodLogo
  alias Ysc.Tickets
  alias Ysc.Tickets.AccessToken
  alias Ysc.Tickets.DonationDisplay
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Listings
  alias YscWeb.WaitlistMessages
  alias YscWeb.Emails.TicketPurchaseConfirmation
  import YscWeb.OfferTicketsComponents
  alias Ysc.MoneyHelper

  # Guest checkout buyers have no account, so the signed ticket token in the
  # URL is their only credential (see `Ysc.Tickets.AccessToken`).
  @impl true
  def mount(%{"token" => token} = params, _session, socket) do
    case AccessToken.verify(token) do
      {:ok, {:order, order_id}} ->
        socket =
          socket
          |> assign(:guest_token, token)
          |> assign_confirmation_defaults(order_id, params)

        if connected?(socket) do
          {:ok, load_guest_order_confirmation(socket, token, order_id)}
        else
          {:ok, socket}
        end

      _ ->
        {:ok,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "That order link isn't valid. Use the link from your ticket email.",
           title: "Order"
         )
         |> redirect(to: ~p"/events")}
    end
  end

  def mount(%{"order_id" => order_id} = params, _session, socket) do
    user = socket.assigns.current_user

    if is_nil(user) do
      {:ok,
       socket
       |> YscWeb.Flash.put_toast(
         :error,
         "You must be signed in to view this order.",
         title: "Order"
       )
       |> redirect(to: ~p"/events")}
    else
      socket =
        socket
        |> assign(:guest_token, nil)
        |> assign_confirmation_defaults(order_id, params)

      if connected?(socket) do
        {:ok, load_order_confirmation(socket, user, order_id)}
      else
        {:ok, socket}
      end
    end
  end

  defp assign_confirmation_defaults(socket, order_id, params) do
    socket
    |> assign(:loading_order_confirmation, true)
    |> assign(:order_id, order_id)
    |> assign(:show_confetti, Map.get(params, "confetti") == "true")
    |> assign(:page_title, "Order Confirmation")
    |> assign(
      :meta_description,
      "Your ticket order confirmation from Young Scandinavians Club."
    )
  end

  defp load_guest_order_confirmation(socket, token, order_id) do
    case Tickets.get_guest_ticket_order_for_confirmation(order_id) do
      %{status: status} = ticket_order
      when status in [:completed, :cancelled] ->
        socket
        |> assign_order_details(
          ticket_order,
          ticket_order.guest_first_name || "there"
        )

      %{} ->
        # Still pending or expired: there's nothing to confirm yet, and the
        # ticket page explains what's going on.
        socket
        |> YscWeb.Flash.put_toast(
          :info,
          "Your order isn't confirmed yet. If you were charged, your tickets will be emailed to you shortly.",
          title: "Tickets"
        )
        |> redirect(to: ~p"/t/#{token}")

      nil ->
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "We couldn't find that ticket purchase.",
          title: "Tickets"
        )
        |> redirect(to: ~p"/events")
    end
  end

  defp load_order_confirmation(socket, user, order_id) do
    case Tickets.get_user_ticket_order_for_confirmation(user.id, order_id) do
      nil ->
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "We couldn't find that ticket purchase.",
          title: "Tickets"
        )
        |> redirect(to: ~p"/events")

      ticket_order ->
        assign_order_details(socket, ticket_order, user.first_name || "Member")
    end
  end

  defp assign_order_details(socket, ticket_order, first_name) do
    event = ticket_order.event

    socket
    |> assign(:loading_order_confirmation, false)
    |> assign(:ticket_order, ticket_order)
    |> assign(:event, event)
    |> assign(:user_first_name, first_name)
    |> assign(:show_line_prices, line_prices_reconcile?(ticket_order))
    |> assign(:event_in_past, event_in_past?(event))
    |> assign(
      :can_offer_tickets,
      can_offer_tickets?(ticket_order, event, socket.assigns.current_user)
    )
    |> assign(:offer_form, to_form(%{}))
    |> assign(:offer_selected, MapSet.new())
    |> assign(:offer_reviewing?, false)
    |> subscribe_to_availability(event)
    |> load_offer_rows()
    |> assign(:refund_data, nil)
    |> assign(
      :payment_method_description,
      payment_method_description_without_stripe(ticket_order.payment)
    )
    |> assign(
      :payment_method_logo,
      PaymentMethodLogo.path_for_payment(ticket_order.payment)
    )
    |> assign(
      :donation_amounts_by_ticket_id,
      DonationDisplay.amounts_by_ticket_id(ticket_order)
    )
    |> assign(:async_data_loaded, false)
    |> load_order_data_async(ticket_order)
  end

  # Offering a ticket to the waitlist, while it is still possible.
  # Only members can offer a ticket, and a public ticket can be bought without
  # a membership, so the buyer's own membership counts too.
  defp can_offer_tickets?(%{status: :completed} = ticket_order, event, user)
       when not is_nil(user) do
    Waitlist.open_for_event?(event) and
      TicketPurchaseConfirmation.offer_tickets_url(ticket_order) != nil and
      Ysc.Accounts.has_active_membership?(user)
  end

  defp can_offer_tickets?(_ticket_order, _event, _user), do: false

  # Selling out opens the waitlist while the buyer may be looking at this page,
  # so the offer rows follow availability as the offer page does.
  # Eligibility is recomputed on every update, so a page that started out
  # ineligible subscribes too, and only once.
  defp subscribe_to_availability(socket, event) do
    if connected?(socket) and socket.assigns.ticket_order.status == :completed and
         socket.assigns[:availability_subscribed?] != true do
      Tickets.subscribe_event(event.id)
      assign(socket, :availability_subscribed?, true)
    else
      socket
    end
  end

  defp refresh_offer_eligibility(socket) do
    %{ticket_order: order, event: event, current_user: user} = socket.assigns

    # Waitlist fields only — keep the confirmation event (cover image, address).
    fresh_event = Waitlist.get_event(event.id)

    socket
    |> assign(
      :can_offer_tickets,
      # The order carries the event as it was when the page loaded.
      can_offer_tickets?(%{order | event: fresh_event}, fresh_event, user)
    )
    |> load_offer_rows(fresh_event)
  end

  # The buyer's tickets in this order, with what can be done with each.
  defp load_offer_rows(socket, event \\ nil)

  defp load_offer_rows(%{assigns: %{can_offer_tickets: true}} = socket, event) do
    %{current_user: user, ticket_order: order} = socket.assigns
    event = event || socket.assigns.event

    rows = Listings.list_for_owner(user, event, ticket_order_id: order.id)

    selected =
      MapSet.intersection(socket.assigns.offer_selected, offerable_ids(rows))

    socket
    |> assign(:offer_rows, rows)
    |> assign(:offer_selected, selected)
    |> assign(
      :offer_reviewing?,
      socket.assigns.offer_reviewing? and MapSet.size(selected) > 0
    )
  end

  defp load_offer_rows(socket, _event), do: assign(socket, :offer_rows, [])

  @impl true
  def handle_event("close", _params, socket) do
    {:noreply, redirect(socket, to: ~p"/events/#{socket.assigns.event.id}")}
  end

  @impl true
  def handle_event("view-tickets", _params, socket) do
    {:noreply, push_navigate(socket, to: view_tickets_path(socket.assigns))}
  end

  @impl true
  def handle_event("view-event", _params, socket) do
    {:noreply,
     push_navigate(socket, to: ~p"/events/#{socket.assigns.event.id}")}
  end

  # Offering tickets to the waitlist, as on the offer page.
  @impl true
  def handle_event("select", params, socket) do
    {:noreply,
     socket
     |> assign(
       :offer_selected,
       offerable_selection(socket, selected_ids(params))
     )
     |> assign(:offer_reviewing?, false)}
  end

  @impl true
  def handle_event("review", _params, socket) do
    {:noreply,
     assign(
       socket,
       :offer_reviewing?,
       MapSet.size(socket.assigns.offer_selected) > 0
     )}
  end

  @impl true
  def handle_event("cancel-review", _params, socket),
    do: {:noreply, assign(socket, :offer_reviewing?, false)}

  @impl true
  def handle_event("offer", _params, socket) do
    ids =
      socket
      |> offerable_selection(socket.assigns.offer_selected)
      |> MapSet.to_list()

    result =
      Listings.offer_tickets(
        socket.assigns.current_user,
        socket.assigns.event.id,
        ids
      )

    socket =
      assign(socket, offer_reviewing?: false, offer_selected: MapSet.new())

    case result do
      {:ok, _listings} ->
        {:noreply,
         socket
         |> offer_toast(
           :info,
           "We'll offer #{if length(ids) == 1, do: "it", else: "them"} to the waitlist and email you if someone buys."
         )
         |> load_offer_rows()}

      {:error, reason} ->
        {:noreply,
         socket
         |> offer_toast(:error, WaitlistMessages.error(reason))
         |> load_offer_rows()}
    end
  end

  @impl true
  def handle_event("withdraw", %{"id" => listing_id}, socket) do
    case Listings.withdraw(socket.assigns.current_user, listing_id) do
      {:ok, _listing} ->
        {:noreply,
         socket
         |> offer_toast(:info, "Your ticket is no longer for sale.")
         |> load_offer_rows()}

      {:error, reason} ->
        {:noreply,
         socket
         |> offer_toast(:error, WaitlistMessages.error(reason))
         |> load_offer_rows()}
    end
  end

  # Only tickets of this order that can be offered, whatever the client sent.
  defp offerable_selection(socket, ids),
    do: MapSet.intersection(ids, offerable_ids(socket.assigns.offer_rows))

  defp offer_toast(socket, kind, message),
    do: YscWeb.Flash.put_toast(socket, kind, message, title: "Your tickets")

  @impl true
  def render(assigns) do
    ~H"""
    <div
      :if={@loading_order_confirmation}
      id="order-confirmation-loading"
      class="py-8 lg:py-10 max-w-(--breakpoint-xl) mx-auto px-4"
      role="status"
      aria-live="polite"
    >
      <span class="sr-only">Loading order confirmation…</span>
      <.confirmation_header_skeleton />

      <div class="grid grid-cols-1 lg:grid-cols-12 gap-10 items-start">
        <div class="lg:col-span-8 space-y-10 min-w-0">
          <.stat_strip_card_skeleton />
          <section>
            <div class="mb-4 flex h-7 items-center justify-between">
              <.skeleton_block class="h-5 w-32 rounded-sm" />
              <.skeleton_block class="h-4 w-36 rounded-sm" />
            </div>
            <div class="divide-y divide-zinc-200 border border-zinc-200 rounded-xl bg-white overflow-hidden">
              <div
                :for={_ <- 1..2}
                class="flex items-center justify-between gap-4 px-5 py-4"
              >
                <div class="space-y-2">
                  <.skeleton_block class="h-4 w-32 rounded-sm" />
                  <.skeleton_block class="h-3 w-44 rounded-sm" />
                </div>
                <.skeleton_block class="h-5 w-14 rounded-sm" />
              </div>
            </div>
          </section>
        </div>
        <aside class="lg:col-span-4 space-y-4">
          <.payment_summary_skeleton announce?={false} />
          <div class="space-y-3">
            <.skeleton_block class="h-12 w-full rounded-lg" />
            <.skeleton_block class="h-12 w-full rounded-lg" />
          </div>
        </aside>
      </div>
    </div>
    <div
      :if={!@loading_order_confirmation}
      id="order-confirmation"
      phx-hook="Confetti"
      data-show-confetti={if @show_confetti, do: "true", else: "false"}
      class="py-8 lg:py-10 max-w-(--breakpoint-xl) mx-auto px-4"
    >
      <.confirmation_header
        id="order-confirmation-header"
        variant={
          if(@ticket_order.status == :cancelled, do: :cancelled, else: :success)
        }
        eyebrow={
          if(@ticket_order.status == :cancelled,
            do: "Order Cancelled",
            else: "Order Confirmed"
          )
        }
        title={
          cond do
            @ticket_order.status == :cancelled -> "Order Cancelled"
            @event_in_past -> "Hope you had a blast, #{@user_first_name}!"
            true -> "See you at the event, #{@user_first_name}!"
          end
        }
        reference_label="Order number"
        reference={@ticket_order.reference_id}
      >
        <%= if @ticket_order.status == :cancelled do %>
          Your order for <strong>{@event.title}</strong>
          has been cancelled.
          <%= if @refund_data && @refund_data.total_refunded do %>
            A refund of
            <strong>
              {MoneyHelper.format_money!(@refund_data.total_refunded)}
            </strong>
            is on the way.
          <% else %>
            Refund information is shown in the payment summary on the right.
          <% end %>
        <% else %>
          <%= if @event_in_past do %>
            Thanks for coming to <strong>{@event.title}</strong>. See you at the next one!
          <% else %>
            Your tickets for <strong>{@event.title}</strong>
            are confirmed.
            <%= if @guest_token do %>
              We've emailed your tickets and receipt to <strong id="order-confirmation-guest-email">
                {@ticket_order.guest_email}
              </strong>.
            <% else %>
              We've sent a copy of these details to your email.
            <% end %>
          <% end %>
        <% end %>
      </.confirmation_header>

      <div class="grid grid-cols-1 lg:grid-cols-12 gap-10 items-start">
        <!-- Left Column: Event + Tickets -->
        <div class="lg:col-span-8 space-y-10 min-w-0">
          <!-- Event Summary: cover photo + hairline stat strip -->
          <.stat_strip_card id="order-confirmation-summary">
            <:cover>
              <%= if @event.cover_image do %>
                <.live_component
                  id={"order-confirmation-event-cover-#{@event.id}"}
                  module={YscWeb.Components.Image}
                  image_id={@event.image_id}
                  image={@event.cover_image}
                  preferred_type={:optimized}
                  rounded_class="rounded-none"
                  class="w-full h-full object-cover relative z-0"
                />
              <% else %>
                <div class="w-full h-full bg-linear-to-br from-blue-500 to-purple-600 flex items-center justify-center">
                  <.icon
                    name="hero-calendar"
                    class="w-16 h-16 text-white opacity-50"
                  />
                </div>
              <% end %>
            </:cover>
            <.labeled_value
              id="order-confirmation-event"
              label="Event"
              class="bg-zinc-50 p-5"
              value_class="text-base font-semibold text-zinc-900"
            >
              {@event.title}
            </.labeled_value>
            <.labeled_value
              id="order-confirmation-when"
              label="Date & Time"
              class="bg-zinc-50 p-5"
              value_class="text-base font-semibold text-zinc-900"
              detail_class="text-xs"
            >
              {DateDisplay.format_date_long(@event.start_date, "TBD")}
              <:detail>
                {DateTimeFormatter.format_time(@event.start_time) || "Time TBD"}
              </:detail>
            </.labeled_value>
            <.labeled_value
              id="order-confirmation-location"
              label="Location"
              class="bg-zinc-50 p-5"
              value_class="text-base font-semibold text-zinc-900"
              detail_class="text-xs"
            >
              {@event.location_name || "TBD"}
              <:detail :if={@event.address}>
                {@event.address}
              </:detail>
            </.labeled_value>
          </.stat_strip_card>
          <!-- Tickets: heading on the canvas, one unified list -->
          <section id="order-confirmation-items-section">
            <div class="flex items-center justify-between mb-4">
              <h2
                id="order-items-section-title"
                class="text-lg text-zinc-900 type-subhead"
              >
                <span id="order-items-section-title-text">
                  {order_items_section_title(@ticket_order.tickets)}
                </span>
                <% ticket_count = non_donation_ticket_count(@ticket_order.tickets) %>
                <span
                  :if={ticket_count > 0}
                  id="event-details-ticket-count-badge"
                  class="ml-1 text-sm font-normal text-zinc-500"
                >
                  ({ticket_count})
                </span>
              </h2>
              <.section_link
                :if={!@guest_token}
                id="order-confirmation-all-tickets"
                phx-click="view-tickets"
              >
                View all my tickets
              </.section_link>
            </div>
            <div class="divide-y divide-zinc-200 border border-zinc-200 rounded-xl bg-white overflow-hidden">
              <%= for ticket <- @ticket_order.tickets do %>
                <% is_refunded = ticket.status == :cancelled %>
                <% is_donation = donation_ticket?(ticket) %>
                <% requires_registration =
                  ticket.ticket_tier.requires_registration == true %>
                <% ticket_detail = ticket.registration %>
                <% ticket_discount =
                  ticket.discount_amount || Money.new(0, :USD) %>
                <% has_discount = Money.positive?(ticket_discount) %>
                <% original_price = Ticket.list_price(ticket) || Money.new(0, :USD) %>
                <% final_price =
                  if has_discount do
                    case Money.sub(original_price, ticket_discount) do
                      {:ok, price} -> price
                      _ -> original_price
                    end
                  else
                    original_price
                  end %>
                <% has_ticket_discount =
                  has_discount && !is_refunded && !is_donation &&
                    @show_line_prices %>
                <div
                  id={"order-confirmation-ticket-#{ticket.id}"}
                  class={[
                    "px-5 py-4",
                    cond do
                      is_refunded -> "bg-red-50/60 opacity-60"
                      is_donation -> "bg-amber-50/60"
                      true -> nil
                    end
                  ]}
                >
                  <div class="flex items-center justify-between gap-4">
                    <div class="min-w-0">
                      <div class="flex items-center gap-2 flex-wrap">
                        <p class={[
                          "text-sm font-semibold",
                          if(is_refunded,
                            do: "text-zinc-500 line-through",
                            else: "text-zinc-900"
                          )
                        ]}>
                          {ticket.ticket_tier.name}
                        </p>
                        <span
                          :if={is_donation}
                          id={"donation-badge-#{ticket.id}"}
                          class="text-xs font-semibold text-amber-800 bg-amber-100 px-2 py-0.5 rounded-sm"
                        >
                          Donation
                        </span>
                        <span
                          :if={is_refunded}
                          class="text-xs font-semibold text-red-600 bg-red-100 px-2 py-0.5 rounded-sm"
                        >
                          Refunded
                        </span>
                      </div>
                      <p
                        :if={is_donation}
                        id={"donation-not-event-ticket-#{ticket.id}"}
                        class={[
                          "text-xs mt-0.5",
                          if(is_refunded,
                            do: "text-zinc-500",
                            else: "text-amber-900"
                          )
                        ]}
                      >
                        Not an event ticket — thank you for your support.
                      </p>
                      <p class="text-xs font-mono text-zinc-500 mt-0.5">
                        {if is_donation,
                          do: "Donation number ",
                          else: "Ticket number "}{ticket.reference_id}
                      </p>
                    </div>
                    <div
                      id={"order-confirmation-ticket-price-#{ticket.id}"}
                      class={[
                        "text-base font-semibold tabular-nums shrink-0 text-right",
                        if(is_refunded,
                          do: "text-zinc-400 line-through",
                          else: "text-zinc-900"
                        )
                      ]}
                    >
                      <%= cond do %>
                        <% is_donation -> %>
                          {Map.get(
                            @donation_amounts_by_ticket_id,
                            ticket.id,
                            "Donation"
                          )}
                        <% Ticket.list_price(ticket) == nil -> %>
                          Free
                        <% Money.zero?(Ticket.list_price(ticket)) -> %>
                          Free
                        <% !@show_line_prices -> %>
                        <% has_discount && !is_refunded -> %>
                          <div class="flex flex-col items-end">
                            <span class="line-through text-zinc-400 text-xs font-normal">
                              {MoneyHelper.format_money!(original_price)}
                            </span>
                            <span>
                              {MoneyHelper.format_money!(final_price)}
                            </span>
                          </div>
                        <% true -> %>
                          {MoneyHelper.format_money!(original_price)}
                      <% end %>
                    </div>
                  </div>
                  <%= if has_ticket_discount do %>
                    <% discount_percentage =
                      ticket_discount_percentage(
                        ticket_discount,
                        Ticket.list_price(ticket)
                      ) %>
                    <div class="mt-3 pt-3 border-t border-zinc-100 flex justify-between text-xs text-emerald-700">
                      <span>
                        Member discount<%= if discount_percentage do %>
                          ({discount_percentage}%)
                        <% end %>
                      </span>
                      <span class="font-medium tabular-nums">
                        -{MoneyHelper.format_money!(ticket_discount)}
                      </span>
                    </div>
                  <% end %>
                  <%= if !is_donation && Ysc.Events.AttendeeInfo.display_answers(ticket_detail) != [] do %>
                    <div
                      id={"ticket-answers-#{ticket.id}"}
                      class="mt-3 pt-3 border-t border-zinc-100"
                    >
                      <p class="text-xs text-zinc-500 mb-2 type-eyebrow">
                        Your Answers
                      </p>
                      <dl class="space-y-1 text-sm">
                        <div
                          :for={
                            answer <-
                              Ysc.Events.AttendeeInfo.display_answers(ticket_detail)
                          }
                          class="text-zinc-700"
                        >
                          <dt class="inline font-medium">{answer.label}:</dt>
                          <dd class="inline">{answer.value}</dd>
                        </div>
                      </dl>
                    </div>
                  <% end %>
                  <%= if requires_registration && ticket_detail && !is_donation do %>
                    <div class="mt-3 pt-3 border-t border-zinc-100">
                      <p class="text-xs text-zinc-500 mb-2 type-eyebrow">
                        Registration Details
                      </p>
                      <div class="space-y-1 text-sm">
                        <p class="text-zinc-700">
                          <span class="font-medium">Name:</span>
                          {ticket_detail.first_name} {ticket_detail.last_name}
                        </p>
                        <p class="text-zinc-700">
                          <span class="font-medium">Email:</span>
                          <a
                            href={"mailto:#{ticket_detail.email}"}
                            class="text-blue-600 hover:text-blue-500 underline"
                          >
                            {ticket_detail.email}
                          </a>
                        </p>
                      </div>
                    </div>
                  <% end %>
                </div>
              <% end %>
            </div>
          </section>
          <section
            :if={@can_offer_tickets}
            id="order-confirmation-offer-section"
          >
            <h2 class="mb-2 text-lg text-zinc-900 type-subhead">
              Can't make it?
            </h2>
            <p class="mb-4 text-sm text-zinc-600">
              If this event sells out, you can sell your ticket to members on the waitlist. If someone buys it, we'll refund what you paid minus the credit card transaction fee. We can't promise it will sell, and your ticket stays valid until it does.
            </p>
            <div class="space-y-4">
              <.offer_tickets_form
                rows={@offer_rows}
                selected={@offer_selected}
                reviewing?={@offer_reviewing?}
                form={@offer_form}
              />
            </div>
          </section>
        </div>
        <!-- Right Column: Receipt + actions -->
        <aside class="lg:col-span-4 space-y-4">
          <% refunded_view? =
            @ticket_order.status == :cancelled ||
              (@refund_data && @refund_data.total_refunded) %>
          <div
            id="order-confirmation-payment-summary"
            class={[
              "rounded-xl p-6 border",
              if(refunded_view?,
                do: "bg-red-50 border-red-200",
                else: "bg-zinc-50/70 border-zinc-200"
              )
            ]}
          >
            <h3 class={[
              "text-xs mb-5 type-eyebrow",
              if(refunded_view?, do: "text-red-700", else: "text-zinc-500")
            ]}>
              <%= cond do %>
                <% refunded_view? -> %>
                  Payment & Refund Summary
                <% free_order?(@ticket_order) -> %>
                  Order Summary
                <% true -> %>
                  Payment Summary
              <% end %>
            </h3>
            <div class="space-y-3 text-sm">
              <div
                :if={active_non_donation_ticket_count(@ticket_order.tickets) > 0}
                class="flex justify-between"
              >
                <span class="text-zinc-500">Tickets</span>
                <span
                  id="order-confirmation-payment-ticket-count"
                  class="font-medium text-zinc-900"
                >
                  <span id="order-confirmation-payment-ticket-count-value">
                    {active_non_donation_ticket_count(@ticket_order.tickets)}
                  </span>
                  <%= if @refund_data && @refund_data.refunded_tickets do %>
                    <% refunded_event_ticket_count =
                      @refund_data.refunded_tickets
                      |> Enum.reject(&donation_ticket?/1)
                      |> length() %>
                    <%= if refunded_event_ticket_count > 0 do %>
                      <span class="text-zinc-400 font-normal">
                        ({refunded_event_ticket_count} refunded)
                      </span>
                    <% end %>
                  <% end %>
                </span>
              </div>
              <div
                :if={active_donation_count(@ticket_order.tickets) > 0}
                class="flex justify-between"
              >
                <span class="text-zinc-500">Donations</span>
                <span
                  id="order-confirmation-payment-donation-count"
                  class="font-medium text-zinc-900"
                >
                  {active_donation_count(@ticket_order.tickets)}
                </span>
              </div>
              <% total_discount =
                @ticket_order.discount_amount || Money.new(0, :USD) %>
              <%= if Money.positive?(total_discount) do %>
                <% gross_total =
                  case Money.add(@ticket_order.total_amount, total_discount) do
                    {:ok, total} -> total
                    _ -> @ticket_order.total_amount
                  end %>
                <div class="flex justify-between">
                  <span class="text-zinc-500">Subtotal</span>
                  <span class="text-zinc-900 tabular-nums">
                    {MoneyHelper.format_money!(gross_total)}
                  </span>
                </div>
                <div class="flex justify-between">
                  <span class="text-zinc-500">Discount</span>
                  <span class="font-medium text-emerald-700 tabular-nums">
                    -{MoneyHelper.format_money!(total_discount)}
                  </span>
                </div>
              <% end %>
              <div class="flex justify-between items-center gap-2">
                <span class="text-zinc-500">Method</span>
                <span class="inline-flex items-center gap-2 justify-end text-right min-w-0 font-medium text-zinc-900">
                  <%= if @payment_method_logo do %>
                    <img
                      src={@payment_method_logo}
                      alt=""
                      class="h-4 w-auto max-w-12 object-contain shrink-0"
                      loading="lazy"
                      decoding="async"
                    />
                  <% end %>
                  <span id="order-confirmation-payment-method" class="min-w-0">
                    {payment_method_label(
                      @ticket_order,
                      @payment_method_description,
                      @async_data_loaded
                    )}
                  </span>
                </span>
              </div>
              <div class={[
                "flex justify-between items-baseline border-t pt-4",
                if(refunded_view?, do: "border-red-200", else: "border-zinc-200")
              ]}>
                <span
                  id="order-confirmation-total-label"
                  class="font-semibold text-zinc-900"
                >
                  {if free_order?(@ticket_order), do: "Total", else: "Total Paid"}
                </span>
                <span
                  id="order-confirmation-total-amount"
                  class="text-lg font-bold text-zinc-900 tabular-nums"
                >
                  {if free_order?(@ticket_order),
                    do: "Free",
                    else: MoneyHelper.format_money!(@ticket_order.total_amount)}
                </span>
              </div>
              <%= if @refund_data && @refund_data.total_refunded do %>
                <div class="flex justify-between border-t border-red-200 pt-4">
                  <span class="text-zinc-600">Refunded</span>
                  <span class="font-bold text-green-600 text-lg tabular-nums">
                    {MoneyHelper.format_money!(@refund_data.total_refunded)}
                  </span>
                </div>
                <%= if @refund_data.processed_refunds && length(@refund_data.processed_refunds) > 0 do %>
                  <div class="border-t border-red-200 pt-4 space-y-2">
                    <p class="text-xs text-zinc-600 type-eyebrow">
                      Refund Details
                    </p>
                    <%= for refund <- @refund_data.processed_refunds do %>
                      <div class="flex justify-between text-xs">
                        <span class="text-zinc-500">
                          {MoneyHelper.format_money!(refund.amount)}
                          <%= if refund.reason do %>
                            <span class="text-zinc-400">
                              • {String.slice(refund.reason, 0, 30)}{if String.length(
                                                                          refund.reason
                                                                        ) >
                                                                          30,
                                                                        do: "..."}
                            </span>
                          <% end %>
                        </span>
                        <span class={[
                          "font-medium",
                          if(refund.status == :completed,
                            do: "text-green-600",
                            else: "text-amber-600"
                          )
                        ]}>
                          {if refund.status == :completed,
                            do: "Complete",
                            else: String.capitalize(Atom.to_string(refund.status))}
                        </span>
                      </div>
                    <% end %>
                  </div>
                <% end %>
                <%= if @refund_data.refunded_tickets && length(@refund_data.refunded_tickets) > 0 do %>
                  <div class="border-t border-red-200 pt-4 space-y-2">
                    <p class="text-xs text-zinc-600 type-eyebrow">
                      Refunded Tickets
                    </p>
                    <%= for ticket <- @refund_data.refunded_tickets do %>
                      <div class="text-xs text-zinc-600">
                        <span class="font-medium">
                          {ticket.ticket_tier.name}
                        </span>
                        <span class="text-zinc-400 font-mono">
                          • #{ticket.reference_id}
                        </span>
                      </div>
                    <% end %>
                  </div>
                <% end %>
                <div class="flex justify-between border-t-2 border-red-300 pt-4 mt-4">
                  <span class="font-semibold text-zinc-900">
                    Amount still charged
                  </span>
                  <span class="font-bold text-red-600 text-lg tabular-nums">
                    {case Money.sub(
                            @ticket_order.total_amount,
                            @refund_data.total_refunded
                          ) do
                      {:ok, net} -> MoneyHelper.format_money!(net)
                      _ -> MoneyHelper.format_money!(@ticket_order.total_amount)
                    end}
                  </span>
                </div>
              <% end %>
            </div>
          </div>
          <!-- Actions: one primary check-in QR, one secondary -->
          <div class="space-y-3">
            <%= if @ticket_order.status != :cancelled and
                    TicketTierHelpers.has_check_in_tickets?(@ticket_order.tickets) do %>
              <.button
                id="order-confirmation-checkin-qr"
                navigate={check_in_path(@ticket_order, @guest_token)}
                class="w-full py-3 gap-2"
              >
                <.icon name="hero-qr-code" class="w-5 h-5" />View tickets for check-in
              </.button>
            <% end %>
            <.button
              phx-click="view-event"
              class="w-full py-3 gap-2"
              variant="outline"
              color="zinc"
            >
              <.icon name="hero-arrow-left" class="w-5 h-5" />Back to Event
            </.button>
          </div>
        </aside>
      </div>
      <!-- Footer Note -->
      <div class="mt-12 pt-8 border-t border-zinc-100">
        <p class="text-sm text-zinc-500 text-center">
          Need help? Contact us at
          <a
            href="mailto:info@ysc.org"
            class="text-blue-600 hover:text-blue-500 underline"
          >
            info@ysc.org
          </a>
        </p>
      </div>
    </div>
    """
  end

  # Tickets only store their tier, so line prices come from the tier's current
  # price. If prices moved since the purchase the lines no longer add up to
  # what was charged; show the order total alone rather than misleading lines.
  defp line_prices_reconcile?(%{total_amount: %Money{} = total} = order) do
    sum =
      order
      |> DonationDisplay.money_amounts_by_ticket_id()
      |> Map.values()
      |> Enum.reduce(Money.new(0, :USD), fn amount, acc ->
        case Money.add(acc, amount) do
          {:ok, sum} -> sum
          _ -> acc
        end
      end)

    Money.equal?(sum, total)
  end

  defp line_prices_reconcile?(_order), do: true

  defp view_tickets_path(%{guest_token: token}) when is_binary(token),
    do: ~p"/t/#{token}"

  defp view_tickets_path(_assigns), do: ~p"/users/tickets"

  defp check_in_path(_ticket_order, token) when is_binary(token),
    do: ~p"/t/#{token}"

  defp check_in_path(ticket_order, _token) do
    ~p"/tickets/#{ticket_order.id}/qr" <>
      "?return_to=/orders/#{ticket_order.id}/confirmation"
  end

  defp non_donation_ticket_count(tickets) do
    tickets
    |> Enum.reject(&donation_ticket?/1)
    |> length()
  end

  defp active_non_donation_ticket_count(tickets) do
    tickets
    |> Enum.reject(&(donation_ticket?(&1) or &1.status == :cancelled))
    |> length()
  end

  defp active_donation_count(tickets) do
    tickets
    |> Enum.filter(&donation_ticket?/1)
    |> Enum.reject(&(&1.status == :cancelled))
    |> length()
  end

  defp order_items_section_title(tickets) do
    ticket_count = non_donation_ticket_count(tickets)
    donation_count = length(tickets) - ticket_count

    cond do
      ticket_count > 0 && donation_count > 0 -> "Tickets & Donations"
      donation_count > 0 -> "Your Donations"
      true -> "Your Tickets"
    end
  end

  defp donation_ticket?(ticket), do: TicketTierHelpers.donation_ticket?(ticket)

  defp ticket_discount_percentage(discount, tier_price) do
    if Money.positive?(tier_price) do
      discount.amount
      |> Decimal.div(tier_price.amount)
      |> Decimal.mult(Decimal.new(100))
      |> Decimal.to_float()
      |> Float.round(2)
    end
  end

  # Label from synced payment method only (no Stripe). Nil when async Stripe lookup is required.
  defp payment_method_description_without_stripe(nil), do: nil

  defp payment_method_description_without_stripe(payment) do
    PaymentMethodFormatter.description_from_stored(payment.payment_method)
  end

  defp payment_method_label(ticket_order, description, async_data_loaded?) do
    cond do
      ticket_order.payment ->
        description ||
          if(async_data_loaded? && ticket_order.payment.external_payment_id,
            do: "Credit or debit card",
            else: "Loading payment details…"
          )

      free_order?(ticket_order) ->
        "Free"

      async_data_loaded? && ticket_order.payment_intent_id ->
        "Credit or debit card"

      true ->
        "Loading payment details…"
    end
  end

  defp free_order?(%{total_amount: %Money{} = total_amount}) do
    Money.zero?(total_amount)
  end

  defp free_order?(_ticket_order), do: false

  # Load order data asynchronously after WebSocket connection
  defp load_order_data_async(socket, ticket_order) do
    start_async(socket, :load_order_data, fn ->
      refund_data = get_refund_data_for_order(ticket_order)

      stripe_payment_summary =
        cond do
          ticket_order.payment && is_nil(ticket_order.payment.payment_method) ->
            PaymentMethodFormatter.stripe_summary(ticket_order.payment)

          is_nil(ticket_order.payment) && !free_order?(ticket_order) &&
              ticket_order.payment_intent_id ->
            PaymentMethodFormatter.stripe_summary(
              ticket_order.payment_intent_id
            )

          true ->
            nil
        end

      %{
        refund_data: refund_data,
        stripe_payment_summary: stripe_payment_summary
      }
    end)
  end

  @impl true
  def handle_info({Tickets, %{event_id: event_id}}, socket) do
    if socket.assigns.event.id == event_id,
      do: {:noreply, refresh_offer_eligibility(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:load_order_data, {:ok, results}, socket) do
    socket =
      socket
      |> assign(:refund_data, results.refund_data)
      |> assign(:async_data_loaded, true)

    socket =
      case results.stripe_payment_summary do
        %{description: description, logo_path: logo} ->
          socket
          |> assign(:payment_method_description, description)
          |> assign(:payment_method_logo, logo)

        _ ->
          socket
      end

    {:noreply, socket}
  end

  def handle_async(:load_order_data, {:exit, reason}, socket) do
    Ysc.Logging.warning("Failed to load order data async: #{inspect(reason)}")
    {:noreply, assign(socket, :async_data_loaded, true)}
  end

  defp get_refund_data_for_order(ticket_order) do
    if ticket_order.payment do
      # Get processed refunds for this payment
      processed_refunds = Ledgers.list_payment_refunds(ticket_order.payment.id)

      # Get refunded tickets (cancelled tickets from this order)
      refunded_tickets =
        Tickets.list_cancelled_tickets_for_order(ticket_order.id)

      # Calculate total refunded amount
      processed_total =
        Enum.reduce(processed_refunds, Money.new(0, :USD), fn refund, acc ->
          case Money.add(acc, refund.amount) do
            {:ok, sum} -> sum
            _ -> acc
          end
        end)

      %{
        processed_refunds: processed_refunds,
        refunded_tickets: refunded_tickets,
        total_refunded:
          if(Money.positive?(processed_total), do: processed_total, else: nil)
      }
    else
      nil
    end
  end

  # Event `start_date` is a California calendar day stored as midnight UTC of
  # that day. Compare the stored date as-is against Pacific today — shifting
  # the DateTime to Pacific would make today's event look like yesterday.
  defp event_in_past?(event) do
    case DateDisplay.calendar_date(event.start_date) do
      %Date{} = date -> Date.compare(date, YscWeb.TimeZone.today()) == :lt
      _ -> false
    end
  end
end
