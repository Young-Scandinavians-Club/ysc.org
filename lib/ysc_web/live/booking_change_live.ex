defmodule YscWeb.BookingChangeLive do
  use YscWeb, :live_view

  alias Ysc.Bookings

  alias Ysc.Bookings.{
    AvailabilityCache,
    BlackoutListCache,
    Booking,
    BookingModeDisplay,
    BookingValidator,
    ConfigCacheTelemetry,
    ModificationDateAvailability,
    PricingRuleCache,
    RoomsListCache,
    SeasonCache
  }

  alias Ysc.MoneyHelper
  alias Ysc.Tickets.CheckoutCancel
  alias YscWeb.BookingActions
  alias YscWeb.BookingGuestForm
  alias YscWeb.BookingDisplay
  import YscWeb.Components.BookingGuestInfoForm
  require Ysc.Logging

  @payment_finalize_retry_attempts 5
  @payment_finalize_retry_delay_ms 400

  @impl true
  def mount(%{"booking_id" => booking_id}, _session, socket) do
    user = socket.assigns.current_user

    if is_nil(user) do
      {:ok,
       socket
       |> YscWeb.Flash.put_toast(
         :error,
         "You must be signed in to change this booking."
       )
       |> redirect(to: ~p"/")}
    else
      socket = assign_change_loading_shell(socket, booking_id)

      if connected?(socket) do
        subscribe_booking_config_caches()
        {:ok, load_booking_for_change(socket, booking_id, user)}
      else
        {:ok, socket}
      end
    end
  end

  defp subscribe_booking_config_caches do
    SeasonCache.subscribe()
    BlackoutListCache.subscribe()
    AvailabilityCache.subscribe()
    PricingRuleCache.subscribe()
    RoomsListCache.subscribe()
  end

  @impl true
  def handle_info({:season_cache_invalidated, _version}, socket) do
    {:noreply, refresh_after_config_cache_change(socket, :season)}
  end

  def handle_info({:blackout_list_cache_invalidated, _version}, socket) do
    {:noreply, refresh_after_config_cache_change(socket, :blackout)}
  end

  def handle_info(:availability_cache_invalidated, socket) do
    {:noreply, refresh_after_config_cache_change(socket, :availability)}
  end

  def handle_info({:pricing_rule_cache_invalidated, _version}, socket) do
    {:noreply, refresh_after_config_cache_change(socket, :pricing_rule)}
  end

  def handle_info({:rooms_list_cache_invalidated, _version}, socket) do
    {:noreply, refresh_after_config_cache_change(socket, :rooms)}
  end

  def handle_info({:updated_event, attrs}, socket) do
    if Map.get(attrs, :id) == "modification-dates" and
         socket.assigns.change_data_loaded? do
      checkin_date = datetime_to_date(attrs.start_date)
      checkout_date = datetime_to_date(attrs.end_date)

      params =
        form_params(socket.assigns.form)
        |> Map.put(
          "checkin_date",
          if(checkin_date, do: Date.to_string(checkin_date), else: "")
        )
        |> Map.put(
          "checkout_date",
          if(checkout_date, do: Date.to_string(checkout_date), else: "")
        )
        |> normalize_modification_params()

      checkout_tooltips =
        if checkin_date do
          ModificationDateAvailability.checkout_date_tooltips(
            socket.assigns.booking,
            checkin_date,
            socket.assigns.calendar_max_date,
            socket.assigns.today,
            socket.assigns.seasons,
            socket.assigns.availability_snapshot
          )
        else
          %{}
        end

      form = modification_form(socket.assigns.booking, params)

      socket =
        socket
        |> assign(:form, form)
        |> assign(:checkout_date_tooltips, checkout_tooltips)
        |> run_preview_and_sync_payment(params)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_async(:load_change_data, {:ok, data}, socket) do
    calendar = data.calendar

    socket =
      socket
      |> assign(:today, calendar.today)
      |> assign(:seasons, calendar.seasons)
      |> assign(:calendar_min_date, calendar.min_date)
      |> assign(:calendar_max_date, calendar.max_date)
      |> assign(:max_nights, calendar.max_nights)
      |> assign(:availability_snapshot, data.availability_snapshot)
      |> assign(:checkout_date_tooltips, data.checkout_tooltips)
      |> assign(:checkin_date_tooltips, data.checkin_tooltips)
      |> assign(:checkin_date_tooltips_loading?, false)
      |> assign(:change_data_loaded?, true)
      |> assign(:amount_paid, amount_paid_from_preview(data.preview_result))
      |> apply_preview_result(data.preview_result)

    {:noreply, socket}
  end

  def handle_async(:load_change_data, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:checkin_date_tooltips, %{})
     |> assign(:checkout_date_tooltips, %{})
     |> assign(:checkin_date_tooltips_loading?, false)
     |> assign(:change_data_loaded?, true)
     |> assign(
       :preview_error,
       "Unable to load availability. Please refresh the page."
     )}
  end

  @impl true
  def handle_async(:finalize_modification, {:ok, result}, socket) do
    payment_intent_id = socket.assigns[:finalize_payment_intent_id]

    handle_apply_modification_result(socket, result, payment_intent_id)
  end

  def handle_async(:finalize_modification, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:submitting, false)
     |> assign(:payment_processing, false)
     |> assign(:finalize_payment_intent_id, nil)
     |> assign(
       :payment_error,
       YscWeb.BookingUserMessages.modification_finalize_failed()
     )
     |> YscWeb.Flash.put_toast(
       :error,
       YscWeb.BookingUserMessages.modification_finalize_failed(),
       title: "Payment received"
     )}
  end

  @impl true
  def handle_event("validate", %{"modification" => params}, socket) do
    if socket.assigns.change_data_loaded? do
      params = normalize_modification_params(params)
      form = modification_form(socket.assigns.booking, params)

      socket =
        socket
        |> assign(:form, form)
        |> assign(
          :checkout_date_tooltips,
          checkout_tooltips_for_params(socket, params)
        )
        |> run_preview_and_sync_payment(params)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("toggle-acknowledgment", _params, socket) do
    {:noreply, assign(socket, :acknowledged, not socket.assigns.acknowledged)}
  end

  @impl true
  def handle_event("submit-modification", %{"modification" => params}, socket) do
    booking = socket.assigns.booking
    params = normalize_modification_params(params)

    if socket.assigns.acknowledged do
      case Bookings.prepare_modification(booking, params, preview_opts(socket)) do
        {:ok, preview} ->
          socket =
            socket
            |> assign(:preview, preview)
            |> assign(:preview_error, nil)

          if BookingGuestForm.guest_info_required_for_modification?(
               booking,
               preview.attrs
             ) do
            user = socket.assigns.current_user

            {_family_members, other_family_members} =
              BookingGuestForm.load_family_members(user)

            preview_booking =
              BookingGuestForm.preview_booking(
                booking,
                preview.attrs.guests_count,
                preview.attrs.children_count,
                preview.attrs
              )

            # Judged on the proposed dates: moving onto the dates of an earlier
            # room means the member is no longer a guest of this one.
            booker_attending? =
              BookingGuestForm.booker_attending?(preview_booking)

            guest_form =
              BookingGuestForm.initialize_modification_guest_forms(
                booking,
                user,
                preview.attrs.guests_count,
                preview.attrs.children_count,
                booker_attending?: booker_attending?
              )

            {:noreply,
             socket
             |> assign(:step, :guest_info)
             |> assign(:preview_booking, preview_booking)
             |> assign(:booker_attending?, booker_attending?)
             |> assign(:guest_info_form, guest_form)
             |> assign(:guest_info_errors, %{})
             |> assign(:pending_modification_params, params)
             |> assign(:pending_guest_params, nil)
             |> assign(:other_family_members, other_family_members)
             |> assign(:selected_family_members_for_guests, %{})
             |> assign(:show_payment_form, false)}
          else
            noreply_after_modification_proceed(
              socket,
              proceed_after_modification_details(socket, params, preview),
              params
            )
          end

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> assign(:form, to_form(changeset, as: "modification"))
           |> assign(:preview_error, format_changeset_errors(changeset))}

        {:error, :no_changes} ->
          {:noreply,
           YscWeb.Flash.put_toast(
             socket,
             :error,
             "No changes were made to your booking."
           )}

        {:error, reason} ->
          {:noreply,
           assign(socket, :preview_error, modification_error_message(reason))}
      end
    else
      {:noreply,
       YscWeb.Flash.put_toast(
         socket,
         :error,
         YscWeb.BookingUserMessages.modification_acknowledgment_required()
       )}
    end
  end

  @impl true
  def handle_event("back-to-modification", _params, socket) do
    if socket.assigns[:payment_processing] || socket.assigns[:submitting] do
      {:noreply, socket}
    else
      handle_back_to_modification(socket)
    end
  end

  @impl true
  def handle_event("validate-guest-info", %{"guests" => guest_params}, socket) do
    {:noreply, validate_guest_info(socket, guest_params)}
  end

  def handle_event("validate-guest-info", _params, socket),
    do: {:noreply, socket}

  @impl true
  def handle_event("save-guest-info", %{"guests" => guest_params}, socket) do
    socket = validate_guest_info(socket, guest_params)

    if map_size(socket.assigns.guest_info_errors || %{}) == 0 &&
         BookingGuestForm.all_guests_valid?(
           socket.assigns.guest_info_form,
           socket.assigns.preview_booking
         ) do
      merged =
        BookingGuestForm.merge_guest_params(
          socket.assigns.guest_info_form,
          guest_params,
          socket.assigns.selected_family_members_for_guests,
          socket.assigns.other_family_members
        )

      params = socket.assigns.pending_modification_params

      socket = assign(socket, :pending_guest_params, merged)

      noreply_after_modification_proceed(
        socket,
        proceed_after_guest_info(socket),
        params
      )
    else
      {:noreply, socket}
    end
  end

  def handle_event("save-guest-info", _params, socket) do
    {:noreply,
     assign(socket, :guest_info_errors, %{
       general: "Please complete guest information for all guests."
     })}
  end

  @impl true
  def handle_event("select-guest-attendee", params, socket) do
    guest_index = guest_index_from_params(params)

    selected_value =
      if guest_index do
        Map.get(params, "guest-#{guest_index}-attendee-select")
      else
        params
        |> Map.keys()
        |> Enum.find(&String.contains?(&1, "attendee-select"))
        |> then(fn key -> if key, do: Map.get(params, key) end)
      end

    if guest_index && selected_value do
      {updated_form, family_update} =
        BookingGuestForm.select_guest_attendee(
          socket.assigns.guest_info_form,
          guest_index,
          selected_value,
          socket.assigns.other_family_members
        )

      selected_family_members =
        Map.merge(
          socket.assigns.selected_family_members_for_guests || %{},
          family_update
        )

      validate_params =
        updated_form.source
        |> Enum.map(fn {index_str, guest_data} ->
          {index_str, Map.take(guest_data, ["first_name", "last_name"])}
        end)
        |> Map.new()

      socket =
        socket
        |> assign(:guest_info_form, updated_form)
        |> assign(:selected_family_members_for_guests, selected_family_members)
        |> validate_guest_info(validate_params)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("payment-redirect-started", _params, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("stripe-payment-element-loading", _params, socket) do
    {:noreply, assign(socket, :stripe_payment_element_ready, false)}
  end

  @impl true
  def handle_event("stripe-payment-element-ready", _params, socket) do
    {:noreply, assign(socket, :stripe_payment_element_ready, true)}
  end

  @impl true
  def handle_event(
        "payment-success",
        %{"payment_intent_id" => payment_intent_id},
        socket
      ) do
    if socket.assigns[:payment_processing] || socket.assigns[:submitting] do
      {:noreply, socket}
    else
      {:noreply, assign_paid_modification_finalize(socket, payment_intent_id)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      :if={@loading_booking?}
      id="booking-change-loading"
      class="max-w-3xl mx-auto px-4 py-8"
      role="status"
      aria-live="polite"
    >
      <span class="sr-only">Loading change booking…</span>
      <.skeleton_block class="h-4 w-40 rounded-sm mb-6" />
      <.skeleton_block class="h-9 w-72 rounded-sm mb-2" />
      <.skeleton_block class="h-5 w-56 rounded-sm mb-6" />
      <div class="bg-white border border-zinc-200 rounded-xl p-6 space-y-4">
        <.skeleton_block :for={_ <- 1..4} class="h-10 w-full rounded-sm" />
      </div>
    </div>
    <div
      :if={!@loading_booking?}
      id="booking-change"
      class="max-w-3xl mx-auto px-4 py-8"
    >
      <div class="mb-6">
        <.link
          navigate={~p"/bookings/#{@booking.id}/receipt"}
          class="text-sm text-blue-600 hover:text-blue-800 inline-flex items-center gap-1"
        >
          <.icon name="hero-arrow-left" class="w-4 h-4" /> Back to your booking
        </.link>
      </div>

      <.page_header
        id="booking-change-header"
        eyebrow="Your booking"
        title="Change Booking"
        subtitle={"Booking #{@booking.reference_id} · #{property_label(@booking.property)}"}
        class="mb-6"
      />

      <div
        :if={@step == :edit}
        class="space-y-6 bg-white border border-zinc-200 rounded-xl p-6 shadow-xs"
      >
        <%= if @show_payment_form && @payment_intent && @payment_delta &&
                Money.positive?(@payment_delta) do %>
          <.modification_payment_step
            preview={@preview}
            payment_delta={@payment_delta}
            payment_intent={@payment_intent}
            payment_error={@payment_error}
            payment_processing={@payment_processing}
            stripe_payment_element_ready={@stripe_payment_element_ready}
            stripe_billing_details={@stripe_billing_details}
            submitting={@submitting}
            booking={@booking}
          />
        <% else %>
          <div
            :if={!@change_data_loaded?}
            id="change-data-loading"
            class="flex items-center gap-2 rounded-lg border border-zinc-200 bg-zinc-50 px-4 py-3 text-sm text-zinc-600"
            role="status"
            aria-live="polite"
          >
            <.icon
              name="hero-arrow-path"
              class="w-4 h-4 shrink-0 text-blue-600 animate-spin"
              aria-hidden="true"
            /> Loading availability and price preview…
          </div>

          <.form
            for={@form}
            id="booking-change-form"
            phx-change="validate"
            phx-debounce="300"
            phx-submit="submit-modification"
            class={[
              "space-y-6",
              !@change_data_loaded? && "pointer-events-none opacity-50"
            ]}
          >
            <%= if @booking.rooms != [] do %>
              <div>
                <h2 class="text-sm text-zinc-700 mb-1 type-subhead">
                  Your rooms
                </h2>
                <p class="text-sm text-zinc-500 mb-2">
                  Room assignments cannot be changed here. To change rooms, cancel this booking and book again.
                </p>
                <ul class="text-sm text-zinc-600 list-disc list-inside">
                  <%= for room <- @booking.rooms do %>
                    <li>{room.name}</li>
                  <% end %>
                </ul>
              </div>
            <% end %>

            <div>
              <.date_range_picker
                id="modification-dates"
                label="Check-in & Check-out Dates"
                form={@form}
                start_date_field={@form[:checkin_date]}
                end_date_field={@form[:checkout_date]}
                min={@calendar_min_date}
                max={@calendar_max_date}
                required
                property={@booking.property}
                today={@today}
                seasons={@seasons}
                min_nights={1}
                max_nights={@max_nights}
                allow_saturdays={@booking.property == :clear_lake}
                date_tooltips={@checkin_date_tooltips}
                checkout_date_tooltips={@checkout_date_tooltips}
              />
              <%= if @checkin_date_tooltips_loading? do %>
                <p class="mt-2 flex items-center gap-1.5 text-xs text-zinc-500">
                  <.icon
                    name="hero-arrow-path"
                    class="w-3 h-3 shrink-0 animate-spin"
                    aria-hidden="true"
                  /> Loading available dates…
                </p>
              <% end %>
            </div>

            <%= if @booking.booking_mode != :buyout do %>
              <div class="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <.input
                  field={@form[:guests_count]}
                  type="number"
                  label={guest_count_field_label(@booking)}
                  min="1"
                  max={max_adults_for_modification(@booking, @form)}
                  required
                />
                <%= if @booking.booking_mode == :room do %>
                  <div>
                    <.input
                      field={@form[:children_count]}
                      type="number"
                      label="Number of children (ages 5-17)"
                      min="0"
                      max={max_children_for_modification(@booking, @form)}
                    />
                    <p
                      id="children-under-5-note"
                      class="mt-1 text-sm text-zinc-600"
                    >
                      {YscWeb.BookingUserMessages.modification_children_under_five_note()}
                    </p>
                  </div>
                <% end %>
              </div>
            <% end %>

            <.callout
              :if={@preview_error}
              id="modification-preview-error"
              type="error"
              role="alert"
              size="compact"
            >
              {@preview_error}
            </.callout>

            <%= if @preview do %>
              <.modification_price_preview preview={@preview} />
            <% end %>
          </.form>

          <div
            id="refund-forfeiture-notice"
            class="space-y-4 p-5 rounded-lg border border-amber-300 bg-amber-50"
          >
            <div class="flex items-start gap-3">
              <.icon
                name="hero-exclamation-triangle"
                class="w-5 h-5 shrink-0 text-amber-600 mt-0.5"
                aria-hidden="true"
              />
              <div class="min-w-0">
                <h3 class="text-sm text-amber-900 mb-1 type-subhead">
                  {YscWeb.BookingUserMessages.modification_forfeiture_title()}
                </h3>
                <p class="text-sm text-amber-800 leading-relaxed mb-4">
                  {YscWeb.BookingUserMessages.modification_forfeiture_body()}
                </p>

                <div class="flex items-start gap-3 bg-white p-3 rounded-sm border border-amber-200">
                  <input
                    type="checkbox"
                    id="acknowledge-forfeiture"
                    phx-click="toggle-acknowledgment"
                    checked={@acknowledged}
                    class="mt-0.5 h-4 w-4 rounded-sm border-amber-300 text-blue-600 focus:ring-blue-500"
                  />
                  <label
                    for="acknowledge-forfeiture"
                    class="text-sm text-amber-950 font-medium cursor-pointer leading-relaxed"
                  >
                    {YscWeb.BookingUserMessages.modification_forfeiture_acknowledgment()}
                  </label>
                </div>
              </div>
            </div>
          </div>

          <.button
            id="submit-modification-button"
            type="submit"
            form="booking-change-form"
            class="w-full py-3"
            disabled={!@acknowledged || @submitting || !@change_data_loaded?}
            phx-disable-with="Saving..."
          >
            {submit_button_label(@preview)}
          </.button>
        <% end %>
      </div>

      <%= if @step == :guest_info && @preview_booking && @guest_info_form do %>
        <div class="mt-8">
          <.booking_guest_info_form
            id="modification-guest-info-form"
            booking={@preview_booking}
            guest_info_form={@guest_info_form}
            guest_info_errors={@guest_info_errors}
            other_family_members={@other_family_members}
            selected_family_members_for_guests={@selected_family_members_for_guests}
            current_user={@current_user}
            intro_text={guest_info_intro(@booking, @preview_booking)}
            submit_label={guest_info_submit_label(@preview)}
          >
            <:actions>
              <.button
                type="button"
                phx-click="back-to-modification"
                variant="outline"
                color="zinc"
                class="px-6 py-3"
              >
                Back
              </.button>
            </:actions>
          </.booking_guest_info_form>
        </div>
      <% end %>
    </div>
    """
  end

  defp assign_change_loading_shell(socket, booking_id) do
    assign(socket,
      booking_id: booking_id,
      loading_booking?: true,
      booking: nil,
      page_title: "Change Booking",
      stripe_billing_details: "{}"
    )
  end

  defp load_booking_for_change(socket, booking_id, user) do
    if loaded_change_booking_matches?(socket, booking_id) do
      socket
      |> assign(:loading_booking?, false)
      |> maybe_restart_change_data_load()
    else
      case load_booking(booking_id, user) do
        {:ok, booking} ->
          if BookingActions.can_change_booking?(booking) do
            calendar =
              ModificationDateAvailability.calendar_placeholder(booking)

            form = modification_form(booking)

            socket
            |> assign(:loading_booking?, false)
            |> assign_change_page_shell(booking, calendar, form)
            |> assign(
              :stripe_billing_details,
              Ysc.Customers.payment_element_default_values_json(user)
            )
            |> load_change_data_async(booking, form)
          else
            socket
            |> YscWeb.Flash.put_toast(
              :error,
              "This booking can no longer be changed.",
              title: "Booking"
            )
            |> redirect(to: ~p"/bookings/#{booking_id}/receipt")
          end

        {:error, :not_found} ->
          socket
          |> YscWeb.Flash.put_toast(
            :error,
            YscWeb.BookingUserMessages.reservation_not_found(),
            title: "Booking"
          )
          |> redirect(to: ~p"/")
      end
    end
  end

  defp loaded_change_booking_matches?(socket, booking_id) do
    case socket.assigns[:booking] do
      %Booking{id: id} -> to_string(id) == to_string(booking_id)
      _ -> false
    end
  end

  defp maybe_restart_change_data_load(socket) do
    if socket.assigns[:change_data_loaded?] do
      socket
    else
      load_change_data_async(
        socket,
        socket.assigns.booking,
        socket.assigns.form
      )
    end
  end

  defp assign_change_page_shell(socket, booking, calendar, form) do
    socket
    |> assign(:page_title, "Change Booking")
    |> assign(:booking, booking)
    |> assign(:form, form)
    |> assign(:availability_snapshot, nil)
    |> assign(:preview, nil)
    |> assign(:preview_error, nil)
    |> assign(:acknowledged, false)
    |> assign(:submitting, false)
    |> assign(:payment_intent, nil)
    |> assign(:payment_delta, nil)
    |> assign(:show_payment_form, false)
    |> assign(:stripe_payment_element_ready, false)
    |> assign(:payment_error, nil)
    |> assign(:payment_processing, false)
    |> assign(:today, calendar.today)
    |> assign(:seasons, calendar.seasons)
    |> assign(:calendar_min_date, calendar.min_date)
    |> assign(:calendar_max_date, calendar.max_date)
    |> assign(:max_nights, calendar.max_nights)
    |> assign(:checkin_date_tooltips, %{})
    |> assign(:checkout_date_tooltips, %{})
    |> assign(:checkin_date_tooltips_loading?, true)
    |> assign(:change_data_loaded?, false)
    |> assign(:step, :edit)
    |> assign(:guest_info_form, nil)
    |> assign(:guest_info_errors, %{})
    |> assign(:preview_booking, nil)
    |> assign(:booker_attending?, true)
    |> assign(:pending_modification_params, nil)
    |> assign(:pending_guest_params, nil)
    |> assign(:amount_paid, nil)
    |> assign(:selected_family_members_for_guests, %{})
    |> assign(:other_family_members, [])
  end

  defp refresh_after_config_cache_change(socket, cache) do
    booking = socket.assigns[:booking]
    form = socket.assigns[:form]

    if booking && form && socket.assigns[:change_data_loaded?] do
      ConfigCacheTelemetry.live_rebuild(:booking_change, cache)
      load_change_data_async(socket, booking, form)
    else
      socket
    end
  end

  defp load_change_data_async(socket, booking, form) do
    params = form_params(form)

    start_async(socket, :load_change_data, fn ->
      calendar = ModificationDateAvailability.calendar_context(booking)

      availability_snapshot =
        ModificationDateAvailability.build_availability_snapshot(
          booking,
          calendar.min_date,
          calendar.max_date,
          calendar.today,
          calendar.seasons
        )

      checkout_tooltips =
        ModificationDateAvailability.checkout_date_tooltips(
          booking,
          booking.checkin_date,
          calendar.max_date,
          calendar.today,
          calendar.seasons,
          availability_snapshot
        )

      checkin_tooltips =
        ModificationDateAvailability.checkin_date_tooltips(
          booking,
          calendar.min_date,
          calendar.max_date,
          calendar.today,
          calendar.seasons,
          availability_snapshot
        )

      preview_result =
        Bookings.prepare_modification(booking, params,
          availability_snapshot: availability_snapshot
        )

      %{
        calendar: calendar,
        availability_snapshot: availability_snapshot,
        checkout_tooltips: checkout_tooltips,
        checkin_tooltips: checkin_tooltips,
        preview_result: preview_result
      }
    end)
  end

  defp apply_preview_result(socket, preview_result) do
    if socket.assigns.show_payment_form do
      socket
    else
      do_apply_preview_result(socket, preview_result)
    end
  end

  defp do_apply_preview_result(socket, preview_result) do
    case preview_result do
      {:ok, preview} ->
        assign(socket, preview: preview, preview_error: nil)

      {:error, %Ecto.Changeset{} = changeset} ->
        socket
        |> assign(:preview, nil)
        |> assign(:preview_error, format_changeset_errors(changeset))

      {:error, :no_changes} ->
        assign(socket, preview: nil, preview_error: nil)

      {:error, reason} ->
        assign(socket,
          preview: nil,
          preview_error: modification_error_message(reason)
        )
    end
  end

  defp load_booking(booking_id, user) do
    case Bookings.get_user_booking_for_member_checkout(booking_id, user.id) do
      nil -> {:error, :not_found}
      booking -> {:ok, booking}
    end
  end

  defp modification_form(booking, params \\ %{}) do
    defaults = %{
      "checkin_date" => date_to_datetime_string(booking.checkin_date),
      "checkout_date" => date_to_datetime_string(booking.checkout_date),
      "guests_count" => to_string(booking.guests_count),
      "children_count" => to_string(booking.children_count || 0)
    }

    defaults
    |> Map.merge(params)
    |> Map.update("checkin_date", "", &ensure_datetime_string/1)
    |> Map.update("checkout_date", "", &ensure_datetime_string/1)
    |> then(&to_form(&1, as: "modification"))
  end

  defp form_params(%Phoenix.HTML.Form{} = form),
    do: normalize_modification_params(form.params)

  defp normalize_modification_params(params) when is_map(params) do
    params
    |> Map.update("checkin_date", "", &normalize_date_param/1)
    |> Map.update("checkout_date", "", &normalize_date_param/1)
  end

  defp ensure_datetime_string(value) when value in [nil, ""], do: ""

  defp ensure_datetime_string(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, _, _} ->
        value

      _ ->
        case parse_date_param(value) do
          %Date{} = date -> date_to_datetime_string(date)
          _ -> ""
        end
    end
  end

  defp ensure_datetime_string(%Date{} = date), do: date_to_datetime_string(date)

  defp parse_date_param(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp date_to_datetime_string(nil), do: ""

  defp date_to_datetime_string(%Date{} = date) do
    Date.to_iso8601(date) <> "T00:00:00Z"
  end

  defp normalize_date_param(value) when value in [nil, ""], do: ""

  defp normalize_date_param(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _} -> datetime |> DateTime.to_date() |> Date.to_iso8601()
      _ -> value
    end
  end

  defp normalize_date_param(%Date{} = date), do: Date.to_iso8601(date)

  defp datetime_to_date(nil), do: nil
  defp datetime_to_date(""), do: nil

  defp datetime_to_date(%Date{} = date), do: date

  defp datetime_to_date(%DateTime{} = datetime) do
    DateTime.to_date(datetime)
  end

  defp datetime_to_date(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _} -> DateTime.to_date(datetime)
      _ -> nil
    end
  end

  defp run_preview_and_sync_payment(socket, params) do
    socket
    |> run_preview(params)
    |> sync_payment_form_with_preview(params)
  end

  defp run_preview(socket, params) do
    case Bookings.prepare_modification(
           socket.assigns.booking,
           params,
           preview_opts(socket)
         ) do
      {:ok, preview} ->
        socket
        |> assign(preview: preview, preview_error: nil)
        |> assign(:amount_paid, preview.amount_paid)

      {:error, %Ecto.Changeset{} = changeset} ->
        socket
        |> assign(:preview, nil)
        |> assign(:preview_error, format_changeset_errors(changeset))

      {:error, :no_changes} ->
        assign(socket, preview: nil, preview_error: nil)

      {:error, reason} ->
        assign(socket,
          preview: nil,
          preview_error: modification_error_message(reason)
        )
    end
  end

  defp preview_opts(socket) do
    # Rebuild while the payment hold is active: inventory rows get buyout_held and
    # a cached snapshot from before the hold would block the member's own change.
    base_opts =
      if socket.assigns.show_payment_form or
           is_nil(socket.assigns.availability_snapshot) do
        []
      else
        [availability_snapshot: socket.assigns.availability_snapshot]
      end

    case socket.assigns[:amount_paid] do
      %Money{} = amount_paid ->
        Keyword.put(base_opts, :amount_paid, amount_paid)

      _ ->
        base_opts
    end
  end

  defp amount_paid_from_preview({:ok, %{amount_paid: %Money{} = amount_paid}}),
    do: amount_paid

  defp amount_paid_from_preview(_), do: nil

  defp refresh_availability_snapshot(socket) do
    if socket.assigns.change_data_loaded? do
      booking = socket.assigns.booking

      snapshot =
        ModificationDateAvailability.build_availability_snapshot(
          booking,
          socket.assigns.calendar_min_date,
          socket.assigns.calendar_max_date,
          socket.assigns.today,
          socket.assigns.seasons
        )

      assign(socket, :availability_snapshot, snapshot)
    else
      assign(socket, :availability_snapshot, nil)
    end
  end

  defp sync_payment_form_with_preview(socket, params) do
    if socket.assigns.show_payment_form do
      case socket.assigns.preview do
        %{delta: %Money{} = delta} = preview ->
          cond do
            not Money.positive?(delta) ->
              maybe_dismiss_modification_payment_form(socket)

            Money.equal?(delta, socket.assigns.payment_delta) ->
              assign(socket, :pending_modification_params, params)

            true ->
              case abandon_modification_payment(socket) do
                {:released, socket} ->
                  refresh_payment_for_preview(socket, params, preview)

                {:already_succeeded, payment_intent_id} ->
                  assign_paid_modification_finalize(socket, payment_intent_id)

                :in_progress ->
                  put_modification_abandon_in_progress_toast(socket)

                {:error, reason} ->
                  put_modification_abandon_failed_toast(socket, reason)
              end
          end

        _ ->
          maybe_dismiss_modification_payment_form(socket)
      end
    else
      socket
    end
  end

  defp refresh_payment_for_preview(socket, params, preview) do
    case proceed_after_modification_details(socket, params, preview) do
      {:payment, payment_socket} ->
        payment_socket

      {:apply, apply_socket} ->
        apply_socket

      {:already_succeeded, payment_intent_id} ->
        assign_paid_modification_finalize(socket, payment_intent_id)

      {:error, error_socket} ->
        error_socket
    end
  end

  defp noreply_after_modification_proceed(socket, result, apply_params) do
    case result do
      {:payment, updated_socket} ->
        {:noreply, updated_socket}

      {:apply, updated_socket} ->
        apply_modification_and_redirect(updated_socket, apply_params, nil)

      {:already_succeeded, payment_intent_id} ->
        {:noreply, assign_paid_modification_finalize(socket, payment_intent_id)}

      {:error, updated_socket} ->
        {:noreply, updated_socket}
    end
  end

  defp restore_modification_edit_form(socket, params) do
    booking = socket.assigns.booking
    form = modification_form(booking, params)
    checkout_tooltips = checkout_tooltips_for_params(socket, params)

    socket
    |> assign(:step, :edit)
    |> assign(:guest_info_form, nil)
    |> assign(:guest_info_errors, %{})
    |> assign(:pending_guest_params, nil)
    |> assign(:form, form)
    |> assign(:checkout_date_tooltips, checkout_tooltips)
    |> run_preview(params)
  end

  defp handle_back_to_modification(socket) do
    params =
      socket.assigns.pending_modification_params
      |> case do
        nil -> form_params(socket.assigns.form)
        pending -> pending
      end
      |> normalize_modification_params()

    case abandon_modification_payment(socket) do
      {:released, socket} ->
        {:noreply, restore_modification_edit_form(socket, params)}

      {:already_succeeded, payment_intent_id} ->
        {:noreply, assign_paid_modification_finalize(socket, payment_intent_id)}

      :in_progress ->
        {:noreply, put_modification_abandon_in_progress_toast(socket)}

      {:error, reason} ->
        {:noreply, put_modification_abandon_failed_toast(socket, reason)}
    end
  end

  defp assign_paid_modification_finalize(socket, payment_intent_id) do
    booking =
      Bookings.get_booking_for_member_checkout!(socket.assigns.booking.id)

    params = modification_params_for_payment_apply(socket, booking)

    socket
    |> assign(:booking, booking)
    |> assign(:payment_processing, true)
    |> assign(:payment_error, nil)
    |> assign(:submitting, true)
    |> assign(:finalize_payment_intent_id, payment_intent_id)
    |> start_async(:finalize_modification, fn ->
      apply_modification_after_payment(booking, params, payment_intent_id)
    end)
  end

  # Cancel the PaymentIntent *before* releasing the modification hold.
  # `StripeService.cancel_payment_intent/1` treats a succeeded Intent as `:ok`,
  # so backing out after a captured charge would orphan the payment, clear
  # `modification_hold_attrs`, and unmount Stripe Elements before
  # `payment-success` can apply the date change. Same Stripe-first abandon as
  # BookingCheckoutLive / HoldExpiryWorker / ticket checkout.
  defp abandon_modification_payment(socket) do
    if socket.assigns.show_payment_form do
      case socket.assigns[:payment_intent] do
        %{id: payment_intent_id} when is_binary(payment_intent_id) ->
          reconcile_abandoned_modification_payment(socket, payment_intent_id)

        _ ->
          {:released, release_modification_payment_form(socket)}
      end
    else
      {:released, socket}
    end
  end

  defp reconcile_abandoned_modification_payment(socket, payment_intent_id) do
    case CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           payment_intent_id,
           "booking_modification_cancel"
         ) do
      {:cancel, _payment_intent} ->
        {:released, release_modification_payment_form(socket)}

      {:already_succeeded, _payment_intent} ->
        {:already_succeeded, payment_intent_id}

      {:in_progress, _payment_intent} ->
        Ysc.Logging.info(
          "Skipped booking modification abandon while payment is in flight",
          booking_id: socket.assigns.booking.id,
          payment_intent_id: payment_intent_id
        )

        :in_progress

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_dismiss_modification_payment_form(socket) do
    case abandon_modification_payment(socket) do
      {:released, socket} ->
        socket

      {:already_succeeded, payment_intent_id} ->
        assign_paid_modification_finalize(socket, payment_intent_id)

      :in_progress ->
        put_modification_abandon_in_progress_toast(socket)

      {:error, reason} ->
        put_modification_abandon_failed_toast(socket, reason)
    end
  end

  defp release_modification_payment_form(socket) do
    Bookings.release_modification_hold(socket.assigns.booking.id)

    socket
    |> assign(
      show_payment_form: false,
      payment_intent: nil,
      payment_delta: nil,
      stripe_payment_element_ready: false,
      payment_error: nil
    )
    |> refresh_availability_snapshot()
  end

  defp put_modification_abandon_in_progress_toast(socket) do
    YscWeb.Flash.put_toast(
      socket,
      :error,
      YscWeb.BookingUserMessages.modification_abandon_payment_in_progress(),
      title: "Payment"
    )
  end

  defp put_modification_abandon_failed_toast(socket, reason) do
    Ysc.Logging.error(
      "Failed to abandon booking modification payment",
      booking_id: socket.assigns.booking.id,
      error: inspect(reason)
    )

    YscWeb.Flash.put_toast(
      socket,
      :error,
      YscWeb.BookingUserMessages.modification_abandon_failed(),
      title: "Payment"
    )
  end

  defp modification_params_for_payment_apply(socket, booking) do
    Bookings.modification_hold_form_params(booking) ||
      socket.assigns.pending_modification_params ||
      form_params(socket.assigns.form)
  end

  defp apply_modification_and_redirect(socket, params, payment_intent_id) do
    result = Bookings.apply_modification(socket.assigns.booking, params, [])
    handle_apply_modification_result(socket, result, payment_intent_id)
  end

  defp handle_apply_modification_result(socket, result, payment_intent_id) do
    booking = socket.assigns.booking

    case result do
      {:ok, updated_booking} ->
        finalize_modification_redirect(
          assign(socket, :finalize_payment_intent_id, nil),
          updated_booking
        )

      {:error, %Ecto.Changeset{} = changeset} ->
        if payment_intent_id do
          redirect_to_receipt_after_payment(
            assign(socket, :finalize_payment_intent_id, nil),
            booking.id,
            payment_intent_id
          )
        else
          {:noreply,
           socket
           |> assign(:submitting, false)
           |> assign(:payment_processing, false)
           |> assign(:finalize_payment_intent_id, nil)
           |> assign(:form, to_form(changeset, as: "modification"))
           |> assign(:preview_error, format_changeset_errors(changeset))}
        end

      {:error, reason} ->
        if payment_intent_id && recoverable_payment_finalize_error?(reason) do
          redirect_to_receipt_after_payment(
            assign(socket, :finalize_payment_intent_id, nil),
            booking.id,
            payment_intent_id
          )
        else
          if payment_intent_id do
            Bookings.maybe_refund_unfulfilled_modification_payment(
              booking,
              payment_intent_id,
              reason
            )
          end

          error_message =
            if payment_intent_id,
              do: modification_error_message_after_payment(reason),
              else: modification_error_message(reason)

          {:noreply,
           socket
           |> assign(:submitting, false)
           |> assign(:payment_processing, false)
           |> assign(:finalize_payment_intent_id, nil)
           |> assign(:payment_error, error_message)
           |> YscWeb.Flash.put_toast(
             :error,
             error_message,
             title:
               if(payment_intent_id,
                 do: "Payment received",
                 else: "Unable to update"
               )
           )}
        end
    end
  end

  defp apply_modification_after_payment(
         booking,
         params,
         payment_intent_id,
         attempt \\ 1
       ) do
    case Bookings.apply_modification(booking, params,
           payment_intent_id: payment_intent_id
         ) do
      {:ok, _} = ok ->
        ok

      {:error, :payment_not_succeeded}
      when attempt < @payment_finalize_retry_attempts ->
        Process.sleep(@payment_finalize_retry_delay_ms)

        apply_modification_after_payment(
          booking,
          params,
          payment_intent_id,
          attempt + 1
        )

      other ->
        other
    end
  end

  defp finalize_modification_redirect(socket, booking) do
    case sync_guests_after_modification(socket, booking) do
      :ok ->
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :info,
           "Your booking has been updated.",
           title: "Booking updated"
         )
         |> push_navigate(
           to: ~p"/bookings/#{booking.id}/receipt?updated=true&confetti=true"
         )}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> YscWeb.Flash.put_toast(
           :info,
           "Your booking has been updated.",
           title: "Booking updated"
         )
         |> YscWeb.Flash.put_toast(
           :warning,
           "We updated your dates, but we couldn't save the guest names. Email #{Ysc.EmailConfig.contact_email()} if the names on your booking look wrong.",
           title: "Guest details"
         )
         |> push_navigate(
           to: ~p"/bookings/#{booking.id}/receipt?updated=true&confetti=true"
         )}
    end
  end

  defp redirect_to_receipt_after_payment(socket, booking_id, payment_intent_id) do
    {:noreply,
     socket
     |> assign(:payment_processing, true)
     |> YscWeb.Flash.put_toast(
       :info,
       "Payment successful. Finishing your booking update…",
       title: "Payment received"
     )
     |> push_navigate(
       to: receipt_after_modification_payment_url(booking_id, payment_intent_id)
     )}
  end

  defp receipt_after_modification_payment_url(booking_id, payment_intent_id) do
    ~p"/bookings/#{booking_id}/receipt?payment_intent=#{payment_intent_id}&redirect_status=succeeded&updated=true&confetti=true"
  end

  defp recoverable_payment_finalize_error?(reason) do
    reason in [
      :payment_not_succeeded,
      :modification_hold_expired,
      :modification_hold_mismatch,
      :inventory_update_failed,
      :payment_metadata_mismatch,
      :payment_amount_mismatch,
      :property_unavailable,
      :room_unavailable,
      :rooms_already_booked,
      :property_buyout_active,
      :blackout_conflict
    ] or
      match?({:payment_verification_failed, _}, reason) or
      match?({:ledger_payment_failed, _}, reason)
  end

  defp modification_error_message_after_payment(reason) do
    "Your payment went through. " <>
      modification_error_message(reason) <>
      YscWeb.BookingUserMessages.modification_after_payment_recovery_suffix()
  end

  # Creating a new Intent uses a unique integer in the Stripe idempotency
  # key (required: after a true unpaid cancel, a stable key would return the
  # *canceled* Intent). Every submit therefore mints PI-B unless the stored
  # PI is reconciled first — same invariant as Edit changes / hold expiry.
  # `attach_modification_payment_intent/2` also Stripe-cancels any previous
  # stored Intent before overwrite so a concurrent tab cannot leave PI-A
  # open while the DB points at unpaid PI-B.
  defp proceed_after_modification_details(socket, params, preview) do
    if Money.positive?(preview.delta) do
      booking =
        Bookings.get_booking_for_member_checkout!(socket.assigns.booking.id)

      case reconcile_existing_modification_payment_for_new_attempt(booking) do
        {:already_succeeded, payment_intent_id} ->
          {:already_succeeded, payment_intent_id}

        :in_progress ->
          {:error, put_modification_abandon_in_progress_toast(socket)}

        {:error, reason} ->
          {:error, put_modification_abandon_failed_toast(socket, reason)}

        :ok ->
          start_modification_delta_payment(socket, booking, params, preview)
      end
    else
      {:apply, assign(socket, :pending_modification_params, params)}
    end
  end

  defp reconcile_existing_modification_payment_for_new_attempt(booking) do
    case Bookings.modification_hold_payment_intent_id(booking) do
      nil ->
        :ok

      payment_intent_id ->
        case CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
               payment_intent_id,
               "booking_modification_new_payment_attempt"
             ) do
          {:cancel, _payment_intent} ->
            :ok

          {:already_succeeded, _payment_intent} ->
            {:already_succeeded, payment_intent_id}

          {:in_progress, _payment_intent} ->
            Ysc.Logging.info(
              "Skipped booking modification new payment attempt while payment is in flight",
              booking_id: booking.id,
              payment_intent_id: payment_intent_id
            )

            :in_progress

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp start_modification_delta_payment(socket, booking, params, preview) do
    hold_opts = modification_hold_guest_opts(socket)

    with {:ok, _booking} <-
           Bookings.place_modification_hold(booking, preview.attrs, hold_opts),
         {:ok, payment_intent} <-
           create_delta_payment_intent(
             booking,
             preview.delta,
             socket.assigns.current_user
           ) do
      {:payment,
       socket
       |> assign(:step, :edit)
       |> assign(:pending_modification_params, params)
       |> assign(:payment_intent, payment_intent)
       |> assign(:payment_delta, preview.delta)
       |> assign(:show_payment_form, true)
       |> assign(:availability_snapshot, nil)
       |> assign(:stripe_payment_element_ready, false)
       |> assign(:payment_error, nil)}
    else
      {:error, {:modification_payment_already_succeeded, payment_intent_id}} ->
        {:already_succeeded, payment_intent_id}

      {:error, :modification_payment_in_progress} ->
        {:error, put_modification_abandon_in_progress_toast(socket)}

      {:error, {:stripe_reconcile_failed, reason}} ->
        {:error, put_modification_abandon_failed_toast(socket, reason)}

      {:error, _reason} ->
        Bookings.release_modification_hold(booking.id)

        {:error,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "We couldn't start the payment form for your date change. Please try again, or email info@ysc.org if this keeps happening."
         )}
    end
  end

  defp proceed_after_guest_info(socket) do
    params = socket.assigns.pending_modification_params
    preview = socket.assigns.preview
    proceed_after_modification_details(socket, params, preview)
  end

  defp validate_guest_info(socket, guest_params) do
    merged =
      BookingGuestForm.merge_guest_params(
        socket.assigns.guest_info_form,
        guest_params,
        socket.assigns.selected_family_members_for_guests,
        socket.assigns.other_family_members
      )

    case BookingGuestForm.validate_guest_params(
           socket.assigns.preview_booking,
           merged,
           booker_attending?: socket.assigns.booker_attending?
         ) do
      {:ok, form, errors} ->
        socket
        |> assign(:guest_info_form, form)
        |> assign(:guest_info_errors, errors)

      {:error, form, errors} ->
        socket
        |> assign(:guest_info_form, form)
        |> assign(:guest_info_errors, errors)
    end
  end

  defp sync_guests_after_modification(socket, booking) do
    BookingGuestForm.sync_guests_after_modification_apply(
      booking,
      socket.assigns.booking.modification_hold_attrs,
      socket.assigns.booking,
      guest_params: socket.assigns.pending_guest_params
    )
  end

  defp modification_hold_guest_opts(socket) do
    case socket.assigns.pending_guest_params do
      params when is_map(params) and map_size(params) > 0 ->
        [guest_params: params]

      _ ->
        []
    end
  end

  defp guest_index_from_params(params) do
    params["guest_index"] ||
      params["guest-index"] ||
      params
      |> Map.keys()
      |> Enum.find(fn key -> String.contains?(key, "attendee-select") end)
      |> case do
        nil ->
          nil

        field_name ->
          field_name
          |> String.replace("guest-", "")
          |> String.replace("-attendee-select", "")
      end
  end

  defp guest_info_intro(booking, preview_booking) do
    room_names =
      if booking.rooms != [],
        do: Enum.map_join(booking.rooms, ", ", & &1.name),
        else: "your room"

    adults = preview_booking.guests_count || 1
    children = preview_booking.children_count || 0

    "You added guests to #{room_names}. Please provide names for all #{BookingDisplay.guests_label(adults, children, separator: " and ")}."
  end

  defp guest_info_submit_label(%{delta: delta}) when is_struct(delta, Money) do
    if Money.positive?(delta), do: "Continue to payment", else: "Save changes"
  end

  defp guest_info_submit_label(_), do: "Save changes"

  defp create_delta_payment_intent(booking, delta, user) do
    amount_cents = MoneyHelper.money_to_cents(delta)

    payment_intent_params = %{
      amount: amount_cents,
      currency: "usd",
      metadata: %{
        booking_id: booking.id,
        booking_reference: booking.reference_id,
        property: Atom.to_string(booking.property),
        user_id: user.id,
        modification: "true"
      },
      description: "Booking modification #{booking.reference_id}",
      automatic_payment_methods: %{enabled: true}
    }

    {payment_intent_params, _user} =
      Ysc.Customers.attach_customer_to_payment_intent_params(
        payment_intent_params,
        user
      )

    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)
    attempt_id = System.unique_integer([:positive])

    idempotency_key =
      Ysc.Stripe.Idempotency.key(
        "booking_modification_#{booking.id}_#{amount_cents}_#{attempt_id}"
      )

    case stripe_client.create_payment_intent(payment_intent_params,
           idempotency_key: idempotency_key
         ) do
      {:ok, payment_intent} ->
        case Bookings.attach_modification_payment_intent(
               booking.id,
               payment_intent.id
             ) do
          {:ok, _booking} ->
            {:ok, payment_intent}

          {:error, reason} ->
            Ysc.Logging.error(
              "Created booking modification PaymentIntent but could not persist it on the hold",
              booking_id: booking.id,
              payment_intent_id: payment_intent.id,
              error: inspect(reason)
            )

            CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
              payment_intent.id,
              "booking_modification_attach_failed"
            )

            {:error, reason}
        end

      other ->
        other
    end
  end

  defp format_changeset_errors(changeset) do
    YscWeb.FormHelpers.format_changeset_errors(changeset, style: :flat)
  end

  defp modification_error_message(:weekend_rule_violation),
    do: BookingValidator.saturday_weekend_policy_message()

  defp modification_error_message(:blackout_conflict),
    do: YscWeb.BookingUserMessages.unavailable_blackout_dates()

  defp modification_error_message(:property_unavailable),
    do: "The selected dates or guest count are not available."

  defp modification_error_message(:room_unavailable),
    do: "One or more of your rooms are not available for the selected dates."

  defp modification_error_message(:property_buyout_active),
    do:
      "The whole cabin is already booked for those dates. Please choose different dates."

  defp modification_error_message(:rooms_already_booked),
    do: "Rooms are already booked for the selected dates."

  defp modification_error_message(:payment_required),
    do: "Additional payment is required to confirm these changes."

  defp modification_error_message(:payment_not_succeeded),
    do: "Payment was not completed. Please try again."

  defp modification_error_message(:payment_amount_mismatch),
    do:
      "We couldn't confirm your payment for these date changes. You have not been charged for the change yet. Please try again, or contact info@ysc.org if the problem continues."

  defp modification_error_message(:payment_metadata_mismatch),
    do:
      "We couldn't verify your payment. Your booking has not been changed yet. Please try again."

  defp modification_error_message(:inventory_update_failed),
    do: "Availability changed while updating your booking. Please try again."

  defp modification_error_message(:checkin_in_past),
    do: "Check-in date cannot be in the past."

  defp modification_error_message(:modification_hold_expired),
    do:
      "Time ran out before payment finished. Your original booking is unchanged. Please start your date change again."

  defp modification_error_message(:modification_hold_mismatch),
    do:
      "Your booking details changed while payment was in progress. Please start again."

  defp modification_error_message(reason) when is_atom(reason),
    do:
      "We couldn't update your booking. Please try again. If this keeps happening, contact info@ysc.org."

  defp modification_error_message(_),
    do: "Unable to update booking. Please try again."

  defp property_label(:tahoe), do: "Tahoe"
  defp property_label(:clear_lake), do: "Clear Lake"

  defp property_label(property),
    do: property |> to_string() |> String.capitalize()

  attr :preview, :map, default: nil
  attr :payment_delta, :any, required: true
  attr :payment_intent, :map, required: true
  attr :payment_error, :string, default: nil
  attr :payment_processing, :boolean, default: false
  attr :stripe_payment_element_ready, :boolean, default: false
  attr :stripe_billing_details, :string, default: "{}"
  attr :submitting, :boolean, default: false
  attr :booking, :map, required: true

  defp modification_payment_step(assigns) do
    ~H"""
    <div id="modification-payment-step" class="space-y-6">
      <div class="flex items-center justify-between gap-4">
        <div>
          <h2 class="text-lg text-zinc-900 type-subhead">
            Complete payment
          </h2>
          <p class="mt-1 text-sm text-zinc-600">
            {YscWeb.BookingUserMessages.modification_payment_step_helper()}
          </p>
        </div>
        <.button
          type="button"
          id="back-to-modification-button"
          phx-click="back-to-modification"
          variant="outline"
          color="zinc"
          class="shrink-0"
          disabled={@payment_processing || @submitting}
        >
          {YscWeb.BookingUserMessages.modification_edit_changes_button()}
        </.button>
      </div>

      <%= if @payment_processing do %>
        <.callout
          id="modification-payment-success"
          type="success"
          icon="hero-check-circle"
        >
          <:title>Payment successful</:title>
          We're saving your booking changes. You'll be redirected to your confirmation shortly.
        </.callout>
      <% else %>
        <%= if @preview do %>
          <.modification_price_preview preview={@preview} />
        <% end %>

        <.callout
          :if={@payment_error}
          id="modification-payment-error"
          type="error"
          role="alert"
          size="compact"
        >
          {@payment_error}
        </.callout>

        <div
          id="stripe-payment-container"
          phx-hook="StripeElements"
          data-client-secret={@payment_intent.client_secret}
          data-booking-id={@booking.id}
          data-modification="true"
          data-billing-details={@stripe_billing_details}
        >
          <.payment_element_loading :if={!@stripe_payment_element_ready} />
          <div
            id="payment-element"
            phx-update="ignore"
            class="min-h-48"
          />
          <div id="payment-message" class="hidden mt-4" />
        </div>

        <.button
          id="submit-payment"
          type="button"
          class="w-full py-3"
          disabled={!@stripe_payment_element_ready || @submitting}
        >
          <.icon name="hero-lock-closed" class="w-5 h-5" />
          Pay {MoneyHelper.format_money!(@payment_delta)} and save changes
        </.button>
      <% end %>
    </div>
    """
  end

  attr :preview, :map, required: true

  defp modification_price_preview(assigns) do
    ~H"""
    <div
      id="modification-price-preview"
      class="p-6 rounded-xl bg-zinc-50 border border-zinc-200"
    >
      <h2 class="text-base text-zinc-900 mb-4 type-subhead">
        Price Summary
      </h2>

      <div
        id="modification-price-comparison"
        class="flex items-center justify-between gap-4 pb-4 border-b border-zinc-200"
      >
        <div id="modification-previous-price" class="min-w-0 space-y-1">
          <p class="text-xs text-zinc-500 type-eyebrow">
            Previous
          </p>
          <p class="text-sm text-zinc-600">
            {modification_stay_delta_label(@preview.previous_stay)}
          </p>
          <p class="text-base font-medium text-zinc-700 tabular-nums">
            {MoneyHelper.format_money!(@preview.previous_total)}
          </p>
        </div>

        <div class="shrink-0 text-zinc-300" aria-hidden="true">
          <.icon name="hero-arrow-right" class="w-6 h-6" />
        </div>

        <div id="modification-new-price" class="min-w-0 space-y-1 text-right">
          <p class="text-xs text-zinc-500 type-eyebrow">
            New
          </p>
          <p class="text-sm text-zinc-900 font-medium">
            {modification_stay_delta_label(@preview.new_stay)}
          </p>
          <p class="text-base font-medium text-zinc-900 tabular-nums">
            {MoneyHelper.format_money!(@preview.new_total)}
          </p>
        </div>
      </div>

      <div class="flex justify-between items-center pt-4">
        <span
          id="modification-amount-due-label"
          class="text-base font-semibold text-zinc-900"
        >
          {modification_amount_due_label(@preview)}
        </span>
        <span
          id="modification-amount-due"
          class="text-2xl font-bold text-blue-700 tabular-nums"
        >
          {MoneyHelper.format_money!(@preview.delta)}
        </span>
      </div>

      <%= if modification_is_downgrade?(@preview) do %>
        <p
          id="modification-downgrade-notice"
          class="mt-4 text-sm text-amber-900 bg-amber-50 border border-amber-200 rounded-lg p-3"
        >
          Shortening your stay reduces the booking total, but we do not refund the difference.
        </p>
      <% end %>
    </div>
    """
  end

  defp modification_stay_delta_label(%{booking_mode: :buyout, nights: nights}) do
    "#{BookingModeDisplay.stay_type_label(:buyout)} × #{night_count_label(nights)}"
  end

  defp modification_stay_delta_label(%{
         booking_mode: :room,
         guests_count: guests,
         children_count: children,
         nights: nights
       }) do
    guests
    |> guest_count_label()
    |> maybe_append_children_to_delta_label(children)
    |> then(&"#{&1} × #{night_count_label(nights)}")
  end

  defp modification_stay_delta_label(%{guests_count: guests, nights: nights}) do
    "#{guest_count_label(guests)} × #{night_count_label(nights)}"
  end

  defp maybe_append_children_to_delta_label(label, children)
       when is_integer(children) and children > 0 do
    "#{label}, #{child_count_label(children)}"
  end

  defp maybe_append_children_to_delta_label(label, _), do: label

  defp night_count_label(1), do: "1 night"
  defp night_count_label(nights), do: "#{nights} nights"

  defp guest_count_label(1), do: "1 guest"
  defp guest_count_label(guests), do: "#{guests} guests"

  defp child_count_label(1), do: "1 child"
  defp child_count_label(children), do: "#{children} children"

  defp submit_button_label(%{delta: %Money{} = delta}) do
    if Money.positive?(delta), do: "Continue to payment", else: "Save changes"
  end

  defp submit_button_label(_), do: "Save changes"

  defp modification_amount_due_label(%{delta: %Money{} = delta}) do
    YscWeb.BookingUserMessages.modification_amount_due_label(
      Money.positive?(delta)
    )
  end

  defp modification_amount_due_label(_) do
    YscWeb.BookingUserMessages.modification_amount_due_label(false)
  end

  defp modification_is_downgrade?(%{
         new_total: new_total,
         previous_total: previous_total
       }) do
    case Money.sub(new_total, previous_total) do
      {:ok, delta} -> Money.negative?(delta)
      _ -> false
    end
  end

  defp modification_is_downgrade?(_), do: false

  defp room_total_capacity(%Booking{rooms: rooms}) when is_list(rooms) do
    Enum.reduce(rooms, 0, fn room, acc -> acc + (room.capacity_max || 0) end)
  end

  defp room_total_capacity(_), do: 0

  defp parse_form_count(%Phoenix.HTML.Form{} = form, field) do
    form.params
    |> Map.get(Atom.to_string(field), form[field].value)
    |> parse_form_count_value()
  end

  defp parse_form_count_value(value) when is_integer(value), do: max(0, value)

  defp parse_form_count_value(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} -> max(0, int)
      :error -> 0
    end
  end

  defp parse_form_count_value(_), do: 0

  defp max_adults_for_modification(
         %Booking{booking_mode: :room} = booking,
         form
       ) do
    capacity = room_total_capacity(booking)
    children = parse_form_count(form, :children_count)
    max(1, capacity - children)
  end

  defp max_adults_for_modification(_booking, _form), do: nil

  defp max_children_for_modification(
         %Booking{booking_mode: :room} = booking,
         form
       ) do
    capacity = room_total_capacity(booking)
    guests = parse_form_count(form, :guests_count)
    max(0, capacity - guests)
  end

  defp max_children_for_modification(_booking, _form), do: nil

  defp guest_count_field_label(%Booking{booking_mode: :room}),
    do: "Number of adults"

  defp guest_count_field_label(_booking), do: "Number of guests"

  defp checkout_tooltips_for_params(socket, params) do
    checkin =
      params
      |> Map.get("checkin_date", "")
      |> parse_date_param()

    if checkin do
      ModificationDateAvailability.checkout_date_tooltips(
        socket.assigns.booking,
        checkin,
        socket.assigns.calendar_max_date,
        socket.assigns.today,
        socket.assigns.seasons,
        socket.assigns.availability_snapshot
      )
    else
      %{}
    end
  end
end
