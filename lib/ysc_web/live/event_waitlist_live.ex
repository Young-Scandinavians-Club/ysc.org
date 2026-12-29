defmodule YscWeb.EventWaitlistLive do
  @moduledoc """
  A member's view of an event's waitlist: joining the line, their place in it,
  and buying or turning down tickets offered to them.
  """
  use YscWeb, :live_view

  import Ysc.MoneyHelper, only: [format_price: 1]

  alias Ysc.Accounts
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Tickets
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Discounts
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias YscWeb.WaitlistMessages

  @impl true
  def render(assigns) do
    ~H"""
    <div id="event-waitlist" class="max-w-3xl mx-auto px-4 py-8">
      <.back
        id="event-waitlist-back"
        navigate={~p"/events/#{@event.id}"}
        variant={:inline}
        class="mb-6"
      >
        Back to the event
      </.back>

      <.page_header
        id="event-waitlist-header"
        eyebrow="Waitlist"
        title={@event.title}
        subtitle={WaitlistMessages.event_starts(@event)}
        class="mb-6"
      />

      <div class="space-y-6">
        <.offer_card
          :if={@offer}
          offer={@offer}
          types={@types}
          form={@offer_form}
          declining?={@declining?}
        />

        <.callout
          :if={!@open?}
          id="waitlist-closed"
          type="neutral"
          icon="hero-lock-closed"
        >
          <:title>This waitlist is closed</:title>
          {closed_reason(@event)}
        </.callout>

        <.callout
          :if={@open? && !@member?}
          id="waitlist-members-only"
          type="info"
          icon="hero-identification"
        >
          <:title>The waitlist is for members</:title>
          You need an active membership to join it.
          <.link navigate={~p"/users/membership"} class="font-semibold underline">
            See your membership
          </.link>
        </.callout>

        <.callout
          :if={@open? && @member? && !@opened?}
          id="waitlist-not-open"
          type="info"
          icon="hero-ticket"
        >
          <:title>There are still tickets for sale</:title>
          The waitlist opens when the event sells out.
        </.callout>

        <.callout
          :if={@open? && @discounts != []}
          id="waitlist-returned-discounts"
          type="success"
          icon="hero-gift"
        >
          <:title>You have a discount to use</:title>
          <span :for={discount <- @discounts} class="block">
            {WaitlistMessages.discount(discount)}
          </span>
        </.callout>

        <.callout
          :if={@opened? && @member? && is_nil(@entry) && @max_quantity == 0}
          id="waitlist-limit-reached"
          type="neutral"
          icon="hero-ticket"
        >
          <:title>You have all the tickets you can buy</:title>
          This event limits how many tickets one person can have.
        </.callout>

        <.entry_card
          :if={@opened? && @member? && (@entry || @max_quantity > 0)}
          entry={@entry}
          position={@position}
          has_offer?={@offer != nil}
          form={@form}
          editing?={@editing?}
          max_quantity={@max_quantity}
        />

        <section :if={@open?} id="waitlist-how-it-works" class="pt-2">
          <h2 class="text-lg text-zinc-900 type-subhead">How the waitlist works</h2>
          <ul class="mt-3 list-disc space-y-2 pl-5 text-sm text-zinc-600">
            <li>
              When someone gives up a ticket, we offer it to the first member in line whose request fits.
            </li>
            <li>
              We email you a link, and you have a limited time to pay. That is usually 24 hours, and less when the event is close.
            </li>
            <li>
              You choose the ticket type when you buy, and pay its normal price less any discount of your own.
            </li>
            <li>The waitlist closes one hour before the event starts.</li>
          </ul>
        </section>
      </div>
    </div>
    """
  end

  attr :offer, :map, required: true
  attr :types, :list, required: true
  attr :form, :map, required: true
  attr :declining?, :boolean, required: true

  defp offer_card(assigns) do
    assigns =
      assign(assigns,
        in_checkout?: Offer.in_checkout?(assigns.offer),
        one?: assigns.offer.quantity == 1
      )

    ~H"""
    <section
      id={"waitlist-offer-#{@offer.id}"}
      class="rounded-xl border-2 border-green-600 bg-white p-6"
    >
      <h2 class="text-2xl text-zinc-900 type-title">
        {if @one?,
          do: "A ticket is available for you",
          else: "#{@offer.quantity} tickets are available for you"}
      </h2>
      <p
        id={"waitlist-offer-deadline-#{@offer.id}"}
        class="mt-1 text-sm text-zinc-600"
      >
        <%= if @in_checkout? do %>
          You've started paying. Finish within 5 minutes of starting.
        <% else %>
          Buy by {WaitlistMessages.time(@offer.expires_at)}. After that we offer {if @one?,
            do: "it",
            else: "them"} to the next person and you lose your place.
        <% end %>
      </p>

      <.form
        :if={!@declining?}
        for={@form}
        id={"waitlist-offer-form-#{@offer.id}"}
        phx-change="choose-types"
        phx-submit="buy"
        class="mt-5 space-y-4"
      >
        <p
          :if={!@in_checkout? and @types == []}
          id="waitlist-no-types"
          class="rounded-lg bg-amber-50 p-4 text-sm text-amber-900"
        >
          There's no ticket type you can buy right now, for example because you've
          reached the limit per person. Turn this offer down and we'll pass it on.
        </p>

        <div :if={!@in_checkout? and @types != []} class="space-y-4">
          <.input
            :for={number <- 1..@offer.quantity}
            field={@form["ticket_#{number}"]}
            id={"waitlist-type-#{number}"}
            type="select"
            label={if @one?, do: "Ticket type", else: "Ticket #{number}"}
            prompt="Choose a ticket type"
            options={Enum.map(@types, &{type_label(&1), &1.id})}
            required
          />
          <p
            :if={total = total(@form, @types, @offer.quantity)}
            id="waitlist-offer-total"
            class="text-zinc-900"
          >
            Total: <strong>{format_price(total)}</strong>
            <span class="text-sm text-zinc-600">
              before any discount of your own
            </span>
          </p>
        </div>

        <div class="flex flex-wrap gap-3">
          <.button
            :if={@in_checkout? or @types != []}
            id={"waitlist-buy-#{@offer.id}"}
            type="submit"
          >
            {cond do
              @in_checkout? -> "Continue to payment"
              @one? -> "Buy your ticket"
              true -> "Buy your tickets"
            end}
          </.button>
          <.button
            :if={!@in_checkout?}
            id={"waitlist-decline-#{@offer.id}"}
            type="button"
            variant="outline"
            color="zinc"
            phx-click="decline"
          >
            No thanks
          </.button>
        </div>
      </.form>

      <div
        :if={@declining?}
        id={"waitlist-decline-choice-#{@offer.id}"}
        class="mt-5 rounded-lg bg-zinc-50 p-4"
      >
        <p class="text-sm text-zinc-700">
          Do you want to stay in line for the next ticket?
        </p>
        <div class="mt-3 flex flex-wrap gap-3">
          <.button
            id={"waitlist-decline-keep-#{@offer.id}"}
            type="button"
            phx-click="confirm-decline"
            phx-value-keep="true"
          >
            Yes, keep my place
          </.button>
          <.button
            id={"waitlist-decline-leave-#{@offer.id}"}
            type="button"
            variant="outline"
            color="red"
            phx-click="confirm-decline"
            phx-value-keep="false"
          >
            No, leave the waitlist
          </.button>
          <.button
            id={"waitlist-decline-back-#{@offer.id}"}
            type="button"
            variant="outline"
            color="zinc"
            phx-click="cancel-decline"
          >
            Go back
          </.button>
        </div>
      </div>
    </section>
    """
  end

  attr :entry, :map, default: nil
  attr :position, :integer, default: nil
  attr :has_offer?, :boolean, required: true
  attr :form, :map, required: true
  attr :editing?, :boolean, required: true
  attr :max_quantity, :integer, required: true

  defp entry_card(assigns) do
    ~H"""
    <section
      id="waitlist-entry-card"
      class="rounded-xl border border-zinc-200 bg-white p-6"
    >
      <h2 class="text-xl text-zinc-900 type-subhead">
        {if @entry, do: "Your place in line", else: "Join the waitlist"}
      </h2>

      <div :if={@entry} id={"waitlist-entry-#{@entry.id}"} class="mt-4">
        <p class="text-zinc-900">
          You're <strong>number {@position}</strong>
          in line for {tickets(Entry.needed(@entry))}.
        </p>
        <p :if={@entry.quantity_bought > 0} class="mt-1 text-sm text-zinc-600">
          You've bought {@entry.quantity_bought} of {@entry.quantity} so far.
        </p>
        <p :if={Entry.needed(@entry) > 1} class="mt-1 text-sm text-zinc-600">
          {if @entry.accept_fewer,
            do: "You'll take fewer if that's all there is.",
            else:
              "We'll only offer you all of them together, which can take a long time."}
        </p>

        <p :if={@has_offer?} class="mt-3 text-sm text-zinc-600">
          Buy or turn down the ticket we've offered you before changing your place.
        </p>
        <div :if={!@has_offer? && !@editing?} class="mt-4 flex flex-wrap gap-3">
          <.button
            id="waitlist-edit"
            type="button"
            variant="outline"
            color="zinc"
            phx-click="edit"
          >
            Change
          </.button>
          <.button
            id="waitlist-leave"
            type="button"
            variant="outline"
            color="red"
            phx-click="leave"
            data-confirm="Leave the waitlist? If you join again, you start at the end of the line."
          >
            Leave the waitlist
          </.button>
        </div>
      </div>

      <.form
        :if={is_nil(@entry) || (@editing? && !@has_offer?)}
        for={@form}
        id="waitlist-form"
        phx-change="validate"
        phx-submit="save"
        class="mt-4 space-y-4"
      >
        <.input
          field={@form[:quantity]}
          id="waitlist-quantity"
          type="select"
          label="How many tickets do you want?"
          options={quantity_options(@max_quantity, @entry)}
        />
        <div :if={quantity(@form) > 1}>
          <.input
            field={@form[:accept_fewer]}
            id="waitlist-accept-fewer"
            type="select"
            label="If there are fewer than that"
            options={[
              {"I'll take fewer if that's all there is", "true"},
              {"Only offer me all of them together", "false"}
            ]}
          />
          <p class="mt-2 text-sm text-zinc-600">
            <%= if accept_fewer?(@form) do %>
              If you buy some of them, you keep your place until you have them all.
            <% else %>
              Tickets often come back one at a time, so you may wait a long time, and members behind you who need fewer can be served first.
            <% end %>
          </p>
        </div>
        <p
          :if={@entry && quantity(@form) > @entry.quantity}
          id="waitlist-moves-back"
          class="text-sm text-amber-700"
        >
          Asking for more tickets moves you to the end of the line.
        </p>
        <div class="flex flex-wrap gap-3">
          <.button id="waitlist-save" type="submit">
            {if @entry, do: "Save", else: "Join the waitlist"}
          </.button>
          <.button
            :if={@entry}
            id="waitlist-cancel-edit"
            type="button"
            variant="outline"
            color="zinc"
            phx-click="cancel-edit"
          >
            Cancel
          </.button>
        </div>
      </.form>
    </section>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Waitlist.get_event(id) do
      nil ->
        {:ok,
         socket
         |> YscWeb.Flash.put_toast(:error, "We couldn't find that event.",
           title: "Waitlist"
         )
         |> redirect(to: ~p"/events")}

      %{state: state} when state not in [:published, :cancelled] ->
        {:ok, redirect(socket, to: ~p"/events")}

      event ->
        if connected?(socket), do: Tickets.subscribe_event(event.id)

        {:ok,
         socket
         |> assign(:page_title, "Waitlist: #{event.title}")
         |> assign(:event, event)
         |> assign(entry: nil, form: nil, offer: nil, offer_form: nil)
         |> assign(editing?: false, declining?: false)
         |> load(event)}
    end
  end

  # Runs again whenever tickets change hands, so it keeps what the member is
  # typing unless their place or offer is a different one.
  defp load(socket, event \\ nil) do
    user = socket.assigns.current_user
    event = event || Waitlist.get_event(socket.assigns.event.id)
    entry = Waitlist.get_entry(user.id, event.id)
    offer = user.id |> Offers.list_open(event.id) |> List.first()
    opened? = Waitlist.opened?(event)

    {types, max_quantity} =
      if opened?,
        do: Waitlist.types_and_max_quantity(user, event),
        else: {[], 0}

    socket
    |> assign_form(entry)
    |> assign_offer_form(offer, types)
    |> assign(:event, event)
    |> assign(:open?, Waitlist.open_for_event?(event))
    |> assign(:opened?, opened?)
    |> assign(:member?, Accounts.has_active_membership?(user))
    |> assign(:entry, entry)
    |> assign(:position, entry && Waitlist.position(entry))
    |> assign(:offer, offer)
    |> assign(:types, types)
    |> assign(:max_quantity, max_quantity)
    |> assign(:discounts, Discounts.list_available(user.id, event.id))
  end

  defp assign_form(%{assigns: %{form: form, entry: entry}} = socket, entry)
       when not is_nil(form),
       do: socket

  defp assign_form(socket, entry),
    do: assign(socket, :form, entry |> choices(%{}) |> to_form())

  defp assign_offer_form(socket, nil, _types),
    do: assign(socket, offer_form: nil, declining?: false)

  defp assign_offer_form(
         %{assigns: %{offer: %{id: id}}} = socket,
         %{id: id},
         _
       ),
       do: socket

  # With one type there is nothing to choose.
  defp assign_offer_form(socket, offer, types) do
    only = if match?([_], types), do: hd(types).id, else: ""

    params =
      Map.new(1..offer.quantity, fn number -> {"ticket_#{number}", only} end)

    assign(socket, :offer_form, to_form(params, as: :offer))
  end

  defp choices(entry, params),
    do: Entry.choices_changeset(entry || %Entry{quantity: 1}, params)

  @impl true
  def handle_event("validate", %{"entry" => params}, socket) do
    changeset =
      socket.assigns.entry |> choices(params) |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"entry" => params}, socket) do
    %{current_user: user, event: event, entry: entry} = socket.assigns

    {result, message} =
      if entry,
        do:
          {Waitlist.update_entry(user, entry.id, params),
           "Your place in line is updated."},
        else: {Waitlist.join(user, event.id, params), "You're on the waitlist."}

    case result do
      {:ok, _entry} ->
        {:noreply,
         socket
         |> assign(editing?: false, form: nil)
         |> toast(:info, message)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> load() |> assign(:form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, :editing?, true)}

  def handle_event("cancel-edit", _params, socket),
    do: {:noreply, socket |> assign(editing?: false, form: nil) |> load()}

  def handle_event(
        "leave",
        _params,
        %{assigns: %{entry: %Entry{} = entry}} = socket
      ) do
    case Waitlist.leave(socket.assigns.current_user, entry.id) do
      :ok ->
        {:noreply,
         socket |> toast(:info, "You've left the waitlist.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("choose-types", params, socket) do
    {:noreply,
     assign(
       socket,
       :offer_form,
       to_form(Map.get(params, "offer", %{}), as: :offer)
     )}
  end

  def handle_event(
        "buy",
        params,
        %{assigns: %{offer: %Offer{} = offer}} = socket
      ) do
    # An offer already in checkout has its types, and sends none.
    selections =
      params
      |> Map.get("offer", %{})
      |> Map.values()
      |> Enum.reject(&(&1 == ""))
      |> Enum.frequencies()

    case Tickets.create_waitlist_ticket_order(
           socket.assigns.current_user,
           offer.id,
           selections
         ) do
      {:ok, order} ->
        {:noreply, push_navigate(socket, to: checkout_path(order))}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("decline", _params, socket),
    do: {:noreply, assign(socket, :declining?, true)}

  def handle_event("cancel-decline", _params, socket),
    do: {:noreply, assign(socket, :declining?, false)}

  def handle_event(
        "confirm-decline",
        %{"keep" => keep},
        %{assigns: %{offer: %Offer{} = offer}} = socket
      ) do
    keep? = keep == "true"

    case Offers.decline(socket.assigns.current_user, offer.id, keep?) do
      :ok ->
        message =
          if keep?,
            do: "You're still in line. We'll email you about the next ticket.",
            else: "You've left the waitlist."

        {:noreply,
         socket |> assign(:declining?, false) |> toast(:info, message) |> load()}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  # The offer or place this was about ended while the page was open.
  def handle_event(_event, _params, socket), do: {:noreply, load(socket)}

  defp checkout_path(order) do
    step = if Money.positive?(order.total_amount), do: "payment", else: "free"

    ~p"/events/#{order.event_id}?#{[checkout: step, order_id: order.id]}"
  end

  @impl true
  def handle_info({Tickets, %{event_id: _event_id}}, socket),
    do: {:noreply, load(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp toast(socket, kind, message),
    do: YscWeb.Flash.put_toast(socket, kind, message, title: "Waitlist")

  defp toast_error(socket, reason),
    do: toast(socket, :error, WaitlistMessages.error(reason))

  defp type_label(tier), do: "#{tier.name}, #{price_label(tier)}"

  defp price_label(tier) do
    if TicketTierHelpers.free_tier?(tier) or is_nil(tier.price),
      do: "free",
      else: format_price(tier.price)
  end

  # Nil until every ticket has a type.
  defp total(form, types, quantity) do
    chosen =
      for number <- 1..quantity,
          tier = Enum.find(types, &(&1.id == form["ticket_#{number}"].value)),
          do: tier.price || Money.new(0, :USD)

    if length(chosen) == quantity,
      do: Enum.reduce(chosen, &Money.add!/2)
  end

  defp quantity_options(max_quantity, nil), do: Enum.to_list(1..max_quantity//1)

  defp quantity_options(max_quantity, entry) do
    lowest = entry.quantity_bought + 1
    highest = max(entry.quantity, entry.quantity_bought + max_quantity)
    Enum.to_list(lowest..highest)
  end

  defp quantity(form) do
    case Ecto.Changeset.get_field(form.source, :quantity) do
      quantity when is_integer(quantity) -> quantity
      _ -> 1
    end
  end

  defp accept_fewer?(form),
    do: Ecto.Changeset.get_field(form.source, :accept_fewer) != false

  defp closed_reason(%{state: :cancelled}), do: "The event has been cancelled."

  defp closed_reason(%{waitlist_enabled: false}),
    do: "This event has no waitlist."

  defp closed_reason(_event), do: "It closes one hour before the event starts."

  defp tickets(1), do: "1 ticket"
  defp tickets(count), do: "#{count} tickets"
end
