defmodule YscWeb.EventWaitlistLive do
  @moduledoc """
  A member's view of an event's waitlist: joining a line, their place in it, and
  buying or turning down tickets offered to them.
  """
  use YscWeb, :live_view

  import Ysc.MoneyHelper, only: [format_price: 1]

  alias Ysc.Accounts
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
          :for={offer <- @offers}
          offer={offer}
          declining?={@declining_offer_id == offer.id}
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
          :if={@open? && @member? && @tiers == []}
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

        <%= if @open? && @member? do %>
          <.tier_card
            :for={tier <- @tiers}
            tier={tier}
            entry={Map.get(@entries, tier.id)}
            position={Map.get(@positions, tier.id)}
            has_offer?={Enum.any?(@offers, &(&1.ticket_tier_id == tier.id))}
            form={Map.fetch!(@forms, tier.id)}
            editing?={@editing_tier_id == tier.id}
          />
        <% end %>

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
              You pay the full price of the ticket, less any discount of your own.
            </li>
            <li>The waitlist stays open until the event starts.</li>
          </ul>
        </section>
      </div>
    </div>
    """
  end

  attr :offer, :map, required: true
  attr :declining?, :boolean, required: true

  defp offer_card(assigns) do
    assigns =
      assign(assigns, :in_checkout?, Offer.in_checkout?(assigns.offer))

    ~H"""
    <section
      id={"waitlist-offer-#{@offer.id}"}
      class="rounded-xl border-2 border-green-600 bg-white p-6"
    >
      <h2 class="text-2xl text-zinc-900 type-title">
        {if @offer.quantity == 1,
          do: "A ticket is available for you",
          else: "#{@offer.quantity} tickets are available for you"}
      </h2>
      <p class="mt-2 text-zinc-700">
        {@offer.ticket_tier.name}, {format_price(Offers.total(@offer))}{if @offer.quantity >
                                                                             1,
                                                                           do:
                                                                             " in total"}
      </p>
      <p id={"waitlist-offer-deadline-#{@offer.id}"} class="mt-1 text-sm text-zinc-600">
        <%= if @in_checkout? do %>
          You've started paying. Finish within 5 minutes of starting.
        <% else %>
          Buy by {WaitlistMessages.time(@offer.expires_at)}. After that we offer {if @offer.quantity ==
                                                                                       1,
                                                                                     do:
                                                                                       "it",
                                                                                     else:
                                                                                       "them"} to the next person and you lose your place.
        <% end %>
      </p>

      <div :if={!@declining?} class="mt-5 flex flex-wrap gap-3">
        <.button
          id={"waitlist-buy-#{@offer.id}"}
          phx-click="buy"
          phx-value-id={@offer.id}
        >
          {cond do
            @in_checkout? -> "Continue to payment"
            @offer.quantity == 1 -> "Buy your ticket"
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
          phx-value-id={@offer.id}
        >
          No thanks
        </.button>
      </div>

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
            phx-value-id={@offer.id}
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
            phx-value-id={@offer.id}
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

  attr :tier, :map, required: true
  attr :entry, :map, default: nil
  attr :position, :integer, default: nil
  attr :has_offer?, :boolean, required: true
  attr :form, :map, required: true
  attr :editing?, :boolean, required: true

  defp tier_card(assigns) do
    ~H"""
    <section
      id={"waitlist-tier-#{@tier.id}"}
      class="rounded-xl border border-zinc-200 bg-white p-6"
    >
      <div class="flex flex-wrap items-baseline justify-between gap-2">
        <h2 class="text-xl text-zinc-900 type-subhead">{@tier.name}</h2>
        <p class="text-sm text-zinc-600">
          {if @tier.price, do: format_price(@tier.price), else: "Free"}
        </p>
      </div>

      <div :if={@entry} id={"waitlist-entry-#{@entry.id}"} class="mt-4">
        <p class="text-zinc-900">
          You're <strong>number {@position}</strong> in line for {tickets(
            Entry.needed(@entry)
          )}.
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
            id={"waitlist-edit-#{@tier.id}"}
            type="button"
            variant="outline"
            color="zinc"
            phx-click="edit"
            phx-value-tier={@tier.id}
          >
            Change
          </.button>
          <.button
            id={"waitlist-leave-#{@tier.id}"}
            type="button"
            variant="outline"
            color="red"
            phx-click="leave"
            phx-value-id={@entry.id}
            data-confirm="Leave the waitlist? If you join again, you start at the end of the line."
          >
            Leave the waitlist
          </.button>
        </div>
      </div>

      <.form
        :if={is_nil(@entry) || (@editing? && !@has_offer?)}
        for={@form}
        id={"waitlist-form-#{@tier.id}"}
        phx-change="validate"
        phx-submit="save"
        class="mt-4 space-y-4"
      >
        <input type="hidden" name="tier_id" value={@tier.id} />
        <.input
          field={@form[:quantity]}
          id={"waitlist-quantity-#{@tier.id}"}
          type="select"
          label="How many tickets do you want?"
          options={quantity_options(@tier, @entry)}
        />
        <div :if={quantity(@form) > 1}>
          <.input
            field={@form[:accept_fewer]}
            id={"waitlist-accept-fewer-#{@tier.id}"}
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
          id={"waitlist-moves-back-#{@tier.id}"}
          class="text-sm text-amber-700"
        >
          Asking for more tickets moves you to the end of the line.
        </p>
        <div class="flex flex-wrap gap-3">
          <.button id={"waitlist-save-#{@tier.id}"} type="submit">
            {if @entry, do: "Save", else: "Join the waitlist"}
          </.button>
          <.button
            :if={@entry}
            id={"waitlist-cancel-edit-#{@tier.id}"}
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
         |> assign(:editing_tier_id, nil)
         |> assign(:declining_offer_id, nil)
         |> load()}
    end
  end

  # Keeps what the member is typing: only forms for a changed place are reset.
  defp load(socket) do
    user = socket.assigns.current_user
    event = Waitlist.get_event(socket.assigns.event.id)
    open? = Waitlist.open_for_event?(event)
    tiers = if open?, do: Waitlist.list_open_tiers(event.id), else: []
    entries = Waitlist.entries_by_tier(user.id, event.id)
    old_entries = socket.assigns[:entries] || %{}
    old_forms = socket.assigns[:forms] || %{}

    forms =
      Map.new(tiers, fn tier ->
        entry = Map.get(entries, tier.id)
        old_form = Map.get(old_forms, tier.id)

        if old_form && Map.get(old_entries, tier.id) == entry,
          do: {tier.id, old_form},
          else: {tier.id, entry |> choices(%{}) |> to_form()}
      end)

    socket
    |> assign(:event, event)
    |> assign(:open?, open?)
    |> assign(:member?, Accounts.has_active_membership?(user))
    |> assign(:tiers, tiers)
    |> assign(:entries, entries)
    |> assign(
      :positions,
      Map.new(entries, fn {tier_id, entry} ->
        {tier_id, Waitlist.position(entry)}
      end)
    )
    |> assign(:offers, Offers.list_open(user.id, event.id))
    |> assign(:discounts, Discounts.list_available(user.id, event.id))
    |> assign(:forms, forms)
  end

  defp choices(entry, params),
    do: Entry.choices_changeset(entry || %Entry{quantity: 1}, params)

  @impl true
  def handle_event(
        "validate",
        %{"tier_id" => tier_id, "entry" => params},
        socket
      ) do
    changeset =
      socket.assigns.entries
      |> Map.get(tier_id)
      |> choices(params)
      |> Map.put(:action, :validate)

    {:noreply, put_form(socket, tier_id, changeset)}
  end

  def handle_event("save", %{"tier_id" => tier_id, "entry" => params}, socket) do
    user = socket.assigns.current_user

    {result, message} =
      case Map.get(socket.assigns.entries, tier_id) do
        nil ->
          {Waitlist.join(user, tier_id, params), "You're on the waitlist."}

        entry ->
          {Waitlist.update_entry(user, entry.id, params),
           "Your place in line is updated."}
      end

    case result do
      {:ok, _entry} ->
        {:noreply,
         socket
         |> assign(:editing_tier_id, nil)
         |> toast(:info, message)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> load() |> put_form(tier_id, changeset)}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("edit", %{"tier" => tier_id}, socket),
    do: {:noreply, assign(socket, :editing_tier_id, tier_id)}

  def handle_event("cancel-edit", _params, socket) do
    {:noreply,
     socket |> assign(:editing_tier_id, nil) |> assign(:forms, %{}) |> load()}
  end

  def handle_event("leave", %{"id" => entry_id}, socket) do
    case Waitlist.leave(socket.assigns.current_user, entry_id) do
      :ok ->
        {:noreply,
         socket |> toast(:info, "You've left the waitlist.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("buy", %{"id" => offer_id}, socket) do
    case Tickets.create_waitlist_ticket_order(
           socket.assigns.current_user,
           offer_id
         ) do
      {:ok, order} ->
        {:noreply,
         push_navigate(socket,
           to:
             ~p"/events/#{socket.assigns.event.id}?#{[checkout: "payment", order_id: order.id]}"
         )}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  def handle_event("decline", %{"id" => offer_id}, socket),
    do: {:noreply, assign(socket, :declining_offer_id, offer_id)}

  def handle_event("cancel-decline", _params, socket),
    do: {:noreply, assign(socket, :declining_offer_id, nil)}

  def handle_event("confirm-decline", %{"id" => id, "keep" => keep}, socket) do
    keep? = keep == "true"
    socket = assign(socket, :declining_offer_id, nil)

    case Offers.decline(socket.assigns.current_user, id, keep?) do
      :ok ->
        message =
          if keep?,
            do: "You're still in line. We'll email you about the next ticket.",
            else: "You've left the waitlist."

        {:noreply, socket |> toast(:info, message) |> load()}

      {:error, reason} ->
        {:noreply, socket |> toast_error(reason) |> load()}
    end
  end

  @impl true
  def handle_info({Tickets, %{event_id: _event_id}}, socket),
    do: {:noreply, load(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp put_form(socket, tier_id, changeset),
    do: update(socket, :forms, &Map.put(&1, tier_id, to_form(changeset)))

  defp toast(socket, kind, message),
    do: YscWeb.Flash.put_toast(socket, kind, message, title: "Waitlist")

  defp toast_error(socket, reason),
    do: toast(socket, :error, WaitlistMessages.error(reason))

  defp quantity_options(tier, entry) do
    lowest = if entry, do: entry.quantity_bought + 1, else: 1
    limit = Tickets.max_checkout_quantity_per_tier()
    highest = min(tier.max_per_buyer || limit, limit)
    Enum.to_list(lowest..max(lowest, highest))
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
  defp closed_reason(%{waitlist_enabled: false}), do: "This event has no waitlist."
  defp closed_reason(_event), do: "The event has started."

  defp tickets(1), do: "1 ticket"
  defp tickets(count), do: "#{count} tickets"
end
