defmodule YscWeb.SaunaTileLive do
  @moduledoc """
  Design page for an engraved thank-you tile (displayed in the Tahoe cabin sauna), opened from the donor's emailed link
  (`/sauna-tiles/:token`).

  The token is the only credential, so donors need no account. It identifies
  exactly one order; there is no way to name another order from this page. An
  unknown token shows a generic "link not valid" page and reveals nothing.

  The donor edits three lines of text (and picks clip art when the donation
  qualifies) with a live preview, and submits. A submitted design stays
  editable until an admin finalizes the order, after which the page is
  read-only.
  """
  use YscWeb, :live_view

  import YscWeb.SaunaTileComponents

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    case SaunaTiles.get_order_by_token(token) do
      nil ->
        {:ok, assign(socket, order: nil, page_title: "Sauna tile")}

      %TileOrder{} = order ->
        {:ok,
         socket
         |> assign(:page_title, "Design your thank-you tile")
         |> assign(:show_grid, true)
         |> assign_order(order)}
    end
  end

  @impl true
  def handle_event("validate", %{"tile" => params}, socket) do
    changeset =
      socket.assigns.order
      |> SaunaTiles.change_design(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"tile" => params}, socket) do
    case SaunaTiles.submit_design(socket.assigns.order, params) do
      {:ok, order} ->
        {:noreply,
         socket
         |> assign_order(%{order | payment: socket.assigns.order.payment})
         |> assign(:just_submitted?, true)}

      {:error, :finalized} ->
        order = SaunaTiles.get_order_by_token(socket.assigns.order.token)

        {:noreply,
         socket
         |> assign_order(order)
         |> put_flash(
           :error,
           "This tile has already been sent for engraving and can't be changed."
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
    end
  end

  def handle_event("toggle-grid", _params, socket) do
    {:noreply, assign(socket, :show_grid, !socket.assigns.show_grid)}
  end

  defp assign_order(socket, %TileOrder{} = order) do
    socket
    |> assign(:order, order)
    |> assign(:just_submitted?, false)
    |> assign(:editable?, SaunaTiles.editable?(order))
    |> assign_form(SaunaTiles.change_design(order))
  end

  defp assign_form(socket, changeset) do
    assign(socket,
      form: to_form(changeset, as: :tile),
      lines: Enum.map(TileOrder.line_fields(), &line_value(changeset, &1)),
      clip_art: Ecto.Changeset.get_field(changeset, :clip_art)
    )
  end

  # The preview shows what the donor has typed, even over the limit, so it can
  # be read next to the error. `Ecto.Changeset.get_field/2` returns the
  # normalized (trailing-space-trimmed) value; the raw params keep live typing.
  defp line_value(changeset, field) do
    changeset.params
    |> Kernel.||(%{})
    |> Map.get(to_string(field))
    |> Kernel.||(Ecto.Changeset.get_field(changeset, field))
    |> to_string()
  end

  defp max_length(clip_art), do: TileOrder.max_line_length(clip_art)

  defp count_over?(line, clip_art),
    do: String.length(line) > max_length(clip_art)

  defp tier_label(:clip_art), do: "Tile with text and clip art"
  defp tier_label(:text_only), do: "Text-only tile"

  @impl true
  def render(%{order: nil} = assigns) do
    ~H"""
    <.page_container id="sauna-tile-page">
      <.page_masthead
        id="sauna-tile-masthead"
        size={:compact}
        eyebrow="Tahoe Kitchen Fund thank-you"
        title="This link isn't valid"
      />
      <p id="sauna-tile-invalid" class="text-zinc-600 max-w-prose">
        We couldn't find a tile for this link. Please check that you copied the whole address from your donation thank-you email, or write to us at
        <a
          href={"mailto:#{Ysc.EmailConfig.contact_email()}"}
          class="text-blue-700 hover:underline"
        >
          {Ysc.EmailConfig.contact_email()}
        </a>
        and we'll help.
      </p>
    </.page_container>
    """
  end

  def render(assigns) do
    ~H"""
    <.page_container id="sauna-tile-page">
      <.page_masthead
        id="sauna-tile-masthead"
        size={:compact}
        eyebrow="Tahoe Kitchen Fund thank-you"
        title="Design your tile"
      />

      <div class="max-w-4xl space-y-8">
        <p class="text-zinc-600">
          <%= if @order.payment do %>
            Thank you for your
            <strong>{Money.to_string!(@order.payment.amount)}</strong>
            donation to the Tahoe Kitchen Fund. As a thank-you, you've earned
          <% else %>
            Thank you for supporting the new Tahoe cabin kitchen. As a thank-you, you've earned
          <% end %>
          an engraved 4"x8" tile displayed on the Tahoe cabin sauna wall: up to three lines of text,
          one character per box. Spaces and punctuation each count as a character.
          <span :if={@order.tile_tier == :clip_art}>
            You can also add a country clip art.
          </span>
        </p>

        <.form_notice
          :if={@just_submitted?}
          kind={:success}
          id="sauna-tile-submitted"
          size={:comfortable}
        >
          <span class="font-semibold">Thank you! Your tile design is submitted.</span>
          You can change it here until we send the tiles for engraving.
        </.form_notice>

        <.form_notice
          :if={@order.status == :submitted and not @just_submitted?}
          kind={:info}
          id="sauna-tile-already-submitted"
          size={:comfortable}
        >
          Your design is submitted. You can still change it until we send the tiles for engraving.
        </.form_notice>

        <.form_notice
          :if={@order.status == :finalized}
          kind={:info}
          id="sauna-tile-finalized"
          size={:comfortable}
        >
          Your tile has been sent for engraving, so it can no longer be changed.
          Questions? Write to {Ysc.EmailConfig.contact_email()}.
        </.form_notice>

        <section aria-labelledby="sauna-tile-preview-heading" class="space-y-3">
          <div class="flex items-end justify-between gap-4">
            <h2 id="sauna-tile-preview-heading" class="type-subhead text-lg">
              {if @editable?, do: "Your tile", else: "Preview"}
            </h2>
            <button
              :if={@editable?}
              id="sauna-tile-toggle-grid"
              type="button"
              phx-click="toggle-grid"
              class="text-sm text-blue-700 hover:underline"
            >
              {if @show_grid,
                do: "Hide character boxes",
                else: "Show character boxes"}
            </button>
          </div>
          <p :if={@editable?} class="text-sm text-zinc-500">
            Click a box and type, one character per box. Leave boxes empty to
            position your text anywhere on the line.
          </p>

          <.form
            :if={@editable?}
            for={@form}
            id="sauna-tile-form"
            phx-change="validate"
            phx-submit="save"
            class="space-y-6"
          >
            <div class="overflow-x-auto">
              <.tile_preview
                lines={@lines}
                clip_art={@clip_art}
                show_grid={@show_grid}
                editable
                form={@form}
                class="min-w-[44rem]"
              />
            </div>

            <div id="sauna-tile-lines" class="space-y-1">
              <div
                :for={{field, index} <- Enum.with_index(TileOrder.line_fields(), 1)}
                class="flex flex-wrap items-center gap-x-3 text-sm"
              >
                <span class="font-semibold text-zinc-700">Line {index}</span>
                <span
                  id={"sauna-tile-count-#{index}"}
                  class={
                    if(count_over?(Enum.at(@lines, index - 1), @clip_art),
                      do: "text-red-600 font-semibold",
                      else: "text-zinc-500"
                    )
                  }
                >
                  {String.length(Enum.at(@lines, index - 1))} / {max_length(
                    @clip_art
                  )} characters
                </span>
                <button
                  id={"sauna-tile-clear-#{index}"}
                  type="button"
                  data-clear-line={index - 1}
                  class="text-blue-700 hover:underline"
                >
                  Clear
                </button>
                <.error :for={msg <- field_errors(@form, field)}>{msg}</.error>
              </div>
            </div>

            <fieldset
              :if={@order.tile_tier == :clip_art}
              id="sauna-tile-clip-art"
              class="space-y-3"
            >
              <legend class="type-subhead text-lg">Clip art</legend>
              <p class="text-sm text-zinc-500">
                Clip art takes the first four boxes of every line, leaving {TileOrder.columns() -
                  TileOrder.art_columns()} for text.
              </p>
              <div class="grid grid-cols-2 sm:grid-cols-4 gap-3">
                <label for="sauna-tile-art-none" class="cursor-pointer">
                  <input
                    type="radio"
                    id="sauna-tile-art-none"
                    name="tile[clip_art]"
                    value=""
                    checked={@clip_art == nil}
                    class="sr-only peer"
                  />
                  <span class="flex h-full min-h-24 items-center justify-center rounded-sm border border-zinc-200 p-2 text-center text-sm text-zinc-600 peer-checked:border-blue-600 peer-checked:text-blue-700 peer-focus-visible:ring-2 peer-focus-visible:ring-blue-600 hover:bg-zinc-50">
                    No clip art
                  </span>
                </label>
                <label
                  :for={art <- TileOrder.clip_arts()}
                  for={"sauna-tile-art-#{art}"}
                  class="cursor-pointer"
                >
                  <input
                    type="radio"
                    id={"sauna-tile-art-#{art}"}
                    name="tile[clip_art]"
                    value={art}
                    checked={@clip_art == art}
                    class="sr-only peer"
                  />
                  <span class="flex h-full flex-col items-center gap-1 rounded-sm border border-zinc-200 p-2 text-center text-sm text-zinc-600 peer-checked:border-blue-600 peer-checked:text-blue-700 peer-focus-visible:ring-2 peer-focus-visible:ring-blue-600 hover:bg-zinc-50">
                    <img
                      src={"/images/sauna_tiles/#{art}.svg"}
                      alt=""
                      class="h-16 w-full object-contain"
                    />
                    {TileOrder.clip_art_label(art)}
                  </span>
                </label>
              </div>
              <.error :for={msg <- field_errors(@form, :clip_art)}>{msg}</.error>
            </fieldset>

            <div class="flex justify-end">
              <.button
                id="sauna-tile-submit"
                type="submit"
                phx-disable-with="Submitting..."
              >
                {if @order.status == :pending_design,
                  do: "Submit my tile design",
                  else: "Update my tile design"}
              </.button>
            </div>
          </.form>

          <.tile_preview
            :if={!@editable?}
            lines={@lines}
            clip_art={@clip_art}
            show_grid={false}
          />
          <p id="sauna-tile-tier" class="text-sm text-zinc-500">
            {tier_label(@order.tile_tier)}
          </p>
        </section>
      </div>
    </.page_container>
    """
  end

  defp field_errors(form, name) do
    field = form[name]

    if Phoenix.Component.used_input?(field) do
      Enum.map(field.errors, fn {msg, _opts} -> msg end)
    else
      []
    end
  end
end
