defmodule YscWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At the first glance, this module may seem daunting, but its goal is
  to provide some core building blocks in your application, such as modals,
  tables, and forms. The components are mostly markup and well documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The default components use Tailwind CSS, a utility-first CSS framework.
  See the [Tailwind CSS documentation](https://tailwindcss.com) to learn
  how to customize them or feel free to swap in another framework altogether.

  Icons are provided by [heroicons](https://heroicons.com). See `icon/1` for usage.
  """
  use Phoenix.Component
  use Gettext, backend: YscWeb.Gettext
  use YscWeb, :verified_routes

  import Phoenix.Controller, only: [get_csrf_token: 0]

  alias Phoenix.LiveView.JS
  alias Ysc.Accounts.UserDisplay
  alias YscWeb.Admin.DateTimeDisplay
  alias YscWeb.{DateDisplay, FormHelpers, UploadErrors}

  @doc """
  Renders a modal.

  ## Examples

      <.modal id="confirm-modal">
        This is a modal.
      </.modal>

  JS commands may be passed to the `:on_cancel` to configure
  the closing/cancel event, for example:

      <.modal id="confirm" on_cancel={JS.navigate(~p"/posts")}>
        This is another modal.
      </.modal>

  By default a cancel (X, Escape, backdrop click) also hides the modal on the
  client straight after `:on_cancel` runs. Set `server_close` when the server
  must decide: cancel then only runs `:on_cancel`, and the modal stays until the
  server removes it, so it can decline (e.g. to ask before discarding edits).

  """
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :fullscreen, :boolean, default: false
  attr :fill_viewport, :boolean, default: false
  attr :max_width, :string, default: "max-w-3xl"
  attr :on_cancel, JS, default: %JS{}
  attr :server_close, :boolean, default: false
  attr :z_index, :string, default: "z-200"
  attr :panel_class, :any, default: nil

  attr :backdrop_class, :string,
    default: "bg-zinc-50/90",
    doc:
      "Tailwind classes for the backdrop colour. Use an opaque colour (e.g. `bg-zinc-100`) or add `backdrop-blur-md` so page content behind the modal is not legible."

  slot :inner_block, required: true

  def modal(assigns) do
    assigns = assign_new(assigns, :z_index, fn -> "z-200" end)

    ~H"""
    <div
      id={@id}
      phx-hook="ModalSheet"
      phx-mounted={@show && show_modal(@id)}
      phx-remove={hide_modal(@id)}
      data-cancel={
        if @server_close, do: @on_cancel, else: JS.exec(@on_cancel, "phx-remove")
      }
      class={"relative #{@z_index} hidden"}
    >
      <%!-- No aria-hidden on backdrop: dialog has aria-modal="true"; avoids blocking focus/hidden violation --%>
      <div
        id={"#{@id}-bg"}
        class={["fixed inset-0 transition-opacity", @backdrop_class]}
      />
      <div
        class={[
          "fixed inset-0",
          if(@fill_viewport,
            do: "h-dvh overflow-hidden",
            else: "overflow-y-auto"
          )
        ]}
        aria-labelledby={"#{@id}-title"}
        aria-describedby={"#{@id}-description"}
        role="dialog"
        aria-modal="true"
        tabindex="0"
      >
        <div class={[
          "flex min-h-full",
          if(@fill_viewport,
            do: "h-full items-stretch",
            else: "items-center justify-center"
          )
        ]}>
          <div class={[
            "w-full",
            @fill_viewport && "h-full",
            @fill_viewport != true && "sm:p-4 sm:py-6 lg:py-8",
            if(@fullscreen != true, do: @max_width, else: "")
          ]}>
            <.focus_wrap
              id={"#{@id}-container"}
              phx-window-keydown={JS.exec("data-cancel", to: "##{@id}")}
              phx-key="escape"
              phx-click-away={JS.exec("data-cancel", to: "##{@id}")}
              class={[
                "modal-panel relative hidden transition bg-white shadow-lg shadow-zinc-700/10 ring-zinc-700/10 ring-1",
                if(@fill_viewport,
                  do:
                    "h-full min-h-0 max-h-full overflow-hidden p-0 sm:rounded-none",
                  else: "p-6 sm:p-8 min-h-screen sm:min-h-fit sm:rounded-sm"
                ),
                @panel_class
              ]}
            >
              <div class="absolute top-1 right-2 sm:top-0.5 sm:right-1 z-20">
                <button
                  phx-click={JS.exec("data-cancel", to: "##{@id}")}
                  type="button"
                  class="group inline-flex flex-none items-center justify-center w-10 h-10 rounded-full bg-white/90 shadow-md hover:shadow-lg hover:bg-white active:scale-95 focus:outline-hidden focus-visible:ring-2 focus-visible:ring-zinc-400 focus-visible:ring-offset-2 transition duration-200 ease-out hover:scale-110"
                  aria-label={gettext("close")}
                >
                  <.icon
                    name="hero-x-mark-solid"
                    class="w-5 h-5 text-zinc-700 group-hover:text-zinc-900 group-hover:rotate-90 transition duration-200 ease-out"
                  />
                </button>
              </div>
              <div
                id={"#{@id}-content"}
                class={[
                  "h-full min-h-0",
                  @fill_viewport && "flex flex-col"
                ]}
              >
                {render_slot(@inner_block)}
              </div>
            </.focus_wrap>
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Renders a consistent heading inside `<.modal>` panels.

  Matches the default admin modal title style (`admin_page_title` level 2 with `mb-6`).
  Set `id` to `"<modal-id>-title"` when the parent modal has `id="<modal-id>"` so
  `aria-labelledby` on the dialog can reference the heading.

  ## Examples

      <.modal id="verify-phone-modal" show>
        <.modal_title id="verify-phone-modal-title">Verify Your Phone Number</.modal_title>
        ...
      </.modal>

      <.modal_title class="mb-4">Custom spacing</.modal_title>
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged with the default title styles"

  slot :inner_block, required: true

  def modal_title(assigns) do
    ~H"""
    <h2
      id={@id}
      class={["text-2xl text-zinc-800 mb-6 type-title", @class]}
    >
      {render_slot(@inner_block)}
    </h2>
    """
  end

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} phx-mounted={show("#flash")}>Welcome Back!</.flash>
      <.flash kind={:error} id="sys-msg" dismissable={false}>System status…</.flash>
  """
  attr :id, :string, default: "flash", doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil

  attr :kind, :atom,
    values: [:info, :error],
    doc: "used for styling and flash lookup"

  attr :rest, :global,
    doc: "the arbitrary HTML attributes to add to the flash container"

  attr :class, :string, default: nil

  attr :dismissable, :boolean,
    default: true,
    doc:
      "when false, omits the close control and click-to-dismiss (for system-driven flashes)"

  slot :inner_block,
    doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={
        if @dismissable,
          do: JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")
      }
      role="alert"
      class={[
        "fixed top-2 right-2 w-80 sm:w-96 z-110 rounded-xl p-3 ring-1",
        @class,
        @kind == :info &&
          "bg-emerald-50 text-emerald-800 ring-emerald-500 fill-cyan-900",
        @kind == :error &&
          "bg-rose-50 text-rose-900 shadow-md ring-rose-500 fill-rose-900"
      ]}
      {@rest}
    >
      <p
        :if={@title}
        class="flex items-center gap-1.5 text-sm font-semibold leading-6"
      >
        <.icon
          :if={@kind == :info}
          name="hero-information-circle-mini"
          class="w-4 h-4"
        />
        <.icon
          :if={@kind == :error}
          name="hero-exclamation-circle-mini"
          class="w-4 h-4"
        />
        {@title}
      </p>
      <p class="mt-2 text-sm leading-5">{msg}</p>
      <button
        :if={@dismissable}
        type="button"
        class="absolute p-2 group top-1 right-1"
        aria-label={gettext("close")}
      >
        <.icon
          name="hero-x-mark-solid"
          class="w-5 h-5 opacity-40 group-hover:opacity-70"
        />
      </button>
    </div>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  def flash_group(assigns) do
    # client-error: shown only after LiveSocket.disconnectedTimeout (see app.js) so short
    # blips do not flash the message. Hidden immediately on reconnect via phx-connected.
    ~H"""
    <.flash id="flash-info" kind={:info} title="Success!" flash={@flash} />
    <.flash id="flash-error" kind={:error} title="Error!" flash={@flash} />
    <.flash
      id="client-error"
      kind={:error}
      title="We can't find the internet"
      dismissable={false}
      phx-disconnected={show(".phx-client-error #client-error")}
      phx-connected={hide("#client-error")}
      hidden
    >
      Attempting to reconnect
      <.icon name="hero-arrow-path" class="w-3 h-3 ml-1 animate-spin" />
    </.flash>

    <.flash
      id="server-error"
      kind={:error}
      title="Something went wrong!"
      dismissable={false}
      phx-disconnected={show(".phx-server-error #server-error")}
      phx-connected={hide("#server-error")}
      hidden
    >
      Hang in there while we get back on track
      <.icon name="hero-arrow-path" class="w-3 h-3 ml-1 animate-spin" />
    </.flash>
    """
  end

  @doc """
  Renders a simple form.

  ## Examples

      <.simple_form for={@form} phx-change="validate" phx-submit="save">
        <.input field={@form[:email]} label="Email"/>
        <.input field={@form[:username]} label="Username" />
        <:actions>
          <.button>Save</.button>
        </:actions>
      </.simple_form>
  """
  attr :for, :any, required: true, doc: "the datastructure for the form"

  attr :as, :any,
    default: nil,
    doc: "the server side parameter to collect all input under"

  attr :id, :string, default: nil

  attr :rest, :global,
    include:
      ~w(autocomplete name rel action enctype method novalidate target multipart onsubmit phx-change phx-submit phx-target phx-auto-recover phx-hook phx-update class),
    doc: "the arbitrary HTML attributes to apply to the form tag"

  slot :inner_block, required: true
  slot :actions, doc: "the slot for form actions, such as a submit button"

  def simple_form(assigns) do
    assigns = ensure_simple_form_id(assigns)

    ~H"""
    <.form :let={f} for={@for} as={@as} id={@id} {@rest}>
      <div class="space-y-8">
        {render_slot(@inner_block, f)}
        <div
          :for={action <- @actions}
          class="flex items-center justify-between gap-6 mt-2"
        >
          {render_slot(action, f)}
        </div>
      </div>
    </.form>
    """
  end

  defp ensure_simple_form_id(assigns) do
    if is_nil(assigns.id) && simple_form_has_phx_change?(assigns) do
      assign(assigns, :id, infer_simple_form_id(assigns))
    else
      assigns
    end
  end

  defp simple_form_has_phx_change?(assigns) do
    rest_has_phx_change?(assigns.rest)
  end

  defp rest_has_phx_change?(rest) when is_map(rest) do
    Map.has_key?(rest, "phx-change") || Map.has_key?(rest, :"phx-change")
  end

  defp rest_has_phx_change?(_), do: false

  defp infer_simple_form_id(%{for: %Phoenix.HTML.Form{id: id}})
       when is_binary(id) and id != "",
       do: id

  defp infer_simple_form_id(%{for: %Phoenix.HTML.Form{name: name}})
       when is_binary(name) and name != "",
       do: "#{name}-form"

  defp infer_simple_form_id(%{as: as}) when not is_nil(as), do: "#{as}-form"
  defp infer_simple_form_id(_), do: "form-#{System.unique_integer([:positive])}"

  @doc """
  Renders a `<button>` or a LiveView `<.link>` styled as a button.

  When `navigate`, `patch`, or `href` is set, renders `<.link>`; otherwise renders `<button>`.

  For LiveView interactions, pass `phx-disable-with` (or `loading_text`) with a short label
  (for example, `"Saving..."`). When structured loading applies, that attribute is **not**
  forwarded to the DOM; instead the component renders a spinner plus that label whenever
  LiveView applies `phx-*-loading` classes, avoiding `phx-disable-with`'s `textContent` swap
  (which would break the loading markup). When structured loading does not apply, the
  attribute is left unchanged for LiveView's default behavior.

  If you omit both `loading_text` and `phx-disable-with` on a **LiveView** control (`navigate`,
  `patch`, `href`, `type="submit"`, or `phx-click` / `phx-submit` / `phx-change` / `phx-hook`),
  the label defaults to `"Loading..."` so the spinner state is used after a press.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" class="ml-2">Send!</.button>
      <.button type="submit" phx-disable-with="Saving...">Save</.button>
      <.button variant="outline" color="zinc">Outlined Button</.button>
      <.button patch={~p"/posts"} loading_text="Loading...">Back</.button>
  """
  attr :type, :string, default: nil
  attr :class, :string, default: nil
  attr :color, :string, default: "blue"
  attr :variant, :string, default: "solid"
  attr :navigate, :string, default: nil
  attr :patch, :string, default: nil
  attr :href, :string, default: nil
  attr :loading_text, :string, default: nil

  attr :rest, :global,
    include: ~w(disabled form name value method rel replace target)

  slot :inner_block, required: true

  def button(assigns) do
    variant = assigns[:variant] || "solid"
    color = assigns[:color] || "blue"
    rest_raw = normalize_rest(assigns[:rest])
    disable_with = read_phx_disable_with(rest_raw)

    is_link =
      [assigns[:navigate], assigns[:patch], assigns[:href]]
      |> Enum.any?(&(&1 not in [nil, ""]))

    loading_text =
      case assigns[:loading_text] do
        nil -> loading_text_to_string(disable_with)
        "" -> loading_text_to_string(disable_with)
        other -> loading_text_to_string(other)
      end

    loading_text =
      if loading_text in [nil, ""] and
           (is_link or phx_live_button?(rest_raw) or assigns[:type] == "submit") do
        "Loading..."
      else
        loading_text
      end

    use_loading_ui? =
      use_button_loading_ui?(
        loading_text,
        is_link,
        rest_raw,
        assigns[:type]
      )

    rest =
      if use_loading_ui? do
        delete_phx_disable_with(rest_raw)
      else
        rest_raw
      end

    base_classes =
      [
        "group relative inline-flex items-center justify-center gap-2 whitespace-nowrap",
        "rounded-sm py-2 px-3 min-h-[44px] transition duration-150 ease-in-out",
        "text-sm font-semibold leading-6",
        "disabled:cursor-not-allowed disabled:opacity-80",
        "phx-click-loading:pointer-events-none phx-submit-loading:pointer-events-none phx-change-loading:pointer-events-none",
        "focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-blue-600 focus-visible:ring-offset-2"
      ]

    variant_classes =
      case variant do
        "outline" ->
          Map.get(button_outline_color_classes(), color) ||
            Map.get(button_outline_color_classes(), "blue")

        _ ->
          Map.get(button_solid_color_classes(), color) ||
            Map.get(button_solid_color_classes(), "blue")
      end

    assigns =
      assigns
      |> assign(:rest, rest)
      |> assign(:loading_text, loading_text)
      |> assign(:is_link, is_link)
      |> assign(:use_loading_ui?, use_loading_ui?)
      |> assign(:base_classes, base_classes)
      |> assign(:variant_classes, variant_classes)

    ~H"""
    <.link
      :if={@is_link}
      navigate={@navigate}
      patch={@patch}
      href={@href}
      class={[
        @base_classes,
        @variant_classes,
        @class
      ]}
      {@rest}
    >
      <%= if @use_loading_ui? do %>
        <span class="inline-flex items-center justify-center gap-2 group-[.phx-click-loading]:hidden group-[.phx-submit-loading]:hidden group-[.phx-change-loading]:hidden">
          {render_slot(@inner_block)}
        </span>
        <span
          class="hidden items-center justify-center gap-2 group-[.phx-click-loading]:inline-flex group-[.phx-submit-loading]:inline-flex group-[.phx-change-loading]:inline-flex"
          role="status"
        >
          <.icon
            name="hero-arrow-path"
            class="h-4 w-4 shrink-0 animate-spin text-current"
          />
          <span class="text-current">{@loading_text}</span>
        </span>
      <% else %>
        {render_slot(@inner_block)}
      <% end %>
    </.link>
    <button
      :if={!@is_link}
      type={@type}
      class={[@base_classes, @variant_classes, @class]}
      {@rest}
    >
      <%= if @use_loading_ui? do %>
        <span class="inline-flex items-center justify-center gap-2 group-[.phx-click-loading]:hidden group-[.phx-submit-loading]:hidden group-[.phx-change-loading]:hidden">
          {render_slot(@inner_block)}
        </span>
        <span
          class="hidden items-center justify-center gap-2 group-[.phx-click-loading]:inline-flex group-[.phx-submit-loading]:inline-flex group-[.phx-change-loading]:inline-flex"
          role="status"
        >
          <.icon
            name="hero-arrow-path"
            class="h-4 w-4 shrink-0 animate-spin text-current"
          />
          <span class="text-current">{@loading_text}</span>
        </span>
      <% else %>
        {render_slot(@inner_block)}
      <% end %>
    </button>
    """
  end

  defp normalize_rest(nil), do: %{}
  defp normalize_rest(rest) when is_map(rest), do: rest
  defp normalize_rest(rest) when is_list(rest), do: Map.new(rest)

  defp loading_text_to_string(nil), do: nil
  defp loading_text_to_string(text), do: to_string(text)

  defp read_phx_disable_with(rest) do
    rest = normalize_rest(rest)
    key_a = :"phx-disable-with"
    key_b = "phx-disable-with"

    cond do
      Map.has_key?(rest, key_a) -> Map.get(rest, key_a)
      Map.has_key?(rest, key_b) -> Map.get(rest, key_b)
      true -> nil
    end
  end

  defp delete_phx_disable_with(rest) do
    rest = normalize_rest(rest)
    key_a = :"phx-disable-with"
    key_b = "phx-disable-with"

    rest
    |> Map.delete(key_a)
    |> Map.delete(key_b)
  end

  defp use_button_loading_ui?(loading_text, is_link, rest, type) do
    loading_text not in [nil, ""] and
      (is_link or type != "button" or phx_live_button?(rest))
  end

  defp phx_live_button?(rest) do
    rest = normalize_rest(rest)

    Enum.any?(
      [
        "phx-click",
        :"phx-click",
        "phx-submit",
        :"phx-submit",
        "phx-change",
        :"phx-change",
        "phx-hook",
        :"phx-hook"
      ],
      &Map.has_key?(rest, &1)
    )
  end

  # Static class maps so Tailwind JIT sees full class names (dynamic bg-#{color}-700 is not purged).
  defp button_solid_color_classes do
    %{
      "blue" =>
        "bg-blue-700 hover:bg-blue-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none",
      "red" =>
        "bg-red-700 hover:bg-red-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none",
      "green" =>
        "bg-green-700 hover:bg-green-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none",
      "amber" =>
        "bg-amber-700 hover:bg-amber-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none",
      "zinc" =>
        "bg-zinc-700 hover:bg-zinc-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none",
      "teal" =>
        "bg-teal-700 hover:bg-teal-800 text-zinc-100 active:text-zinc-100/80 active:scale-[0.98] active:transition-none"
    }
  end

  defp button_outline_color_classes do
    %{
      "blue" =>
        "border border-blue-200 hover:bg-blue-50 text-blue-700 active:bg-blue-100 active:scale-[0.98] active:transition-none bg-transparent",
      "red" =>
        "border border-red-200 hover:bg-red-50 text-red-700 active:bg-red-100 active:scale-[0.98] active:transition-none bg-transparent",
      "green" =>
        "border border-green-200 hover:bg-green-50 text-green-700 active:bg-green-100 active:scale-[0.98] active:transition-none bg-transparent",
      "amber" =>
        "border border-amber-200 hover:bg-amber-100 text-amber-700 active:bg-amber-200 active:scale-[0.98] active:transition-none bg-transparent",
      "zinc" =>
        "border border-zinc-200 hover:bg-zinc-50 text-zinc-700 active:bg-zinc-100 active:scale-[0.98] active:transition-none bg-transparent",
      "teal" =>
        "border border-teal-200 hover:bg-teal-50 text-teal-700 active:bg-teal-100 active:scale-[0.98] active:transition-none bg-transparent",
      "purple" =>
        "border border-purple-200 hover:bg-purple-50 text-purple-700 active:bg-purple-100 active:scale-[0.98] active:transition-none bg-transparent"
    }
  end

  @doc """
  Renders a toggle (switch) control with an optional label.

  Uses a full-size overlay checkbox with Tailwind's `peer` and `peer-checked:` so the track
  and knob (via `after:` pseudo-element) animate when toggled. The input receives the click
  so it toggles immediately; pass phx-click/phx-target on the input to sync with the server.

  ## Examples

      <.toggle
        id="tickets-tbd"
        checked={@event.tickets_tbd}
        label="Tickets Coming Soon"
        phx-click="toggle-tickets-tbd"
        phx-target={@myself}
      />

  """
  attr :id, :string, default: nil
  attr :checked, :boolean, required: true, doc: "Whether the toggle is on"

  attr :label, :string,
    default: nil,
    doc: "Optional label text shown next to the toggle"

  attr :class, :string,
    default: nil,
    doc: "Additional classes for the wrapper label"

  attr :rest, :global, include: ~w(phx-click phx-target disabled tabindex)

  def toggle(assigns) do
    ~H"""
    <label
      id={@id}
      class={[
        "relative inline-flex items-center cursor-pointer select-none p-2 gap-3",
        @class
      ]}
      {@rest}
    >
      <span
        :if={@label}
        class={[
          "text-sm font-semibold",
          if(@checked, do: "text-green-700", else: "text-zinc-500")
        ]}
        style="transition: color 0.3s ease-in-out;"
      >
        {@label}
      </span>
      <span
        class={[
          "inline-flex items-center shrink-0 w-14 h-8 p-1 rounded-full",
          if(@checked, do: "bg-green-500", else: "bg-zinc-300")
        ]}
        style="transition: background-color 0.3s ease-in-out;"
      >
        <span
          class="block w-6 h-6 bg-white rounded-full shadow-md"
          style={"transform: translateX(#{if @checked, do: "1.5rem", else: "0"}); transition: transform 0.3s ease-in-out;"}
        ></span>
      </span>
    </label>
    """
  end

  @doc """
  Renders a form-bound on/off switch for a boolean field.

  Unlike `toggle/1`, which is driven by server state, this is a real checkbox
  (with the hidden `"false"` companion `<.input type="checkbox">` uses), so it
  submits with the form. The optional `description` is wired to the checkbox
  through `aria-describedby`.

  ## Examples

      <.switch
        field={@form[:member_only]}
        label="Member-only tier"
        description="Only members can buy this tier."
      />
  """
  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :description, :string, default: nil

  attr :class, :string,
    default: nil,
    doc: "Additional classes for the wrapper label"

  attr :rest, :global, include: ~w(phx-change phx-target disabled)

  def switch(assigns) do
    field = assigns.field

    assigns =
      assigns
      |> assign(:id, field.id)
      |> assign(:name, field.name)
      |> assign(
        :checked,
        Phoenix.HTML.Form.normalize_value("checkbox", field.value)
      )
      |> assign(:errors, Enum.map(field.errors, &translate_error/1))

    ~H"""
    <div>
      <label class={[
        "flex cursor-pointer items-start justify-between gap-4 py-1",
        @class
      ]}>
        <span class="flex min-w-0 flex-col gap-0.5">
          <span class="text-sm font-medium leading-6 text-zinc-900">
            {@label}
          </span>
          <span
            :if={@description}
            id={"#{@id}-description"}
            class="text-xs text-zinc-500"
          >
            {@description}
          </span>
        </span>
        <input type="hidden" name={@name} value="false" />
        <input
          type="checkbox"
          role="switch"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          aria-describedby={@description && "#{@id}-description"}
          class="peer sr-only"
          {@rest}
        />
        <span
          aria-hidden="true"
          class={[
            "relative mt-0.5 h-6 w-11 shrink-0 rounded-full bg-zinc-300 transition-colors",
            "peer-checked:bg-blue-600",
            "peer-focus-visible:ring-2 peer-focus-visible:ring-zinc-600 peer-focus-visible:ring-offset-2",
            "after:absolute after:left-0.5 after:top-0.5 after:h-5 after:w-5 after:rounded-full after:bg-white after:shadow-sm after:transition-transform after:content-['']",
            "peer-checked:after:translate-x-5"
          ]}
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any
  attr :subtitle, :string, default: ""
  attr :icon, :string
  attr :footer, :string, default: nil

  attr :growing_field_size, :string, default: "small"

  attr :type, :string,
    default: "text",
    values:
      ~w(checkbox color date datetime-local email file hidden month number password
               range radio search select tel text textarea time url week checkgroup
               country-select large-radio phone-input date-text text-growing password-toggle otp)

  attr :field, Phoenix.HTML.FormField,
    doc:
      "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []

  attr :toggle_button, :boolean,
    default: true,
    doc:
      "password-toggle only: false to render `password_toggle_button/1` yourself (e.g. to control tab order)"

  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"

  attr :options, :list,
    doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"

  attr :multiple, :boolean,
    default: false,
    doc: "the multiple flag for select inputs"

  attr :rest, :global,
    include:
      ~w(accept autocomplete autofocus capture cols disabled form list max maxlength min
                minlength multiple pattern placeholder readonly required rows size step)

  slot :inner_block

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn ->
      if assigns.multiple, do: field.name <> "[]", else: field.name
    end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "checkbox", value: value} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", value)
      end)

    ~H"""
    <div>
      <label class="flex items-center gap-3 text-sm leading-6 text-zinc-600 cursor-pointer py-1">
        <input type="hidden" name={@name} value="false" />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          class="rounded-sm border-zinc-300 text-zinc-900 focus:ring-2 focus:ring-blue-500 focus:ring-offset-0 w-5 h-5 shrink-0"
          {@rest}
        />
        <span class="flex-1">{@label}</span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "radio"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <input
        type="radio"
        id={@id}
        name={@name}
        value={@value}
        checked={@checked}
        class="rounded-sm border-zinc-300 text-zinc-900 focus:ring-2 focus:ring-blue-500 focus:ring-offset-0"
        {@rest}
      />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "large-radio"} = assigns) do
    ~H"""
    <input
      type="radio"
      id={@id}
      name={@name}
      value={@value}
      checked={@checked}
      class="sr-only peer"
      {@rest}
      required
    />
    <label
      for={@id}
      class="inline-flex items-center transition duration-150 ease-in-out justify-between w-full p-5 bg-white border rounded-sm cursor-pointer text-zinc-500 border-zinc-200 peer-checked:border-blue-600 peer-checked:text-blue-600 peer-focus-visible:ring-2 peer-focus-visible:ring-blue-600 peer-focus-visible:ring-offset-2 hover:text-zinc-600 hover:bg-zinc-100 h-full"
    >
      <div class="flex flex-row">
        <div class="text-center items-center flex mr-4">
          <.icon name={"hero-" <> @icon} class="w-8 h-8" />
        </div>
        <div class="block">
          <div class="w-full font-semibold text-base text-zinc-800">
            {@label}
          </div>
          <div class="w-full text-sm text-zinc-600">{@subtitle}</div>
          <div :if={@footer != nil} class="w-full text-sm font-semibold pt-2">
            {@footer}
          </div>
        </div>
      </div>
    </label>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div>
      <.label :if={@label != ""} for={@id}>{@label}</.label>
      <select
        id={@id}
        name={@name}
        class={[
          "block w-full h-10 min-w-30 bg-white border rounded-sm shadow-xs border-zinc-300 focus:border-blue-500 focus:ring-1 focus:ring-blue-500 sm:text-sm",
          if(@label != "", do: "mt-2", else: "")
        ]}
        multiple={@multiple}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "country-select"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <select
        id={@id}
        name={@name}
        class="block w-full mt-2 h-10 bg-white border rounded-sm shadow-xs border-zinc-300 focus:border-blue-500 focus:ring-1 focus:ring-blue-500 sm:text-sm text-zinc-800"
        multiple={@multiple}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(
          Enum.map(
            LivePhone.Country.list(["US", "SE", "FI", "DK", "NO", "IS"]),
            fn x ->
              {x.name, x.code}
            end
          ),
          @value
        )}
      </select>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <textarea
        id={@id}
        name={@name}
        class={[
          "mt-2 block w-full rounded-sm text-zinc-800 focus:ring-1 sm:text-sm sm:leading-6 min-h-24",
          @errors == [] &&
            "border-zinc-300 focus:border-blue-500 focus:ring-blue-500",
          @errors != [] && "border-rose-400 focus:border-rose-400"
        ]}
        {@rest}
      ><%= Phoenix.HTML.Form.normalize_value("textarea", @value) %></textarea>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "checkgroup"} = assigns) do
    ~H"""
    <fieldset class="text-sm">
      <legend class="mb-1 block text-sm font-semibold leading-6 text-zinc-700">
        {@label}
      </legend>
      <div class="w-full bg-white rounded-sm text-left cursor-default focus:outline-hidden focus:ring-1 focus:ring-blue-500 focus:border-blue-500 sm:text-sm">
        <div class="grid grid-cols-1 gap-1 text-sm items-baseline">
          <div :for={{label, value} <- @options} class="flex items-center">
            <%!-- Flex so a long label wraps under its own text, not under the box --%>
            <label
              for={"#{@name}-#{value}"}
              class="flex items-start gap-2 font-medium leading-6 text-zinc-700 py-1"
            >
              <input
                type="checkbox"
                id={"#{@name}-#{value}"}
                name={@name}
                value={value}
                checked={
                  @value &&
                    Enum.any?(@value, fn v -> to_string(v) == to_string(value) end)
                }
                class="mt-1 h-4 w-4 shrink-0 rounded-sm border-zinc-300 text-blue-600 focus:ring-blue-400 transition duration-150 ease-in-out"
                {@rest}
              />
              <span>{label}</span>
            </label>
          </div>
        </div>
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </fieldset>
    """
  end

  def input(%{type: "phone-input"} = assigns) do
    ~H"""
    <div>
      <.label for={"live_phone-tel-" <> @id}>{@label}</.label>
      <.live_component
        module={LivePhone}
        id={@id}
        form={assigns[:form]}
        field={@field}
        tabindex={0}
        name={@name}
        value={@value}
        preferred={["US", "SE", "FI", "NO", "IS", "DK"]}
        class={[
          @errors == [] &&
            "border-zinc-300 focus:border-blue-500 focus:ring-1 focus:ring-blue-500",
          @errors != [] && "border-rose-400 focus:border-rose-400"
        ]}
        {@rest}
      />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "date-text"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <div class="relative">
        <input
          type="date"
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value("date", @value)}
          class={[
            "mt-2 block w-full rounded-sm text-zinc-900 focus:ring-1 sm:text-sm sm:leading-6",
            @errors == [] &&
              "border-zinc-300 focus:border-blue-500 focus:ring-blue-500",
            @errors != [] && "border-rose-400 focus:border-rose-400"
          ]}
          placeholder="YYYY-MM-DD"
          pattern="[0-9]{4}-[0-9]{2}-[0-9]{2}"
          title="Date format: YYYY-MM-DD"
          {@rest}
        />
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "text-growing"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <input
        type={@type}
        name={@name}
        id={@id}
        phx-hook="GrowingInput"
        growing-input-size={@growing_field_size}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        {@rest}
      />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "text-icon"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>

      <div class="relative">
        <div class="absolute inset-y-0 inset-s-0 flex items-center ps-3 pointer-events-none">
          {render_slot(@inner_block)}
        </div>
        <input
          type="text"
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            "mt-2 block w-full ps-7 rounded-sm text-zinc-900 focus:ring-1 sm:text-sm sm:leading-6",
            @errors == [] &&
              "border-zinc-300 focus:border-blue-500 focus:ring-blue-500",
            @errors != [] && "border-rose-400 focus:border-rose-400"
          ]}
          {@rest}
        />
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "otp"} = assigns) do
    # Generate id from name if not provided
    id =
      assigns.id || assigns.name ||
        "input-#{System.unique_integer([:positive])}"

    assigns = assign(assigns, :id, id)

    ~H"""
    <div>
      <.label :if={@label} for={@id}>{@label}</.label>

      <div
        id={"#{@id}-otp"}
        class="flex gap-x-3 mt-1"
        data-otp-input=""
        phx-hook="OtpInput"
      >
        <%= for i <- 0..5 do %>
          <input
            type="text"
            name={"#{@name}[#{i}]"}
            id={"#{@id}_#{i}"}
            inputmode="numeric"
            pattern="[0-9]*"
            maxlength="1"
            autocomplete={if i == 0, do: "one-time-code", else: "off"}
            class="block w-12 h-12 text-center border-zinc-200 rounded-sm sm:text-sm focus:scale-110 focus:border-blue-600 focus:ring-blue-600 disabled:opacity-50 disabled:pointer-events-none"
            data-otp-input-item=""
            {@rest}
          />
        <% end %>
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # Hidden inputs - no label needed
  def input(%{type: "hidden"} = assigns) do
    # Generate id from name if not provided
    id =
      assigns.id || assigns.name ||
        "input-#{System.unique_integer([:positive])}"

    assigns = assign(assigns, :id, id)

    ~H"""
    <input
      type="hidden"
      name={@name}
      id={@id}
      value={Phoenix.HTML.Form.normalize_value(@type, @value)}
      {@rest}
    />
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    # Generate id from name if not provided
    id =
      assigns.id || assigns.name ||
        "input-#{System.unique_integer([:positive])}"

    # Handle password-toggle type
    {type, is_password_toggle} =
      case assigns.type do
        "password-toggle" -> {"password", true}
        other -> {other, false}
      end

    assigns =
      assigns
      |> assign(:id, id)
      |> assign(:type, type)
      |> assign(:is_password_toggle, is_password_toggle)

    ~H"""
    <div>
      <.label :if={@label} for={@id}>{@label}</.label>

      <div class={["relative", @is_password_toggle && ""]}>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          autocomplete={@is_password_toggle && "current-password"}
          class={[
            "mt-2 block w-full rounded-sm text-zinc-900 focus:ring-1 sm:text-sm sm:leading-6",
            @is_password_toggle && "pr-10",
            @errors == [] &&
              "border-zinc-300 focus:border-blue-500 focus:ring-blue-500",
            @errors != [] && "border-rose-400 focus:border-rose-400"
          ]}
          {@rest}
        />

        <.password_toggle_button
          :if={@is_password_toggle && @toggle_button}
          target_id={@id}
          class="absolute inset-y-0 right-0"
        />
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  @doc """
  Show/hide button for a `type="password-toggle"` input.

  Rendered automatically by `input/1`. Pass `toggle_button={false}` to the
  input and render this yourself when the button must come later in the DOM
  (and so the tab order) than the input, positioning it over the field with
  `class`.
  """
  attr :target_id, :string, required: true, doc: "id of the password input"
  attr :class, :any, default: nil, doc: "positioning classes"

  def password_toggle_button(assigns) do
    ~H"""
    <button
      type="button"
      class={[
        "flex items-center pr-3 cursor-pointer password-toggle-btn",
        @class
      ]}
      data-target={"##{@target_id}"}
      aria-label="Show password"
      aria-pressed="false"
      aria-controls={@target_id}
    >
      <.icon
        name="hero-eye-solid"
        class="h-5 w-5 text-zinc-500 hover:text-zinc-600"
      />
    </button>
    """
  end

  attr :field, Phoenix.HTML.FormField,
    doc:
      "a form field struct retrieved from the form, for example: @form[:email]"

  attr :options, :list, doc: "the options for the radio buttons in the fieldset"
  attr :checked_value, :string, doc: "the currently checked value"

  def radio_fieldset(%{field: %Phoenix.HTML.FormField{}} = assigns) do
    ~H"""
    <div>
      <ul class="grid w-full gap-6 md:grid-cols-2">
        <li :for={{_, values} <- @options} class="flex flex-col">
          <.input
            field={@field}
            id={"#{@field.id}_#{values[:option]}"}
            type="large-radio"
            label={String.capitalize(values[:option])}
            value={values[:option]}
            checked={
              @checked_value == values[:option] ||
                @field.value == String.to_atom(values[:option])
            }
            subtitle={values[:subtitle]}
            icon={values[:icon]}
            footer={values[:footer]}
          />
        </li>
      </ul>
    </div>
    """
  end

  @doc """
  Generate a checkbox group for multi-select.
  """
  attr :id, :any
  attr :name, :any
  attr :label, :string, default: nil

  attr :field, Phoenix.HTML.FormField,
    doc:
      "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list

  attr :options, :list,
    doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"

  attr :rest, :global, include: ~w(disabled form readonly)
  attr :class, :string, default: nil

  def checkgroup(assigns) do
    new_assigns =
      assigns
      |> assign(:multiple, true)
      |> assign(:type, "checkgroup")

    input(new_assigns)
  end

  @doc """
  Renders a label.
  """
  attr :for, :string, default: nil
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <label for={@for} class="block text-sm font-semibold leading-6 text-zinc-700">
      {render_slot(@inner_block)}
    </label>
    """
  end

  @doc """
  Generates a generic error message.
  """
  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <p class="field-error flex gap-3 mt-3 text-sm leading-6 text-rose-600">
      <.icon name="hero-exclamation-circle-mini" class="mt-0.5 h-5 w-5 flex-none" />
      <span class="min-w-0">{render_slot(@inner_block)}</span>
    </p>
    """
  end

  @min_date Date.utc_today() |> Date.add(-365)

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)

  attr(:start_date_field, :any,
    doc:
      "a %Phoenix.HTML.Form{}/field name tuple, for example: @form[:start_date]"
  )

  attr(:end_date_field, :any,
    doc:
      "a %Phoenix.HTML.Form{}/field name tuple, for example: @form[:end_date]"
  )

  attr(:required, :boolean, default: false)
  attr(:readonly, :boolean, default: false)
  attr(:disabled, :boolean, default: false)
  attr(:min, :any, default: @min_date, doc: "the earliest date that can be set")
  attr(:max, :any, default: nil, doc: "the latest date that can be set")
  attr(:errors, :list, default: [])
  attr(:form, :any)
  attr(:date_tooltips, :map, default: %{})
  attr(:property, :atom, default: nil)
  attr(:today, :any, default: nil)
  attr(:seasons, :list, default: nil)

  attr(:allow_saturdays, :boolean,
    default: false,
    doc: "Allow Saturday selection (default: false for booking restrictions)"
  )

  attr(:max_nights, :integer,
    default: 4,
    doc: "Maximum nights allowed for the selected date range"
  )

  attr(:min_nights, :integer,
    default: 1,
    doc: """
    Minimum nights between start and end.
    Booking calendars keep the default of 1 (checkout must be after check-in).
    Pass 0 for admin event dates so a single calendar day is allowed, with an
    optional later click to extend into a multi-day range.
    """
  )

  attr(:checkout_date_tooltips, :map,
    default: %{},
    doc: "Unavailable checkout dates keyed by ISO date when selecting check-out"
  )

  attr(:blocked_stay_dates, :map,
    default: %{},
    doc:
      "Nights that cannot be stayed (ISO date => reason). Used when selecting check-out so blackout start dates remain valid check-outs."
  )

  def date_range_picker(assigns) do
    ~H"""
    <.live_component
      module={YscWeb.Components.DateRangePicker}
      label={@label}
      id={@id}
      form={@form}
      start_date_field={@start_date_field}
      end_date_field={@end_date_field}
      required={@required}
      readonly={@readonly}
      disabled={@disabled}
      is_range?
      min={@min}
      max={@max}
      date_tooltips={@date_tooltips}
      checkout_date_tooltips={@checkout_date_tooltips}
      blocked_stay_dates={@blocked_stay_dates}
      property={@property}
      today={@today}
      seasons={@seasons}
      allow_saturdays={@allow_saturdays}
      max_nights={@max_nights}
      min_nights={@min_nights}
    />
    <div :if={Phoenix.Component.used_input?(@start_date_field)}>
      <.error :for={msg <- @start_date_field.errors}>
        {FormHelpers.format_form_error(msg)}
      </.error>
    </div>
    <div :if={Phoenix.Component.used_input?(@end_date_field)}>
      <.error :for={msg <- @end_date_field.errors}>
        {FormHelpers.format_form_error(msg)}
      </.error>
    </div>
    """
  end

  attr :class, :string, default: nil

  attr :tag, :string,
    default: "h1",
    values: ~w(h1 h2 h3),
    doc: "heading level; use h2/h3 for section headings so a page keeps one h1"

  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[
      @actions != [] && "flex items-center justify-between gap-6",
      @class
    ]}>
      <div>
        <.dynamic_tag tag_name={@tag} class="text-lg text-zinc-800 type-subhead">
          {render_slot(@inner_block)}
        </.dynamic_tag>
        <p :if={@subtitle != []} class="mt-2 text-sm leading-6 text-zinc-600">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc ~S"""
  Renders an alert banner with icon, message, and optional action button.

  ## Examples

      <.alert_banner
        type="warning"
        icon="hero-exclamation-triangle"
        title="Application Under Review"
      >
        Your membership application is currently being reviewed.
      </.alert_banner>

      <.alert_banner
        type="warning"
        icon="hero-exclamation-triangle"
        title="Membership Required"
        action_label="Manage Membership"
        action_path={~p"/users/membership"}
      >
        To access events, you need an active membership.
      </.alert_banner>
  """
  attr :type, :string,
    default: "info",
    doc: "alert type: info, warning, error, success, orange"

  attr :icon, :string, required: true, doc: "heroicon name"
  attr :title, :string, default: nil, doc: "optional title text"
  attr :action_label, :string, default: nil, doc: "optional action button label"
  attr :action_path, :string, default: nil, doc: "optional action button path"

  attr :action_class, :string,
    default: nil,
    doc: "optional action button custom classes"

  slot :inner_block, required: true, doc: "the main message content"

  def alert_banner(assigns) do
    type_classes = %{
      "info" => "bg-blue-50 border-blue-400 text-blue-700",
      "warning" => "bg-yellow-50 border-yellow-400 text-yellow-700",
      "error" => "bg-red-50 border-red-400 text-red-700",
      "success" => "bg-green-50 border-green-400 text-green-700",
      "orange" => "bg-orange-50 border-orange-400 text-orange-700"
    }

    icon_classes = %{
      "info" => "text-blue-400",
      "warning" => "text-yellow-400",
      "error" => "text-red-400",
      "success" => "text-green-400",
      "orange" => "text-orange-400"
    }

    button_classes = %{
      "info" => "bg-blue-600 hover:bg-blue-700 focus:ring-blue-500",
      "warning" => "bg-yellow-600 hover:bg-yellow-700 focus:ring-yellow-500",
      "error" => "bg-red-600 hover:bg-red-700 focus:ring-red-500",
      "success" => "bg-green-600 hover:bg-green-700 focus:ring-green-500",
      "orange" => "bg-orange-600 hover:bg-orange-700 focus:ring-orange-500"
    }

    base_classes = type_classes[assigns.type] || type_classes["info"]
    icon_color = icon_classes[assigns.type] || icon_classes["info"]
    button_color = button_classes[assigns.type] || button_classes["info"]

    assigns =
      assigns
      |> assign(:base_classes, base_classes)
      |> assign(:icon_color, icon_color)
      |> assign(:button_color, button_color)

    ~H"""
    <div class={"border-l-4 p-4 #{@base_classes}"}>
      <div class={"flex items-start max-w-(--breakpoint-xl) mx-auto md:px-4 #{if @action_label, do: "", else: "items-center"}"}>
        <div class="shrink-0 pt-1">
          <.icon name={@icon} class={"h-8 w-8 #{@icon_color}"} />
        </div>
        <div class="px-4 flex-1">
          <p class="text-sm">
            <strong :if={@title}>{@title}:</strong>
            {render_slot(@inner_block)}
          </p>
          <div :if={@action_label} class="flex flex-col sm:flex-row gap-2 mt-3">
            <.link
              navigate={@action_path}
              class={[
                "inline-flex items-center px-4 py-2 text-sm font-semibold text-white rounded-md focus:outline-hidden focus:ring-2 focus:ring-offset-2 transition-colors duration-200",
                @button_color,
                @action_class
              ]}
            >
              <.icon name="hero-credit-card" class="w-5 h-5 me-2" />
              {@action_label}
            </.link>
          </div>
        </div>
      </div>
    </div>
    """
  end

  @callout_type_classes %{
    "info" => "border-blue-200 bg-blue-50 text-blue-800",
    "warning" => "border-amber-200 bg-amber-50 text-amber-800",
    "error" => "border-red-200 bg-red-50 text-red-800",
    "success" => "border-green-200 bg-green-50 text-green-800",
    "neutral" => "border-zinc-200 bg-zinc-50 text-zinc-700"
  }

  @callout_icon_classes %{
    "info" => "text-blue-600",
    "warning" => "text-amber-600",
    "error" => "text-red-500",
    "success" => "text-green-600",
    "neutral" => "text-zinc-500"
  }

  @doc ~S"""
  Renders a bordered callout box for notices, warnings, and contextual messages.

  Use `layout="banner"` for a horizontal row with optional `:actions` on the right
  (admin help banners, etc.). Pass `icon` to show a hero icon beside the content.

  ## Examples

      <.callout type="warning">
        Development mode: photos are saved locally.
      </.callout>

      <.callout type="error" role="alert">
        Uploads are temporarily unavailable.
      </.callout>

      <.callout type="info" layout="banner" icon="hero-question-mark-circle" id="help-banner">
        <:title>Volunteer guides</:title>
        Step-by-step help for posts, events, newsletters, media, and check-in.
        <:actions>
          <.link navigate={~p"/admin/help"}>Open Help</.link>
        </:actions>
      </.callout>
  """
  attr :id, :string, default: nil

  attr :type, :string,
    default: "info",
    values: ~w(info warning error success neutral)

  attr :layout, :string,
    default: "default",
    values: ~w(default banner),
    doc:
      "default is a padded box; banner is a horizontal row with optional actions"

  attr :icon, :string,
    default: nil,
    doc: "optional heroicon name shown before content"

  attr :size, :string,
    default: "default",
    values: ~w(default compact),
    doc:
      "compact tightens padding and text for sidebars and summary cards (ignored by the banner layout)"

  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(role aria-label aria-live)

  slot :inner_block, required: true
  slot :title
  slot :actions

  def callout(assigns) do
    type = to_string(assigns.type)
    layout = to_string(assigns.layout)

    assigns =
      assigns
      |> assign(:type_classes, Map.fetch!(@callout_type_classes, type))
      |> assign(:icon_classes, Map.fetch!(@callout_icon_classes, type))
      |> assign(:banner?, layout == "banner")
      |> assign(
        :compact?,
        layout != "banner" and to_string(assigns.size) == "compact"
      )
      |> assign(:has_title?, assigns.title != [])
      |> assign(:has_actions?, assigns.actions != [])

    ~H"""
    <div
      id={@id}
      class={[
        "rounded-lg border",
        @compact? && "text-xs",
        !@compact? && "text-sm",
        @type_classes,
        @banner? &&
          "rounded-xl px-5 py-4 flex flex-wrap items-center justify-between gap-3",
        !@banner? && !@compact? && "p-4",
        @compact? && "p-3",
        @class
      ]}
      {@rest}
    >
      <div class={[
        @banner? && "flex items-start gap-3 min-w-0",
        @icon && !@banner? && "flex",
        @icon && !@banner? && !@compact? && "gap-3",
        @icon && @compact? && "gap-2"
      ]}>
        <.icon
          :if={@icon}
          name={@icon}
          class={[
            "shrink-0",
            @icon_classes,
            @banner? && "w-6 h-6 mt-0.5",
            !@banner? && !@compact? && "h-5 w-5",
            @compact? && "h-4 w-4 mt-0.5"
          ]}
        />
        <div class={[@banner? && "min-w-0", @icon && !@banner? && "space-y-1"]}>
          <p
            :if={@has_title?}
            class={[
              @banner? && "font-semibold",
              !@banner? && "font-medium",
              @type == "info" && "text-blue-900",
              @type == "warning" &&
                ((@banner? && "text-amber-900") || "text-amber-800"),
              @type == "error" && "text-red-800",
              @type == "success" && "text-green-800",
              @type == "neutral" && "text-zinc-800",
              @banner? && "mt-0",
              !@banner? && "mb-1"
            ]}
          >
            {render_slot(@title)}
          </p>
          <div class={[
            @banner? && "text-sm text-blue-800/90 mt-0.5",
            @type == "warning" && @banner? && "text-amber-800/90",
            @type == "error" && @banner? && "text-red-700",
            @type == "success" && @banner? && "text-green-800/90",
            @type == "neutral" && @banner? && "text-zinc-700"
          ]}>
            {render_slot(@inner_block)}
          </div>
        </div>
      </div>
      <div
        :if={@has_actions?}
        class={["shrink-0", !@banner? && "mt-3 flex flex-wrap gap-2"]}
      >
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  @doc """
  Confirm-cancel modal for cabin bookings.

  Used on the booking receipt and booking-detail pages. Put refund notices
  in the default slot; they render above the optional reason form.

  LiveView events (same names on both pages):

    * `confirm-cancel` — form submit
    * `hide-cancel-modal` — keep-booking button and overlay close
    * `update-cancel-reason` — textarea blur

  ## Examples

      <.booking_cancel_modal :if={@show_cancel_modal} cancel_reason={@cancel_reason}>
        <.callout type="warning" icon="hero-exclamation-triangle" id="cancel-no-refund-notice">
          <:title>No refund available</:title>
          You may still cancel, but you will not receive a refund.
        </.callout>
      </.booking_cancel_modal>
  """
  attr :id, :string, default: "cancel-booking-modal"

  attr :form_id, :string,
    default: "cancel-booking-form",
    doc: "DOM id on the cancellation reason form"

  attr :title_id, :string,
    default: "cancel-booking-modal-title",
    doc: "DOM id on the modal heading"

  attr :cancel_reason, :string, default: ""

  slot :inner_block,
    doc: "Optional refund / policy notices rendered above the reason form"

  def booking_cancel_modal(assigns) do
    ~H"""
    <.modal id={@id} on_cancel={JS.push("hide-cancel-modal")} show>
      <.modal_title id={@title_id}>
        Cancel Booking
      </.modal_title>

      <div class="space-y-4">
        <p class="text-zinc-600">
          Cancel this booking? This can't be undone.
        </p>

        {render_slot(@inner_block)}

        <.simple_form for={%{}} id={@form_id} phx-submit="confirm-cancel">
          <.input
            type="textarea"
            name="reason"
            label="Cancellation Reason (Optional)"
            value={@cancel_reason}
            phx-blur="update-cancel-reason"
            phx-debounce="300"
            rows="3"
          />

          <:actions>
            <.button type="submit" color="red" phx-disable-with="Cancelling...">
              Cancel Booking
            </.button>
            <.button
              type="button"
              phx-click="hide-cancel-modal"
              class="bg-zinc-200 text-zinc-800 hover:bg-zinc-300"
            >
              Keep Booking
            </.button>
          </:actions>
        </.simple_form>
      </div>
    </.modal>
    """
  end

  @doc ~S"""
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id"><%= user.id %></:col>
        <:col :let={user} label="username"><%= user.username %></:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true

  attr :row_id, :any,
    default: nil,
    doc: "the function for generating the row id"

  attr :row_click, :any,
    default: nil,
    doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc:
      "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action,
    doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <div class="px-4 overflow-y-auto sm:overflow-visible sm:px-0">
      <table class="w-160 mt-11 sm:w-full">
        <thead class="text-sm leading-6 text-left text-zinc-500">
          <tr>
            <th :for={col <- @col} class="p-0 pb-4 pr-6 font-normal">
              {col[:label]}
            </th>
            <th class="relative p-0 pb-4">
              <span class="sr-only">{gettext("Actions")}</span>
            </th>
          </tr>
        </thead>
        <tbody
          id={@id}
          phx-update={match?(%Phoenix.LiveView.LiveStream{}, @rows) && "stream"}
          class="relative text-sm leading-6 border-t divide-y divide-zinc-100 border-zinc-200 text-zinc-700"
        >
          <tr
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class="group hover:bg-zinc-50"
          >
            <td
              :for={{col, i} <- Enum.with_index(@col)}
              phx-click={@row_click && @row_click.(row)}
              class={["relative p-0", @row_click && "hover:cursor-pointer"]}
            >
              <div class="block py-4 pr-6">
                <span class="absolute right-0 -inset-y-px -left-4 group-hover:bg-zinc-50 sm:rounded-l-xl" />
                <span class={["relative", i == 0 && "font-semibold text-zinc-900"]}>
                  {render_slot(col, @row_item.(row))}
                </span>
              </div>
            </td>
            <td :if={@action != []} class="relative p-0 w-14">
              <div class="relative py-4 text-sm font-medium text-right whitespace-nowrap">
                <span class="absolute left-0 -inset-y-px -right-4 group-hover:bg-zinc-50 sm:rounded-r-xl" />
                <span
                  :for={action <- @action}
                  class="relative ml-4 font-semibold leading-6 text-zinc-900 hover:text-zinc-700"
                >
                  {render_slot(action, @row_item.(row))}
                </span>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title"><%= @post.title %></:item>
        <:item title="Views"><%= @post.views %></:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <div class="mt-14">
      <dl class="-my-4 divide-y divide-zinc-100">
        <div :for={item <- @item} class="flex gap-4 py-4 text-sm leading-6 sm:gap-8">
          <dt class="flex-none w-1/4 text-zinc-500">{item.title}</dt>
          <dd class="text-zinc-700">{render_slot(item)}</dd>
        </div>
      </dl>
    </div>
    """
  end

  @doc """
  Placeholder shown inside a file-upload drop zone when no files are selected.

  Pair with a dashed `<label>` (see `upload_dropzone_label_class/1`) and show only
  when the upload has zero entries.

  ## Examples

      <div :if={length(@uploads.avatar.entries) == 0}>
        <.upload_dropzone_empty_state />
      </div>

      <.upload_dropzone_empty_state
        size={:compact}
        formats="PNG, JPG, JPEG, GIF or WebP"
      />
  """
  attr :formats, :string,
    default: "SVG, PNG, JPG, JPEG or GIF",
    doc: "Human-readable list of accepted file types"

  attr :size, :atom,
    default: :default,
    values: [:default, :compact],
    doc: ":compact uses tighter padding for embedded pickers"

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the outer container"

  attr :id, :string, default: nil

  def upload_dropzone_empty_state(assigns) do
    ~H"""
    <div id={@id} class={upload_dropzone_empty_state_class(@size, @class)}>
      <.icon
        name="hero-cloud-arrow-up"
        class={upload_dropzone_empty_state_icon_class(@size)}
      />
      <p class={upload_dropzone_empty_state_primary_text_class(@size)}>
        <span class="font-semibold">Click to upload</span> or drag and drop
      </p>
      <p class="text-xs text-zinc-500">{@formats}</p>
    </div>
    """
  end

  @doc """
  Default Tailwind classes for dashed upload drop-zone labels.

  Pass `min_height` to override the default `min-h-72` (e.g. `"min-h-52"`).
  """
  def upload_dropzone_label_class(opts \\ []) do
    min_height = Keyword.get(opts, :min_height, "min-h-72")

    [
      "flex p-6 flex-col items-center justify-center w-full border-2 border-zinc-300 border-dashed rounded-lg cursor-pointer bg-zinc-50 hover:bg-zinc-100",
      min_height
    ]
  end

  defp upload_dropzone_empty_state_class(:default, extra),
    do: ["flex flex-col items-center justify-center pt-5 pb-6", extra]

  defp upload_dropzone_empty_state_class(:compact, extra),
    do: ["flex flex-col items-center justify-center pt-3 pb-4", extra]

  defp upload_dropzone_empty_state_icon_class(:default),
    do: "w-8 h-10 mb-4 text-zinc-500"

  defp upload_dropzone_empty_state_icon_class(:compact),
    do: "w-8 h-10 mb-3 text-zinc-500"

  defp upload_dropzone_empty_state_primary_text_class(:default),
    do: "mb-2 text-sm text-zinc-500"

  defp upload_dropzone_empty_state_primary_text_class(:compact),
    do: "mb-1 text-sm text-zinc-500"

  @doc """
  Renders a single LiveView upload validation error with an icon.

  Pair with `upload_errors/1` or `upload_errors/2` from `Phoenix.Component`.

  ## Examples

      <%= for err <- upload_errors(@uploads.avatar, entry) do %>
        <.upload_error error={err} variant={:avatar} />
      <% end %>

      <.upload_error error={:too_large} alert? />
  """
  attr :error, :any, required: true

  attr :variant, :atom,
    default: :default,
    values: [:default, :admin, :avatar, :expense, :event_photo],
    doc: "Copy preset; see `YscWeb.UploadErrors.error_to_string/2`"

  attr :alert?, :boolean,
    default: false,
    doc:
      "When true, adds the `alert alert-danger` classes used on admin upload forms"

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the paragraph"

  def upload_error(assigns) do
    ~H"""
    <p class={upload_error_class(@alert?, @class)}>
      <.icon name="hero-exclamation-circle" class="-mt-0.5 h-5 w-5" />
      {UploadErrors.error_to_string(@error, variant: @variant)}
    </p>
    """
  end

  defp upload_error_class(true, extra),
    do: ["alert alert-danger text-sm text-red-600 font-semibold mt-1", extra]

  defp upload_error_class(false, extra),
    do: ["text-sm text-red-600 font-semibold mt-1", extra]

  @doc """
  Cancel overlay + LiveView image preview for one upload drop-zone entry.

  Pair with `upload_dropzone_empty_state/1` and `upload_error/1`. Keep the
  `<article class="upload-entry">` wrapper and per-entry `upload_errors/2`
  loop at the call site so error variants can differ.

  Do not use this for event-photo upload tiles (video placeholder, progress
  bar, corner remove button) — that layout is not drop-in.

  ## Examples

      <.upload_entry_preview
        entry={entry}
        cancel="cancel-upload"
        preview_class="group-hover:blur-sm h-[120px] w-[120px]"
        figure_class="w-28 group relative"
      />

      <.upload_entry_preview
        entry={entry}
        cancel="cancel"
        preview_class="group-hover:blur-sm h-80 w-full"
        button_class="upload-entry__cancel w-full"
        phx-target={@myself}
      />

      <.upload_entry_preview
        entry={entry}
        cancel="cancel-upload"
        caption?={false}
        preview_class={["group-hover:blur-sm rounded-lg", "h-60 w-full"]}
        button_class="upload-entry__cancel w-full"
        phx-target={@myself}
      />
  """
  attr :entry, Phoenix.LiveView.UploadEntry, required: true

  attr :cancel, :string,
    required: true,
    doc: "LiveView event that cancels this entry (`phx-click`)"

  attr :preview_class, :any,
    required: true,
    doc: "Classes on `live_img_preview/1` (include `group-hover:blur-sm`)"

  attr :figure_class, :any,
    default: "group relative",
    doc: "Classes on the wrapping `<figure>`"

  attr :button_class, :any,
    default: nil,
    doc: "Classes on the cancel button (e.g. `upload-entry__cancel w-full`)"

  attr :caption?, :boolean,
    default: true,
    doc: "When true, shows `entry.client_name` as a figcaption overlay"

  attr :rest, :global, include: ~w(phx-target)

  def upload_entry_preview(assigns) do
    ~H"""
    <figure class={@figure_class}>
      <button
        type="button"
        phx-click={@cancel}
        phx-value-ref={@entry.ref}
        aria-label="cancel"
        class={@button_class}
        {@rest}
      >
        <div class="hidden group-hover:block absolute top-1/2 left-1/2 transform -translate-x-1/2 -translate-y-1/2 text-red-500 z-10">
          <.icon name="hero-x-circle" class="w-10 h-10" />
        </div>
        <.live_img_preview entry={@entry} class={@preview_class} />
        <figcaption
          :if={@caption?}
          class="text-sm truncate overflow-hidden bg-zinc-100 text-zinc-600 w-28 z-8 absolute inset-x-0 bottom-0 py-1"
        >
          {@entry.client_name}
        </figcaption>
      </button>
    </figure>
    """
  end

  @doc """
  Renders a back navigation link.

  `:button` (default) is the padded control used on admin editors and auth
  pages. `:inline` is the quieter text link used above page titles (membership
  report, merch order, newsletter editor, help guides, newsletter archive).

  ## Examples

      <.back navigate={~p"/posts"}>Back to posts</.back>

      <.back navigate={~p"/admin/memberships"} variant={:inline} id="membership-report-back">
        Memberships
      </.back>
  """
  attr :id, :string, default: nil
  attr :navigate, :any, required: true

  attr :variant, :atom,
    default: :button,
    values: [:button, :inline],
    doc:
      ":button is padded with a hover background; :inline is a muted text link"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the link (use for margin)"

  slot :inner_block, required: true

  def back(%{variant: :inline} = assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      class={[
        "inline-flex items-center gap-1 text-sm text-zinc-500 hover:text-zinc-800",
        @class
      ]}
    >
      <.icon name="hero-arrow-left" class="w-4 h-4" />
      {render_slot(@inner_block)}
    </.link>
    """
  end

  def back(assigns) do
    ~H"""
    <div>
      <.link
        id={@id}
        navigate={@navigate}
        class={[
          "text-sm font-semibold leading-6 text-zinc-600 hover:text-zinc-800 rounded-sm hover:bg-zinc-100 p-2",
          @class
        ]}
      >
        <.icon name="hero-arrow-left-solid" class="w-3 h-3 -mt-0.5" />
        {render_slot(@inner_block)}
      </.link>
    </div>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from your `assets/vendor/heroicons` directory and bundled
  within your compiled app.css by the plugin in your `assets/tailwind.config.js`.

  ## Examples

      <.icon name="hero-x-mark-solid" />
      <.icon name="hero-arrow-path" class="w-3 h-3 ml-1 animate-spin" />
  """
  attr :name, :string, required: true
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span :if={@id != nil} id={@id} class={[@name, @class]} {@rest} />
    <span :if={@id == nil} class={[@name, @class]} {@rest} />
    """
  end

  attr :name, :string, required: true
  attr :class, :string, default: nil

  def flash_toast_icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <.icon name={@name} class={["w-5 h-5 shrink-0 me-1", @class]} />
    """
  end

  @doc false
  def flash_toast_icon_success(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-check-circle" class="text-green-500" />
    """
  end

  @doc false
  def flash_toast_icon_error(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-x-circle" class="text-red-500" />
    """
  end

  @doc false
  def flash_toast_icon_warning(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-exclamation-triangle" class="text-yellow-500" />
    """
  end

  @doc false
  def flash_toast_icon_clock(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-clock" class="text-blue-500" />
    """
  end

  @doc false
  def flash_toast_icon_payment(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-credit-card" class="text-indigo-500" />
    """
  end

  @doc false
  def flash_toast_icon_calendar(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-calendar-days" class="text-sky-500" />
    """
  end

  @doc false
  def flash_toast_icon_mail(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-envelope" class="text-violet-500" />
    """
  end

  @doc false
  def flash_toast_icon_shield(assigns) do
    ~H"""
    <.flash_toast_icon name="hero-shield-check" class="text-emerald-500" />
    """
  end

  @doc """
  Renders a fixed red banner at the bottom when an admin is impersonating a user.
  Shows the impersonated user's name and email and a "Stop Impersonating" button.
  """
  attr :impersonating?, :boolean, required: true
  attr :impersonated_user_name, :string, required: true
  attr :impersonated_user_email, :string, required: true

  def impersonation_banner(assigns) do
    ~H"""
    <div
      :if={@impersonating?}
      class="fixed bottom-0 left-0 right-0 z-9999 bg-red-600 text-white shadow-lg"
    >
      <div class="container mx-auto px-4 py-3 flex items-center justify-between">
        <div class="flex items-center gap-3">
          <.icon name="hero-exclamation-triangle" class="w-6 h-6 shrink-0" />
          <div>
            <p class="font-bold text-sm">IMPERSONATING USER</p>
            <p class="text-xs">
              Viewing as: {@impersonated_user_name} ({@impersonated_user_email})
            </p>
          </div>
        </div>
        <form
          id="stop-impersonation-form"
          action={~p"/admin/stop-impersonation"}
          method="post"
          class="inline m-0"
        >
          <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
          <button
            type="submit"
            class="bg-white text-red-600 px-4 py-2 rounded-sm font-semibold hover:bg-red-50 transition-colors"
          >
            Stop Impersonating
          </button>
        </form>
      </div>
    </div>
    """
  end

  attr :country, :string, required: true
  attr :class, :string, default: nil
  attr :rest, :global

  def flag(%{country: "fi-" <> _} = assigns) do
    ~H"""
    <span class={["fi", @country, @class]} {@rest} />
    """
  end

  attr :id, :string, required: true
  attr :class, :string, default: nil
  attr :right, :boolean, default: false
  attr :mobile, :boolean, default: false
  attr :wide, :boolean, default: false
  attr :drop_up, :boolean, default: false
  slot :button_block, required: true
  slot :inner_block, required: true

  def dropdown(assigns) do
    ~H"""
    <div class="relative" phx-click-away={hide_dropdown("##{@id}")}>
      <button
        type="button"
        id={"#{@id}Link"}
        data-dropdown-toggle={@id}
        aria-expanded="false"
        class={"group flex items-center justify-between w-full px-3 py-2 font-bold transition duration-200 ease-in-out rounded-sm lg:w-auto #{@class}"}
        phx-click={toggle_dropdown("##{@id}")}
      >
        {render_slot(@button_block)}
      </button>
      <!-- Dropdown menu -->
      <%!-- Mobile renders inline as an accordion inside the slide-in sheet (styled via .dropdown-content in app.css) --%>
      <div
        id={@id}
        class={[
          "dropdown-panel hidden font-normal",
          @mobile && "dropdown-content",
          !@mobile &&
            "absolute z-110 bg-white divide-y rounded-sm divide-zinc-100 shadow-sm w-52 wide:w-72",
          !@mobile && @drop_up && "bottom-full mb-1",
          !@mobile && !@drop_up && "mt-1",
          !@mobile && @right && "right-0",
          !@mobile && !@right && "left-0",
          !@mobile && dropdown_origin(@drop_up, @right),
          !@mobile && @wide && "wide"
        ]}
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  # Scale from the corner nearest the trigger, so the menu appears to grow out of
  # its button rather than from its own centre.
  defp dropdown_origin(true, true), do: "origin-bottom-right"
  defp dropdown_origin(true, _right), do: "origin-bottom-left"
  defp dropdown_origin(_drop_up, true), do: "origin-top-right"
  defp dropdown_origin(_drop_up, _right), do: "origin-top-left"

  @doc """
  Ellipsis menu for per-row actions in tables and card lists.

  Stops row click propagation and renders a right-aligned trigger.
  Place `<.dropdown_menu_item>` elements in the default slot.

  ## Examples

      <.row_actions_dropdown id="member-actions-1" label="Member actions">
        <.dropdown_menu_item
          id="member-actions-1-edit"
          icon="hero-pencil-square"
          phx-click="edit"
          phx-value-id={@member.id}
        >
          Edit
        </.dropdown_menu_item>
      </.row_actions_dropdown>
  """
  attr :id, :string, required: true

  attr :label, :string,
    required: true,
    doc: "Accessible name for the trigger (rendered sr-only)"

  attr :drop_up, :boolean,
    default: true,
    doc:
      "Open the menu above the trigger (default). Pass false for rows near the top of a scrollable container, where opening upward would be clipped by the container's overflow."

  slot :inner_block, required: true

  def row_actions_dropdown(assigns) do
    ~H"""
    <div id={"#{@id}-stop-click"} phx-hook="StopClick" class="flex justify-end">
      <.dropdown
        id={@id}
        right={true}
        drop_up={@drop_up}
        class="min-w-0 w-auto! shrink-0 rounded-md! px-1! py-1! text-zinc-600 hover:bg-zinc-100 hover:text-zinc-900"
      >
        <:button_block>
          <span class="sr-only">{@label}</span>
          <.icon name="hero-ellipsis-vertical" class="h-5 w-5" />
        </:button_block>

        <div class="w-full divide-y divide-zinc-100 py-1 text-sm text-zinc-700">
          <ul class="py-1">
            {render_slot(@inner_block)}
          </ul>
        </div>
      </.dropdown>
    </div>
    """
  end

  @doc """
  A single item inside `<.row_actions_dropdown>` (or any actions dropdown menu).

  Renders a `<.link>` when `navigate`, `patch`, or `href` is set; otherwise a `<button>`.
  Set `static` for non-interactive status rows (e.g. "Sending…").

  ## Examples

      <.dropdown_menu_item
        id="actions-view"
        icon="hero-arrow-top-right-on-square"
        href={~p"/posts/1"}
        target="_blank"
        rel="noopener noreferrer"
      >
        View live
      </.dropdown_menu_item>

      <.dropdown_menu_item
        id="actions-delete"
        icon="hero-trash"
        tone={:danger}
        phx-click="delete"
        phx-value-id={@id}
        data-confirm="Delete this item?"
      >
        Delete
      </.dropdown_menu_item>
  """
  attr :id, :string, required: true
  attr :icon, :string, default: nil

  attr :tone, :atom,
    default: :default,
    values: [:default, :success, :danger, :info]

  attr :static, :boolean, default: false
  attr :navigate, :any, default: nil
  attr :patch, :any, default: nil
  attr :href, :any, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the menu item"

  attr :icon_class, :any,
    default: nil,
    doc: "Override or extend default icon classes"

  attr :rest, :global,
    include:
      ~w(phx-click phx-target phx-value-id phx-value-payment_id phx-value-webhook_id phx-value-expense_report_id phx-value-user_id phx-value-invite_id phx-value-tier-id phx-value-email phx-value-booking-id phx-disable-with data-confirm disabled target rel aria-label)

  slot :inner_block, required: true
  slot :leading, doc: "Custom leading content instead of a hero icon"

  def dropdown_menu_item(assigns) do
    assigns =
      assign(
        assigns,
        :icon_classes,
        dropdown_menu_item_icon_class(assigns.tone, assigns.icon_class)
      )

    ~H"""
    <li>
      <%= cond do %>
        <% @static -> %>
          <span id={@id} class={dropdown_menu_item_class(@tone, @class)}>
            <%= if @leading != [] do %>
              {render_slot(@leading)}
            <% else %>
              <.icon :if={@icon} name={@icon} class={@icon_classes} />
            <% end %>
            <span>{render_slot(@inner_block)}</span>
          </span>
        <% @navigate || @patch || @href -> %>
          <.link
            id={@id}
            navigate={@navigate}
            patch={@patch}
            href={@href}
            class={dropdown_menu_item_class(@tone, @class)}
            {@rest}
          >
            <%= if @leading != [] do %>
              {render_slot(@leading)}
            <% else %>
              <.icon :if={@icon} name={@icon} class={@icon_classes} />
            <% end %>
            <span>{render_slot(@inner_block)}</span>
          </.link>
        <% true -> %>
          <button
            id={@id}
            type="button"
            class={dropdown_menu_item_class(@tone, @class)}
            {@rest}
          >
            <%= if @leading != [] do %>
              {render_slot(@leading)}
            <% else %>
              <.icon :if={@icon} name={@icon} class={@icon_classes} />
            <% end %>
            <span>{render_slot(@inner_block)}</span>
          </button>
      <% end %>
    </li>
    """
  end

  defp dropdown_menu_item_class(tone, extra) do
    [
      "flex w-full items-center gap-2 px-4 py-2 text-left transition hover:bg-zinc-100",
      dropdown_menu_item_tone_class(tone),
      extra
    ]
  end

  defp dropdown_menu_item_tone_class(:default), do: nil
  defp dropdown_menu_item_tone_class(:success), do: "text-emerald-700"
  defp dropdown_menu_item_tone_class(:danger), do: "text-red-600"
  defp dropdown_menu_item_tone_class(:info), do: "text-blue-600"

  defp dropdown_menu_item_icon_class(:default, nil),
    do: "h-5 w-5 shrink-0 text-zinc-500"

  defp dropdown_menu_item_icon_class(_tone, nil), do: "h-5 w-5 shrink-0"

  defp dropdown_menu_item_icon_class(_tone, custom), do: custom

  attr :user, :any,
    default: nil,
    doc:
      "User struct or map; when provided, derives all user fields automatically"

  attr :email, :string, default: nil
  attr :title, :string, required: false, default: nil
  attr :user_id, :string, default: nil
  attr :most_connected_country, :string, default: nil
  attr :first_name, :string, default: nil
  attr :last_name, :string, default: nil
  attr :right, :boolean, default: false
  attr :show_subtitle, :boolean, default: true
  attr :class, :string, default: ""
  attr :avatar_url, :string, default: nil

  attr :truncate, :boolean,
    default: false,
    doc:
      "Truncate the name/subtitle with an ellipsis instead of letting them set the card's width; the caller must give the card a bounded width (e.g. `flex-1 min-w-0`)"

  attr :avatar_only_on_mobile, :boolean,
    default: false,
    doc:
      "Show only the avatar below the `sm` breakpoint, for tight spots like the mobile navbar"

  def user_card(assigns) do
    assigns = derive_user_card_assigns(assigns)

    subtitle =
      if assigns[:title] != nil do
        "YSC #{Ysc.Accounts.format_board_position(assigns[:title])}"
      else
        String.downcase(assigns[:email] || "")
      end

    assigns = assign(assigns, :subtitle, subtitle)

    first_name = Ysc.title_case(assigns[:first_name] || "")
    last_name = Ysc.title_case(assigns[:last_name] || "")

    full_name =
      cond do
        first_name != "" && last_name != "" -> "#{first_name} #{last_name}"
        first_name != "" -> first_name
        last_name != "" -> last_name
        true -> assigns[:email] || "Unknown User"
      end

    display_name =
      if String.length(full_name) > 30 do
        String.slice(full_name, 0, 27) <> "..."
      else
        full_name
      end

    assigns = assign(assigns, :display_name, display_name)

    ~H"""
    <div class={[
      "flex items-center whitespace-nowrap h-10",
      @truncate && "min-w-0",
      @class
    ]}>
      <.user_avatar_image
        user={@user}
        email={@email}
        user_id={@user_id}
        country={@most_connected_country}
        avatar_url={@avatar_url}
        class={
          Enum.join(
            [
              "w-10 h-10 rounded-full ring-2 ring-zinc-200 ring-offset-2 ring-offset-white",
              @right && "order-2"
            ],
            " "
          )
        }
      />
      <div class={[
        @right && "order-1 pe-3",
        !@right && "ps-3",
        @truncate && "min-w-0",
        @avatar_only_on_mobile && "hidden sm:block"
      ]}>
        <div class={[
          "text-sm font-semibold text-zinc-800 text-left",
          @truncate && "truncate"
        ]}>
          {@display_name}
        </div>
        <div
          :if={@show_subtitle}
          class={["font-normal text-sm text-zinc-500", @truncate && "truncate"]}
        >
          {@subtitle}
        </div>
      </div>
    </div>
    """
  end

  defp derive_user_card_assigns(%{user: user} = assigns)
       when not is_nil(user) do
    assigns
    |> assign(:email, Map.get(user, :email, ""))
    |> assign(:user_id, to_string(Map.get(user, :id, "0")))
    |> assign(
      :most_connected_country,
      Map.get(user, :most_connected_country, "SE")
    )
    |> assign(:first_name, Map.get(user, :first_name, ""))
    |> assign(:last_name, Map.get(user, :last_name, ""))
    |> assign(
      :avatar_url,
      assigns[:avatar_url] ||
        Ysc.Avatars.resolve_user_avatar_url(user, :profile)
    )
  end

  defp derive_user_card_assigns(assigns), do: assigns

  attr :user, :any,
    default: nil,
    doc:
      "User struct or map; when provided, derives all user fields automatically"

  attr :user_id, :string, default: nil
  attr :email, :string, default: nil
  attr :first_name, :string, default: nil
  attr :last_name, :string, default: nil
  attr :most_connected_country, :string, default: nil
  attr :avatar_url, :string, default: nil
  slot :inner_block, required: true

  def user_avatar(assigns) do
    assigns = derive_user_card_assigns(assigns)

    ~H"""
    <div class="relative" phx-click-away={hide_dropdown("#avatar-menu")}>
      <button
        type="button"
        data-dropdown-toggle="avatar-menu"
        id="avatar-menuLink"
        aria-expanded="false"
        aria-label="Account menu"
        class="flex flex-row items-center h-10 rounded-sm hover:bg-zinc-100 sm:pl-3"
        phx-click={toggle_dropdown("#avatar-menu")}
      >
        <.user_card
          user={@user}
          email={@email}
          user_id={@user_id}
          most_connected_country={@most_connected_country}
          first_name={@first_name}
          last_name={@last_name}
          avatar_url={@avatar_url}
          right={true}
          show_subtitle={false}
          avatar_only_on_mobile
        />
      </button>
      <!-- Dropdown menu -->
      <div
        id="avatar-menu"
        class="dropdown-panel absolute z-110 hidden w-60 mt-0 font-normal bg-white divide-y rounded-sm shadow-sm divide-zinc-100 right-4 mt-1 origin-top-right"
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :toggle_id, :string, required: true
  attr :current_user, :any, required: true
  slot :desktop_content, required: true
  slot :mobile_content, required: true
  slot :cta_section

  def hamburger_menu(assigns) do
    ~H"""
    <div class="flex w-full items-center justify-between lg:justify-between">
      <%!-- Mobile: Hamburger button --%>
      <button
        type="button"
        class="hamburger-btn nav-link inline-flex items-center justify-center h-10 p-2 transition ease-in-out rounded-sm lg:hidden focus:outline-hidden duration-400 text-zinc-900 hover:bg-zinc-200"
        id={"#{@toggle_id}-button"}
        aria-controls={@toggle_id}
        aria-expanded="false"
        phx-click={show_mobile_menu(@toggle_id)}
      >
        <div id={"#{@toggle_id}-hamburger"} class="nav-icon">
          <span></span>
          <span></span>
          <span></span>
          <span></span>
        </div>
        <span class="menu-label ms-4 font-semibold">
          Menu
        </span>
      </button>

      <%!-- Desktop: Navigation links inline --%>
      <div class="hidden lg:flex lg:items-center lg:space-x-8">
        {render_slot(@desktop_content)}
      </div>

      <%!-- CTA section (visible on both mobile and desktop) --%>
      <div id="cta-section" class="flex items-center">
        {render_slot(@cta_section)}
      </div>
    </div>

    <%!-- Mobile: Slide-in menu overlay --%>
    <div
      id={"#{@toggle_id}-overlay"}
      class="mobile-menu-overlay fixed inset-0 bg-black/50 z-9998 lg:hidden touch-none opacity-0 invisible pointer-events-none transition-[opacity,visibility] duration-300 ease-out"
      phx-click={hide_mobile_menu(@toggle_id)}
      aria-hidden="true"
    />

    <%!-- Mobile: Slide-in menu panel --%>
    <div
      id={@toggle_id}
      phx-hook="SwipeSheet"
      data-open={show_mobile_menu(@toggle_id)}
      data-close={hide_mobile_menu(@toggle_id)}
      inert
      class="mobile-menu-panel fixed top-0 left-0 h-full w-80 max-w-[85vw] bg-white z-9999 transform -translate-x-full transition-transform duration-[350ms] ease-[cubic-bezier(0.32,0.72,0,1)] lg:hidden overflow-y-auto overscroll-contain touch-pan-y shadow-2xl"
    >
      <%!-- Menu header with logo and close button --%>
      <div class="flex items-center justify-between p-4 border-b border-zinc-200">
        <.link
          navigate="/"
          class="flex items-center gap-3"
          phx-click={hide_mobile_menu(@toggle_id)}
        >
          <.ysc_logo
            no_circle={true}
            class="h-14 w-14"
            width={56}
            height={56}
            decorative
          />
          <span class="text-lg font-bold text-zinc-900">YSC.org</span>
        </.link>
        <button
          type="button"
          class="p-2 rounded-md text-zinc-500 hover:bg-zinc-100 hover:text-zinc-900 transition-colors"
          phx-click={hide_mobile_menu(@toggle_id)}
          aria-label="Close menu"
        >
          <.icon name="hero-x-mark" class="w-6 h-6" />
        </button>
      </div>

      <%!-- Menu content --%>
      <div class="mobile-menu-content p-4">
        {render_slot(@mobile_content)}
      </div>
    </div>
    """
  end

  defp show_mobile_menu(id) do
    JS.add_class("open", to: "##{id}-hamburger")
    |> JS.remove_class("opacity-0 invisible pointer-events-none",
      to: "##{id}-overlay"
    )
    |> JS.add_class("opacity-100 visible", to: "##{id}-overlay")
    |> JS.remove_class("-translate-x-full", to: "##{id}")
    |> JS.add_class("translate-x-0", to: "##{id}")
    |> JS.remove_attribute("inert", to: "##{id}")
    |> JS.set_attribute({"aria-expanded", "true"}, to: "##{id}-button")
    |> JS.add_class("overflow-hidden", to: "body")
  end

  @doc """
  Closes the slide-in mobile menu created by `hamburger_menu/1` for the given `id`
  (the `toggle_id` passed to the component).

  Chain with `|>` when composing other `Phoenix.LiveView.JS` commands on the same click.
  """
  def hide_mobile_menu(id) when is_binary(id) do
    JS.remove_class("open", to: "##{id}-hamburger")
    |> JS.remove_class("opacity-100 visible", to: "##{id}-overlay")
    |> JS.add_class("opacity-0 invisible pointer-events-none",
      to: "##{id}-overlay"
    )
    |> JS.add_class("-translate-x-full", to: "##{id}")
    |> JS.remove_class("translate-x-0", to: "##{id}")
    |> JS.set_attribute({"inert", ""}, to: "##{id}")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "##{id}-button")
    |> JS.remove_class("overflow-hidden", to: "body")
  end

  @doc """
  Circular numbered marker for ordered steps and indexed rows.

  Used for checkout "what happens next" lists and guest index circles.
  Pass an avatar or icon in the slot when the marker is a person instead of a number.

  ## Examples

      <.numbered_badge>1</.numbered_badge>
      <.numbered_badge size={:md} tone={:success}>2</.numbered_badge>
      <.numbered_badge tone={:solid}>1</.numbered_badge>
      <.numbered_badge tone={:teal}>2</.numbered_badge>
  """
  attr :id, :string, default: nil

  attr :size, :atom,
    default: :sm,
    values: [:sm, :md],
    doc: ":sm is 24px (step lists); :md is 32px (guest rows)"

  attr :tone, :atom,
    default: :info,
    values: [:info, :success, :solid, :teal],
    doc:
      ":info is blue (adults / default); :success is green (children); :solid is filled blue (Tahoe booking steps); :teal is filled teal (Clear Lake booking steps)"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the marker"

  attr :rest, :global
  slot :inner_block, required: true

  def numbered_badge(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "inline-flex shrink-0 items-center justify-center rounded-full font-bold overflow-hidden",
        numbered_badge_size_class(@size),
        numbered_badge_tone_class(@tone),
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp numbered_badge_size_class(:sm), do: "w-6 h-6 text-xs"
  defp numbered_badge_size_class(:md), do: "w-8 h-8 text-sm"

  defp numbered_badge_tone_class(:info), do: "bg-blue-100 text-blue-600"
  defp numbered_badge_tone_class(:success), do: "bg-green-100 text-green-600"
  defp numbered_badge_tone_class(:solid), do: "bg-blue-600 text-white"
  defp numbered_badge_tone_class(:teal), do: "bg-teal-600 text-white"

  @doc """
  Numbered "what happens next" list with circular step markers.

  Step numbers are assigned in slot order (1-based). Hide unused steps with
  `:if` on `<:step>` so remaining items stay sequentially numbered.

  ## Examples

      <.step_list id="checkout-next-steps">
        <:step>Enter guest names</:step>
        <:step>Pay to confirm your dates</:step>
      </.step_list>
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the list"

  attr :rest, :global, include: ~w(aria-labelledby)
  slot :step, required: true

  def step_list(assigns) do
    ~H"""
    <ol
      id={@id}
      class={["list-none space-y-3 text-sm text-zinc-600", @class]}
      {@rest}
    >
      <li
        :for={{step, index} <- Enum.with_index(@step, 1)}
        id={@id && "#{@id}-step-#{index}"}
        class="flex items-start gap-3"
      >
        <.numbered_badge>{index}</.numbered_badge>
        <span>{render_slot(step)}</span>
      </li>
    </ol>
    """
  end

  @doc """
  Numbered section heading for multi-step booking forms.

  Uses `numbered_badge/1` with a filled accent matching the property
  (`:blue` for Tahoe, `:teal` for Clear Lake). Extra title content (counts,
  hints) can go in the inner block.

  ## Examples

      <.step_heading step={1} class="mb-4">Choose Booking Type</.step_heading>
      <.step_heading step={2} accent={:teal}>Select Dates</.step_heading>
  """
  attr :id, :string, default: nil
  attr :step, :integer, required: true

  attr :accent, :atom,
    default: :blue,
    values: [:blue, :teal],
    doc: ":blue for Tahoe; :teal for Clear Lake"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the heading (e.g. `mb-4`)"

  slot :inner_block, required: true

  def step_heading(assigns) do
    ~H"""
    <h2
      id={@id}
      class={["text-lg flex items-center gap-2 type-subhead", @class]}
    >
      <.numbered_badge tone={step_heading_tone(@accent)}>{@step}</.numbered_badge>
      {render_slot(@inner_block)}
    </h2>
    """
  end

  defp step_heading_tone(:blue), do: :solid
  defp step_heading_tone(:teal), do: :teal

  attr :type, :string, default: "default"
  attr :class, :string, default: ""
  slot :inner_block, required: true

  def badge(assigns) do
    assigns = assign(assigns, :type, to_string(assigns.type))

    ~H"""
    <span class={[
      "inline-block text-xs font-medium me-2 px-2 py-1 rounded-sm whitespace-nowrap #{@class}",
      @type == "sky" && "bg-sky-100 text-sky-800",
      @type == "green" && "bg-green-100 text-green-800",
      @type == "yellow" && "bg-yellow-100 text-yellow-800",
      @type == "orange" && "bg-orange-100 text-orange-800",
      @type == "red" && "bg-red-100 text-red-800",
      @type == "violet" && "bg-violet-100 text-violet-800",
      @type == "dark" && "bg-zinc-100 text-zinc-800",
      @type == "zinc" && "bg-zinc-100 text-zinc-800",
      @type == "default" && "bg-blue-100 text-blue-800"
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :class, :string, default: nil
  attr :tooltip_text, :string, required: true

  attr :max_width, :string,
    default: "max-w-xl",
    doc:
      "Maximum width class (e.g., max-w-xs, max-w-sm, max-w-md, max-w-lg, max-w-xl, max-w-2xl, max-w-3xl, max-w-4xl)"

  attr :text_align, :string,
    default: "text-center",
    values: ~w(text-left text-center text-right),
    doc: "Text alignment for the tooltip content"

  slot :inner_block, required: true

  @spec tooltip(map()) :: Phoenix.LiveView.Rendered.t()
  def tooltip(assigns) do
    ~H"""
    <div>
      <div class="group relative">
        {render_slot(@inner_block)}
        <span
          role="tooltip"
          class={[
            "absolute transition-opacity mt-10 top-0 left-1/2 transform -translate-x-1/2 duration-200 opacity-0 pointer-events-none z-50 text-xs font-medium text-zinc-100 bg-zinc-900 rounded-md shadow-xs px-4 py-2 block tooltip group-hover:opacity-100 group-hover:pointer-events-auto whitespace-normal",
            @max_width,
            @text_align
          ]}
        >
          {@tooltip_text}
        </span>
      </div>
    </div>
    """
  end

  attr :class, :string, default: nil
  slot :inner_block, required: true
  slot :tooltip_body, required: true

  def tooltip_special(assigns) do
    ~H"""
    <div class="group relative">
      {render_slot(@inner_block)}
      <span
        role="tooltip"
        class="absolute transition-opacity mt-10 top-0 left-1/2 transform -translate-x-1/2 w-80 duration-200 opacity-0 pointer-events-none z-50 text-xs font-medium text-zinc-100 bg-zinc-900 rounded-md shadow-xs px-3 py-2 inline-block text-left tooltip group-hover:opacity-100 group-hover:pointer-events-auto"
      >
        {render_slot(@tooltip_body)}
      </span>
    </div>
    """
  end

  @doc """
  Avatar stack showing who else is currently editing a resource, via `Phoenix.Presence`.

  `editors` is a list of `%{user_id:, name:, avatar_url:}` maps (see
  `YscWeb.Admin.EditingPresence`). Renders nothing when the list is empty.
  """
  attr :editors, :list, required: true

  attr :size, :atom,
    default: :sm,
    values: [:sm, :md],
    doc: ":sm for table rows, :md for editor headers"

  attr :max_shown, :integer, default: 3
  attr :class, :string, default: nil

  def presence_avatars(assigns) do
    ~H"""
    <div
      :if={@editors != []}
      class={["flex items-center -space-x-2 [&>div]:shrink-0", @class]}
    >
      <.tooltip
        :for={editor <- Enum.take(@editors, @max_shown)}
        tooltip_text={"#{editor.name} is editing"}
      >
        <img
          src={editor.avatar_url}
          alt=""
          class={[
            "shrink-0 max-w-none aspect-square rounded-full ring-2 ring-white object-cover",
            @size == :sm && "h-5 w-5",
            @size == :md && "h-7 w-7"
          ]}
        />
      </.tooltip>
      <.tooltip
        :if={length(@editors) > @max_shown}
        tooltip_text={
          @editors |> Enum.drop(@max_shown) |> Enum.map_join(", ", & &1.name)
        }
      >
        <span class={[
          "flex shrink-0 items-center justify-center rounded-full bg-zinc-200 font-semibold text-zinc-700 ring-2 ring-white",
          @size == :sm && "h-5 w-5 text-[9px]",
          @size == :md && "h-7 w-7 text-[10px]"
        ]}>
          +{length(@editors) - @max_shown}
        </span>
      </.tooltip>
    </div>
    """
  end

  @doc """
  Small "Last edited by X · DATE" line for admin editor/listing pages.

  `user` is the resource's `updated_by` (or a fallback owner for
  pre-migration records with no `updated_by_id` yet).

  By default the timestamp is formatted with
  `DateTimeDisplay.format_pacific_datetime_at/1`. Pass `formatter` to keep a
  different date style (e.g. date-only on the newsletter editor).

  Renders nothing when `user` or `at` is nil.

  ## Examples

      <.last_edited_by user={@post.updated_by || @post.author} at={@post.updated_at} />

      <.last_edited_by
        user={@edition.updated_by || @edition.creator}
        at={@edition.updated_at}
        formatter={&DateTimeDisplay.format_utc_date/1}
      />
  """
  attr :user, :any, required: true
  attr :at, :any, required: true

  attr :formatter, :any,
    default: &DateTimeDisplay.format_pacific_datetime_at/1,
    doc: "fun(DateTime.t()) :: String.t()"

  attr :class, :string, default: nil

  def last_edited_by(assigns) do
    ~H"""
    <p :if={@user && @at} class={["text-xs text-zinc-500", @class]}>
      Last edited by
      <span class="font-medium text-zinc-700">
        {Ysc.Accounts.UserDisplay.full_name(@user)}
      </span>
      · {@formatter.(@at)}
    </p>
    """
  end

  attr :event, :any, required: true
  attr :sold_out, :boolean, default: false
  attr :selling_fast, :boolean, default: false

  def event_badge(assigns) do
    assigns =
      assigns
      |> assign(:event, assigns.event)
      |> assign(
        :badges,
        get_event_badges(
          assigns.event,
          assigns.sold_out,
          assigns.selling_fast
        )
      )

    ~H"""
    <div class="flex flex-wrap gap-2">
      <.badge :for={{type, text} <- @badges} type={type} class="text-xs font-medium">
        <.icon
          :if={text == "Going Fast!"}
          name="hero-bolt-solid"
          class="w-3 h-3 inline-block me-0.5 -mt-0.5"
        />
        {text}
      </.badge>
    </div>
    """
  end

  defp get_event_badges(event, sold_out, selling_fast)
       when is_map(event) do
    event
    |> YscWeb.EventBadgeHelpers.exclusive_badge_kinds(
      sold_out: sold_out,
      selling_fast: selling_fast,
      proximity: :days_only,
      include_save_the_date: false
    )
    |> YscWeb.EventBadgeHelpers.to_core_badges()
  end

  defp get_event_badges(_, _, _), do: []

  attr :event, :any, required: true
  attr :class, :string, default: nil
  attr :sold_out, :boolean, default: false
  attr :selling_fast, :boolean, default: false
  attr :variant, :string, default: "default"

  def event_card(assigns) do
    YscWeb.Components.Events.EventCard.event_card(assigns)
  end

  @doc """
  Reservation card for an upcoming or in-progress cabin stay (date stub plus
  details). See `YscWeb.Components.Bookings.BookingCard`.

  ## Examples

      <.booking_card id="booking-1" booking={@booking} />

      <.booking_card
        id="booking-1"
        booking={@booking}
        accent={:teal}
        detail="2 Guests • Day Pass"
      />
  """
  attr :id, :string, required: true
  attr :booking, :map, required: true
  attr :accent, :atom, default: nil, values: [nil, :blue, :emerald, :teal]
  attr :detail, :string, default: nil
  attr :class, :any, default: nil

  def booking_card(assigns) do
    YscWeb.Components.Bookings.BookingCard.booking_card(assigns)
  end

  @doc """
  Add-to-calendar web component for an event.

  Used on event details and ticket QR. Callers still gate visibility
  (upcoming vs past, presence of `start_date`). Pass `light_mode="dark"` on
  dark screens.

  ## Examples

      <.add_to_calendar_button event={@event} />

      <.add_to_calendar_button
        id="ticket-add-to-calendar"
        event={@event}
        light_mode="dark"
      />
  """
  attr :event, :map, required: true
  attr :id, :string, default: nil
  attr :light_mode, :string, default: "bodyScheme"
  attr :class, :any, default: nil

  def add_to_calendar_button(assigns) do
    YscWeb.Components.Events.AddToCalendarButton.add_to_calendar_button(assigns)
  end

  attr :post, :any, required: true
  attr :class, :string, default: nil
  attr :variant, :string, default: "default"

  def news_card(assigns) do
    YscWeb.Components.News.NewsCard.news_card(assigns)
  end

  @doc """
  Multi-step progress indicator. Inactive steps are clickable and send `set-step`.

  One control set (segmented bars) is shared across breakpoints:
  - Mobile: card chrome + current-step title above the bars
  - `sm+`: truncated labels under each segment

  Used by registration, account setup, onboarding, and admin help guides.
  """
  attr :id, :string, default: nil
  attr :active_step, :integer, required: true
  attr :steps, :list, default: []
  attr :class, :string, default: nil

  @spec stepper(map()) :: Phoenix.LiveView.Rendered.t()
  def stepper(assigns) do
    assigns =
      assigns
      |> assign(:step_count, length(assigns.steps))
      |> assign(:active_step_label, Enum.at(assigns.steps, assigns.active_step))

    ~H"""
    <nav
      id={@id}
      aria-label="Progress"
      class={[
        "rounded-xl border border-zinc-200 bg-white px-4 py-3.5 shadow-xs sm:border-0 sm:bg-transparent sm:p-0 sm:shadow-none",
        @class
      ]}
    >
      <div :if={@active_step_label} class="mb-3 sm:hidden">
        <p class="text-xs font-medium leading-5 text-zinc-500">
          Step {@active_step + 1} of {@step_count}
        </p>
        <p class="mt-0.5 text-lg font-semibold leading-7 text-zinc-800 line-clamp-2">
          {@active_step_label}
        </p>
      </div>

      <ol class="flex items-stretch gap-1.5 sm:gap-2">
        <li :for={{label, idx} <- Enum.with_index(@steps)} class="min-w-0 flex-1">
          <button
            type="button"
            phx-click="set-step"
            phx-value-step={idx}
            aria-current={if(idx == @active_step, do: "step")}
            aria-label={"Step #{idx + 1}: #{label}"}
            title={"Step #{idx + 1}: #{label}"}
            class="group block w-full cursor-pointer rounded-sm text-left focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-blue-600 focus-visible:ring-offset-2"
          >
            <span class={[
              "block h-1.5 rounded-full transition-colors duration-200",
              stepper_segment_class(idx, @active_step)
            ]} />
            <span class={[
              "mt-2 hidden items-center gap-1.5 text-xs leading-5 sm:flex",
              stepper_segment_label_class(idx, @active_step)
            ]}>
              <span class="shrink-0 tabular-nums">
                <%= if idx < @active_step do %>
                  <.icon name="hero-check" class="h-3.5 w-3.5 -mt-0.5" />
                <% else %>
                  {idx + 1}.
                <% end %>
              </span>
              <span class="truncate">{label}</span>
            </span>
          </button>
        </li>
      </ol>
    </nav>
    """
  end

  defp stepper_segment_class(idx, active) do
    cond do
      idx == active -> "bg-blue-600"
      idx < active -> "bg-blue-400 group-hover:bg-blue-500"
      true -> "bg-zinc-200 group-hover:bg-zinc-300"
    end
  end

  defp stepper_segment_label_class(idx, active) do
    cond do
      idx == active -> "font-semibold text-blue-800"
      idx < active -> "text-zinc-600 group-hover:text-blue-700"
      true -> "text-zinc-500 group-hover:text-zinc-600"
    end
  end

  attr :class, :string, default: nil
  attr :no_circle, :boolean, default: false
  attr :fetchpriority, :string, default: nil
  attr :width, :integer, required: true
  attr :height, :integer, required: true

  attr :decorative, :boolean,
    default: false,
    doc:
      "Render with an empty `alt` when the surrounding link already has an accessible name (aria-label or visible text)"

  attr :seasonal, :boolean,
    default: true,
    doc:
      "Allow seasonal decoration (a santa hat every December, see `YscWeb.Holiday`). Pass `false` where the plain mark is required"

  @doc """
  The YSC mark. Every December it wears a little santa hat (see
  `YscWeb.Holiday`); the rest of the year it renders exactly as before.
  """
  def ysc_logo(assigns) do
    assigns =
      assign(
        assigns,
        :alt,
        if(assigns.decorative, do: "", else: "The Young Scandinavian Club Logo")
      )

    ~H"""
    <%= if @seasonal and YscWeb.Holiday.december?() do %>
      <span class="santa-logo" data-holiday="santa-hat">
        <.logo_image
          no_circle={@no_circle}
          class={@class}
          alt={@alt}
          width={@width}
          height={@height}
          fetchpriority={@fetchpriority}
        />
        <%!-- Square the size of the logo itself, so the hat's percentages ignore any
             margin the caller put on the image (e.g. `me-3` in the footer) --%>
        <span class="santa-hat-anchor" aria-hidden="true">
          <.santa_hat circle={!@no_circle} />
        </span>
      </span>
    <% else %>
      <.logo_image
        no_circle={@no_circle}
        class={@class}
        alt={@alt}
        width={@width}
        height={@height}
        fetchpriority={@fetchpriority}
      />
    <% end %>
    """
  end

  attr :class, :string, default: nil
  attr :no_circle, :boolean, default: false
  attr :fetchpriority, :string, default: nil
  attr :width, :integer, required: true
  attr :height, :integer, required: true
  attr :alt, :string, required: true

  defp logo_image(assigns) do
    ~H"""
    <picture :if={!@no_circle}>
      <source srcset={~p"/images/ysc_logo.webp"} type="image/webp" />
      <img
        class={["object-contain", @class]}
        src={~p"/images/ysc_logo.png"}
        alt={@alt}
        width={@width}
        height={@height}
        fetchpriority={@fetchpriority}
      />
    </picture>
    <img
      :if={@no_circle}
      class={["object-contain", @class]}
      src={~p"/images/ysc_logo_no_circle.svg"}
      alt={@alt}
      width={@width}
      height={@height}
      fetchpriority={@fetchpriority}
    />
    """
  end

  # A cartoon santa hat perched on the logo's top-right. Positioned and tilted
  # by `.santa-hat` in app.css; the pom-pom gently bobs unless the visitor
  # prefers reduced motion. On the round seal (`circle`) it is tilted further so
  # the brim follows the ring (`.santa-hat--circle`).
  attr :circle, :boolean, default: false

  defp santa_hat(assigns) do
    ~H"""
    <svg
      class={["santa-hat", @circle && "santa-hat--circle"]}
      viewBox="0 0 100 84"
      aria-hidden="true"
      focusable="false"
      xmlns="http://www.w3.org/2000/svg"
    >
      <path
        d="M12 68 C 14 38 34 12 62 10 C 80 9 92 20 93 36 C 85 27 71 29 67 41 C 63 53 70 62 88 68 Z"
        fill="#d12329"
      />
      <path
        d="M23 58 C 26 38 38 24 52 18"
        stroke="#ff7b7b"
        stroke-width="3.5"
        stroke-linecap="round"
        fill="none"
        opacity=".75"
      />
      <rect
        x="3"
        y="58"
        width="88"
        height="20"
        rx="10"
        fill="#fff"
        stroke="#d3dfee"
        stroke-width="1"
      />
      <path
        d="M12 74 Q 47 81 82 74"
        stroke="#dbe7f3"
        stroke-width="2.5"
        stroke-linecap="round"
        fill="none"
      />
      <g class="santa-hat-pom">
        <circle
          cx="92"
          cy="42"
          r="9.5"
          fill="#fff"
          stroke="#d3dfee"
          stroke-width="1"
        />
        <circle cx="89" cy="39" r="3.2" fill="#eef4fb" />
        <path
          d="M85 47 Q 92 52 99 46"
          stroke="#dbe7f3"
          stroke-width="2"
          stroke-linecap="round"
          fill="none"
        />
      </g>
    </svg>
    """
  end

  @doc """
  Home-linked YSC logo used on unauthenticated and focused screens.

  Sign-in, registration, password reset, account setup, error pages, and the
  `Layouts.focus` template all share this 112px mark that navigates home.

  ## Examples

      <.home_logo_link id="login-home-logo" class="py-8" />

      <.home_logo_link id="error-404-home-logo" />
  """
  attr :id, :string, default: "home-logo-link"

  attr :class, :any,
    default: nil,
    doc: "Extra classes on the link (e.g. `py-8` for auth pages)"

  def home_logo_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={~p"/"}
      class={[
        "flex items-center justify-center hover:opacity-80 transition duration-200 ease-in-out",
        @class
      ]}
      aria-label="Young Scandinavians Club home"
    >
      <.ysc_logo
        class="h-28"
        width={112}
        height={112}
        fetchpriority="high"
        decorative
      />
    </.link>
    """
  end

  @doc """
  Narrow centered column for unauthenticated auth screens.

  Sign-in, forgot/reset password, and the admin-app mobile handoff share this
  `max-w-sm` column with the home-linked YSC logo above the form. Keep
  registration (`max-w-xl` + `p-8` logo), account setup, and passkey
  registration (`py-10`, no logo) on their own chrome. HTML 404/500 pages use
  `error_page/1`.

  `logo_id` is the existing DOM id on the home logo link — LiveView and
  controller tests assert those ids.

  ## Examples

      <.auth_panel logo_id="login-home-logo">
        <.header class="text-center">Sign in to your YSC account</.header>
        ...
      </.auth_panel>
  """
  attr :id, :string,
    default: nil,
    doc: "Optional DOM id on the column wrapper"

  attr :logo_id, :string,
    required: true,
    doc: "DOM id forwarded to `home_logo_link/1`"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the column"

  slot :inner_block, required: true

  def auth_panel(assigns) do
    ~H"""
    <div id={@id} class={["max-w-sm mx-auto py-4 px-4", @class]}>
      <.home_logo_link id={@logo_id} class="py-8" />
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Photo-hero HTML error page with a top-left home logo and a home action.

  The 404 and 500 templates share this full-viewport layout (background, copy,
  and illustration differ). Keep the surrounding document chrome on
  `Layouts.error`, and keep auth screens on `auth_panel/1`.

  `logo_id` is the existing DOM id on the home logo link — controller tests
  assert those ids.

  ## Examples

      <.error_page
        logo_id="error-404-home-logo"
        status={404}
        title="Page not found"
        class="bg-[#fcf9ec]"
        image={~p"/images/lost_tomte.webp"}
        image_alt="404 Lost Tomte"
      >
        The page you're looking for doesn't exist or has been moved.
      </.error_page>
  """
  attr :id, :string,
    default: nil,
    doc: "Optional DOM id on the page wrapper"

  attr :logo_id, :string,
    required: true,
    doc: "DOM id forwarded to `home_logo_link/1`"

  attr :status, :integer,
    required: true,
    doc: "HTTP status shown as the display heading (404 or 500)"

  attr :title, :string, required: true

  attr :class, :any,
    default: nil,
    doc: "Background (and any extra) classes on the page wrapper"

  attr :image, :string, required: true

  attr :image_alt, :string, required: true

  slot :inner_block, required: true, doc: "Supporting copy under the title"

  def error_page(assigns) do
    ~H"""
    <div id={@id} class={["w-full h-full", @class]}>
      <div class="absolute top-5 left-5 z-10">
        <.home_logo_link id={@logo_id} />
      </div>
      <div class="min-h-screen flex items-center justify-center px-4">
        <div class="max-w-5xl w-full flex flex-col md:flex-row items-center gap-7 md:gap-12">
          <div class="flex-1 text-center md:text-left">
            <h1 class="text-5xl md:text-6xl text-zinc-900 mb-4 type-display">
              {@status}
            </h1>
            <h2 class="text-2xl md:text-3xl text-zinc-800 mb-3 type-title">
              {@title}
            </h2>
            <p class="text-lg text-zinc-600 mb-6">
              {render_slot(@inner_block)}
            </p>
            <.link
              navigate={~p"/"}
              class="inline-block px-6 py-3 bg-zinc-900 text-white rounded-lg hover:bg-zinc-800 transition duration-200 ease-in-out font-semibold"
            >
              <.icon name="hero-arrow-left-solid" class="w-5 h-5 -mt-0.5 me-2" />
              Go back home
            </.link>
          </div>
          <div class="flex-1 flex items-center justify-center">
            <img
              src={@image}
              alt={@image_alt}
              class="w-full max-w-4xl h-auto object-contain"
            />
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Centered public page for unsubscribing from an email list via a token link.

  Shared by the newsletter and event-notification unsubscribe LiveViews.
  Three states:

    * Recipient still subscribed — title, email, unsubscribe button
    * Already unsubscribed — confirmation and a home link
    * Missing/invalid token (`email` nil or blank) — "link no longer works" and contact

  Keep token verification and the unsubscribe side-effect in the LiveView.

  ## Examples

      <.unsubscribe_page
        id="newsletter-unsubscribe-page"
        email={@subscriber && @subscriber.email}
        unsubscribed={@unsubscribed}
        subscribed_title="Unsubscribe from our newsletter"
        subscribed_action="our newsletter"
        unsubscribed_body="You will no longer receive our newsletter. You can sign up again anytime from our home page."
        still_receive="our newsletter"
      />
  """
  attr :id, :string, required: true

  attr :email, :string,
    default: nil,
    doc:
      "Recipient email when the token resolved; omit or nil for the invalid-link state"

  attr :unsubscribed, :boolean, required: true

  attr :subscribed_title, :string, required: true

  attr :subscribed_action, :string,
    required: true,
    doc: "Phrase after \"stop receiving\", e.g. `our newsletter`"

  attr :unsubscribed_body, :string, required: true

  attr :still_receive, :string,
    required: true,
    doc: "Phrase after \"If you still receive\" on the invalid-link state"

  attr :unsubscribe_event, :string,
    default: "unsubscribe",
    doc: "LiveView event name for the unsubscribe button"

  attr :unsubscribed_next_href, :string,
    default: nil,
    doc: "Optional path after unsubscribe, e.g. Notifications"

  attr :unsubscribed_next_label, :string,
    default: nil,
    doc: "Label for the optional post-unsubscribe link"

  def unsubscribe_page(assigns) do
    recipient? = present_unsubscribe_email?(assigns.email)

    assigns =
      assign(assigns,
        recipient?: recipient?,
        show_unsubscribe?: recipient? and not assigns.unsubscribed
      )

    ~H"""
    <div class="py-16 lg:py-24 max-w-xl mx-auto px-4" id={@id}>
      <div class="text-center">
        <h1 :if={@show_unsubscribe?} class="text-2xl text-zinc-900 type-display">
          {@subscribed_title}
        </h1>
        <h1
          :if={@recipient? && @unsubscribed}
          class="text-2xl text-zinc-900 type-display"
        >
          You have been unsubscribed
        </h1>
        <h1 :if={!@recipient?} class="text-2xl text-zinc-900 type-display">
          This link no longer works
        </h1>

        <p :if={@show_unsubscribe?} class="mt-4 text-zinc-600">
          You are subscribed as <strong>{@email}</strong>. Click below to stop receiving {@subscribed_action}.
        </p>

        <p :if={@recipient? && @unsubscribed} class="mt-4 text-zinc-600">
          {@unsubscribed_body}
        </p>

        <p :if={!@recipient?} class="mt-4 text-zinc-600">
          This link does not work. It may be outdated or mistyped. If you still receive {@still_receive}, email
          <.link
            href="mailto:info@ysc.org"
            class="text-blue-600 hover:underline font-semibold"
          >
            info@ysc.org
          </.link>
          with the address you want removed and we will unsubscribe you manually.
        </p>

        <.button
          :if={@show_unsubscribe?}
          id={"#{@id}-button"}
          phx-click={@unsubscribe_event}
          class="mt-8"
        >
          Unsubscribe
        </.button>

        <div
          :if={!@show_unsubscribe?}
          class="mt-8 flex flex-col items-center gap-4"
        >
          <.link
            :if={
              @recipient? && @unsubscribed && @unsubscribed_next_href &&
                @unsubscribed_next_label
            }
            id={"#{@id}-settings"}
            href={@unsubscribed_next_href}
            class="text-blue-600 hover:underline font-semibold"
          >
            {@unsubscribed_next_label}
          </.link>
          <.link id={"#{@id}-home"} navigate={~p"/"} class="inline-block">
            <.button>Return to home</.button>
          </.link>
        </div>
      </div>
    </div>
    """
  end

  defp present_unsubscribe_email?(email) when is_binary(email),
    do: String.trim(email) != ""

  defp present_unsubscribe_email?(_), do: false

  attr :viking, :integer, default: 4
  attr :title, :string, default: "Looks like this page is empty"
  attr :suggestion, :string, default: nil

  def empty_viking_state(assigns) do
    ~H"""
    <div class="text-center justify-center items-center w-full">
      <img
        class={[
          "w-60 mx-auto",
          Enum.member?([2, 4], @viking) && "rounded-full"
        ]}
        src={"/images/vikings/small/viking_#{@viking}.png"}
        alt="Looks like this page is empty"
      />
      <.header class="pt-8">
        {@title}
        <:subtitle>{@suggestion}</:subtitle>
      </.header>
    </div>
    """
  end

  attr :user, :any,
    default: nil,
    doc:
      "User struct or map; when provided, derives email/user_id/country/avatar_url automatically"

  attr :email, :string, default: nil
  attr :user_id, :string, default: nil
  attr :country, :string, default: nil
  attr :class, :string, default: ""
  attr :avatar_url, :string, default: nil

  attr :size, :atom,
    default: :profile,
    doc: "Avatar size variant (:thumb, :profile, :large)"

  def user_avatar_image(assigns) do
    user_avatar_identity(Map.put(assigns, :variant, :badge))
  end

  @doc """
  Returns ordered flag hex colors for a Nordic country code (falls back to Sweden).
  """
  def country_flag_colors(country) when is_binary(country) do
    case normalize_nordic_country_code(country) do
      "SE" -> ["#006AA7", "#FECC00"]
      "NO" -> ["#BA0C2F", "#FFFFFF", "#00205B"]
      "DK" -> ["#C8102E", "#FFFFFF"]
      "FI" -> ["#003580", "#FFFFFF"]
      "IS" -> ["#02529C", "#FFFFFF", "#DC1E35"]
      _ -> country_flag_colors("SE")
    end
  end

  def country_flag_colors(_), do: country_flag_colors("SE")

  attr :user, :any,
    default: nil,
    doc:
      "User struct or map; when provided, derives email/user_id/country/avatar_url automatically"

  attr :email, :string, default: nil
  attr :user_id, :string, default: nil
  attr :country, :string, default: nil
  attr :class, :string, default: ""
  attr :avatar_url, :string, default: nil

  attr :size, :atom,
    default: :profile,
    doc: "Avatar size variant (:thumb, :profile, :large)"

  attr :variant, :atom,
    default: :badge,
    values: [:ring, :badge, :peek],
    doc:
      "Identity treatment: flag-color ring, corner badge, or rounded-square flag peek"

  def user_avatar_identity(assigns) do
    assigns = derive_avatar_assigns(assigns)

    country = normalize_nordic_country_code(assigns[:country] || "SE")
    assigns = assign(assigns, :country, country)

    assigns =
      assigns
      |> assign(:full_path, resolve_user_avatar_src(assigns))
      |> assign(:flag_path, country_flag_image_path(country))
      |> assign(:ring_gradient, country_flag_ring_gradient(country))

    ~H"""
    <%= case @variant do %>
      <% :ring -> %>
        <div
          class={[
            "avatar-identity-ring inline-flex rounded-full p-[2px] shrink-0",
            @class
          ]}
          style={"background: #{@ring_gradient};"}
        >
          <div class="rounded-full overflow-hidden bg-white w-full h-full">
            <img
              class="w-full h-full object-cover"
              src={@full_path}
              loading="lazy"
              alt="User avatar"
            />
          </div>
        </div>
      <% :badge -> %>
        <div class={["relative inline-flex shrink-0", @class]}>
          <img
            class="w-full h-full rounded-full object-cover"
            src={@full_path}
            loading="lazy"
            alt="User avatar"
          />
          <span
            class="avatar-identity-badge absolute -bottom-0.5 -right-0.5 w-[30%] min-w-[0.65rem] aspect-square rounded-full overflow-hidden ring-2 ring-white shadow-xs"
            aria-hidden="true"
          >
            <img
              class="w-full h-full object-cover"
              src={@flag_path}
              alt=""
            />
          </span>
        </div>
      <% :peek -> %>
        <div class={["avatar-identity-peek relative inline-flex shrink-0", @class]}>
          <div
            class="absolute inset-y-0 right-0 w-[18%] rounded-r-md overflow-hidden"
            aria-hidden="true"
          >
            <img class="h-full w-full object-cover" src={@flag_path} alt="" />
          </div>
          <div class="absolute inset-0 right-[12%] rounded-xl overflow-hidden shadow-xs ring-1 ring-white/80">
            <img
              class="w-full h-full object-cover"
              src={@full_path}
              loading="lazy"
              alt="User avatar"
            />
          </div>
        </div>
    <% end %>
    """
  end

  defp resolve_user_avatar_src(assigns) do
    if is_binary(assigns[:avatar_url]) and assigns[:avatar_url] != "" do
      assigns[:avatar_url]
    else
      user_id = assigns[:user_id] || "0"
      country = assigns[:country] || "SE"

      image_id =
        user_id
        |> String.replace(~r/[^\d]/, "")
        |> then(fn s -> if s == "", do: "0", else: s end)
        |> String.to_integer()
        |> rem(2)

      default_avatar_path(country, image_id)
    end
  end

  defp normalize_nordic_country_code(country) when is_binary(country) do
    country |> String.trim() |> String.upcase() |> String.slice(0, 2)
  end

  defp normalize_nordic_country_code(_), do: "SE"

  defp country_flag_image_path(country) do
    code = country |> normalize_nordic_country_code() |> String.downcase()
    "/images/flagicons/flags/1x1/#{code}.svg"
  end

  defp country_flag_ring_gradient(country) do
    colors = country_flag_colors(country)
    count = length(colors)

    stops =
      colors
      |> Enum.with_index()
      |> Enum.map_join(", ", fn {color, index} ->
        start_pct = Float.round(index / count * 100, 2)
        end_pct = Float.round((index + 1) / count * 100, 2)
        "#{color} #{start_pct}% #{end_pct}%"
      end)

    "conic-gradient(from 135deg, #{stops})"
  end

  defp derive_avatar_assigns(%{user: user} = assigns) when not is_nil(user) do
    assigns
    |> assign(:email, Map.get(user, :email))
    |> assign(:user_id, to_string(Map.get(user, :id, "0")))
    |> assign(:country, Map.get(user, :most_connected_country, "SE"))
    |> assign(
      :avatar_url,
      assigns[:avatar_url] ||
        Ysc.Avatars.resolve_user_avatar_url(user, assigns[:size] || :profile)
    )
  end

  defp derive_avatar_assigns(assigns), do: assigns

  defp default_avatar_path("DK", 0),
    do: ~p"/images/default_avatars/denmark_flag.webp"

  defp default_avatar_path("DK", 1),
    do: ~p"/images/default_avatars/denmark_houses.webp"

  defp default_avatar_path("FI", 0),
    do: ~p"/images/default_avatars/finland_flag.webp"

  defp default_avatar_path("FI", 1),
    do: ~p"/images/default_avatars/finland_house.webp"

  defp default_avatar_path("IS", 0),
    do: ~p"/images/default_avatars/iceland_flag.webp"

  defp default_avatar_path("IS", 1),
    do: ~p"/images/default_avatars/iceland_landscape.webp"

  defp default_avatar_path("NO", 0),
    do: ~p"/images/default_avatars/norway_flag.webp"

  defp default_avatar_path("NO", 1),
    do: ~p"/images/default_avatars/norway_fjord.webp"

  defp default_avatar_path("SE", 0),
    do: ~p"/images/default_avatars/sweden_flag.webp"

  defp default_avatar_path("SE", 1),
    do: ~p"/images/default_avatars/sweden_houses.webp"

  defp default_avatar_path(_, image_id), do: default_avatar_path("SE", image_id)

  attr :color, :string, default: "blue"
  slot :inner_block, required: true

  def alert_box(assigns) do
    ~H"""
    <div
      class={"flex p-4 mb-4 text-sm text-#{@color}-800 rounded-sm bg-#{@color}-50 border border-#{@color}-100"}
      role="alert"
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Centered loading row (spinner + label) for async-loaded sections and modals.

  Uses the standard hero refresh icon with `animate-spin`. Override vertical padding
  via `class` when the default `py-8` is too tight (e.g. modal bodies often use `py-12`).
  Announces itself to screen readers via `role="status"` / `aria-live="polite"`.

  Prefer `<.skeleton_block>` (or a shape-aware skeleton) instead when the loaded
  content's layout is predictable — skeletons reduce perceived loading time and avoid
  layout shift. Reach for `async_section_loader` for short, unpredictable-shape gaps.

  ## Examples

      <.async_section_loader :if={@passkeys_loading} id="passkeys-loading" label="Loading passkeys..." />

      <.async_section_loader label="Loading your payment methods..." class="py-12" />
  """
  attr :id, :string, default: nil
  attr :label, :string, required: true

  attr :class, :any,
    default: "py-8",
    doc:
      "Tailwind utilities merged with the flex row (default vertical padding is py-8)"

  def async_section_loader(assigns) do
    ~H"""
    <div
      id={@id}
      class={["flex items-center justify-center", @class]}
      role="status"
      aria-live="polite"
    >
      <.icon
        name="hero-arrow-path"
        class="w-6 h-6 shrink-0 text-blue-600 animate-spin"
        aria-hidden="true"
      />
      <span class="ml-3 text-zinc-600 text-sm">{@label}</span>
    </div>
    """
  end

  @doc """
  Inline autosave status for draft editors (posts, newsletters, expense reports).

  Shows a spinning "Saving…" while a write is in flight. After a successful save,
  shows `saved_label` when `saved?` is true, or "Saved {time}" from `saved_at`.
  Hidden entirely when `readonly?` is true.

  ## Examples

      <.autosave_status id="post-editor-autosave-status" saving?={@saving?} />

      <.autosave_status
        id="newsletter-editor-autosave-status"
        saving?={@saving?}
        saved_at={@last_saved_at}
        readonly?={@readonly?}
      />

      <.autosave_status
        id="expense-report-autosave-status"
        saving?={@draft_status == :saving}
        saved?={@draft_status == :saved}
        saved_label="All changes saved"
        idle_label="Draft not started"
        class="mb-3"
      />
  """
  attr :id, :string, default: nil
  attr :saving?, :boolean, required: true
  attr :saved?, :boolean, default: false

  attr :saved_at, :any,
    default: nil,
    doc: "UTC DateTime of the last successful save"

  attr :saved_label, :string,
    default: nil,
    doc: "Confirmation copy when `saved?` is true (e.g. \"All changes saved\")"

  attr :idle_label, :string,
    default: nil,
    doc: "Screen-reader-only copy while nothing has been saved yet"

  attr :readonly?, :boolean, default: false

  attr :size, :atom,
    default: :xs,
    values: [:xs, :sm],
    doc:
      "Type size. `:sm` matches the post editor header; `:xs` is the default toolbar size"

  attr :class, :any, default: nil

  def autosave_status(assigns) do
    assigns =
      assigns
      |> assign(:saved_text, autosave_saved_text(assigns))
      |> assign(:size_class, autosave_size_class(assigns.size))

    ~H"""
    <p
      :if={!@readonly?}
      id={@id}
      class={[
        "inline-flex shrink-0 items-center gap-1.5 h-4",
        @size_class,
        @class
      ]}
      role="status"
      aria-live="polite"
    >
      <%= cond do %>
        <% @saving? -> %>
          <.icon
            name="hero-arrow-path"
            class="w-3.5 h-3.5 shrink-0 animate-spin"
          /> Saving…
        <% @saved_text -> %>
          <%= if @saved_label || @saved? do %>
            <.icon name="hero-check" class="w-3.5 h-3.5 shrink-0 text-green-600" />
          <% else %>
            <span class="w-1.5 h-1.5 rounded-full bg-emerald-400 shrink-0"></span>
          <% end %>
          {@saved_text}
        <% true -> %>
          <span :if={@idle_label} class="sr-only">{@idle_label}</span>
      <% end %>
    </p>
    """
  end

  defp autosave_size_class(:sm), do: "text-sm text-zinc-600"
  defp autosave_size_class(:xs), do: "text-xs text-zinc-500"

  defp autosave_saved_text(%{saving?: true}), do: nil

  defp autosave_saved_text(%{saved?: true, saved_label: label})
       when is_binary(label) and label != "",
       do: label

  defp autosave_saved_text(%{saved?: true}), do: "Saved"

  defp autosave_saved_text(%{saved_at: %DateTime{} = saved_at}) do
    "Saved #{Calendar.strftime(saved_at, "%I:%M %p")}"
  end

  defp autosave_saved_text(_), do: nil

  @doc """
  Generic shimmer placeholder block for skeleton loading layouts.

  Combine with Tailwind sizing/spacing/color classes via `class` to match the shape
  of the content that will replace it once loaded. Building block for the more
  specific skeleton components below (`ticket_order_card_skeleton/1`,
  `payment_summary_skeleton/1`, `admin_table_skeleton/1`, etc).

  ## Examples

      <.skeleton_block class="h-4 w-1/3 rounded-sm" />
      <.skeleton_block class="h-20 w-20 rounded-lg bg-zinc-700" />
  """
  attr :class, :any, default: "h-4 rounded-sm"

  def skeleton_block(assigns) do
    ~H"""
    <div class={["skeleton-shimmer bg-zinc-200/70", @class]} aria-hidden="true" />
    """
  end

  @doc """
  Skeleton placeholder mimicking a ticket-order card (badge/order-ref row, title,
  meta row). Reuse while ticket orders are streamed in asynchronously.

  ## Examples

      <div :for={_ <- 1..2}><.ticket_order_card_skeleton /></div>
  """
  attr :class, :any, default: nil
  attr :announce?, :boolean, default: true

  def ticket_order_card_skeleton(assigns) do
    ~H"""
    <div
      class={["bg-white border border-zinc-200 rounded-2xl p-8", @class]}
      role={@announce? && "status"}
      aria-label={@announce? && "Loading ticket order"}
    >
      <span :if={@announce?} class="sr-only">Loading ticket order…</span>
      <div class="flex justify-between items-start mb-6">
        <.skeleton_block class="h-5 w-20 rounded-full" />
        <.skeleton_block class="h-3 w-24 rounded-sm" />
      </div>
      <.skeleton_block class="h-7 w-3/4 rounded-sm mb-3" />
      <div class="flex gap-4">
        <.skeleton_block class="h-4 w-32 rounded-sm" />
        <.skeleton_block class="h-4 w-24 rounded-sm" />
      </div>
    </div>
    """
  end

  @doc """
  Skeleton placeholder for table/list pages: a borderless desktop table (header
  row + row dividers, matching Flop admin lists) and bordered shimmer cards for
  the mobile stack.

  Pair with `<div :if={@meta}>` (or equivalent) for the loaded table/card content.

  ## Examples

      <.table_skeleton :if={is_nil(@meta)} rows={8} columns={5} />
  """
  attr :id, :string, default: nil

  attr :rows, :integer,
    default: 6,
    doc: "Number of shimmer rows/cards to render"

  attr :columns, :integer,
    default: 4,
    doc: "Number of shimmer cells per desktop row"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the outer container"

  attr :announce?, :boolean,
    default: true,
    doc: "When false, suppresses internal status live-region announcement"

  def table_skeleton(assigns) do
    ~H"""
    <div
      id={@id}
      class={@class}
      role={@announce? && "status"}
      aria-live={@announce? && "polite"}
    >
      <span :if={@announce?} class="sr-only">Loading…</span>
      <%!-- Desktop: borderless table with header + row dividers (matches Flop admin lists) --%>
      <div class="hidden md:block w-full">
        <div class="flex items-center gap-6 px-6 py-3 bg-zinc-50">
          <div :for={_col <- 1..@columns} class="flex-1 min-w-0">
            <.skeleton_block class="h-3 w-16 rounded-sm" />
          </div>
        </div>
        <div
          :for={_row <- 1..@rows}
          class="flex items-center gap-6 px-6 py-3 border-b border-zinc-100"
        >
          <.skeleton_block :for={_col <- 1..@columns} class="h-4 flex-1 rounded-sm" />
        </div>
      </div>
      <%!-- Mobile: bordered cards matching the stacked list layout --%>
      <div class="md:hidden space-y-4">
        <div
          :for={_row <- 1..min(@rows, 4)}
          class="bg-white rounded-lg border border-zinc-200 p-4 space-y-3"
        >
          <.skeleton_block class="h-4 w-2/3 rounded-sm" />
          <.skeleton_block class="h-3 w-1/3 rounded-sm" />
          <div class="flex items-center gap-2 pt-1">
            <.skeleton_block class="h-5 w-16 rounded-full" />
            <.skeleton_block class="h-5 w-20 rounded-full" />
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Skeleton placeholder mimicking the payment summary receipt card used on
  order/booking confirmation and checkout pages (eyebrow heading, a couple of
  line items, then the ruled total row).

  ## Examples

      <.payment_summary_skeleton :if={!@async_data_loaded} />
  """
  attr :class, :any, default: nil
  attr :announce?, :boolean, default: true

  def payment_summary_skeleton(assigns) do
    ~H"""
    <div
      class={["rounded-xl p-6 border border-zinc-200 bg-zinc-50/70", @class]}
      role={@announce? && "status"}
      aria-label={@announce? && "Loading payment summary"}
    >
      <span :if={@announce?} class="sr-only">Loading payment summary…</span>
      <div class="mb-5 flex h-4 items-center">
        <.skeleton_block class="h-3 w-32 rounded-sm" />
      </div>
      <div class="space-y-3">
        <div :for={_ <- 1..2} class="flex h-5 items-center justify-between">
          <.skeleton_block class="h-4 w-24 rounded-sm" />
          <.skeleton_block class="h-4 w-20 rounded-sm" />
        </div>
        <div class="flex items-center justify-between border-t border-zinc-200 pt-4">
          <.skeleton_block class="h-5 w-24 rounded-sm" />
          <.skeleton_block class="h-6 w-20 rounded-sm" />
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Status header shared by ticket order confirmation and cabin booking receipt.

  Success uses a green check; cancelled uses a red X. The inner block is the
  supporting copy under the title. Pair with `confirmation_header_skeleton/1`
  for the loading state.

  ## Examples

      <.confirmation_header
        id="order-confirmation-header"
        variant={:success}
        eyebrow="Order Confirmed"
        title="See you at the event, Astrid!"
        reference_label="Order number"
        reference={@ticket_order.reference_id}
      >
        Your tickets for <strong>{@event.title}</strong> are confirmed.
      </.confirmation_header>

      <.confirmation_header
        variant={:cancelled}
        eyebrow="Booking Cancelled"
        title="Booking Cancelled"
        reference_label="Booking Reference"
        reference={@booking.reference_id}
      >
        Your booking at <strong>Lake Tahoe Cabin</strong>
        has been cancelled.
      </.confirmation_header>
  """
  attr :id, :string, default: nil

  attr :variant, :atom,
    default: :success,
    values: [:success, :cancelled]

  attr :eyebrow, :string, required: true
  attr :title, :string, required: true
  attr :reference_label, :string, required: true
  attr :reference, :any, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def confirmation_header(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "mb-10 flex flex-col md:flex-row md:items-end justify-between gap-4 border-b border-zinc-200 pb-8",
        @class
      ]}
    >
      <div>
        <div class={[
          "flex items-center gap-2 mb-2",
          @variant == :cancelled && "text-red-600",
          @variant == :success && "text-green-600"
        ]}>
          <.icon
            name={
              if(@variant == :cancelled,
                do: "hero-x-circle",
                else: "hero-check-circle-solid"
              )
            }
            class="w-6 h-6"
          />
          <span class="text-sm type-eyebrow">
            {@eyebrow}
          </span>
        </div>
        <h1 class="text-3xl md:text-4xl text-zinc-900 type-display">
          {@title}
        </h1>
        <p class="text-zinc-500 mt-2 text-lg">
          {render_slot(@inner_block)}
        </p>
      </div>
      <div class="text-left md:text-right">
        <p class="text-xs text-zinc-500 type-eyebrow">
          {@reference_label}
        </p>
        <p class="font-mono text-lg font-semibold text-zinc-900 whitespace-nowrap">
          {@reference}
        </p>
      </div>
    </div>
    """
  end

  @doc """
  Skeleton for `confirmation_header/1`: status eyebrow with its icon, headline,
  one-line summary, and the reference number on the right.

  ## Examples

      <.confirmation_header_skeleton />
  """
  attr :class, :any, default: nil

  def confirmation_header_skeleton(assigns) do
    ~H"""
    <div class={[
      "mb-10 flex flex-col md:flex-row md:items-end justify-between gap-4 border-b border-zinc-200 pb-8",
      @class
    ]}>
      <div class="min-w-0 max-w-full">
        <div class="mb-2 flex h-6 items-center gap-2">
          <.skeleton_block class="h-6 w-6 rounded-full" />
          <.skeleton_block class="h-3.5 w-32 rounded-sm" />
        </div>
        <div class="flex h-9 items-center md:h-10">
          <.skeleton_block class="h-7 w-80 max-w-full rounded-sm md:h-8" />
        </div>
        <div class="mt-2 flex h-7 items-center">
          <.skeleton_block class="h-5 w-96 max-w-full rounded-sm" />
        </div>
      </div>
      <div class="text-left md:text-right">
        <div class="flex h-4 items-center md:justify-end">
          <.skeleton_block class="h-3 w-28 rounded-sm" />
        </div>
        <div class="flex h-7 items-center md:justify-end">
          <.skeleton_block class="h-5 w-24 rounded-sm" />
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Cover photo above a hairline-divided strip of labelled stats.

  Used on ticket order confirmation, cabin booking receipt, and checkout.
  Put the photo (or fallback) in `:cover` and `labeled_value/1` cells in
  the inner block. Pair with `stat_strip_card_skeleton/1` for loading.

  When `cancelled?` is true, the card is muted and a "Cancelled" overlay
  sits on the cover — the booking receipt cancelled state.

  ## Examples

      <.stat_strip_card id="checkout-booking-summary" cover_class="h-40">
        <:cover>
          <img src={@thumbnail} alt="Tahoe Cabin" class="object-cover h-full w-full" />
        </:cover>
        <.labeled_value label="Cabin" class="bg-zinc-50 p-5">Tahoe Cabin</.labeled_value>
      </.stat_strip_card>

      <.stat_strip_card cancelled?>
        <:cover>
          <img src={@thumbnail} alt="Tahoe Cabin" class="object-cover h-full w-full" />
        </:cover>
        <.labeled_value label="Check-in" muted class="bg-zinc-50 p-5">Jun 1</.labeled_value>
      </.stat_strip_card>
  """
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :cover_class, :any, default: "h-48", doc: "Height of the cover photo"

  attr :cancelled?, :boolean,
    default: false,
    doc: "Muted chrome plus a Cancelled overlay on the cover"

  slot :cover, required: true
  slot :inner_block, required: true

  def stat_strip_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-xl border overflow-hidden",
        if(@cancelled?,
          do: "bg-zinc-100 border-zinc-300 opacity-60",
          else: "bg-white border-zinc-200"
        ),
        @class
      ]}
    >
      <div class={[
        "bg-zinc-100 relative overflow-hidden",
        @cover_class,
        @cancelled? && "opacity-50 grayscale"
      ]}>
        {render_slot(@cover)}
        <div
          :if={@cancelled?}
          class="absolute inset-0 bg-red-500/20 flex items-center justify-center"
        >
          <div class="bg-white/90 rounded-lg px-6 py-3 shadow-lg">
            <p class="text-red-700 font-bold text-lg">
              Cancelled
            </p>
          </div>
        </div>
      </div>
      <div class="grid grid-cols-1 md:grid-cols-3 gap-px bg-zinc-200 border-t border-zinc-200">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  Skeleton for `stat_strip_card/1`: a cover photo above a hairline-divided
  strip of labelled stats. Mirrors the markup built from `labeled_value/1`
  (`gap-px bg-zinc-200` strip, `bg-zinc-50 p-5` cells).

  ## Examples

      <.stat_strip_card_skeleton />
      <.stat_strip_card_skeleton cover_class="h-40" />
  """
  attr :class, :any, default: nil
  attr :cover_class, :any, default: "h-48", doc: "Height of the cover photo"
  attr :cells, :integer, default: 3

  def stat_strip_card_skeleton(assigns) do
    ~H"""
    <div
      class={[
        "bg-white rounded-xl border border-zinc-200 overflow-hidden",
        @class
      ]}
      aria-hidden="true"
    >
      <.skeleton_block class={["w-full rounded-none", @cover_class]} />
      <div class="grid grid-cols-1 md:grid-cols-3 gap-px bg-zinc-200 border-t border-zinc-200">
        <div :for={_ <- 1..@cells} class="bg-zinc-50 p-5">
          <div class="mb-1 flex h-4 items-center">
            <.skeleton_block class="h-3 w-16 rounded-sm" />
          </div>
          <div class="flex h-6 items-center">
            <.skeleton_block class="h-4 w-28 rounded-sm" />
          </div>
          <div class="flex h-5 items-center">
            <.skeleton_block class="h-3 w-20 rounded-sm" />
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Skeleton placeholder mimicking `YscWeb.Components.Events.EventCard`: padded
  card, 16:9 cover, date and time chips, two-line title, two-line description,
  and the ruled location / price footer.

  ## Examples

      <.event_card_skeleton :for={_ <- 1..4} />
  """
  attr :class, :any, default: nil

  def event_card_skeleton(assigns) do
    ~H"""
    <div
      class={[
        "flex flex-col rounded-xl border border-zinc-100 bg-white p-2",
        @class
      ]}
      aria-hidden="true"
    >
      <.skeleton_block class="aspect-video w-full rounded-lg" />
      <div class="flex flex-1 flex-col px-4 pb-4 pt-5">
        <div class="mb-4 flex items-center gap-2">
          <.skeleton_block class="h-7 w-28 rounded-sm" />
          <.skeleton_block class="h-4 w-14 rounded-sm" />
        </div>
        <div class="mb-3 min-h-16 space-y-2">
          <.skeleton_block class="h-6 w-5/6 rounded-sm" />
          <.skeleton_block class="h-6 w-1/2 rounded-sm" />
        </div>
        <div class="mb-6 space-y-2.5">
          <.skeleton_block class="h-4 w-full rounded-sm" />
          <.skeleton_block class="h-4 w-4/5 rounded-sm" />
        </div>
        <div class="mt-auto space-y-3 border-t border-zinc-100 pt-5">
          <div class="flex h-5 items-center">
            <.skeleton_block class="h-4 w-40 rounded-sm" />
          </div>
          <div class="flex items-center justify-between gap-3">
            <.skeleton_block class="h-9 w-24 rounded-sm" />
            <.skeleton_block class="h-5 w-5 rounded-sm" />
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Flexible skeleton row: an optional leading accessory (dot/avatar/icon-sized
  block), one or more stacked text lines, and an optional trailing accessory
  (e.g. an action button placeholder). Building block for list-style loading
  rows reused across dashboard widgets, member/passkey lists, etc.

  ## Examples

      <.skeleton_list_row
        leading_class="h-3 w-3 rounded-full mt-1.5 shrink-0"
        lines={["h-4 w-2/3 rounded-sm", "h-3 w-1/3 rounded-sm"]}
      />

      <.skeleton_list_row
        class="flex items-center justify-between p-4 border border-zinc-200 rounded-lg"
        lines={["h-4 w-40 rounded-sm", "h-3 w-32 rounded-sm", "h-3 w-28 rounded-sm"]}
        trailing_class="h-8 w-20 rounded-sm"
      />
  """
  attr :class, :any, default: nil
  attr :leading_class, :any, default: nil
  attr :lines, :list, default: ["h-4 w-2/3 rounded-sm", "h-3 w-1/3 rounded-sm"]
  attr :trailing_class, :any, default: nil

  def skeleton_list_row(assigns) do
    ~H"""
    <div class={["flex items-center gap-3", @class]}>
      <.skeleton_block :if={@leading_class} class={@leading_class} />
      <div class="flex-1 space-y-2">
        <.skeleton_block :for={line <- @lines} class={line} />
      </div>
      <.skeleton_block :if={@trailing_class} class={@trailing_class} />
    </div>
    """
  end

  @doc """
  Skeleton placeholder for a saved payment-method row (card icon, masked
  number, expiry) used on settings/membership/checkout pages while the
  default payment method loads.

  ## Examples

      <.payment_method_row_skeleton :if={@loading_payment_methods} id="membership-payment-method-loading" />
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default:
      "flex items-center justify-between p-4 bg-white border border-zinc-200 rounded-lg"

  def payment_method_row_skeleton(assigns) do
    ~H"""
    <div
      id={@id}
      class={[@class, "min-h-18"]}
      role="status"
      aria-live="polite"
    >
      <span class="sr-only">Loading your cards…</span>
      <div class="flex items-center gap-3">
        <.skeleton_block class="h-8 w-12 rounded-sm" />
        <div class="space-y-1.5">
          <.skeleton_block class="h-4 w-32 rounded-sm" />
          <.skeleton_block class="h-3 w-20 rounded-sm" />
        </div>
      </div>
      <.skeleton_block class="h-4 w-16 rounded-sm" />
    </div>
    """
  end

  @doc """
  Grid of square shimmer thumbnails for image/post/event picker grids that
  load asynchronously (media library, newsletter post/event pickers).

  ## Examples

      <.thumbnail_grid_skeleton count={12} class="grid-cols-2 sm:grid-cols-3 md:grid-cols-4" />
  """
  attr :count, :integer, default: 10
  attr :class, :any, default: "grid-cols-3 sm:grid-cols-4 md:grid-cols-5"
  attr :gap, :any, default: "gap-3"

  def thumbnail_grid_skeleton(assigns) do
    ~H"""
    <div class={["grid", @class, @gap]}>
      <.skeleton_block
        :for={_ <- 1..@count}
        class="aspect-square w-full rounded-lg"
      />
    </div>
    """
  end

  @doc """
  Shimmer `<tr>` rows for a table `<tbody>` while paginated/async list data
  loads — each row spans `colspan` columns with a single shimmer line. Wrap
  in a `<tbody id="..." role="status" aria-live="polite">` at the call site
  (the sr-only label is rendered once, on the first row).

  ## Examples

      <tbody :if={!@sections_loaded.payments} id="recent-payments-loading" role="status" aria-live="polite">
        <.table_rows_skeleton rows={5} colspan={7} label="Loading recent payments…" />
      </tbody>
  """
  attr :rows, :integer, default: 5
  attr :colspan, :integer, required: true
  attr :label, :string, default: "Loading…"
  attr :padding_class, :any, default: "px-6 py-4"

  def table_rows_skeleton(assigns) do
    ~H"""
    <tr :for={i <- 1..@rows}>
      <td class={@padding_class} colspan={@colspan}>
        <span :if={i == 1} class="sr-only">{@label}</span>
        <.skeleton_block class="h-4 w-full rounded-sm" />
      </td>
    </tr>
    """
  end

  @doc """
  Small inline action used in section headers and status rows ("View all
  events", "Turn off", "Subscribe").

  The text stays compact, but the tap area is at least 44px tall; negative
  vertical margin keeps the surrounding layout unchanged. Renders a link when
  given `navigate`, `patch` or `href`, otherwise a `<button type="button">`.

  ## Examples

      <.section_link navigate={~p"/events"}>View All Events</.section_link>

      <.section_link phx-click="toggle" phx-disable-with="Saving...">Turn off</.section_link>
  """
  attr :class, :any, default: nil

  attr :rest, :global,
    include: ~w(navigate patch href id phx-click phx-disable-with)

  slot :inner_block, required: true

  def section_link(%{rest: rest} = assigns) do
    assigns =
      assign(
        assigns,
        :link?,
        Enum.any?([:navigate, :patch, :href], &Map.has_key?(rest, &1))
      )

    ~H"""
    <.link
      :if={@link?}
      class={[section_link_class(), @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.link>
    <button
      :if={!@link?}
      type="button"
      class={[section_link_class(), @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp section_link_class do
    "inline-flex items-center gap-1 min-h-11 -my-3.5 text-xs font-bold text-blue-600 hover:underline"
  end

  @account_settings_nav_keys [
    {:profile, "Profile", "hero-user"},
    {:membership, "Membership", "hero-heart"},
    {:payments, "My Bookings & Payments", "hero-wallet"},
    {:family, "Family", "hero-user-group"},
    {:security, "Security", "hero-shield-check"},
    {:notifications, "Notifications", "hero-bell-alert"}
  ]

  defp account_settings_nav_items do
    paths = %{
      profile: ~p"/users/settings",
      membership: ~p"/users/membership",
      payments: ~p"/users/payments",
      family: ~p"/users/settings/family",
      security: ~p"/users/settings/security",
      notifications: ~p"/users/notifications"
    }

    Enum.map(@account_settings_nav_keys, fn {key, label, icon} ->
      {key, label, icon, Map.fetch!(paths, key)}
    end)
  end

  @doc """
  Sidebar navigation for account settings pages (profile, membership, payments, family, security, notifications).

  Pass `current` for the active section and `show_family_link?` when the Family link should appear
  (eligibility differs by page — e.g. family/lifetime plan vs. any primary or sub-account holder).

  ## Examples

      <.account_settings_nav current={:profile} show_family_link?={@show_family_link?} />

      <.account_settings_nav current={:security} show_family_link?={false} />
  """
  attr :current, :atom,
    required: true,
    values: [
      :profile,
      :membership,
      :payments,
      :family,
      :security,
      :notifications
    ]

  attr :show_family_link?, :boolean, default: false

  def account_settings_nav(assigns) do
    assigns = assign(assigns, :nav_items, account_settings_nav_items())

    ~H"""
    <nav
      id="account-settings-nav"
      phx-hook="AccountNavScroll"
      aria-label="Account settings"
      class="shrink-0 md:pr-10 md:me-4 mb-4 md:mb-0 text-sm font-medium text-zinc-600"
    >
      <h2 class="text-zinc-800 text-2xl mb-4 md:mb-10 type-title">
        Account
      </h2>
      <ul class="account-settings-nav-list relative flex md:flex-col gap-2 md:gap-4 -mx-4 px-4 md:mx-0 md:px-0 overflow-x-auto md:overflow-visible thin-scrollbar">
        <%= for {key, label, icon, path} <- @nav_items do %>
          <%= if key != :family || @show_family_link? do %>
            <li class="shrink-0 md:shrink">
              <.account_settings_nav_link
                navigate={path}
                icon={icon}
                label={label}
                active?={@current == key}
              />
            </li>
          <% end %>
        <% end %>
      </ul>
    </nav>
    """
  end

  attr :navigate, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :active?, :boolean, default: false

  @doc "Single link in the account settings sidebar."
  def account_settings_nav_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      class={[
        "inline-flex items-center px-4 py-3 rounded-sm md:w-full whitespace-nowrap",
        @active? && "bg-blue-600 active text-zinc-100",
        !@active? && "hover:bg-zinc-100 hover:text-zinc-900"
      ]}
      aria-active={@active?}
      aria-current={@active? && "page"}
    >
      <.icon name={@icon} class="w-5 h-5 me-2" /> {@label}
    </.link>
    """
  end

  @doc """
  Column header for data tables on member-facing pages (family, settings,
  payments).

  Same chrome as `YscWeb.AdminComponents.admin_th/1` (`text-xs text-zinc-500
  type-eyebrow` with density padding) so tables read as one system. Use this
  from LiveViews that do not import AdminComponents. Admin pages keep calling
  `admin_th/1`.

  ## Densities

    * `:comfortable` — `px-6 py-3` (default; full-page tables)
    * `:medium` — `px-4 py-3` (family tables)
    * `:compact` — `px-4 py-2`
    * `:tight` — `px-2 py-2`

  ## Examples

      <.table_th density={:medium}>Member</.table_th>
      <.table_th align={:right} density={:medium}>Actions</.table_th>
      <.table_th align={:center}>Status</.table_th>
  """
  attr :align, :atom,
    default: :left,
    values: [:left, :right, :center]

  attr :density, :atom,
    default: :comfortable,
    values: [:comfortable, :medium, :compact, :tight]

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the `<th>`"

  attr :rest, :global
  slot :inner_block, required: true

  def table_th(assigns) do
    ~H"""
    <th
      scope="col"
      class={[
        "text-xs text-zinc-500 type-eyebrow",
        @density == :comfortable && "px-6 py-3",
        @density == :medium && "px-4 py-3",
        @density == :compact && "px-4 py-2",
        @density == :tight && "px-2 py-2",
        @align == :left && "text-left",
        @align == :right && "text-right",
        @align == :center && "text-center",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </th>
    """
  end

  @doc """
  Bordered card for a section on account settings pages (profile, security, family).

  Wraps a type-subhead title and body in the shared `rounded-sm border` chrome
  used across those pages. Pass `count` to append a muted `({n})` after the title.

  ## Examples

      <.settings_section title="Passkeys">
        <p class="text-zinc-600 text-sm">A passkey is a passwordless way to sign in.</p>
      </.settings_section>

      <.settings_section title="Family Members" count={length(@members)}>
        ...
      </.settings_section>
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true

  attr :count, :integer,
    default: nil,
    doc: "Optional count rendered after the title as muted `({n})`"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the section container"

  slot :inner_block, required: true

  def settings_section(assigns) do
    ~H"""
    <section
      id={@id}
      class={[
        "rounded-sm border border-zinc-100 py-4 px-4 space-y-4",
        @class
      ]}
    >
      <h2 class="text-zinc-900 text-xl type-subhead">
        {@title}
        <span
          :if={@count != nil}
          class="text-zinc-500 font-normal text-sm ml-2"
        >
          ({@count})
        </span>
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc """
  Shared column for public content pages: max width, side padding, and the
  same vertical rhythm.

  Wrap `page_masthead` and the page body in this so every public text page
  shares the same edges. Cabin photo heroes and shop pages keep their own
  frames.

  ## Examples

      <.page_container id="choir-page">
        <.page_masthead id="choir-masthead" eyebrow="Get involved" title="YSC Choir" />
        ...
      </.page_container>
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the container"

  slot :inner_block, required: true

  def page_container(assigns) do
    ~H"""
    <div
      id={@id}
      class={["py-6 md:py-12 max-w-(--breakpoint-xl) mx-auto px-4", @class]}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Google Calendar iframe in the bordered frame used on the choir and board
  pages.

  ## Examples

      <.calendar_embed
        id="choir-google-calendar"
        src="https://calendar.google.com/calendar/embed?src=..."
        title="YSC Choir Calendar"
      />
  """
  attr :id, :string, required: true
  attr :src, :string, required: true
  attr :title, :string, required: true

  attr :height, :string,
    default: "600",
    doc: "iframe height in pixels"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the frame"

  def calendar_embed(assigns) do
    ~H"""
    <div class={["w-full overflow-hidden rounded-xl border border-zinc-200", @class]}>
      <iframe
        id={@id}
        src={@src}
        class="w-full border-0"
        height={@height}
        frameborder="0"
        scrolling="no"
        title={@title}
      ></iframe>
    </div>
    """
  end

  @doc """
  Page title for public pages: left-aligned eyebrow + title + optional
  subtitle. Public text pages open with this so the site reads as one place.
  (The cabin pages keep their own photo hero.)

  - `size={:default}` for section hubs (events, news, newsletters, history):
    `text-3xl sm:text-4xl md:text-7xl`.
  - `size={:compact}` for content pages (board, choir, volunteer, contact,
    legal and governance pages): `text-3xl md:text-4xl`.

  Use the eyebrow to say what kind of page this is ("Events", "Governance",
  "Legal"); the title says what's on it. Use `subtitle` only when it adds
  something the title doesn't (a "Last updated" date, a scope note); skip it
  when it would just restate the title.
  Wrap the masthead and page body in `<.page_container>`.

  ## Examples

      <.page_masthead eyebrow="Events" title="What's Next" />

      <.page_masthead eyebrow="Archive" title="Newsletters" />

      <.page_masthead
        size={:compact}
        eyebrow="Legal"
        title="Privacy Policy"
        subtitle="Last updated: July 15, 2026"
      />

      <.page_masthead eyebrow="Since 1993" title="Experience Tahoe" heading_tag={:h2} />
  """
  attr :id, :string, default: nil
  attr :eyebrow, :string, default: nil
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil

  attr :size, :atom,
    default: :default,
    values: [:default, :compact],
    doc:
      "`:default` is the section-hub title; `:compact` is for content and legal pages"

  attr :heading_tag, :atom,
    default: :h1,
    values: [:h1, :h2],
    doc: "Semantic heading level for the title"

  attr :title_class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged with the default title styles"

  attr :class, :any, default: nil

  attr :margin_class, :string,
    default: nil,
    doc:
      "Replaces the size's default bottom margin (for pages that sit closer to their content)"

  slot :inner_block,
    doc:
      "Optional content rendered below the title and subtitle inside the bordered masthead"

  def page_masthead(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        @margin_class || page_masthead_frame_class(@size),
        @class
      ]}
    >
      <p
        :if={@eyebrow}
        class="text-sm text-blue-600 mb-2 md:mb-3 type-eyebrow"
      >
        {@eyebrow}
      </p>
      <%= if @heading_tag == :h2 do %>
        <h2 class={[page_masthead_title_class(@size), @title_class]}>
          {@title}
        </h2>
      <% else %>
        <h1 class={[page_masthead_title_class(@size), @title_class]}>
          {@title}
        </h1>
      <% end %>
      <p :if={@subtitle} class="mt-3 max-w-2xl text-zinc-600 text-lg">
        {@subtitle}
      </p>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # Neither size draws rules or padding: just a bottom margin, so the gap to
  # the content is the same on every page (callers should not add their own).
  defp page_masthead_frame_class(:default),
    do: "mb-10 md:mb-16"

  defp page_masthead_frame_class(:compact),
    do: "mb-8 md:mb-10"

  defp page_masthead_title_class(:default),
    do: "text-3xl sm:text-4xl md:text-7xl text-zinc-900 type-display"

  defp page_masthead_title_class(:compact),
    do: "text-3xl md:text-4xl text-zinc-900 type-display"

  @doc """
  Title block for signed-in app pages (tickets, expense reports, family,
  booking steps): left-aligned eyebrow + title + optional subtitle, with an
  `actions` slot on the right. Unbordered, so it sits comfortably above cards.

  ## Examples

      <.page_header eyebrow="Account" title="Your Tickets" />

      <.page_header eyebrow="Expenses" title="My Expense Reports" subtitle="3 drafts, 2 submitted">
        <:actions><.button navigate={~p"/expensereport"}>New report</.button></:actions>
      </.page_header>
  """
  attr :id, :string, default: nil
  attr :eyebrow, :string, default: nil
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  attr :class, :any, default: nil
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header
      id={@id}
      class={[
        "flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between",
        @class
      ]}
    >
      <div class="min-w-0">
        <p :if={@eyebrow} class="text-xs text-blue-600 mb-2 type-eyebrow">
          {@eyebrow}
        </p>
        <h1 class="text-3xl md:text-4xl text-zinc-900 wrap-break-word type-display">
          {@title}
        </h1>
        <p :if={@subtitle} class="mt-2 text-base text-zinc-600">
          {@subtitle}
        </p>
      </div>
      <div :if={@actions != []} class="flex flex-wrap items-center gap-2 shrink-0">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  @doc """
  Rounded feature card with an uppercase eyebrow title and a body slot.

  Used on booking landing pages, event sidebars, and similar marketing sections.

  ## Examples

      <.feature_card title="Private Dock Access">
        <p class="text-sm md:text-base text-zinc-600 leading-relaxed">
          Swim, boat, and unwind at our private dock.
        </p>
      </.feature_card>

      <.feature_card title="Ready to Book?" title_tone={:accent}>
        <p class="text-base text-zinc-700 leading-relaxed mb-6">Sign in to view availability.</p>
        <.link navigate={~p"/users/log-in"}>Sign In to Book</.link>
      </.feature_card>

      <.feature_card id="events-stay-connected" title="Stay Connected" title_tone={:surface}>
        <p class="text-base text-zinc-600 leading-relaxed mb-4">
          Read club news, or join the groups where members post informal get-togethers.
        </p>
      </.feature_card>
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true

  attr :title_tone, :atom,
    default: :muted,
    values: [:muted, :accent, :surface],
    doc:
      "`:muted` is a zinc fill; `:accent` is a blue fill; `:surface` is a white card on a light page"

  attr :class, :any, default: nil

  slot :inner_block, required: true

  def feature_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "p-6 md:p-8 rounded-xl border",
        feature_card_container_class(@title_tone),
        @class
      ]}
    >
      <h4 class={feature_card_title_class(@title_tone)}>
        {@title}
      </h4>
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp feature_card_container_class(:muted), do: "bg-zinc-50 border-zinc-100"

  defp feature_card_container_class(:accent),
    do: "bg-blue-50/40 border-blue-200"

  defp feature_card_container_class(:surface), do: "bg-white border-zinc-100"

  defp feature_card_title_class(:muted),
    do: "text-sm text-zinc-500 mb-4 md:mb-6 type-eyebrow"

  defp feature_card_title_class(:accent),
    do: "text-sm text-blue-600 mb-3 md:mb-4 type-eyebrow"

  defp feature_card_title_class(:surface),
    do: "text-sm text-zinc-500 mb-3 md:mb-4 type-eyebrow"

  @doc """
  Responsive grid wrapper for `at_glance_stat/1` tiles on booking landing pages.

  ## Examples

      <.at_glance_grid>
        <.at_glance_stat icon="🛏️" label="Capacity" value="17 Guests" detail="7 Bedrooms" />
        <.at_glance_stat icon="🧖" label="Sauna" value="Traditional" detail="Scandinavian Style" />
      </.at_glance_grid>
  """
  attr :class, :any, default: nil

  slot :inner_block, required: true

  def at_glance_grid(assigns) do
    ~H"""
    <div class={["grid grid-cols-2 lg:grid-cols-4 gap-4 mb-12", @class]}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Compact stat tile for property "at a glance" grids on booking landing pages.

  Pass `accent={:teal}` for Clear Lake styling; Tahoe uses the default `:blue`.

  ## Examples

      <.at_glance_stat
        icon="🛏️"
        label="Capacity"
        value="17 Guests"
        detail="7 Bedrooms"
      />

      <.at_glance_stat
        accent={:teal}
        icon="⚓"
        label="Dock"
        value="100-Foot Private"
        detail="Boat mooring & swimming"
      />
  """
  attr :icon, :string, required: true, doc: "Emoji or short icon text"
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :detail, :string, default: nil
  attr :accent, :atom, default: :blue, values: [:blue, :teal]
  attr :class, :any, default: nil

  def at_glance_stat(assigns) do
    ~H"""
    <div class={[
      "bg-white border border-zinc-200 rounded-xl p-5 shadow-xs transition-colors",
      at_glance_hover_border(@accent),
      @class
    ]}>
      <div class={[
        "w-10 h-10 rounded-full flex items-center justify-center text-xl mb-4 mx-auto",
        at_glance_icon_bg(@accent)
      ]}>
        {@icon}
      </div>
      <div class="text-xs text-zinc-500 mb-1 text-center type-eyebrow">
        {@label}
      </div>
      <div class="text-lg font-bold text-zinc-900 leading-tight text-center">
        {@value}
      </div>
      <div :if={@detail} class="text-xs text-zinc-500 text-center mt-1">
        {@detail}
      </div>
    </div>
    """
  end

  defp at_glance_hover_border(:blue), do: "hover:border-blue-200"
  defp at_glance_hover_border(:teal), do: "hover:border-teal-200"
  defp at_glance_icon_bg(:blue), do: "bg-blue-50"
  defp at_glance_icon_bg(:teal), do: "bg-teal-50"

  @doc """
  Eyebrow label over a prominent value, with an optional quieter detail line.

  Used on ticket/booking receipts, forms, and admin detail panels so label +
  value markup stays consistent.

  ## Examples

      <.labeled_value label="Event">{@event.title}</.labeled_value>

      <.labeled_value label="Date & Time">
        {DateDisplay.format_date_long(@event.start_date, "TBD")}
        <:detail>7:00 PM</:detail>
      </.labeled_value>

      <.labeled_value label="Check-in" muted>
        {DateDisplay.format_date_long(@booking.checkin_date, "—")}
        <:detail>After 3:00 PM</:detail>
      </.labeled_value>
  """
  attr :id, :string, default: nil
  attr :label, :string, required: true

  attr :muted, :boolean,
    default: false,
    doc: "Struck, muted value for cancelled records"

  attr :class, :any, default: nil, doc: "Extra classes on the wrapper"

  attr :label_class, :any,
    default: nil,
    doc: "Extra classes on the eyebrow label"

  attr :value_class, :any,
    default: nil,
    doc: """
    Classes on the value. Defaults to receipt-size `text-xl font-bold
    text-zinc-900`, or muted zinc with a strike when `muted`.
    """

  attr :detail_class, :any, default: nil
  attr :value_id, :string, default: nil
  attr :detail_id, :string, default: nil

  slot :inner_block, required: true
  slot :detail

  def labeled_value(assigns) do
    value_class =
      cond do
        assigns.value_class -> assigns.value_class
        assigns.muted -> "text-xl font-bold text-zinc-500 line-through"
        true -> "text-xl font-bold text-zinc-900"
      end

    assigns = assign(assigns, :resolved_value_class, value_class)

    ~H"""
    <div id={@id} class={@class}>
      <p class={["text-xs mb-1 type-eyebrow text-zinc-500", @label_class]}>
        {@label}
      </p>
      <div id={@value_id} class={@resolved_value_class}>
        {render_slot(@inner_block)}
      </div>
      <div
        :if={@detail != []}
        id={@detail_id}
        class={["text-sm text-zinc-500", @detail_class]}
      >
        {render_slot(@detail)}
      </div>
    </div>
    """
  end

  @doc """
  Linked card for a downloadable file (PDF, DOCX, PPTX).

  Used on the financials page. `kind` picks the icon tile: `:summary` (red),
  `:report` (blue), `:minutes` (green), `:slides` (orange).

  ## Examples

      <.document_download_card
        href={~p"/annual_meetings/2026/report.pdf"}
        title="Full Annual Report"
        meta="PDF • 107K"
        kind={:report}
      />
  """
  attr :id, :string, default: nil
  attr :href, :string, required: true
  attr :title, :string, required: true
  attr :meta, :string, required: true

  attr :kind, :atom,
    default: :report,
    values: [:summary, :report, :minutes, :slides]

  attr :icon, :string, default: nil
  attr :class, :any, default: nil

  def document_download_card(assigns) do
    YscWeb.Components.DocumentDownload.document_download_card(assigns)
  end

  @doc """
  Year block wrapping a grid of `document_download_card/1` links.

  `:featured` is a standalone card with a light heading bar. `:archive` is a
  padded inner block for the collapsible archive on `/financials`. `badge`
  and `note` add a pill beside the title and a quiet label on the right.

  ## Examples

      <.annual_meeting_section id="year-2026" title="2026 General Meeting">
        <.document_download_card title="Full Annual Report" ... />
      </.annual_meeting_section>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :badge, :string, default: nil
  attr :note, :string, default: nil
  attr :variant, :atom, default: :featured, values: [:featured, :archive]
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def annual_meeting_section(assigns) do
    YscWeb.Components.DocumentDownload.annual_meeting_section(assigns)
  end

  @doc """
  Section heading with a leading emoji or custom icon.

  Used on booking landing pages and similar member-facing content. Pass an
  emoji via `icon`, or a hero icon via the `:leading` slot. Default color
  and spacing is `text-zinc-900 mb-4`; override with `class`.

  ## Examples

      <.icon_heading icon="🏔️">Nearby Destinations</.icon_heading>

      <.icon_heading icon="🌲" size={:lg} class="text-zinc-900 mb-6">
        About the Cabin
      </.icon_heading>

      <.icon_heading class="text-zinc-900 mb-6">
        <:leading>
          <.icon name="hero-document-text" class="w-6 h-6" />
        </:leading>
        Booking Policies
      </.icon_heading>
  """
  attr :id, :string, default: nil

  attr :icon, :string,
    default: nil,
    doc: "Emoji or short icon text; ignored when `:leading` is provided"

  attr :size, :atom,
    default: :md,
    values: [:sm, :md, :lg],
    doc: ":sm is text-lg; :md is text-xl; :lg is text-2xl"

  attr :class, :any,
    default: "text-zinc-900 mb-4",
    doc: "Additional Tailwind classes merged onto the heading"

  slot :leading,
    doc: "Custom leading icon (e.g. a hero icon); takes precedence over `icon`"

  slot :inner_block, required: true

  def icon_heading(assigns) do
    ~H"""
    <h2
      id={@id}
      class={[
        "flex items-center gap-2 type-subhead",
        icon_heading_size_class(@size),
        @class
      ]}
    >
      <%= if @leading != [] do %>
        {render_slot(@leading)}
      <% else %>
        <span :if={@icon}>{@icon}</span>
      <% end %>
      <span>{render_slot(@inner_block)}</span>
    </h2>
    """
  end

  defp icon_heading_size_class(:sm), do: "text-lg"
  defp icon_heading_size_class(:md), do: "text-xl"
  defp icon_heading_size_class(:lg), do: "text-2xl"

  @doc """
  Nearby-destination list with travel-time pills on booking landing pages.

  Pass `accent={:teal}` for Clear Lake; Tahoe uses the default `:blue`.

  ## Examples

      <.nearby_destination_list id="tahoe-nearby-destinations">
        <:destination icon="⛷️" name="Palisades Tahoe" minutes={20} />
        <:destination icon="❄️" name="Northstar Ski Resort" minutes={30} />
      </.nearby_destination_list>

      <.nearby_destination_list id="clear-lake-nearby-destinations" accent={:teal}>
        <:destination icon="🍷" name="Red Hills Wineries" minutes={10} />
      </.nearby_destination_list>
  """
  attr :id, :string, default: nil

  attr :accent, :atom,
    default: :blue,
    values: [:blue, :teal],
    doc: ":blue for Tahoe; :teal for Clear Lake"

  attr :class, :any, default: nil

  slot :destination, required: true do
    attr :icon, :string, required: true
    attr :name, :string, required: true
    attr :minutes, :integer, required: true
  end

  def nearby_destination_list(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "bg-white border border-zinc-200 rounded-xl overflow-hidden shadow-xs",
        @class
      ]}
    >
      <div
        :for={{dest, index} <- Enum.with_index(@destination)}
        id={@id && "#{@id}-#{index}"}
        class="flex items-center justify-between p-4 border-b border-zinc-100 last:border-b-0"
      >
        <div class="flex items-center gap-3">
          <span class="text-xl">{dest.icon}</span>
          <span class="font-semibold">{dest.name}</span>
        </div>
        <span class={[
          "px-3 py-1 rounded-full text-xs font-bold",
          nearby_destination_badge_class(@accent)
        ]}>
          {dest.minutes} MINS
        </span>
      </div>
    </div>
    """
  end

  defp nearby_destination_badge_class(:blue), do: "bg-blue-100 text-blue-700"
  defp nearby_destination_badge_class(:teal), do: "bg-teal-100 text-teal-700"

  @doc """
  Split image + copy showcase for a cabin property on the public homepage.

  Pass `accent={:emerald}` and `image_side={:left}` for Clear Lake; Tahoe uses
  the default blue accent with the image on the right at the `lg` breakpoint.

  ## Examples

      <.cabin_showcase
        id="home-cabin-tahoe"
        location="Lake Tahoe, CA"
        title="The Alpine Retreat"
        navigate={~p"/bookings/tahoe"}
        cta="Learn More About Tahoe"
        image_src="/images/tahoe/tahoe_cabin_main.webp"
        image_srcset="/images/tahoe/tahoe_cabin_main-480.webp 480w"
        image_sizes="(min-width: 1280px) 700px, 100vw"
        image_alt="Lake Tahoe Cabin"
      >
        Ski in winter, hike in summer, and relax year-round.
        <:feature>Minutes from world-class ski resorts & hiking trails</:feature>
        <:feature>
          Member-only rates: <strong>$45.00 / night</strong>
        </:feature>
      </.cabin_showcase>
  """
  attr :id, :string, required: true
  attr :location, :string, required: true
  attr :title, :string, required: true
  attr :navigate, :any, required: true
  attr :cta, :string, required: true
  attr :image_src, :string, required: true
  attr :image_srcset, :string, required: true
  attr :image_sizes, :string, required: true
  attr :image_alt, :string, required: true

  attr :accent, :atom,
    default: :blue,
    values: [:blue, :emerald],
    doc: ":blue for Tahoe; :emerald for Clear Lake"

  attr :image_side, :atom,
    default: :right,
    values: [:left, :right],
    doc: "Desktop image column. Mobile always shows the image first."

  slot :inner_block, required: true, doc: "Property description"

  slot :feature,
    required: true,
    doc: "Bullet under the description (check-circle prefix is added)"

  def cabin_showcase(assigns) do
    ~H"""
    <div id={@id} class="grid lg:grid-cols-12 gap-8 sm:gap-12 items-center">
      <div class={[
        "lg:col-span-7",
        @image_side == :right && "lg:order-2"
      ]}>
        <div class="relative group overflow-hidden rounded-2xl sm:rounded-[2.5rem] border border-zinc-100">
          <img
            id={"#{@id}-image"}
            src={@image_src}
            srcset={@image_srcset}
            sizes={@image_sizes}
            loading="lazy"
            decoding="async"
            alt={@image_alt}
            class="w-full aspect-4/3 object-cover group-hover:scale-[1.03] transition-transform duration-500"
          />
          <div class="absolute inset-0 bg-linear-to-t from-black/20 to-transparent">
          </div>
        </div>
      </div>
      <div class={[
        "lg:col-span-5",
        @image_side == :right && "lg:order-1"
      ]}>
        <div class={[
          "inline-flex items-center px-3 py-1 rounded-full text-xs mb-4 sm:mb-6 type-eyebrow",
          cabin_showcase_badge_class(@accent)
        ]}>
          <.icon name="hero-map-pin" class="w-3 h-3 mr-1" /> {@location}
        </div>
        <h3 class="text-3xl sm:text-4xl text-zinc-900 mb-3 sm:mb-4 type-title">
          {@title}
        </h3>
        <p class="text-zinc-600 text-base sm:text-lg leading-relaxed mb-4 sm:mb-6 font-normal">
          {render_slot(@inner_block)}
        </p>
        <ul class="space-y-4 mb-8">
          <li
            :for={feature <- @feature}
            class="flex items-start gap-3 text-zinc-700 text-sm"
          >
            <.icon
              name="hero-check-circle"
              class="w-5 h-5 text-teal-500 shrink-0"
            />
            <span>{render_slot(feature)}</span>
          </li>
        </ul>
        <.link
          id={"#{@id}-cta"}
          navigate={@navigate}
          class={[
            "inline-flex items-center min-h-[44px] px-8 py-3 bg-zinc-900 text-white rounded-sm font-bold transition-colors duration-200 focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-zinc-900 focus-visible:ring-offset-2",
            cabin_showcase_cta_class(@accent)
          ]}
        >
          {@cta}
        </.link>
      </div>
    </div>
    """
  end

  defp cabin_showcase_badge_class(:blue), do: "bg-blue-50 text-blue-700"

  defp cabin_showcase_badge_class(:emerald),
    do: "bg-emerald-50 text-emerald-700"

  defp cabin_showcase_cta_class(:blue), do: "hover:bg-blue-700"
  defp cabin_showcase_cta_class(:emerald), do: "hover:bg-emerald-700"

  @doc """
  Compact dashboard shortcut cell used in the signed-in homepage quick-action bar.

  Renders an icon beside a two-line label; the parent supplies the dividers and
  border so several cells read as one unified bar. The icon carries the only
  colour (`tone`) and there is no tinted well behind it.

  ## Examples

      <.quick_action_card
        id="home-quick-action-tahoe"
        navigate={~p"/bookings/tahoe"}
        icon="hero-home"
        title="Lake Tahoe"
        subtitle="Book a stay"
      />
  """
  attr :id, :string, required: true
  attr :navigate, :any, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, required: true

  attr :tone, :atom,
    default: :blue,
    values: [:blue, :emerald, :violet, :yellow, :zinc],
    doc: "Icon colour"

  def quick_action_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      class="group flex items-center gap-3 px-4 py-3 min-h-14 bg-white hover:bg-zinc-50 transition-colors duration-150 focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-zinc-900"
    >
      <.icon
        name={@icon}
        class={[
          "w-5 h-5 shrink-0 transition-transform duration-150 group-hover:scale-110",
          quick_action_card_icon_class(@tone)
        ]}
      />
      <span class="min-w-0">
        <span class="block text-sm font-semibold text-zinc-900 leading-tight">
          {@title}
        </span>
        <span class="block text-xs text-zinc-500 leading-snug truncate">
          {@subtitle}
        </span>
      </span>
    </.link>
    """
  end

  defp quick_action_card_icon_class(:blue), do: "text-blue-600"
  defp quick_action_card_icon_class(:emerald), do: "text-emerald-600"
  defp quick_action_card_icon_class(:violet), do: "text-violet-600"
  defp quick_action_card_icon_class(:yellow), do: "text-yellow-600"
  defp quick_action_card_icon_class(:zinc), do: "text-zinc-500"

  @filter_chip_active_classes %{
    blue: "bg-blue-600 text-white shadow-md",
    emerald: "bg-emerald-600 text-white shadow-md",
    purple: "bg-purple-600 text-white shadow-md",
    yellow: "bg-yellow-600 text-white shadow-md",
    teal: "bg-teal-600 text-white shadow-md",
    rose: "bg-rose-600 text-white shadow-md"
  }

  @filter_chip_icon_idle_classes %{
    blue: "text-blue-600",
    emerald: "text-emerald-600",
    purple: "text-purple-600",
    yellow: "text-yellow-600",
    teal: "text-teal-600",
    rose: "text-rose-600"
  }

  @doc """
  Rounded pill for mutually exclusive filters.

  Use this for payment-history chips and admin list filters instead of
  repeating `rounded-full px-4 py-2 text-sm font-semibold` plus the
  selected/unselected color pair. The caller still owns the filter event
  or patch URL.

  `color` is the filled background when the chip is selected (`:blue`
  by default). Idle chips always use zinc. Pass `patch` or `navigate` to
  render a `<.link>`; otherwise a `<button type="button">`. Optional `icon`
  is white when selected and `text-{color}-600` when idle.

  Do not convert shop color filters (`rounded-full px-3 py-1.5 text-base`)
  or `admin_tab` underline tabs onto this chip.

  ## Examples

      <.filter_chip
        id="orders-filter-all"
        active={@filter == :all}
        patch={~p"/admin/merch/orders"}
      >
        All
      </.filter_chip>

      <.filter_chip
        id="payment-filter-merch"
        active={@payment_filter == :merch}
        color={:rose}
        icon="hero-shopping-bag"
        phx-click="filter-payments"
        phx-value-filter="merch"
      >
        Club Gear
      </.filter_chip>
  """
  attr :id, :string, default: nil
  attr :active, :boolean, default: false

  attr :color, :atom,
    default: :blue,
    values: [:blue, :emerald, :purple, :yellow, :teal, :rose]

  attr :icon, :string, default: nil
  attr :patch, :any, default: nil
  attr :navigate, :any, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the control"

  attr :rest, :global, include: ~w(phx-click phx-value-filter type)

  slot :inner_block, required: true

  def filter_chip(assigns) do
    ~H"""
    <%= if @patch || @navigate do %>
      <.link
        id={@id}
        patch={@patch}
        navigate={@navigate}
        aria-current={@active && "true"}
        class={filter_chip_class(assigns)}
      >
        <.filter_chip_body icon={@icon} active={@active} color={@color}>
          {render_slot(@inner_block)}
        </.filter_chip_body>
      </.link>
    <% else %>
      <button id={@id} type="button" class={filter_chip_class(assigns)} {@rest}>
        <.filter_chip_body icon={@icon} active={@active} color={@color}>
          {render_slot(@inner_block)}
        </.filter_chip_body>
      </button>
    <% end %>
    """
  end

  attr :icon, :string, default: nil
  attr :active, :boolean, required: true
  attr :color, :atom, required: true
  slot :inner_block, required: true

  defp filter_chip_body(assigns) do
    ~H"""
    <.icon
      :if={@icon}
      name={@icon}
      class={[
        "w-4 h-4",
        if(@active, do: "text-white", else: filter_chip_icon_idle_class(@color))
      ]}
    />
    {render_slot(@inner_block)}
    """
  end

  defp filter_chip_class(assigns) do
    [
      "rounded-full px-4 py-2 text-sm font-semibold transition",
      assigns.icon && "flex items-center gap-2",
      if(assigns.active,
        do: Map.fetch!(@filter_chip_active_classes, assigns.color),
        else: "bg-zinc-100 text-zinc-700 hover:bg-zinc-200"
      ),
      assigns.class
    ]
  end

  defp filter_chip_icon_idle_class(color),
    do: Map.fetch!(@filter_chip_icon_idle_classes, color)

  @doc """
  Right-aligned Cancel/Submit row with a top divider.

  Use this at the bottom of modal forms and stacked admin editors instead of
  repeating `flex justify-end gap-3` plus a `border-t`. The caller still owns
  the buttons and their events.

  `spacing={:default}` is the member-modal footer (`mt-8 pt-4`).
  `spacing={:compact}` is the stacked admin-form footer (`pt-6`, no extra top
  margin — the form already has vertical spacing).

  ## Examples

      <.form_actions>
        <.button type="button" variant="outline" color="zinc" phx-click="cancel">
          Cancel
        </.button>
        <.button type="submit">Save</.button>
      </.form_actions>

      <.form_actions id="ticket-grant-form-actions" spacing={:compact}>
        <.button type="button" variant="outline" color="zinc">Cancel</.button>
        <.button type="submit">Grant Tickets</.button>
      </.form_actions>
  """
  attr :id, :string, default: nil

  attr :spacing, :atom,
    default: :default,
    values: [:default, :compact],
    doc:
      ":default is mt-8 pt-4 (modal forms); :compact is pt-6 (stacked admin forms)"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the wrapper"

  slot :inner_block, required: true

  def form_actions(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex justify-end gap-3 border-t border-zinc-200",
        @spacing == :default && "mt-8 pt-4",
        @spacing == :compact && "pt-6",
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Compact bordered notice for forms (info, error, or success), used in modals and inline forms.

  For `:info`, a default information icon is shown unless `:icon` is set to another
  hero icon name or `icon={false}` is passed to omit the icon. For `:error`, no icon
  is shown unless `:icon` is set explicitly. For `:success`, a check-circle icon is
  shown by default.

  Use `size={:comfortable}` for the larger `p-4 mb-6 rounded-lg` variant common on
  full-page forms (checkout, contact, passkey registration).

  ## Examples

      <.form_notice kind={:info} id="verify-hint">
        <strong>Keep this window open</strong> while you check your messages.
      </.form_notice>

      <.form_notice :if={@error} kind={:error} id="verify-error">
        {@error}
      </.form_notice>

      <.form_notice kind={:error} margin_bottom={false} id="inline-error">
        Invalid password.
      </.form_notice>

      <.form_notice :if={@success} kind={:success} id="passkey-success" size={:comfortable}>
        Passkey added successfully!
      </.form_notice>
  """
  attr :kind, :atom, values: [:info, :error, :success], required: true
  attr :id, :string, default: nil

  attr :icon, :any,
    default: :default,
    doc: "hero icon name, false to hide, or :default for kind-based default"

  attr :size, :atom,
    default: :default,
    values: [:default, :comfortable],
    doc: ":comfortable uses p-4 mb-6 rounded-lg instead of p-3 mb-4 rounded-md"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the wrapper"

  attr :margin_bottom, :boolean, default: true

  slot :inner_block, required: true

  def form_notice(assigns) do
    icon_name = form_notice_icon(assigns.kind, assigns.icon)
    role = if assigns.kind in [:error, :success], do: "alert", else: nil

    assigns =
      assigns
      |> assign(:icon_name, icon_name)
      |> assign(:role, role)

    ~H"""
    <div
      id={@id}
      role={@role}
      class={form_notice_wrapper_classes(assigns)}
    >
      <p class={[
        "text-sm",
        @kind == :info && "text-blue-800",
        @kind == :error && "text-red-800",
        @kind == :success && "text-green-800"
      ]}>
        <.icon
          :if={@icon_name}
          name={@icon_name}
          class="w-5 h-5 inline-block -mt-0.5 me-1"
        />
        {render_slot(@inner_block)}
      </p>
    </div>
    """
  end

  defp form_notice_wrapper_classes(assigns) do
    size_classes =
      case assigns.size do
        :comfortable ->
          ["p-4 border rounded-lg", assigns.margin_bottom && "mb-6"]

        :default ->
          ["p-3 border rounded-md", assigns.margin_bottom && "mb-4"]
      end

    kind_classes =
      case assigns.kind do
        :info -> "bg-blue-50 border-blue-200"
        :error -> "bg-red-50 border-red-200"
        :success -> "bg-green-50 border-green-200"
      end

    [size_classes, kind_classes, assigns.class]
  end

  defp form_notice_icon(:info, :default), do: "hero-information-circle"
  defp form_notice_icon(:error, :default), do: nil
  defp form_notice_icon(:success, :default), do: "hero-check-circle"
  defp form_notice_icon(_kind, false), do: nil
  defp form_notice_icon(_kind, icon) when is_binary(icon), do: icon

  @doc """
  Amber hint that the six-digit bypass code `000000` works in non-prod.

  Hidden in production via `Ysc.Env.non_prod?/0`. Used under phone OTP
  inputs on account setup and user settings.

  ## Examples

      <.verification_dev_hint id="phone-verification-dev-hint" />
  """
  attr :id, :string, default: "verification-dev-hint"

  def verification_dev_hint(assigns) do
    assigns = assign(assigns, :show?, Ysc.Env.non_prod?())

    ~H"""
    <p
      :if={@show?}
      id={@id}
      class="text-xs text-amber-600 mt-2 bg-amber-50 p-2 rounded-sm border border-amber-200"
    >
      <strong>Dev Mode:</strong>
      You can use <code class="bg-amber-100 px-1 rounded-sm">000000</code>
      as the verification code.
    </p>
    """
  end

  @doc """
  "Didn't receive the code?" prompt with a resend link or countdown.

  Pair with `phx-hook="ResendTimer"` on an ancestor. The countdown span
  keeps `data-countdown` and `data-timer-type` so the hook can tick and
  push `resend_timer_expired`.

  ## Examples

      <.verification_resend_prompt
        id="phone-verification-resend"
        channel={:sms}
        event="resend_phone_code"
        disabled_until={@sms_resend_disabled_until}
      />

      <.verification_resend_prompt
        id="email-verification-resend"
        channel={:email}
        event="resend_code"
        disabled_until={@email_resend_disabled_until}
        check_hint="Check your spam folder."
      />
  """
  attr :id, :string, required: true
  attr :channel, :atom, required: true, values: [:email, :sms]
  attr :event, :string, required: true

  attr :disabled_until, :any,
    default: nil,
    doc: "UTC DateTime until which resend is blocked, or nil when allowed"

  attr :check_hint, :string,
    default: nil,
    doc:
      "Where to look for the code. Defaults to messages (SMS) or email (email)."

  def verification_resend_prompt(assigns) do
    seconds = verification_resend_seconds_remaining(assigns.disabled_until)

    assigns =
      assigns
      |> assign(
        :available?,
        verification_resend_available?(assigns.disabled_until)
      )
      |> assign(:seconds_remaining, seconds)
      |> assign(
        :check_hint,
        assigns.check_hint || verification_resend_default_hint(assigns.channel)
      )
      |> assign(:wait_copy, verification_resend_wait_copy(seconds))

    ~H"""
    <p id={@id} class="text-xs text-zinc-600 mt-1">
      Didn't receive the code? {@check_hint}
      <.link
        :if={@available?}
        phx-click={@event}
        phx-disable-with="Sending..."
        class="text-blue-600 hover:underline cursor-pointer"
      >
        Resend the code
      </.link>
      <span
        :if={!@available?}
        id={"#{@id}-countdown"}
        class="text-zinc-500 cursor-not-allowed font-bold"
        data-countdown={@seconds_remaining}
        data-timer-type={Atom.to_string(@channel)}
      >
        {@wait_copy}
      </span>
    </p>
    """
  end

  defp verification_resend_default_hint(:sms), do: "Check your messages."
  defp verification_resend_default_hint(:email), do: "Check your email."

  defp verification_resend_available?(nil), do: true

  defp verification_resend_available?(%DateTime{} = disabled_until) do
    DateTime.compare(disabled_until, DateTime.utc_now()) == :lt
  end

  defp verification_resend_available?(_), do: true

  defp verification_resend_seconds_remaining(%DateTime{} = disabled_until) do
    max(0, DateTime.diff(disabled_until, DateTime.utc_now(), :second))
  end

  defp verification_resend_seconds_remaining(_), do: 0

  defp verification_resend_wait_copy(1),
    do: "You can resend the code in 1 second."

  defp verification_resend_wait_copy(seconds) do
    "You can resend the code in #{seconds} seconds."
  end

  @doc """
  Signed-in identity banner for public forms (contact, volunteer).

  Shows the member's avatar, title-cased name, and email so they can confirm
  who the submission will be attributed to. Pass extra content (for example
  hidden name/email fields) via the inner block.

  ## Examples

      <.submitting_as user={@current_user} />

      <.submitting_as user={@current_user} id="volunteer-submitting-as">
        <input type="hidden" name={@form[:name].name} value={@form[:name].value} />
      </.submitting_as>
  """
  attr :user, :map, required: true
  attr :id, :string, default: "submitting-as"
  attr :class, :any, default: nil
  slot :inner_block

  def submitting_as(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "mb-6 p-4 bg-blue-50 border border-blue-200 rounded-lg",
        @class
      ]}
    >
      <div class="flex items-center gap-3">
        <.user_avatar_image user={@user} class="w-10 h-10 shrink-0" />
        <div>
          <p class="text-sm font-semibold text-blue-900">
            Sending from your account
          </p>
          <p class="text-sm text-blue-700">
            {UserDisplay.full_name(@user)} ({@user.email})
          </p>
        </div>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Department mailto card used on the public contact page.

  ## Examples

      <.mailto_card
        id="contact-card-tahoe"
        email={Ysc.EmailConfig.tahoe_email()}
        icon="hero-home-modern"
        title="Tahoe Cabin"
      >
        Questions about bookings or stays.
      </.mailto_card>
  """
  attr :id, :string, default: nil
  attr :email, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def mailto_card(assigns) do
    ~H"""
    <.link
      id={@id}
      href={"mailto:#{@email}"}
      class={[
        "p-5 border border-zinc-200 rounded-xl hover:bg-zinc-50 hover:border-blue-300 transition duration-200",
        @class
      ]}
    >
      <div class="flex items-start gap-3">
        <.icon
          name={@icon}
          class="w-6 h-6 text-blue-600 shrink-0 mt-0.5"
        />
        <div>
          <h3 class="text-zinc-900 mb-1 type-subhead">{@title}</h3>
          <p class="text-sm text-zinc-600">
            {render_slot(@inner_block)}
          </p>
          <p class="text-sm text-blue-600 mt-2">{@email}</p>
        </div>
      </div>
    </.link>
    """
  end

  @doc """
  Large selectable checkbox card for multi-select interest/option grids.

  Renders a boolean checkbox with a hidden `"false"` companion input so
  unchecked values submit, matching `<.input type="checkbox">`.

  ## Examples

      <.checkbox_card
        field={@form[:interest_events]}
        icon="hero-calendar"
        label="Events & Parties"
        description="Help organize banquets and social gatherings."
      />
  """
  attr :field, Phoenix.HTML.FormField, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :description, :string, required: true

  attr :hover_class, :string,
    default: nil,
    doc: "Optional extra hover utilities (e.g. hover:border-orange-200)"

  attr :rest, :global, include: ~w(phx-debounce disabled)

  def checkbox_card(assigns) do
    field = assigns.field

    assigns =
      assigns
      |> assign(:id, field.id)
      |> assign(:name, field.name)
      |> assign(
        :checked,
        Phoenix.HTML.Form.normalize_value("checkbox", field.value)
      )
      |> assign(
        :aria_label,
        "#{assigns.label}: #{String.trim_trailing(assigns.description, ".")}"
      )

    ~H"""
    <label
      for={@id}
      class={[
        "relative flex flex-col p-5 border-2 rounded-xl cursor-pointer hover:bg-zinc-50 transition border-zinc-200 has-checked:border-blue-600 has-checked:bg-blue-50/50 has-checked:scale-[1.02] group",
        @hover_class
      ]}
    >
      <input type="hidden" name={@name} value="false" />
      <input
        type="checkbox"
        id={@id}
        name={@name}
        value="true"
        checked={@checked}
        aria-label={@aria_label}
        class="absolute top-4 right-4 w-5 h-5 rounded-sm border-zinc-300 text-blue-600 focus:ring-2 focus:ring-blue-500/20 focus:ring-offset-0"
        {@rest}
      />
      <.icon
        name={@icon}
        class="w-8 h-8 text-zinc-500 group-has-checked:text-blue-600 mb-3 transition duration-200 group-has-checked:animate-bounce"
      />
      <span class="font-bold text-zinc-900 leading-tight mb-1">
        {@label}
      </span>
      <span class="text-xs text-zinc-500">{@description}</span>
    </label>
    """
  end

  @doc """
  Amber warning panel with leading icon, optional title, and free-form body (often `{raw/1}` HTML).

  Used for booking eligibility and similar server-controlled notices.

  ## Examples

      <.warning_callout title={@booking_error_title}>
        {raw(@booking_disabled_reason)}
      </.warning_callout>
  """
  attr :id, :string, default: nil
  attr :title, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the outer container"

  slot :inner_block, required: true

  def warning_callout(assigns) do
    ~H"""
    <div
      id={@id}
      class={["bg-amber-50 border border-amber-200 rounded-sm p-4", @class]}
    >
      <div class="flex items-start">
        <div class="shrink-0">
          <.icon
            name="hero-exclamation-triangle-solid"
            class="h-5 w-5 text-amber-600"
          />
        </div>
        <div class="ms-2 flex-1">
          <h3 :if={@title} class="text-sm text-amber-900 type-subhead">
            {@title}
          </h3>
          <div class="mt-2 text-sm text-amber-800">
            <p>{render_slot(@inner_block)}</p>
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Full-width amber banner shown when staff preview unpublished content.

  ## Examples

      <.staff_content_preview_banner
        :if={@content_preview?}
        id="event-content-preview-banner"
        kind={:event}
      />
  """
  attr :id, :string, required: true
  attr :kind, :atom, required: true, values: [:event, :article]

  def staff_content_preview_banner(assigns) do
    assigns =
      assign(
        assigns,
        :message,
        staff_content_preview_message(assigns.kind)
      )

    ~H"""
    <div
      id={@id}
      class="bg-amber-50 border-b border-amber-200 px-4 py-3 text-center"
    >
      <p class="text-sm font-semibold text-amber-900">
        <.icon name="hero-eye" class="w-4 h-4 inline -mt-0.5 me-1" />
        {@message}
      </p>
    </div>
    """
  end

  defp staff_content_preview_message(:event),
    do: "Staff preview — this event is not published yet."

  defp staff_content_preview_message(:article),
    do: "Staff preview — this article is not published yet."

  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :author, :string, required: true
  attr :author_email, :string, required: true
  attr :author_most_connected, :string, required: true
  attr :author_id, :string, required: true
  attr :author_avatar_url, :string, default: nil
  attr :date, :any, required: true
  attr :reply, :boolean, default: false
  attr :form, :any, required: true
  attr :post_id, :string, required: true
  attr :reply_to_comment_id, :string, default: nil
  attr :animate, :boolean, default: false

  def comment(assigns) do
    ~H"""
    <article
      id={@id}
      class={[
        "p-6 bg-zinc-50/50 rounded-xl border border-zinc-100 mb-4 hover:bg-white hover:shadow-xl hover:-translate-y-1 transition duration-300",
        @reply && "mb-3 ml-6"
      ]}
      phx-mounted={
        @animate &&
          JS.transition(
            {"transition ease-in duration-500", "opacity-0 ping", "opacity-100"}
          )
      }
    >
      <footer class="flex justify-between items-center mb-4">
        <div class="flex items-center gap-3">
          <.user_avatar_image
            email={@author_email}
            user_id={@author_id}
            country={@author_most_connected}
            avatar_url={@author_avatar_url}
            class="w-8 h-8 rounded-full ring-2 ring-white shadow-xs"
          />
          <div>
            <p class="text-sm font-bold text-zinc-900 leading-none">
              {@author}
            </p>
            <p class="text-xs text-zinc-500 mt-1 type-eyebrow">
              <time
                pubdate
                datetime={Timex.format!(@date, "%Y-%m-%d", :strftime)}
                title={Timex.format!(@date, "%B %e, %Y", :strftime)}
              >
                {Timex.format!(@date, "%b %e, %Y", :strftime)}
              </time>
            </p>
          </div>
        </div>
      </footer>
      <p class="text-zinc-600 leading-relaxed ps-11 text-sm md:text-base">
        {@text}
      </p>
      <div :if={!@reply} class="flex items-center mt-4 space-x-4">
        <button
          phx-click={JS.show(to: "#reply-to-#{@id}")}
          type="button"
          class="flex items-center text-sm text-zinc-600 hover:text-zinc-800 hover:bg-zinc-100 rounded-sm font-medium px-2 py-1"
        >
          <.icon
            name="hero-chat-bubble-bottom-center-text"
            class="mr-1.5 w-4 h-4 mt-0.5"
          /> Reply
        </button>
      </div>

      <div :if={!@reply} id={"reply-to-#{@id}"} class="hidden mt-2">
        <.form for={@form} id={"reply-form-#{@post_id}-#{@id}"} phx-submit="save">
          <.input
            field={@form[:text]}
            type="textarea"
            id={"reply-comment-#{@id}"}
            rows="4"
            class="px-0 w-full text-sm text-zinc-900 border-0 focus:ring-0 focus:outline-hidden"
            placeholder="Write a nice reply..."
            required
          >
          </.input>
          <input type="hidden" name="comment[post_id]" value={@post_id} />
          <input
            type="hidden"
            name="comment[comment_id]"
            value={@reply_to_comment_id}
          />
          <button
            type="submit"
            class="inline-flex items-center py-2.5 px-4 text-sm font-bold text-center text-zinc-100 bg-blue-700 rounded-sm focus:ring-4 focus:ring-blue-200 hover:bg-blue-800 mt-4"
            phx-click={
              JS.dispatch("submit", to: "reply-form-#{@post_id}-#{@id}")
              |> JS.hide(to: "#reply-to-#{@id}")
            }
          >
            Post Reply
          </button>
          <button
            type="button"
            phx-click={JS.hide(to: "#reply-to-#{@id}")}
            class="inline-flex items-center py-2.5 px-4 text-sm font-bold text-center text-zinc-600 rounded-sm focus:ring-4 hover:bg-zinc-100 mt-4"
          >
            Cancel
          </button>
        </.form>
      </div>
    </article>
    """
  end

  attr :id, :string, required: true

  def dummy_component(assigns) do
    ~H"""
    <div
      id={@id}
      class="max-w-0 sm:min-h-0 md:min-h-0 min-h-0 border border-orange-500 hover:border-orange-500 transition duration-300"
    >
      <p>Dummy component</p>
    </div>
    """
  end

  ## JS Commands

  # Shared motion for show/1, hide/1 and the modal helpers below: one duration
  # for enter and exit, and mirrored start/end states, so appearing and
  # disappearing are the same motion played forwards and backwards.
  #
  # Enter decelerates (ease-out), exit accelerates (ease-in). The exit curve is
  # deliberately NOT the strict time-reversal of the enter curve: reversing a
  # strong ease-out gives a curve that barely moves for most of its duration and
  # then snaps in the last few milliseconds, which reads as a delay followed by a
  # hard cut (measured: still at 70% opacity when the element was hidden).
  #
  # `time` on every JS.show/JS.hide must exceed the CSS duration, because
  # LiveView hides the element and strips the transition classes `time` after the
  # call, but the CSS transition only starts about two animation frames later
  # (LiveView applies the start and run classes over two requestAnimationFrames).
  # With time == duration the last ~35ms is cut off; measured, an exit was hidden
  # while still at 49% opacity. LiveView's default (200ms) cuts a 250ms one short.
  @motion_ms 250
  @motion_time @motion_ms + 50
  @motion_in "transition-[opacity,translate,scale] duration-250 ease-[cubic-bezier(0.32,0.72,0,1)]"
  @motion_out "transition-[opacity,translate,scale] duration-250 ease-[cubic-bezier(0.32,0,0.67,0)]"
  @motion_away "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"
  @motion_here "opacity-100 translate-y-0 sm:scale-100"

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: @motion_time,
      transition: {@motion_in, @motion_away, @motion_here}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: @motion_time,
      transition: {@motion_out, @motion_here, @motion_away}
    )
  end

  def toggle_expanded(js \\ %JS{}, id) do
    js
    |> JS.remove_class(
      "expanded",
      to: "##{id}.expanded"
    )
    |> JS.add_class(
      "expanded",
      to: "##{id}:not(.expanded)"
    )
    |> JS.toggle_class("open", to: "##{id}-hamburger")
  end

  def hide_expanded(js \\ %JS{}, id) do
    js
    |> JS.remove_class(
      "expanded",
      to: "##{id}.expanded"
    )
    |> JS.remove_class("open", to: "##{id}-hamburger")
  end

  def close_menu(js \\ %JS{}, id) do
    hide_expanded(js, id)
  end

  # Modal motion. Uses the shared @motion_* constants (one duration, ease-out in,
  # ease-in out) for both the panel and its backdrop, so the layers never desync.
  #
  # On phones the panel is a full-height sheet that slides up from the bottom
  # (and can be dragged back down: see the ModalSheet hook). From `sm` up it
  # scales from the point that opened it (see modal_origin.js).
  @modal_time @motion_time
  @modal_enter @motion_in
  @modal_exit @motion_out
  @modal_away "opacity-0 translate-y-full sm:translate-y-0 sm:scale-[0.92]"
  @modal_here "opacity-100 translate-y-0 sm:scale-100"

  def show_modal(js \\ %JS{}, id) when is_binary(id) do
    js
    |> JS.dispatch("ysc:modal-opening", to: "##{id}-container")
    |> JS.show(to: "##{id}")
    |> JS.show(
      to: "##{id}-bg",
      time: @modal_time,
      transition:
        {"transition-opacity duration-250 ease-out", "opacity-0", "opacity-100"}
    )
    |> JS.show(
      to: "##{id}-container",
      time: @modal_time,
      transition: {@modal_enter, @modal_away, @modal_here}
    )
    |> JS.add_class("overflow-hidden", to: "body")
    |> JS.focus_first(to: "##{id}-content")
  end

  def hide_modal(js \\ %JS{}, id) do
    js
    |> JS.dispatch("ysc:modal-closing", to: "##{id}-container")
    |> JS.hide(
      to: "##{id}-bg",
      time: @modal_time,
      transition:
        {"transition-opacity duration-250 ease-in", "opacity-100", "opacity-0"}
    )
    |> JS.hide(
      to: "##{id}-container",
      time: @modal_time,
      transition: {@modal_exit, @modal_here, @modal_away}
    )
    |> JS.hide(
      to: "##{id}",
      time: @modal_time,
      transition: {"block", "block", "hidden"}
    )
    |> JS.remove_class("overflow-hidden", to: "body")
    |> JS.pop_focus()
  end

  def show_sidebar(to) do
    JS.remove_class("-translate-x-full", to: to)
    |> JS.add_class("transform-none", to: to)
    |> JS.show(
      to: "#drawer-backdrop",
      transition:
        {"transition-opacity ease-out duration-75", "opacity-0", "opacity-100"}
    )
    |> JS.set_attribute({"aria-expanded", "true"}, to: to)
  end

  def hide_sidebar(to) do
    JS.remove_class("transform-none", to: to)
    |> JS.add_class("-translate-x-full", to: to)
    |> JS.hide(
      to: "#drawer-backdrop",
      transition:
        {"transition-opacity ease-in duration-75", "opacity-100", "opacity-0"}
    )
    |> JS.set_attribute({"aria-expanded", "false"}, to: to)
  end

  def toggle_dropdown(to) do
    %{
      menu: menu,
      button: button,
      show_transition: show_in,
      hide_transition: hide_out
    } =
      dropdown_js_targets(to)

    JS.toggle(to: menu, in: show_in, out: hide_out)
    |> JS.toggle_class("dropdown-open", to: button)
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: button)
  end

  def show_dropdown(to) do
    %{menu: menu, button: button, show_transition: show_in} =
      dropdown_js_targets(to)

    JS.show(to: menu, transition: show_in)
    |> JS.set_attribute({"aria-expanded", "true"}, to: button)
    |> JS.add_class("dropdown-open", to: button)
  end

  def hide_dropdown(to) do
    %{menu: menu, button: button, hide_transition: hide_out} =
      dropdown_js_targets(to)

    JS.hide(to: menu, transition: hide_out)
    |> JS.set_attribute({"aria-expanded", "false"}, to: button)
    |> JS.remove_class("dropdown-open", to: button)
  end

  defp dropdown_js_targets(to) do
    id = String.replace(to, "#", "")

    show_transition =
      {"transition ease-out duration-75", "transform opacity-0 scale-95",
       "transform opacity-100 scale-100"}

    hide_transition =
      {"transition ease-in duration-75", "transform opacity-100 scale-100",
       "transform opacity-0 scale-95"}

    %{
      menu: to,
      button: "##{id}Link",
      show_transition: show_transition,
      hide_transition: hide_transition
    }
  end

  @doc """
  Closes a dropdown opened via `toggle_dropdown/1` without toggling.

  Idempotent: safe to call when the menu is already closed (e.g. click-away).
  """
  def close_dropdown(to), do: hide_dropdown(to)

  @spec translate_error({binary(), keyword() | map()}) :: binary()
  @doc """
  Translates an error message using gettext.
  """
  def translate_error(error), do: FormHelpers.translate_error(error)

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  def random_id(prefix) do
    prefix <>
      "_" <> (:crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false))
  end

  @doc """
  Renders a notice banner explaining that membership billing is paused because a
  household member holds a board position.

  Pass `board_member` (the `%User{}` with the board position) and `current_user`
  (the signed-in user) so the copy can be personalised:
  - If `current_user` is the board member themselves, the copy uses "you".
  - Otherwise it names the relevant household member.

  ## Examples

      <.board_pause_notice board_member={@membership_paused_by_board} current_user={@current_user} />

  """
  attr :board_member, :any, required: true
  attr :current_user, :any, required: true

  def board_pause_notice(assigns) do
    ~H"""
    <div
      id="board-pause-notice"
      class="bg-blue-50 border border-blue-200 rounded-md p-4"
    >
      <div class="flex gap-3">
        <.icon
          name="hero-shield-check"
          class="h-5 w-5 text-blue-500 shrink-0 mt-0.5"
        />
        <div class="text-sm text-blue-800 space-y-1">
          <p class="font-semibold">Membership billing paused — board volunteer</p>
          <p>
            <%= if @board_member.id == @current_user.id do %>
              Your membership billing is currently paused while you serve as <span class="font-medium">{Ysc.Accounts.format_board_position(@board_member.board_position)}</span>.
            <% else %>
              Your membership billing is currently paused because
              <span class="font-medium">
                {board_member_display_name(@board_member)}
              </span>
              serves as <span class="font-medium">{Ysc.Accounts.format_board_position(@board_member.board_position)}</span>.
            <% end %>
            Billing will resume automatically 6 months after the board service ends.
          </p>
        </div>
      </div>
    </div>
    """
  end

  defp board_member_display_name(%{first_name: first, last_name: last}) do
    case {first, last} do
      {nil, nil} -> "a household member"
      {nil, last} -> last
      {first, nil} -> first
      {first, last} -> "#{first} #{last}"
    end
  end

  @doc """
  Notice that a membership plan change is scheduled.

  Used three times on the membership settings page (family member, lifetime,
  and regular membership cards). Set `family?` on the family-member card so
  the copy names the primary member.

  ## Examples

      <.scheduled_plan_change_notice
        info={@scheduled_downgrade_info}
        timezone={@timezone}
      />

      <.scheduled_plan_change_notice
        info={@scheduled_downgrade_info}
        timezone={@timezone}
        family?={true}
        primary_user={@primary_user}
      />
  """
  attr :info, :map, required: true
  attr :timezone, :string, required: true
  attr :primary_user, :any, default: nil
  attr :family?, :boolean, default: false
  attr :id, :string, default: "scheduled-downgrade-notice"

  def scheduled_plan_change_notice(assigns) do
    assigns =
      assign(assigns, %{
        plan_label: plan_change_label(assigns.info.target_plan),
        date_label:
          format_plan_change_date(assigns.info.effective_date, assigns.timezone)
      })

    ~H"""
    <.callout
      type="warning"
      icon="hero-arrow-trending-down"
      id={@id}
      data-testid="scheduled-downgrade-notice"
    >
      <:title>Plan change scheduled</:title>
      <p>
        <%= cond do %>
          <% @family? && @primary_user -> %>
            The membership from
            <strong>
              {@primary_user.first_name} {@primary_user.last_name}
            </strong>
            will change to
          <% @family? -> %>
            Your family membership will change to
          <% true -> %>
            Your membership will change to
        <% end %>
        <strong>{@plan_label}</strong>
        on <strong>{@date_label}</strong>. You will keep your current benefits until then.
      </p>
      <:actions>
        <.button
          id="cancel-scheduled-downgrade-btn"
          phx-click="cancel-scheduled-downgrade"
          phx-disable-with="Updating..."
          variant="outline"
          color="amber"
          data-confirm="Cancel your scheduled plan change and keep your current membership? You will stay on your current plan and will not switch on the date shown above."
        >
          Keep my current plan
        </.button>
      </:actions>
    </.callout>
    """
  end

  defp plan_change_label(plan) when is_atom(plan),
    do: plan |> Atom.to_string() |> String.capitalize()

  defp plan_change_label(plan) when is_binary(plan), do: String.capitalize(plan)
  defp plan_change_label(_), do: ""

  defp format_plan_change_date(%DateTime{} = dt, timezone) do
    dt
    |> YscWeb.TimeZone.shift(timezone)
    |> DateTime.to_date()
    |> DateDisplay.format_date_long()
  end

  defp format_plan_change_date(%Date{} = date, _timezone),
    do: DateDisplay.format_date_long(date)

  defp format_plan_change_date(_, _), do: ""

  @doc """
  Renders a membership status display component.

  ## Examples

      <.membership_status current_membership={@current_membership} />
      <.membership_status current_membership={@current_membership} primary_user={@primary_user} is_sub_account={true} />

  """
  attr :current_membership, :any, required: true
  attr :primary_user, :any, default: nil
  attr :is_sub_account, :boolean, default: false
  attr :scheduled_downgrade_info, :any, default: nil
  attr :timezone, :string, default: YscWeb.TimeZone.default()
  attr :class, :string, default: ""

  def membership_status(assigns) do
    ~H"""
    <div
      :if={@current_membership != nil && membership_active?(@current_membership)}
      class={["space-y-4", @class]}
    >
      <div :if={membership_cancelled?(@current_membership)}>
        <div class="bg-yellow-50 border border-yellow-200 rounded-md p-4">
          <p class="text-sm text-yellow-800 font-semibold">
            <.icon
              name="hero-clock"
              class="w-5 h-5 text-yellow-600 inline-block -mt-0.5 me-2"
            />
            <%= if @is_sub_account do %>
              <%= if @primary_user do %>
                The membership from
                <strong>
                  {@primary_user.first_name} {@primary_user.last_name}
                </strong>
                has been canceled.
              <% else %>
                Your family membership has been canceled.
              <% end %>
            <% else %>
              Your membership has been canceled.
            <% end %>
          </p>

          <p
            :if={get_membership_renewal_date(@current_membership) != nil}
            class="text-sm text-yellow-900 mt-2"
          >
            <%= if @is_sub_account do %>
              You will still have access to membership benefits until <strong>
              {DateDisplay.format_date_in_zone(get_membership_ends_at(@current_membership), @timezone)}
              </strong>, after which you won't be able to book cabins, buy member event tickets, or use other member-only benefits until you renew.
            <% else %>
              You are still an active member until <strong>
              {DateDisplay.format_date_in_zone(get_membership_ends_at(@current_membership), @timezone)}
              </strong>, after which you won't be able to book cabins, buy member event tickets, or use other member-only benefits until you renew.
            <% end %>
          </p>
        </div>
      </div>

      <div :if={
        !membership_cancelled?(@current_membership) &&
          !membership_scheduled_for_cancellation?(@current_membership)
      }>
        <div class="bg-green-50 border border-green-200 rounded-md p-4">
          <p class="text-sm text-green-800 font-semibold">
            <.icon
              name="hero-check-circle"
              class="w-5 h-5 text-green-600 inline-block -mt-0.5 me-2"
            />
            <%= if @is_sub_account do %>
              You have access to an active
              <strong>{get_membership_type(@current_membership)}</strong>
              membership
              <%= if @primary_user do %>
                from
                <strong>
                  {@primary_user.first_name} {@primary_user.last_name}
                </strong>
              <% end %>.
            <% else %>
              You have an active
              <strong>{get_membership_type(@current_membership)}</strong>
              membership.
            <% end %>
          </p>

          <%= if @is_sub_account && @primary_user do %>
            <p class="text-sm text-green-900 mt-2">
              As a family member, you share all membership benefits through <strong>{@primary_user.first_name} {@primary_user.last_name}</strong>.
            </p>
          <% end %>

          <p
            :if={
              get_membership_renewal_date(@current_membership) != nil &&
                !@is_sub_account
            }
            class="text-sm text-green-900 mt-2"
          >
            Your membership will
            <strong class="text-green-900">automatically renew</strong>
            on
            <strong class="text-green-900">
              {DateDisplay.format_date_in_zone(
                get_membership_renewal_date(@current_membership),
                @timezone
              )}
            </strong>
            unless you turn off automatic renewal beforehand.
          </p>

          <p
            :if={get_membership_type(@current_membership) == "Lifetime"}
            class="text-sm text-green-900 mt-2 font-medium"
          >
            <%= if @is_sub_account do %>
              The lifetime membership never expires and includes all Family membership perks.
            <% else %>
              Your lifetime membership never expires and includes all Family membership perks.
            <% end %>
          </p>
        </div>
      </div>

      <div :if={
        !membership_cancelled?(@current_membership) &&
          membership_scheduled_for_cancellation?(@current_membership) &&
          @scheduled_downgrade_info == nil
      }>
        <div class="bg-yellow-50 border border-yellow-200 rounded-md p-4">
          <p class="text-sm text-yellow-800 font-semibold">
            <.icon
              name="hero-clock"
              class="w-5 h-5 text-yellow-600 inline-block -mt-0.5 me-2"
            />
            <%= if @is_sub_account do %>
              <%= if @primary_user do %>
                The membership from
                <strong>
                  {@primary_user.first_name} {@primary_user.last_name}
                </strong>
                will not automatically renew.
              <% else %>
                Your family membership will not automatically renew.
              <% end %>
            <% else %>
              Your <strong>{get_membership_type(@current_membership)}</strong>
              membership will not automatically renew.
            <% end %>
          </p>

          <p
            :if={get_membership_renewal_date(@current_membership) != nil}
            class="text-sm text-yellow-900 mt-2"
          >
            <%= if @is_sub_account do %>
              You will still have access to membership benefits until <strong>
              {DateDisplay.format_date_in_zone(get_membership_renewal_date(@current_membership), @timezone)}
              </strong>. After that date, you won't be able to book cabins, buy member event tickets, or use other member-only benefits until you renew.
            <% else %>
              You are still an active member until <strong>
              {DateDisplay.format_date_in_zone(get_membership_renewal_date(@current_membership), @timezone)}
              </strong>. After that date, you won't be able to book cabins, buy member event tickets, or use other member-only benefits until you renew.
            <% end %>
          </p>
        </div>
      </div>
    </div>

    <div
      :if={
        @current_membership == nil ||
          (!membership_active?(@current_membership) &&
             !membership_cancelled?(@current_membership))
      }
      class="space-y-4"
    >
      <div class="flex items-center justify-between p-4 bg-red-50 rounded-xl border border-red-200">
        <div class="flex items-center">
          <div class="shrink-0">
            <.icon name="hero-exclamation-triangle" class="w-8 h-8 text-red-600" />
          </div>
          <div class="ml-3">
            <h3 class="text-lg text-red-900 type-subhead">No Active Membership</h3>
            <p class="text-sm text-red-700">
              <%= if @is_sub_account do %>
                <%= if @primary_user do %>
                  <strong>{@primary_user.first_name} {@primary_user.last_name}</strong>
                  does not have an active membership. You need an active family membership to access YSC events and benefits.
                <% else %>
                  The member who manages your family account does not have an active membership. You need an active family membership to access YSC events and benefits.
                <% end %>
              <% else %>
                You need an active membership to access YSC events and benefits.
              <% end %>
            </p>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp get_membership_type(membership),
    do: YscWeb.UserAuth.get_membership_type_display_string(membership)

  # Helper functions to handle different membership data structures
  defp membership_active?(%{type: :lifetime}), do: true

  defp membership_active?(%{subscription: subscription})
       when is_map(subscription) do
    Ysc.Subscriptions.active?(subscription)
  end

  defp membership_active?(subscription) when is_struct(subscription) do
    Ysc.Subscriptions.active?(subscription)
  end

  defp membership_active?(_), do: false

  defp membership_cancelled?(%{type: :lifetime}), do: false

  defp membership_cancelled?(%{subscription: subscription})
       when is_map(subscription) do
    Ysc.Subscriptions.cancelled?(subscription)
  end

  defp membership_cancelled?(subscription) when is_struct(subscription) do
    Ysc.Subscriptions.cancelled?(subscription)
  end

  defp membership_cancelled?(_), do: false

  defp membership_scheduled_for_cancellation?(%{type: :lifetime}), do: false

  defp membership_scheduled_for_cancellation?(%{subscription: subscription})
       when is_map(subscription) do
    Ysc.Subscriptions.scheduled_for_cancellation?(subscription)
  end

  defp membership_scheduled_for_cancellation?(subscription)
       when is_struct(subscription) do
    Ysc.Subscriptions.scheduled_for_cancellation?(subscription)
  end

  defp get_membership_ends_at(%{type: :lifetime}), do: nil

  defp get_membership_ends_at(%{subscription: subscription})
       when is_map(subscription) do
    subscription.ends_at
  end

  defp get_membership_ends_at(subscription) when is_struct(subscription) do
    subscription.ends_at
  end

  defp get_membership_renewal_date(%{type: :lifetime}), do: nil

  defp get_membership_renewal_date(%{renewal_date: renewal_date})
       when not is_nil(renewal_date) do
    renewal_date
  end

  defp get_membership_renewal_date(%{subscription: subscription})
       when is_map(subscription) do
    subscription.current_period_end
  end

  defp get_membership_renewal_date(subscription) when is_struct(subscription) do
    subscription.current_period_end
  end

  # Layout for the hero flag grid: a plain CSS Grid (cols x rows), but only every
  # other cell in a checkerboard (row + col even) actually gets a flag, leaving
  # the rest of the track empty — that's what produces the diamond/lattice look
  # instead of a solid block. Cells stay strictly aligned to the grid (each flag
  # is explicitly placed via grid-row/grid-column) so it still reads as a grid
  # even when only a couple of columns are visible past the hero media's edge.
  # Flag choice hashes each cell's position, nudging collisions so no cell
  # repeats its nearest diamond neighbors (up-left, up-right).
  defp hero_flag_cells(cols, rows, flags) do
    n = length(flags)

    cells =
      for row <- 0..(rows - 1),
          col <- 0..(cols - 1),
          rem(row + col, 2) == 0,
          reduce: %{} do
        acc ->
          up_left = row > 0 && col > 0 && Map.get(acc, {row - 1, col - 1})

          up_right =
            row > 0 && col < cols - 1 && Map.get(acc, {row - 1, col + 1})

          base = rem(:erlang.phash2({row, col, :hero_flag_grid}), n)
          code = hero_flag_pick(flags, n, base, up_left, up_right)

          Map.put(acc, {row, col}, code)
      end

    for row <- 0..(rows - 1), col <- 0..(cols - 1), rem(row + col, 2) == 0 do
      {Map.fetch!(cells, {row, col}), row, col}
    end
  end

  defp hero_flag_pick(flags, n, base, left, top) do
    Enum.find_value(0..(n - 1), fn offset ->
      candidate = Enum.at(flags, rem(base + offset, n))
      if candidate != left and candidate != top, do: candidate
    end)
  end

  @doc """
  Renders a hero section with a background image or video and optional overlay content.

  The hero is designed to work with a transparent navigation bar. When using this
  component, set `hero_mode: true` in your LiveView assigns to enable transparent
  navigation with white text.

  Media is capped at 1920px and centered so ultrawide viewports do not stretch a
  single asset edge-to-edge. Side gaps use the section background fill.

  ## Examples

      <.hero image={~p"/images/hero-bg.webp"} height="70vh">
        <:title>Welcome to YSC</:title>
        <:subtitle>Your Scandinavian community in the Bay Area</:subtitle>
        <:cta>
          <.link navigate={~p"/events"} class="btn-primary">View Events</.link>
        </:cta>
      </.hero>

      <.hero video={~p"/video/hero.mp4"} height="100vh">
        <:title>Welcome</:title>
      </.hero>

  """
  attr :image, :string, default: nil, doc: "Path to the background image"

  attr :image_srcset, :string,
    default: nil,
    doc: "Optional srcset for the background image"

  attr :video, :string,
    default: nil,
    doc: "Path to the background video (takes precedence over image)"

  attr :poster, :string,
    default: nil,
    doc: "Path to the poster image shown while video is loading"

  attr :poster_srcset, :string,
    default: nil,
    doc: "Optional srcset for the poster image"

  attr :sizes, :string,
    default: "(max-width: 1920px) 100vw, 1920px",
    doc: "sizes attribute for responsive hero images"

  attr :captions, :string,
    default: nil,
    doc:
      "URL to WebVTT captions file (kind=captions). Defaults to shared hero captions when video is set."

  attr :height, :string,
    default: "70vh",
    doc: "Height of the hero section (e.g., '100vh', '500px')"

  attr :overlay, :boolean,
    default: true,
    doc: "Whether to show a dark overlay for text readability"

  attr :overlay_opacity, :string,
    default: "bg-black/40",
    doc: "Tailwind class for overlay opacity"

  attr :class, :string,
    default: nil,
    doc: "Additional classes for the hero container"

  attr :flag_grid, :boolean,
    default: true,
    doc:
      "Show a subtle animated grid of Nordic flags blended over the media as background texture"

  attr :flag_grid_id, :string,
    default: "hero-flag-grid",
    doc:
      "DOM id for the flag grid; override if a page renders more than one hero"

  slot :title, doc: "The main hero title"
  slot :subtitle, doc: "Secondary text below the title"
  slot :cta, doc: "Call-to-action buttons or links"
  slot :inner_block, doc: "Additional custom content"

  @nordic_flags ["fi-se", "fi-no", "fi-dk", "fi-fi", "fi-is"]
  @hero_flag_grid_cols 22
  @hero_flag_grid_rows 12

  def hero(assigns) do
    bleed_src = assigns.poster || assigns.image

    bleed_srcset =
      if assigns.poster, do: assigns.poster_srcset, else: assigns.image_srcset

    assigns =
      assigns
      |> assign(:bleed_src, bleed_src)
      |> assign(:bleed_srcset, bleed_srcset)

    ~H"""
    <section
      id="hero-section"
      phx-hook={@video && "HeroVideoControls"}
      class={[
        "relative w-full flex items-center justify-center overflow-clip hero-nav-overlap bg-zinc-950",
        @video && "group",
        @class
      ]}
      style={"min-height: #{@height};"}
    >
      <div class="hero-media-stage">
        <.hero_flag_grid :if={@flag_grid} id={@flag_grid_id} />

        <%!-- Lazy: the bleed is display:none below 1921px. Eager would let the
             preload scanner request the shared poster URL from here first at
             low priority, defeating fetchpriority="high" on the LCP image. --%>
        <div :if={@bleed_src} class="hero-media-stage__bleed" aria-hidden="true">
          <img
            src={@bleed_src}
            srcset={@bleed_srcset}
            sizes="100vw"
            alt=""
            loading="lazy"
            decoding="async"
          />
        </div>
        <div class="hero-media-stage__inner">
          <img
            :if={@video && @poster}
            src={@poster}
            srcset={@poster_srcset}
            sizes={@poster_srcset && @sizes}
            alt=""
            aria-hidden="true"
            fetchpriority="high"
            loading="eager"
          />
          <img
            :if={!@video && @image}
            src={@image}
            srcset={@image_srcset}
            sizes={@image_srcset && @sizes}
            alt=""
            aria-hidden="true"
            fetchpriority="high"
            loading="eager"
          />
          <%!-- No HTML autoplay: LiveView morphdom calls video.play() on autoplay
               nodes without catching NotAllowedError (common on iOS Safari). Playback
               is started by HeroVideoControls with a caught promise instead.
               No poster attribute: the responsive poster <img> above already
               shows through until the first frame, and a poster here would
               download a second, full-size copy. --%>
          <video
            :if={@video}
            id="hero-video"
            muted
            loop
            playsinline
            preload="metadata"
          >
            <source src={@video} type="video/mp4" />
            <track
              kind="captions"
              src={@captions || "/video/hero_captions.vtt"}
              srclang="en"
              label="English"
            />
          </video>

          <div
            :if={@overlay}
            class={["absolute inset-0 z-1", @overlay_opacity]}
            aria-hidden="true"
          />

          <%!-- Pause/play control: visible on hover (or always on touch) for performance --%>
          <div
            :if={@video}
            class="absolute bottom-4 right-4 z-20 opacity-0 transition-opacity duration-200 group-hover:opacity-100 group-focus-within:opacity-100 max-md:opacity-100"
          >
            <button
              type="button"
              data-hero-video-toggle
              aria-label="Pause video"
              class="flex h-12 w-12 items-center justify-center rounded-full bg-zinc-900/40 border border-white/30 text-white shadow-lg hover:bg-zinc-900/55 hover:border-white/50 transition-colors focus:outline-hidden focus:ring-2 focus:ring-white/50 focus:ring-offset-2 focus:ring-offset-transparent"
            >
              <span class="pause-icon inline-flex in-[.paused]:hidden">
                <.icon name="hero-pause" class="w-6 h-6" />
              </span>
              <span class="play-icon hidden in-[.paused]:inline-flex!">
                <.icon name="hero-play" class="w-6 h-6" />
              </span>
            </button>
          </div>
        </div>
      </div>

      <div class="relative z-10 w-full min-w-0 max-w-(--breakpoint-lg) mx-auto px-5 sm:px-6 py-12 sm:py-14 md:py-16 text-center text-white box-border flex flex-col items-center justify-center">
        <h1
          :if={@title != []}
          class="text-4xl md:text-5xl lg:text-6xl drop-shadow-lg type-display"
        >
          {render_slot(@title)}
        </h1>

        <p
          :if={@subtitle != []}
          class="mt-6 text-lg md:text-xl lg:text-2xl max-w-2xl mx-auto drop-shadow-md"
        >
          {render_slot(@subtitle)}
        </p>

        <div :if={@cta != []} class="mt-8 flex flex-wrap gap-4 justify-center">
          {render_slot(@cta)}
        </div>

        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc """
  Renders a subtle, animated grid of Nordic flags (grayscale, occasionally
  blooming into color) confined to the space around a hero's media. Meant to be
  dropped inside any `.hero-media-stage` (as its first child, before
  `.hero-media-stage__bleed`/`__inner`) so it sits behind the media and only shows
  through in the margin space around it — see `hero/1` for the built-in usage.

  Requires a unique `id` when a page renders more than one hero (e.g. separate
  logged-in/logged-out hero sections).

  ## Examples

      <div class="hero-media-stage">
        <.hero_flag_grid id="tahoe-hero-flag-grid" />
        <div class="hero-media-stage__bleed">...</div>
        <div class="hero-media-stage__inner">...</div>
      </div>
  """
  attr :id, :string, required: true

  def hero_flag_grid(assigns) do
    flag_cells =
      hero_flag_cells(@hero_flag_grid_cols, @hero_flag_grid_rows, @nordic_flags)

    assigns = assign(assigns, :flag_cells, flag_cells)

    ~H"""
    <div
      id={@id}
      phx-hook="HeroFlagGrid"
      phx-update="ignore"
      class="hero-flag-grid"
      aria-hidden="true"
    >
      <div class="hero-flag-grid__tile">
        <.flag
          :for={{code, row, col} <- @flag_cells}
          country={code}
          class="hero-flag-grid__cell"
          style={"grid-row: #{row + 1}; grid-column: #{col + 1};"}
        />
      </div>
    </div>
    """
  end

  @doc """
  Renders an official "Add to Apple Wallet" badge linking to the given href.

  Uses Apple's provided SVG artwork as required by the
  Add to Apple Wallet badge guidelines.

  ## Examples

      <.add_to_wallet_button href="/wallet/tickets/abc123" />
  """
  attr :href, :string, required: true

  def add_to_wallet_button(assigns) do
    ~H"""
    <a href={@href}>
      <img
        src={~p"/images/apple/US-UK_Add_to_Apple_Wallet_RGB_101421.svg"}
        alt="Add to Apple Wallet"
        class="block w-[200px]"
      />
    </a>
    """
  end

  @doc """
  Horizontal rule with a centered label, used between alternative actions.

  Sign-in, re-authentication, and similar screens place this between OAuth /
  passkey options and a password form. Payment-method settings uses the same
  rule between saved cards and the add-new action; pass `show_label={false}`
  to keep the line when the label should hide.

  ## Examples

      <.labeled_divider id="login-or-divider" class="my-6" line_class="border-zinc-300">
        or
      </.labeled_divider>

      <.labeled_divider id="reauth-oauth-or-divider">OR</.labeled_divider>

      <.labeled_divider
        id="payment-add-new-divider"
        class="my-6"
        show_label={!@show_new_payment_form}
        label_class="bg-white px-3 text-xs text-zinc-500 type-eyebrow"
      >
        Add new
      </.labeled_divider>
  """
  attr :id, :string, required: true

  attr :class, :any,
    default: nil,
    doc: "Extra classes on the wrapper (e.g. `my-6` for vertical spacing)"

  attr :line_class, :string,
    default: "border-zinc-200",
    doc: "Border color class for the rule"

  attr :label_class, :any,
    default: "bg-white px-2 text-zinc-500",
    doc: "Classes on the centered label span"

  attr :show_label, :boolean,
    default: true,
    doc: "When false, renders only the rule (e.g. while an add form is open)"

  slot :inner_block, required: true

  def labeled_divider(assigns) do
    ~H"""
    <div id={@id} class={["relative", @class]}>
      <div class="absolute inset-0 flex items-center" aria-hidden="true">
        <div class={["w-full border-t", @line_class]}></div>
      </div>
      <div
        :if={@show_label}
        class="relative flex justify-center items-center text-sm leading-none"
      >
        <span class={@label_class}>{render_slot(@inner_block)}</span>
      </div>
    </div>
    """
  end

  @doc """
  Inline circular busy spinner for in-place actions (deleting a row, overlay
  on an avatar). Decorative: `aria-hidden` so surrounding buttons keep their
  accessible name.

  For a labeled loading row, prefer `<.async_section_loader>`.

  ## Examples

      <.loading_spinner id="delete-pm-spinner" class="w-4 h-4 text-red-600" />

      <.loading_spinner
        id="avatar-processing-spinner"
        class="w-8 h-8 text-blue-600"
      />
  """
  attr :id, :string, required: true

  attr :class, :any,
    default: "w-5 h-5",
    doc: "Size and color utilities (merged with `animate-spin`)"

  def loading_spinner(assigns) do
    ~H"""
    <svg
      id={@id}
      class={["animate-spin", @class]}
      xmlns="http://www.w3.org/2000/svg"
      fill="none"
      viewBox="0 0 24 24"
      aria-hidden="true"
    >
      <circle
        class="opacity-25"
        cx="12"
        cy="12"
        r="10"
        stroke="currentColor"
        stroke-width="4"
      />
      <path
        class="opacity-75"
        fill="currentColor"
        d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z"
      />
    </svg>
    """
  end

  @doc """
  Renders an OAuth provider button with brand icon styling.

  Use for sign-in and re-authentication flows. Pass LiveView event attrs via
  `phx-click`, `phx-target`, and related global attributes.

  ## Examples

      <.oauth_button
        provider={:google}
        label="Sign in with Google"
        phx-click="sign_in_with_google"
      />

      <.oauth_button
        provider={:facebook}
        label="Continue with Facebook"
        phx-click="reauth_with_facebook"
        phx-target={@myself}
      />
  """
  attr :provider, :atom, required: true, values: [:google, :facebook]
  attr :label, :string, required: true
  attr :class, :string, default: nil

  attr :rest, :global,
    include: ~w(phx-click phx-target phx-disable-with disabled id)

  def oauth_button(assigns) do
    assigns =
      assign(
        assigns,
        :button_class,
        [
          "w-full flex items-center justify-center gap-2 h-10 border-zinc-300 text-zinc-700",
          assigns[:class]
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")
      )

    ~H"""
    <.button
      type="button"
      variant="outline"
      class={@button_class}
      {@rest}
    >
      <.oauth_provider_icon provider={@provider} />
      {@label}
    </.button>
    """
  end

  attr :provider, :atom, required: true, values: [:google, :facebook]

  defp oauth_provider_icon(%{provider: :google} = assigns) do
    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      height="20"
      viewBox="0 0 24 24"
      width="20"
      class="w-5 h-5"
      aria-hidden="true"
    >
      <path
        d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z"
        fill="#4285F4"
      />
      <path
        d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z"
        fill="#34A853"
      />
      <path
        d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.07H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.93l2.85-2.22.81-.62z"
        fill="#FBBC05"
      />
      <path
        d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.07l3.66 2.84c.87-2.6 3.3-4.53 6.16-4.53z"
        fill="#EA4335"
      />
      <path d="M1 1h22v22H1z" fill="none" />
    </svg>
    """
  end

  defp oauth_provider_icon(%{provider: :facebook} = assigns) do
    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      height="20"
      viewBox="0 0 24 24"
      width="20"
      class="w-5 h-5"
      aria-hidden="true"
    >
      <path
        d="M24 12.073c0-6.627-5.373-12-12-12s-12 5.373-12 12c0 5.99 4.388 10.954 10.125 11.854v-8.385H7.078v-3.47h3.047V9.43c0-3.007 1.792-4.669 4.533-4.669 1.312 0 2.686.235 2.686.235v2.953H15.83c-1.491 0-1.956.925-1.956 1.874v2.25h3.328l-.532 3.47h-2.796v8.385C19.612 23.027 24 18.062 24 12.073z"
        fill="#1877F2"
      />
    </svg>
    """
  end

  @doc """
  Renders an official "Add to Google Wallet" badge linking to the given href.

  Uses Google's provided SVG artwork as required by the
  Add to Google Wallet badge guidelines. Opens in a new tab since the save URL
  navigates to Google's domain.

  ## Examples

      <.add_to_google_wallet_button href="https://pay.google.com/gp/v/save/..." />
  """
  attr :href, :string, required: true

  def add_to_google_wallet_button(assigns) do
    ~H"""
    <a href={@href} target="_blank" rel="noopener noreferrer">
      <img
        src={~p"/images/google/enGB_add_to_google_wallet_add-wallet-badge.svg"}
        alt="Add to Google Wallet"
        class="block w-[200px]"
      />
    </a>
    """
  end

  @doc """
  Renders a QR code as an inline SVG.

  ## Examples

      <.qr_code data="https://example.com" />
      <.qr_code data={@token} size={200} class="mx-auto" />
  """
  attr :data, :string, required: true
  attr :size, :integer, default: 250
  attr :class, :string, default: ""

  def qr_code(assigns) do
    svg =
      assigns.data
      |> EQRCode.encode()
      |> EQRCode.svg(width: assigns.size)

    assigns = assign(assigns, :svg, svg)

    ~H"""
    <div class={["inline-block", @class]}>
      {Phoenix.HTML.raw(@svg)}
    </div>
    """
  end

  @doc """
  Membership QR modal shown from the home dashboard and membership settings.

  Callers keep their own `:if` so the modal is omitted from the DOM when
  closed. Pair with `YscWeb.MembershipQr.show/2` and `hide/1`.

  ## Examples

      <.membership_qr_modal
        :if={@show_membership_qr}
        id="membership-qr-modal"
        token={@membership_qr_token}
        details={@membership_qr_details}
        timezone={@timezone}
        apple_wallet_enabled?={@apple_wallet_membership_enabled?}
        google_wallet_enabled?={@google_wallet_membership_enabled?}
        wallet_platform={@wallet_platform}
      />
  """
  attr :id, :string, required: true
  attr :token, :string, required: true
  attr :details, :any, default: nil
  attr :timezone, :string, required: true
  attr :apple_wallet_enabled?, :boolean, default: false
  attr :google_wallet_enabled?, :boolean, default: false
  attr :wallet_platform, :atom, required: true

  def membership_qr_modal(assigns) do
    ~H"""
    <.modal id={@id} show on_cancel={JS.push("hide_membership_qr")}>
      <div class="text-center">
        <h3 class="text-xl text-zinc-900 mb-1 type-subhead">
          My Membership QR
        </h3>
        <p class="text-sm text-zinc-500 mb-5">
          Show this at check-in so a volunteer can confirm your membership.
        </p>
        <.qr_code
          data={@token}
          size={250}
          class="mx-auto p-2 rounded-lg border"
        />
        <%= if @apple_wallet_enabled? &&
            @wallet_platform in [:apple_only, :both] do %>
          <div class="flex justify-center mt-4">
            <.add_to_wallet_button href={~p"/wallet/membership"} />
          </div>
        <% end %>
        <%= if @google_wallet_enabled? &&
            @wallet_platform in [:google_only, :both] do %>
          <div class="flex justify-center mt-2">
            <.add_to_google_wallet_button href={~p"/wallet/membership/google"} />
          </div>
        <% end %>
        <%= if @details do %>
          <div class="mt-5 rounded-xl bg-zinc-50 border border-zinc-200 divide-y divide-zinc-200 text-left">
            <.membership_qr_detail_row label="Type">
              {@details.type_label}
            </.membership_qr_detail_row>
            <.membership_qr_detail_row
              :if={@details.member_since}
              label="Member Since"
            >
              {DateDisplay.format_date_in_zone(
                @details.member_since,
                @timezone
              )}
            </.membership_qr_detail_row>
            <.membership_qr_detail_row
              label="Valid Until"
              value_class={
                if(@details.renewal_date,
                  do: "text-sm font-semibold text-zinc-900",
                  else: "text-sm font-semibold text-emerald-700"
                )
              }
            >
              <%= if @details.renewal_date do %>
                {DateDisplay.format_date_in_zone(
                  @details.renewal_date,
                  @timezone
                )}
              <% else %>
                Forever ✦
              <% end %>
            </.membership_qr_detail_row>
            <.membership_qr_detail_row
              :if={@details.is_sub_account && @details.primary_name}
              label="Through"
            >
              {@details.primary_name}
            </.membership_qr_detail_row>
          </div>
        <% end %>
        <.button
          phx-click="hide_membership_qr"
          color="zinc"
          class="w-full mt-3"
        >
          Close
        </.button>
      </div>
    </.modal>
    """
  end

  attr :label, :string, required: true

  attr :value_class, :string, default: "text-sm font-semibold text-zinc-900"

  slot :inner_block, required: true

  defp membership_qr_detail_row(assigns) do
    ~H"""
    <div class="flex items-center justify-between px-4 py-3">
      <span class="text-xs text-zinc-500 type-eyebrow">
        {@label}
      </span>
      <span class={@value_class}>
        {render_slot(@inner_block)}
      </span>
    </div>
    """
  end

  @doc """
  Renders a skeleton placeholder while the Stripe Payment Element loads.

  Mimics the layout of card tabs and input fields with a shimmer animation.

  ## Examples

      <.payment_element_loading />
      <.payment_element_loading id="custom-loading-id" class="mt-4" />
  """
  attr :id, :string, default: "payment-element-loading"
  attr :class, :string, default: ""

  def payment_element_loading(assigns) do
    ~H"""
    <div
      id={@id}
      aria-busy="true"
      aria-label="Loading secure payment form"
      class={[
        "mb-6 min-h-48 rounded-lg border border-zinc-200 bg-white p-4 space-y-4",
        @class
      ]}
    >
      <div class="flex gap-2">
        <div class="skeleton-shimmer h-10 flex-1 rounded-md bg-zinc-100" />
        <div class="skeleton-shimmer h-10 flex-1 rounded-md bg-zinc-50 opacity-70" />
      </div>

      <div class="space-y-2">
        <div class="skeleton-shimmer h-3 w-24 rounded-sm bg-zinc-100" />
        <div class="skeleton-shimmer h-11 w-full rounded-md bg-zinc-100" />
      </div>

      <div class="grid grid-cols-2 gap-3">
        <div class="space-y-2">
          <div class="skeleton-shimmer h-3 w-16 rounded-sm bg-zinc-100" />
          <div class="skeleton-shimmer h-11 w-full rounded-md bg-zinc-100" />
        </div>
        <div class="space-y-2">
          <div class="skeleton-shimmer h-3 w-10 rounded-sm bg-zinc-100" />
          <div class="skeleton-shimmer h-11 w-full rounded-md bg-zinc-100" />
        </div>
      </div>

      <p class="flex items-center gap-1.5 pt-1 text-xs text-zinc-500">
        <.icon name="hero-lock-closed" class="w-3 h-3" />
        Loading secure payment form…
      </p>
    </div>
    """
  end
end
