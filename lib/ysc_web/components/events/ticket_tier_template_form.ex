defmodule YscWeb.AdminEventsLive.TicketTierTemplateForm do
  @moduledoc """
  Quick setup for a common set of ticket tiers.

  The admin picks a template, sets the prices and options that change from
  event to event, and creates every tier in that template at once.
  """
  use YscWeb, :live_component

  import YscWeb.AdminComponents

  alias Ysc.Events
  alias Ysc.Events.TicketTierTemplates
  alias Ysc.MoneyHelper
  alias YscWeb.AdminEventsLive.TicketTierManagement

  @early_bird_key "early_bird_member_and_guest"

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:paid?, paid?(assigns.form))
      |> assign(:early_bird?, early_bird?(assigns.form))
      |> assign(:include_meal?, include_meal?(assigns.form))
      |> assign(:templates, TicketTierTemplates.list())
      |> assign(
        :tier_names,
        TicketTierTemplates.tier_names(assigns.form[:template_key].value)
      )
      |> assign(:early_bird_max, early_bird_max(assigns.event_start_date))

    ~H"""
    <div id={"ticket-tier-template-#{@event_id}"}>
      <h2
        id="ticket-tier-template-modal-title"
        class="text-lg text-zinc-900 type-subhead"
      >
        Ticket tier template
      </h2>
      <p
        id="ticket-tier-template-modal-description"
        class="mt-1 text-sm text-zinc-500"
      >
        Start from a setup you use often, then set prices and details.
        You can still edit each tier afterward.
      </p>

      <.form
        for={@form}
        id="ticket-tier-template-form"
        phx-change="validate"
        phx-submit="save"
        phx-target={@myself}
        class="mt-5 space-y-5"
      >
        <.error :for={
          msg <- Enum.map(@form[:template_key].errors, &translate_error/1)
        }>
          {msg}
        </.error>

        <div
          id="ticket-tier-template-options"
          class="grid grid-cols-1 gap-2 sm:grid-cols-2"
          role="radiogroup"
          aria-label="Ticket tier template"
        >
          <label
            :for={template <- @templates}
            class={[
              "flex cursor-pointer flex-col gap-1 rounded-lg border p-3 transition-colors",
              "focus-within:ring-2 focus-within:ring-zinc-600 focus-within:ring-offset-1",
              if(selected?(@form, :template_key, template.key),
                do: "border-blue-600 bg-blue-50 ring-1 ring-blue-600",
                else: "border-zinc-200 hover:border-zinc-300 hover:bg-zinc-50"
              )
            ]}
          >
            <input
              type="radio"
              id={"template-option-#{template.key}"}
              name={@form[:template_key].name}
              value={template.key}
              checked={selected?(@form, :template_key, template.key)}
              class="sr-only"
            />
            <span class="text-sm text-zinc-900 type-subhead">{template.title}</span>
            <span class="text-xs text-zinc-500">{template.description}</span>
          </label>
        </div>

        <div id="template-tier-preview">
          <p class="text-xs text-zinc-500 type-eyebrow">Tiers this creates</p>
          <ul class="mt-2 flex flex-wrap gap-2">
            <li
              :for={name <- @tier_names}
              class="rounded-full bg-zinc-100 px-2.5 py-1 text-xs text-zinc-700"
            >
              {name}
            </li>
          </ul>
          <p id="template-checkout-summary" class="mt-2 text-xs text-zinc-500">
            {checkout_summary(@form)}
          </p>
        </div>

        <fieldset class="space-y-3">
          <legend class="text-sm text-zinc-900 type-subhead">Pricing</legend>
          <div
            id="template-pricing-options"
            class="grid grid-cols-2 gap-2"
            role="radiogroup"
            aria-label="Pricing"
          >
            <label
              :for={{value, title} <- [{"paid", "Paid"}, {"free", "Free"}]}
              class={[
                "flex cursor-pointer items-center gap-2 rounded-lg border px-3 py-2 text-sm transition-colors",
                "focus-within:ring-2 focus-within:ring-zinc-600 focus-within:ring-offset-1",
                if(selected?(@form, :pricing, value),
                  do: "border-blue-600 bg-blue-50 ring-1 ring-blue-600",
                  else: "border-zinc-200 hover:border-zinc-300 hover:bg-zinc-50"
                )
              ]}
            >
              <input
                type="radio"
                id={"template-pricing-#{value}"}
                name={@form[:pricing].name}
                value={value}
                checked={selected?(@form, :pricing, value)}
                class="sr-only"
              />
              <span class="font-medium text-zinc-800">{title}</span>
            </label>
          </div>

          <div
            :if={@paid?}
            class="grid grid-cols-1 gap-4 sm:grid-cols-2"
          >
            <.price_input
              form={@form}
              field={:member_price}
              id="template-member-price"
              label="Member price"
            />
            <.price_input
              form={@form}
              field={:guest_price}
              id="template-guest-price"
              label="Guest price"
            />
            <.price_input
              :if={@early_bird?}
              form={@form}
              field={:early_bird_member_price}
              id="template-early-bird-member-price"
              label="Early bird member price"
            />
            <.price_input
              :if={@early_bird?}
              form={@form}
              field={:early_bird_guest_price}
              id="template-early-bird-guest-price"
              label="Early bird guest price"
            />
          </div>
          <p :if={@paid? and @early_bird?} class="text-xs text-zinc-500">
            Regular member and guest prices are what those tiers cost after early bird ends.
          </p>
        </fieldset>

        <section
          :if={@early_bird?}
          id="template-early-bird"
          class="space-y-4 border-t border-zinc-100 pt-5"
        >
          <h3 class="text-sm text-zinc-900 type-subhead">Early bird</h3>
          <.date_picker
            id="template-early-bird-end"
            label="Early bird ends"
            form={@form}
            start_date_field={@form[:early_bird_end_date]}
            min={TicketTierTemplates.pacific_today()}
            max={@early_bird_max}
            required
            timezone="America/Los_Angeles"
            end_of_day?={true}
          />
          <.error :for={
            msg <- Enum.map(@form[:early_bird_end_date].errors, &translate_error/1)
          }>
            {msg}
          </.error>
          <p class="text-xs text-zinc-500">
            Early bird tiers stop at the end of this day (Pacific time).
          </p>
          <.switch
            field={@form[:standard_after_early_bird]}
            label="Regular tiers start the next day"
            description="Turn off to sell the regular member and guest tiers during early bird as well."
          />
        </section>

        <section class="space-y-4 border-t border-zinc-100 pt-5">
          <h3 class="text-sm text-zinc-900 type-subhead">Guests and checkout</h3>
          <div class="w-full sm:w-56">
            <.input
              id="template-max-per-buyer"
              type="number"
              label="Guest limit"
              field={@form[:max_per_buyer]}
              min="1"
              step="1"
              placeholder="No limit"
              aria-describedby="template-max-per-buyer-help"
            />
            <p id="template-max-per-buyer-help" class="mt-1 text-xs text-zinc-500">
              The most guest tickets one member can buy. For example, 1 for a single guest.
              Applies to every guest tier in this template.
            </p>
          </div>

          <.switch
            field={@form[:requires_registration]}
            label="Ask for each attendee's name and email"
            description="Collects first name, last name, and email on every ticket, not just the buyer's."
          />
          <.switch
            field={@form[:include_meal]}
            label="Ask for a meal choice"
            description="Adds a required choice on every ticket, and collects each attendee's name and email."
          />

          <div :if={@include_meal?} id="template-meal" class="space-y-3">
            <.input
              id="template-meal-options"
              type="textarea"
              label="Meal choices (one per line)"
              field={@form[:meal_options_text]}
              rows="4"
            />
            <.switch
              field={@form[:include_dietary]}
              label="Also ask about dietary restrictions"
              description="Optional note for allergies, in addition to the meal choice."
            />
          </div>
        </section>

        <div
          id="template-form-actions"
          class="sticky bottom-0 z-10 -mx-6 -mb-6 flex items-center justify-end gap-2 border-t border-zinc-100 bg-white px-6 py-4 sm:-mx-8 sm:-mb-8 sm:px-8"
        >
          <.button
            id="ticket-tier-template-cancel"
            type="button"
            variant="outline"
            color="zinc"
            phx-click="close"
            phx-target={@myself}
          >
            Cancel
          </.button>
          <.button
            id="ticket-tier-template-submit"
            type="submit"
            phx-disable-with="Creating..."
          >
            <.icon name="hero-plus" class="h-5 w-5" />
            Create {length(@tier_names)} tiers
          </.button>
        </div>
      </.form>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :field, :atom, required: true
  attr :label, :string, required: true
  attr :id, :string, required: true

  defp price_input(assigns) do
    ~H"""
    <.input
      id={@id}
      type="text"
      label={@label}
      field={@form[@field]}
      placeholder="0.00"
      phx-hook="MoneyInput"
      value={format_money(@form[@field].value)}
      required
    >
      <div class="text-zinc-800">$</div>
    </.input>
    """
  end

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:admin_role, fn -> nil end)

    # The modal stays open across parent re-renders. A newer event (another
    # admin moved the start date) refreshes the early-bird limit without
    # throwing away prices and options already typed.
    if socket.assigns[:form] do
      {:ok, refresh_event_snapshot(socket)}
    else
      {:ok, init_form(socket)}
    end
  end

  @impl true
  def handle_event("validate", params, socket) do
    changeset = build_changeset(params["ticket_tier_template"] || %{}, socket)
    action = socket.assigns.form.source.action

    changeset =
      if action do
        Map.put(changeset, :action, action)
      else
        changeset
      end

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("close", _params, socket) do
    send_update(TicketTierManagement,
      id: management_id(socket),
      close_template_modal: true
    )

    {:noreply, socket}
  end

  def handle_event("save", params, socket) do
    if cannot?(socket.assigns[:admin_role], :ticket_tier_create) do
      {:noreply,
       YscWeb.Flash.put_toast(
         socket,
         :error,
         "You do not have permission to perform this action.",
         title: "Ticket tier template"
       )}
    else
      save_template(params["ticket_tier_template"] || %{}, socket)
    end
  end

  defp save_template(params, socket) do
    changeset =
      params
      |> build_changeset(socket)
      |> Map.put(:action, :insert)

    if changeset.valid? do
      create_tiers(changeset, socket)
    else
      {:noreply, assign_form(socket, changeset)}
    end
  end

  defp create_tiers(changeset, socket) do
    key = Ecto.Changeset.get_field(changeset, :template_key)

    case Events.create_ticket_tiers_from_template(
           socket.assigns.event_id,
           key,
           TicketTierTemplates.form_attrs(changeset),
           actor: socket.assigns[:staff_user] || socket.assigns[:current_user]
         ) do
      {:ok, tiers} ->
        send_update(TicketTierManagement,
          id: management_id(socket),
          close_template_modal: true,
          template_created_count: length(tiers)
        )

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = failed} ->
        {:noreply, assign_form(socket, Map.put(failed, :action, :insert))}

      {:error, :event_not_found} ->
        {:noreply,
         YscWeb.Flash.put_toast(socket, :error, "Event not found.",
           title: "Ticket tier template"
         )}
    end
  end

  defp build_changeset(params, socket) do
    previous =
      Ecto.Changeset.get_field(socket.assigns.form.source, :template_key)

    params = merge_template_defaults(params, previous)
    data = Ecto.Changeset.apply_changes(socket.assigns.form.source)

    TicketTierTemplates.changeset(data, params, event: socket.assigns.event)
  end

  defp merge_template_defaults(params, previous_key) do
    new_key = params["template_key"]

    if is_binary(new_key) and new_key != previous_key and
         TicketTierTemplates.valid_key?(new_key) do
      Map.merge(params, TicketTierTemplates.ui_defaults(new_key))
    else
      params
    end
  end

  defp init_form(socket) do
    event = loaded_event(socket)

    changeset =
      TicketTierTemplates.changeset(
        %TicketTierTemplates{},
        TicketTierTemplates.opening_attrs(socket.assigns[:template_key])
      )

    socket
    |> assign(:event, event)
    |> assign(:event_start_date, event_start_date(event))
    |> assign_form(changeset)
  end

  defp refresh_event_snapshot(socket) do
    event = loaded_event(socket)

    socket
    |> assign(:event, event)
    |> assign(:event_start_date, event_start_date(event))
  end

  defp loaded_event(socket) do
    event_id = socket.assigns.event_id

    case socket.assigns[:event] do
      %{id: ^event_id, start_date: _} = event ->
        event

      _ ->
        Events.get_event(event_id)
    end
  end

  defp assign_form(socket, changeset) do
    assign(socket, :form, to_form(changeset, as: "ticket_tier_template"))
  end

  defp management_id(socket),
    do: "ticket-tier-management-#{socket.assigns.event_id}"

  defp event_start_date(%{start_date: %DateTime{} = start_date}),
    do: DateTime.to_date(start_date)

  defp event_start_date(%{start_date: %Date{} = start_date}), do: start_date
  defp event_start_date(_event), do: nil

  defp early_bird_max(nil), do: nil
  defp early_bird_max(%Date{} = date), do: Date.add(date, -1)

  defp paid?(form), do: selected?(form, :pricing, "paid")
  defp early_bird?(form), do: selected?(form, :template_key, @early_bird_key)
  defp include_meal?(form), do: form[:include_meal].value in [true, "true"]

  defp selected?(form, field, value) do
    to_string(form[field].value || "") == to_string(value)
  end

  defp checkout_summary(form) do
    cond do
      include_meal?(form) ->
        "Each ticket asks for a name, email, and a meal choice."

      form[:requires_registration].value in [true, "true"] ->
        "Each ticket asks for a name and email."

      true ->
        "Nothing extra is collected. Buyers check out with their own details."
    end
  end

  defp format_money(nil), do: nil
  defp format_money(""), do: nil

  defp format_money(%Money{} = value) do
    case MoneyHelper.format_money(value) do
      {:ok, money} -> money
      _ -> nil
    end
  end

  defp format_money(value) when is_binary(value), do: value
end
