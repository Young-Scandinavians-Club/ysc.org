defmodule YscWeb.AdminComponents do
  @moduledoc """
  UI components that are exclusively used in the admin section of the application.

  These components are imported automatically in all admin LiveViews via the
  `use YscWeb, :admin_live_view` macro. For admin LiveComponents, import this
  module explicitly if you need to use any of these components.
  """
  use Phoenix.Component
  use Gettext, backend: YscWeb.Gettext
  use YscWeb, :verified_routes

  import YscWeb.Authorization, only: [can?: 2]

  alias Phoenix.LiveView.JS
  alias Ysc.Accounts.{SignupApplication, UserDisplay}
  alias YscWeb.Admin.DateTimeDisplay
  alias YscWeb.AdminBadgeHelpers
  alias YscWeb.AdminFlopHelpers
  alias YscWeb.AdminBookingEntitlementHelpers, as: EntitlementHelpers
  alias YscWeb.FormHelpers

  import Flop.Phoenix
  import YscWeb.AdminHelpComponents, only: [admin_help_link: 1]
  import YscWeb.Components.Autocomplete
  import YscWeb.CoreComponents

  @min_date Date.utc_today() |> Date.add(-365)

  # ---------------------------------------------------------------------------
  # date_picker
  # ---------------------------------------------------------------------------

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)

  attr(:start_date_field, :any,
    doc:
      "a %Phoenix.HTML.Form{}/field name tuple, for example: @form[:start_date]"
  )

  attr(:required, :boolean, default: false)
  attr(:readonly, :boolean, default: false)
  attr(:min, :any, default: @min_date, doc: "the earliest date that can be set")
  attr(:max, :any, default: nil, doc: "the latest date that can be set")
  attr(:errors, :list, default: [])
  attr(:form, :any)

  attr(:allow_saturdays, :boolean,
    default: true,
    doc:
      "Saturday restrictions are a Tahoe booking rule; standalone date fields (e.g. ticket sale dates) allow every day"
  )

  attr(:timezone, :string,
    default: "Etc/UTC",
    doc:
      "timezone used to anchor a freshly-picked calendar day into a DateTime instant"
  )

  attr(:end_of_day?, :boolean,
    default: false,
    doc:
      "when true, a freshly-picked date is anchored at 23:59:59 (in :timezone) instead of 00:00:00 — use for fields whose selected day should remain valid through its end, e.g. a sale end date"
  )

  def date_picker(assigns) do
    ~H"""
    <.live_component
      module={YscWeb.Components.DateRangePicker}
      label={@label}
      id={@id}
      form={@form}
      start_date_field={@start_date_field}
      required={@required}
      readonly={@readonly}
      is_range?={false}
      min={@min}
      max={@max}
      allow_saturdays={@allow_saturdays}
      timezone={@timezone}
      end_of_day?={@end_of_day?}
    />
    <div :if={Phoenix.Component.used_input?(@start_date_field)}>
      <.error :for={msg <- @start_date_field.errors}>
        {FormHelpers.format_form_error(msg)}
      </.error>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_page_title
  # ---------------------------------------------------------------------------

  @doc """
  Renders a consistent primary heading for admin pages and modals.

  Use `variant={:emphasis}` for bold modal or panel titles (e.g. review flows).
  Pass extra Tailwind utilities via `class` (e.g. `mb-4`).

  Set `help_topic` to place `<.admin_help_link>` immediately after the heading
  (the repeated admin index-page pattern).

  ## Examples

      <.admin_page_title>Users</.admin_page_title>

      <.admin_page_title
        help_topic="posts/publish"
        help_label="How to publish a post"
        help_role={@admin_role}
      >
        Posts
      </.admin_page_title>
  """
  attr :level, :integer, default: 1, values: [1, 2]
  attr :variant, :atom, default: :default, values: [:default, :emphasis]

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged with the default title styles"

  attr :subtitle, :string,
    default: nil,
    doc: "Optional muted description rendered below the title"

  attr :help_topic, :string,
    default: nil,
    doc: "Guide slug passed to `<.admin_help_link>` when present"

  attr :help_label, :string,
    default: "Open the guide for this page",
    doc: "Accessible label and tooltip for the help link"

  attr :help_role, :atom,
    default: nil,
    doc: "Admin role used to hide the help link when the guide is inaccessible"

  slot :inner_block, required: true

  def admin_page_title(assigns) do
    ~H"""
    <%= if @help_topic do %>
      <div class="flex items-center gap-2">
        <.admin_page_title_heading level={@level} variant={@variant} class={@class}>
          {render_slot(@inner_block)}
        </.admin_page_title_heading>
        <.admin_help_link
          topic={@help_topic}
          label={@help_label}
          role={@help_role}
        />
      </div>
    <% else %>
      <.admin_page_title_heading level={@level} variant={@variant} class={@class}>
        {render_slot(@inner_block)}
      </.admin_page_title_heading>
    <% end %>
    <p :if={@subtitle} class="text-sm text-zinc-500 mt-1">
      {@subtitle}
    </p>
    """
  end

  attr :level, :integer, required: true
  attr :variant, :atom, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  defp admin_page_title_heading(assigns) do
    ~H"""
    <%= case @level do %>
      <% 1 -> %>
        <h1 class={[title_base_classes(@variant), @class]}>
          {render_slot(@inner_block)}
        </h1>
      <% 2 -> %>
        <h2 class={[title_base_classes(@variant), @class]}>
          {render_slot(@inner_block)}
        </h2>
    <% end %>
    """
  end

  defp title_base_classes(:emphasis), do: "text-2xl text-zinc-900 type-display"

  defp title_base_classes(:default),
    do: "text-2xl text-zinc-800 type-display"

  # ---------------------------------------------------------------------------
  # admin_page_header
  # ---------------------------------------------------------------------------

  @doc """
  Index-page header: `admin_page_title` on the left, optional actions on the right.

  Use this on admin list/index pages instead of wrapping the title in a
  `flex justify-between py-6` div. Modal and nested headings still use
  `admin_page_title` directly.

  Title options (`subtitle`, `help_topic`, …) are forwarded to `admin_page_title/1`.

  ## Examples

      <.admin_page_header
        help_topic="posts/publish"
        help_label="How to publish a post"
        help_role={@admin_role}
      >
        Posts
        <:actions>
          <.button navigate={~p"/admin/posts/new"}>New Post</.button>
        </:actions>
      </.admin_page_header>
  """
  attr :id, :string, default: nil
  attr :level, :integer, default: 1, values: [1, 2]
  attr :variant, :atom, default: :default, values: [:default, :emphasis]

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged with the default header layout"

  attr :subtitle, :string,
    default: nil,
    doc: "Optional muted description rendered below the title"

  attr :help_topic, :string,
    default: nil,
    doc: "Guide slug passed to `<.admin_help_link>` when present"

  attr :help_label, :string,
    default: "Open the guide for this page",
    doc: "Accessible label and tooltip for the help link"

  attr :help_role, :atom,
    default: nil,
    doc: "Admin role used to hide the help link when the guide is inaccessible"

  slot :inner_block, required: true
  slot :actions

  def admin_page_header(assigns) do
    ~H"""
    <header
      id={@id}
      class={[
        "flex flex-wrap items-start justify-between gap-4 py-6",
        @class
      ]}
    >
      <div class="min-w-0">
        <.admin_page_title
          level={@level}
          variant={@variant}
          subtitle={@subtitle}
          help_topic={@help_topic}
          help_label={@help_label}
          help_role={@help_role}
        >
          {render_slot(@inner_block)}
        </.admin_page_title>
      </div>
      <div :if={@actions != []} class="flex items-center gap-3 shrink-0">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_kbd
  # ---------------------------------------------------------------------------

  @doc """
  Renders a small keyboard-key pill for admin shortcut hints (check-in flows, etc.).

  - `size={:compact}` — square keys (arrows, single digits); uses `min-w` matching check-in UIs.
  - `size={:inline}` — wider keys (`↵ enter`, `alt`); horizontal padding only.
  - `tone={:muted}` — slightly softer text (`text-zinc-400`) for secondary hints.

  Pass `data-key`, `title`, or other safe global attributes via `rest`.

  ## Examples

      <.admin_kbd size={:compact}>↑</.admin_kbd>
      <.admin_kbd size={:inline}>↵ enter</.admin_kbd>
      <.admin_kbd size={:inline} data-key="alt">alt</.admin_kbd>
      <.admin_kbd size={:compact} tone={:muted}>{@index + 1}</.admin_kbd>
  """
  attr :size, :atom,
    default: :compact,
    values: [:compact, :inline],
    doc: ":compact for single-character keys; :inline for wider labels"

  attr :tone, :atom,
    default: :default,
    values: [:default, :muted],
    doc: ":muted for de-emphasized shortcut badges"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the key"

  attr :rest, :global, include: ~w(data-key id title aria-label)

  slot :inner_block, required: true

  def admin_kbd(assigns) do
    ~H"""
    <kbd class={kbd_class_list(@size, @tone, @class)} {@rest}>
      {render_slot(@inner_block)}
    </kbd>
    """
  end

  defp kbd_class_list(:compact, :default, extra),
    do: kbd_base(:default) ++ ["min-w-5.5 px-1 py-0.5", extra]

  defp kbd_class_list(:inline, :default, extra),
    do: kbd_base(:default) ++ ["px-1.5 py-0.5", extra]

  defp kbd_class_list(:compact, :muted, extra),
    do: kbd_base(:muted) ++ ["min-w-5.5 px-1 py-0.5", extra]

  defp kbd_class_list(:inline, :muted, extra),
    do: kbd_base(:muted) ++ ["px-1.5 py-0.5", extra]

  defp kbd_base(:default),
    do: [
      "inline-flex justify-center items-center min-h-5.5",
      "bg-white border border-zinc-300 font-mono text-[10px] text-zinc-500 rounded-sm",
      "shadow-[0_2px_0_0_var(--color-zinc-300)]"
    ]

  defp kbd_base(:muted),
    do: [
      "inline-flex justify-center items-center min-h-5.5",
      "bg-white border border-zinc-300 font-mono text-[10px] text-zinc-400 rounded-sm",
      "shadow-[0_2px_0_0_var(--color-zinc-300)]"
    ]

  # ---------------------------------------------------------------------------
  # admin_local_time
  # ---------------------------------------------------------------------------

  @doc """
  Renders a UTC timestamp that the `LocalTime` hook converts to the browser timezone.

  The inner block is the server-rendered fallback shown before JS runs and when
  conversion fails. Pass `phx-update="ignore"` when LiveView should not replace
  the converted text on subsequent diffs.

  ## Examples

      <.admin_local_time id="outage-time-1" datetime={outage.inserted_at}>
        {DateTimeDisplay.format_utc_iso(outage.inserted_at)}
      </.admin_local_time>
  """
  attr :id, :string, required: true
  attr :datetime, :any, required: true, doc: "A `%DateTime{}` in UTC"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the span"

  attr :rest, :global, include: ~w(phx-update)

  slot :inner_block, required: true

  def admin_local_time(assigns) do
    ~H"""
    <span
      id={@id}
      phx-hook="LocalTime"
      data-utc-time={DateTime.to_iso8601(@datetime)}
      class={@class}
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_relative_time
  # ---------------------------------------------------------------------------

  @doc """
  A timestamp that reads naturally in a list: "3 days ago" for the past week,
  the short Pacific date after that. The exact Pacific date and time is always
  in the hover tooltip (`title`) and the machine-readable `datetime` attribute.

  Use it for **Created** columns. Ledger-style tables where the precise time
  matters should keep an absolute format.

  Accepts `DateTime`, `NaiveDateTime` (read as UTC) or `nil` (renders a dash).
  `now` is only for tests.

  ## Examples

      <.admin_relative_time datetime={event.inserted_at} />
  """
  attr :id, :string, default: nil
  attr :datetime, :any, required: true
  attr :class, :any, default: nil
  attr :now, :any, default: nil, doc: "Reference time; defaults to now (UTC)"

  def admin_relative_time(assigns) do
    case relative_time_utc(assigns.datetime) do
      nil ->
        ~H"""
        <span id={@id} class={["text-zinc-400", @class]}>—</span>
        """

      datetime ->
        now = assigns.now || DateTime.utc_now()

        assigns =
          assigns
          |> assign(:iso, DateTime.to_iso8601(datetime))
          |> assign(:phrase, relative_time_phrase(datetime, now))
          |> assign(:exact, relative_time_exact(datetime))

        ~H"""
        <time
          id={@id}
          datetime={@iso}
          title={@exact}
          class={["whitespace-nowrap", @class]}
        >
          {@phrase}
        </time>
        """
    end
  end

  defp relative_time_utc(%DateTime{} = dt), do: dt

  defp relative_time_utc(%NaiveDateTime{} = dt),
    do: DateTime.from_naive!(dt, "Etc/UTC")

  defp relative_time_utc(_), do: nil

  defp relative_time_phrase(datetime, now) do
    age = DateTime.diff(now, datetime, :second)

    cond do
      age < 0 -> DateTimeDisplay.format_utc_date(datetime)
      age < 60 -> "just now"
      age < 7 * 86_400 -> Timex.from_now(datetime, now)
      true -> DateTimeDisplay.format_utc_date(datetime)
    end
  end

  defp relative_time_exact(datetime),
    do: DateTimeDisplay.format_pacific_datetime_at(datetime) <> " PT"

  # ---------------------------------------------------------------------------
  # admin_check_in_keyboard_hints
  # ---------------------------------------------------------------------------

  @doc """
  Keyboard shortcut legend shown below admin check-in search bars.

  Used on event and membership check-in LiveViews; keeps shortcut copy and
  `admin_kbd` layout consistent. The quick-check-in range and the order-level
  shortcut differ per desk, so both are configurable:

  - `quick_range` — digit range advertised for `alt` quick check-in (the event
    desk enumerates up to 8 rows, the membership desk only 3).
  - `order_shortcut` — when true, also advertises `⇧⌘/⇧ ctrl` + digit for
    checking in a whole order (event desk only).
  """
  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the hint row"

  attr :show, :boolean,
    default: true,
    doc: "When false, the shortcut legend is not rendered"

  attr :quick_range, :string,
    default: "1–3",
    doc: "Digit range shown next to the `alt` quick-check-in key"

  attr :order_shortcut, :boolean,
    default: false,
    doc: "When true, also show the `⇧⌘` + digit whole-order shortcut"

  def admin_check_in_keyboard_hints(assigns) do
    ~H"""
    <p
      :if={@show}
      class={[
        "mt-1.5 hidden sm:flex items-center gap-1.5 text-xs text-zinc-400 select-none",
        @class
      ]}
    >
      <span class="flex items-center gap-0.5">
        <.admin_kbd size={:compact}>↑</.admin_kbd>
        <.admin_kbd size={:compact}>↓</.admin_kbd>
      </span>
      <span>navigate</span>
      <span class="text-zinc-300">·</span>
      <.admin_kbd size={:inline}>↵ enter</.admin_kbd>
      <span>check in</span>
      <span class="text-zinc-300">·</span>
      <span class="flex items-center gap-0.5">
        <.admin_kbd size={:inline} data-key="alt">alt</.admin_kbd>
        <.admin_kbd size={:compact}>{@quick_range}</.admin_kbd>
      </span>
      <span>quick check in</span>
      <span :if={@order_shortcut} class="text-zinc-300">·</span>
      <span :if={@order_shortcut} class="flex items-center gap-0.5">
        <.admin_kbd size={:inline} data-key="shift-mod">⇧ ctrl</.admin_kbd>
        <.admin_kbd size={:compact}>{@quick_range}</.admin_kbd>
      </span>
      <span :if={@order_shortcut}>check in order</span>
    </p>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_check_in_counter
  # ---------------------------------------------------------------------------

  @doc """
  Live attendance counter for admin check-in sticky headers.

  Pass `total` to show a `checked / total` fraction inside the green badge.
  """
  attr :count, :integer, required: true
  attr :total, :integer, default: nil
  attr :label, :string, default: "Checked in:"

  def admin_check_in_counter(assigns) do
    ~H"""
    <div class="flex items-center gap-2 shrink-0">
      <span class="text-sm text-zinc-500 hidden sm:inline">{@label}</span>
      <.badge type="green">
        <.icon name="hero-user-group" class="inline -mt-0.5" />
        {counter_text(@count, @total)}
      </.badge>
    </div>
    """
  end

  defp counter_text(count, nil), do: "#{count}"
  defp counter_text(count, total), do: "#{count} / #{total}"

  # ---------------------------------------------------------------------------
  # admin_message_type_badge
  # ---------------------------------------------------------------------------

  @doc """
  Badge for notification / idempotency `message_type` (`:email` or `:sms`).

  - `variant={:table}` — colored by channel (email blue, SMS green) with uppercase label
  - `variant={:detail}` — default blue badge with sentence-case label (detail panels)
  """
  attr :message_type, :atom, required: true
  attr :variant, :atom, default: :table, values: [:table, :detail]

  def admin_message_type_badge(assigns) do
    badge_type =
      case assigns.variant do
        :table ->
          YscWeb.AdminBadgeHelpers.message_type_badge_type(assigns.message_type)

        :detail ->
          "default"
      end

    label =
      YscWeb.AdminBadgeHelpers.message_type_label(
        assigns.message_type,
        assigns.variant
      )

    assigns = assign(assigns, badge_type: badge_type, label: label)

    ~H"""
    <.badge type={@badge_type}>
      {@label}
    </.badge>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_user_state_badge
  # ---------------------------------------------------------------------------

  @doc """
  Badge for a user's account state on admin user list and detail pages.

  ## Examples

      <.admin_user_state_badge state={user.state} />
  """
  attr :state, :atom, required: true

  def admin_user_state_badge(assigns) do
    assigns =
      assign(assigns,
        badge_type:
          YscWeb.AdminBadgeHelpers.user_state_badge_type(assigns.state),
        label: YscWeb.AdminBadgeHelpers.user_state_label(assigns.state)
      )

    ~H"""
    <.badge type={@badge_type}>
      {@label}
    </.badge>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_state_badge
  # ---------------------------------------------------------------------------

  @doc """
  Badge for an event's `EventState` on admin event list and editor pages.

  When `state` is `:scheduled` and `publish_at` is set, the badge shows a
  tooltip with the Pacific publish time.

  ## Examples

      <.admin_event_state_badge id="admin-event-1-state" state={event.state} />

      <.admin_event_state_badge
        id="admin-event-1-state"
        state={event.state}
        publish_at={event.publish_at}
      />
  """
  attr :id, :string, default: nil
  attr :state, :atom, required: true
  attr :publish_at, :any, default: nil

  def admin_event_state_badge(assigns) do
    assigns =
      assign(assigns,
        badge_type:
          YscWeb.AdminBadgeHelpers.event_state_badge_type(assigns.state),
        label: YscWeb.AdminBadgeHelpers.event_state_label(assigns.state),
        tooltip_text:
          scheduled_publish_tooltip(assigns.state, assigns.publish_at)
      )

    ~H"""
    <div id={@id} class="contents">
      <%= if @tooltip_text do %>
        <.tooltip tooltip_text={@tooltip_text}>
          <.badge type={@badge_type}>
            {@label}
          </.badge>
        </.tooltip>
      <% else %>
        <.badge type={@badge_type}>
          {@label}
        </.badge>
      <% end %>
    </div>
    """
  end

  defp scheduled_publish_tooltip(:scheduled, %DateTime{} = publish_at) do
    formatted =
      publish_at
      |> DateTime.shift_zone!("America/Los_Angeles")
      |> Calendar.strftime("%B %d, %Y at %I:%M %p %Z")

    "Publishes on #{formatted}"
  end

  defp scheduled_publish_tooltip(_, _), do: nil

  # ---------------------------------------------------------------------------
  # admin_country_with_flag
  # ---------------------------------------------------------------------------

  @doc """
  Country label with an optional flag icon for supported Nordic/US codes.

  Used on admin membership application review (users list modal and user detail).
  Unsupported or blank values render the raw label with no flag.

  ## Examples

      <.admin_country_with_flag country={@application.place_of_birth} />
  """
  attr :id, :string, default: nil

  attr :country, :any,
    default: nil,
    doc: "ISO country code, display name, or nil"

  attr :class, :any, default: nil

  attr :flag_class, :string,
    default: "h-4 w-6 rounded-sm inline-block align-middle"

  def admin_country_with_flag(assigns) do
    country =
      case assigns.country do
        nil -> nil
        country when is_binary(country) -> country
        other -> to_string(other)
      end

    assigns =
      assign(assigns,
        flag_css: UserDisplay.country_flag_class(country),
        label: UserDisplay.country_label(country)
      )

    render_country_with_flag(assigns)
  end

  defp render_country_with_flag(%{flag_css: nil} = assigns) do
    ~H"""
    <span id={@id} class={["inline-flex items-center gap-2", @class]}>
      {@label}
    </span>
    """
  end

  defp render_country_with_flag(assigns) do
    ~H"""
    <span id={@id} class={["inline-flex items-center gap-2", @class]}>
      <span class="shrink-0">
        <.flag country={@flag_css} class={@flag_class} />
      </span>
      {@label}
    </span>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_user_chip
  # ---------------------------------------------------------------------------

  @doc """
  Compact avatar + name for the **User** and **Created by** table columns.

  Takes any user-shaped map (a slim `select: struct(...)` preload is fine) and
  falls back to the email when there is no name. A missing or unloaded user
  renders a muted dash so empty cells line up.

  For the user's real photo, preload `current_avatar` with
  `Ysc.Avatars.chip_user_preload_query/0`; without it the chip shows the
  country default avatar.

  ## Sizes

    * `:sm` — 24px avatar, single line (default; lists with a Created by column)
    * `:md` — 32px avatar, pairs well with `subtitle={:email}`

  ## Examples

      <.admin_user_chip user={event.organizer} />
      <.admin_user_chip user={booking.user} size={:md} subtitle={:email} />
  """
  attr :id, :string, default: nil

  attr :user, :any,
    default: nil,
    doc: "User struct/map, `nil`, or an unloaded association"

  attr :size, :atom, default: :sm, values: [:sm, :md]

  attr :subtitle, :atom,
    default: :none,
    values: [:none, :email],
    doc: "Optional second line under the name"

  attr :class, :any, default: nil

  slot :inner_block, doc: "Rendered inline after the name (e.g. a badge)"

  def admin_user_chip(assigns) do
    user = chip_user(assigns.user)

    assigns =
      assigns
      |> assign(:user, user)
      |> assign(:name, chip_name(user))
      |> assign(:email, chip_email(user))
      |> assign(
        :avatar_class,
        case assigns.size do
          :sm -> "h-6 w-6 shrink-0"
          :md -> "h-8 w-8 shrink-0"
        end
      )

    ~H"""
    <span
      :if={is_nil(@user)}
      id={@id}
      class={["text-zinc-400", @class]}
      data-admin-user-chip="empty"
    >
      —
    </span>
    <div
      :if={@user}
      id={@id}
      class={["flex min-w-0 items-center gap-2", @class]}
      data-admin-user-chip="user"
    >
      <.user_avatar_image user={@user} size={:thumb} class={@avatar_class} />
      <div class="min-w-0">
        <div class="flex min-w-0 items-center gap-1.5">
          <span class="truncate text-sm font-medium text-zinc-900">
            {@name}
          </span>
          {render_slot(@inner_block)}
        </div>
        <p
          :if={@subtitle == :email && @email && @email != @name}
          class="truncate text-xs text-zinc-500"
        >
          {@email}
        </p>
      </div>
    </div>
    """
  end

  defp chip_user(nil), do: nil
  defp chip_user(%Ecto.Association.NotLoaded{}), do: nil
  defp chip_user(user) when is_map(user), do: user
  defp chip_user(_), do: nil

  defp chip_name(nil), do: nil

  defp chip_name(user) do
    [Map.get(user, :first_name), Map.get(user, :last_name)]
    |> Enum.map(&chip_name_part/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
    |> case do
      "" -> chip_email(user) || "Unknown user"
      name -> name
    end
  end

  # Names typed in one case ("jane", "DOE") are title-cased; names that already
  # mix case ("McDonald", "DeLaCruz") are shown exactly as stored.
  defp chip_name_part(nil), do: ""

  defp chip_name_part(part) when is_binary(part) do
    trimmed = String.trim(part)

    if trimmed == String.downcase(trimmed) or trimmed == String.upcase(trimmed),
      do: Ysc.title_case(trimmed),
      else: trimmed
  end

  defp chip_name_part(_), do: ""

  defp chip_email(nil), do: nil

  defp chip_email(user) do
    case Map.get(user, :email) do
      email when is_binary(email) and email != "" -> email
      _ -> nil
    end
  end

  # ---------------------------------------------------------------------------
  # admin_user_autocomplete
  # ---------------------------------------------------------------------------

  @doc """
  Admin member/user search picker built on `<.autocomplete>`.

  Displays `UserDisplay.full_name/1` with the user's email as the subtitle.
  Pass `target={@myself}` from LiveComponents so search/select/clear events
  stay on the component.

  Drive the search / select / clear assigns with `YscWeb.AdminUserSearch`
  instead of copying `Accounts.search_users/2` handlers in each LiveView.

  ## Examples

      <.admin_user_autocomplete
        id="ticket-grant-user-autocomplete"
        label="Member"
        name="ticket_grant[user_id]"
        search_event="search-users"
        select_event="select-user"
        clear_event="clear-user"
        search_value={@user_search}
        results={@user_search_results}
        selected={@selected_user}
        target={@myself}
        required
      />

      # In the LiveView / LiveComponent:
      alias YscWeb.AdminUserSearch

      {:noreply, AdminUserSearch.search(socket, query)}
      {:noreply, AdminUserSearch.select(socket, id)}
      {:noreply, AdminUserSearch.assign_blank(socket)}
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Member"
  attr :name, :string, required: true
  attr :search_event, :string, required: true
  attr :select_event, :string, required: true
  attr :clear_event, :string, required: true
  attr :search_value, :string, default: ""
  attr :results, :list, default: []
  attr :selected, :any, default: nil
  attr :placeholder, :string, default: "Search by name or email..."
  attr :required, :boolean, default: false
  attr :errors, :list, default: []
  attr :class, :string, default: ""
  attr :debounce, :integer, default: 300

  attr :target, :any,
    default: nil,
    doc: "Optional phx-target (typically @myself from LiveComponents)"

  def admin_user_autocomplete(assigns) do
    assigns =
      assigns
      |> assign(:display_fn, &UserDisplay.full_name/1)
      |> assign(:subtitle_fn, fn user -> user.email end)

    ~H"""
    <.autocomplete
      id={@id}
      label={@label}
      name={@name}
      search_event={@search_event}
      select_event={@select_event}
      clear_event={@clear_event}
      search_value={@search_value}
      results={@results}
      selected={@selected}
      display_fn={@display_fn}
      subtitle_fn={@subtitle_fn}
      placeholder={@placeholder}
      required={@required}
      errors={@errors}
      class={@class}
      debounce={@debounce}
      target={@target}
    />
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_autocomplete
  # ---------------------------------------------------------------------------

  @doc """
  Fuzzy event picker for linking a record to an event.

  Focusing the empty field offers the upcoming events (soonest first) and a
  few recent ones; typing searches titles and reference ids, forgiving typos.
  Items are the slim maps from `Ysc.Events.Picker` (`id`, `title`,
  `start_date`, `state`).

  Pass `target={@myself}` from LiveComponents so search/select/clear events
  stay on the component. Drive the assigns with `YscWeb.AdminEventSearch`.

  ## Examples

      <.admin_event_autocomplete
        id="merch-order-event"
        label="Event (optional)"
        name="order[event_id]"
        search_event="search-events"
        select_event="select-event"
        clear_event="clear-event"
        search_value={@event_search}
        results={@event_search_results}
        suggestions={@event_suggestions}
        selected={@selected_event}
      />

      # In the LiveView / LiveComponent:
      alias YscWeb.AdminEventSearch

      socket |> AdminEventSearch.assign_blank() |> AdminEventSearch.assign_suggestions()
      {:noreply, AdminEventSearch.search(socket, query)}
      {:noreply, AdminEventSearch.select(socket, id)}
      {:noreply, AdminEventSearch.assign_blank(socket)}
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Event"
  attr :name, :string, required: true
  attr :search_event, :string, required: true
  attr :select_event, :string, required: true
  attr :clear_event, :string, required: true
  attr :search_value, :string, default: ""
  attr :results, :list, default: []
  attr :suggestions, :list, default: []
  attr :selected, :any, default: nil
  attr :placeholder, :string, default: "Search events by name..."
  attr :required, :boolean, default: false
  attr :errors, :list, default: []
  attr :class, :string, default: ""
  attr :debounce, :integer, default: 300

  attr :target, :any,
    default: nil,
    doc: "Optional phx-target (typically @myself from LiveComponents)"

  def admin_event_autocomplete(assigns) do
    ~H"""
    <.autocomplete
      id={@id}
      label={@label}
      name={@name}
      search_event={@search_event}
      select_event={@select_event}
      clear_event={@clear_event}
      search_value={@search_value}
      results={@results}
      suggestions={@suggestions}
      suggestion_group_fn={&event_timing/1}
      selected={@selected}
      display_fn={& &1.title}
      detail_fn={&event_date/1}
      subtitle_fn={&event_state/1}
      placeholder={@placeholder}
      required={@required}
      errors={@errors}
      class={@class}
      debounce={@debounce}
      target={@target}
    />
    """
  end

  defp event_timing(event) do
    if Ysc.Events.Picker.upcoming?(event), do: "Upcoming", else: "Recent"
  end

  @doc """
  Date shown beside an event's name in pickers, so events with the same name
  can be told apart (e.g. `"Nov 08, 2026"`).
  """
  def event_date(event), do: DateTimeDisplay.format_event_date(event.start_date)

  @doc """
  Secondary line for an event in pickers: its state when it is not published
  (a draft, say), otherwise nothing.
  """
  def event_state(%{state: state}) when state in [nil, :published], do: nil

  def event_state(%{state: state}),
    do: state |> to_string() |> String.capitalize()

  # ---------------------------------------------------------------------------
  # admin_section_heading
  # ---------------------------------------------------------------------------

  @doc """
  Uppercase section label for admin check-in and similar list panels.

  Optionally appends a pill count badge (`badge_tone` controls colors).
  """
  attr :count, :integer, default: nil
  attr :badge_tone, :atom, default: :zinc, values: [:zinc, :emerald]

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the heading"

  slot :inner_block, required: true

  def admin_section_heading(assigns) do
    ~H"""
    <h2 class={[
      "text-sm text-zinc-500 type-eyebrow",
      @class
    ]}>
      {render_slot(@inner_block)}
      <span
        :if={@count != nil}
        class={[
          "ml-1.5 inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
          section_badge_classes(@badge_tone)
        ]}
      >
        {@count}
      </span>
    </h2>
    """
  end

  defp section_badge_classes(:zinc), do: "bg-zinc-100 text-zinc-700"
  defp section_badge_classes(:emerald), do: "bg-emerald-100 text-emerald-700"

  # ---------------------------------------------------------------------------
  # admin_collapsible_section
  # ---------------------------------------------------------------------------

  @doc """
  Collapsible panel for admin pages (e.g. Money Management sections).

  Fires `phx-click="toggle_section"` with `phx-value-section` set to `section`.
  The parent LiveView should track collapse state in a map assign (e.g.
  `sections_collapsed`).

  - `content_variant={:padded}` — content wrapper uses `p-4 pt-0` (card grids)
  - `content_variant={:table}` — content wrapper uses `overflow-hidden` (tables)
  """
  attr :section, :string, required: true
  attr :title, :string, required: true
  attr :collapsed?, :boolean, required: true

  attr :content_variant, :atom,
    default: :table,
    values: [:padded, :table]

  attr :class, :any,
    default: "mb-8 bg-white rounded-sm border",
    doc: "Classes on the outer bordered container"

  slot :inner_block, required: true

  def admin_collapsible_section(assigns) do
    ~H"""
    <div class={@class}>
      <button
        type="button"
        phx-click="toggle_section"
        phx-value-section={@section}
        class="w-full flex items-center justify-between p-4 text-left hover:bg-zinc-50 transition-colors"
      >
        <h2 class="text-xl text-zinc-800 type-subhead">{@title}</h2>
        <.icon
          name={
            if @collapsed?,
              do: "hero-chevron-right",
              else: "hero-chevron-down"
          }
          class="w-5 h-5 text-zinc-600"
        />
      </button>
      <div :if={!@collapsed?} class={collapsible_content_classes(@content_variant)}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  defp collapsible_content_classes(:padded), do: "p-4 pt-0"
  defp collapsible_content_classes(:table), do: "overflow-hidden"

  # ---------------------------------------------------------------------------
  # Newsletter edition status (admin newsletters)
  # ---------------------------------------------------------------------------

  @doc """
  Maps a newsletter edition status atom to a `<.badge>` type.
  """
  def newsletter_edition_status_badge_type(:draft), do: "yellow"
  def newsletter_edition_status_badge_type(:scheduled), do: "sky"
  def newsletter_edition_status_badge_type(:sent), do: "green"
  def newsletter_edition_status_badge_type(_), do: "dark"

  @doc """
  Human-readable label for a newsletter edition status atom.
  """
  def newsletter_edition_status_label(:draft), do: "Draft"
  def newsletter_edition_status_label(:scheduled), do: "Scheduled"
  def newsletter_edition_status_label(:sent), do: "Sent"

  def newsletter_edition_status_label(other),
    do: other |> to_string() |> String.capitalize()

  @doc """
  Maps a newsletter subscriber subscribed flag to a `<.badge>` type.
  """
  def newsletter_subscriber_status_badge_type(true), do: "green"
  def newsletter_subscriber_status_badge_type(false), do: "zinc"

  @doc """
  Human-readable label for a newsletter subscriber subscribed flag.
  """
  def newsletter_subscriber_status_label(true), do: "Active"
  def newsletter_subscriber_status_label(false), do: "Inactive"

  # ---------------------------------------------------------------------------
  # Booking entitlement grant form (admin user detail + entitlements list)
  # ---------------------------------------------------------------------------

  @doc """
  Shared benefit-type radios, property/expires inputs, and conditional value fields
  for admin grant-entitlement forms.

  Wrap in a `<.form>`; submit button stays in the parent so each page can set its own id.

  ## Examples

      <.form for={@entitlement_form} id="grant-entitlement-form" ...>
        <.admin_grant_entitlement_fields form={@entitlement_form} />
        <.button type="submit" id="grant-entitlement-submit">Grant benefit</.button>
      </.form>
  """
  attr :form, :any, required: true

  attr :fieldset_class, :any,
    default: nil,
    doc:
      "Extra classes for the benefit-type fieldset (e.g. `mt-4` when member search precedes it)"

  def admin_grant_entitlement_fields(assigns) do
    benefit_kind = EntitlementHelpers.benefit_kind_form_value(assigns.form)

    assigns =
      assigns
      |> assign(:benefit_kind, benefit_kind)
      |> assign(
        :benefit_kind_options,
        EntitlementHelpers.grant_benefit_kind_options()
      )
      |> assign(
        :property_options,
        EntitlementHelpers.grant_property_select_options()
      )

    ~H"""
    <fieldset class={@fieldset_class}>
      <legend class="text-sm font-medium text-zinc-700 mb-2">
        Benefit type
      </legend>
      <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
        <label
          :for={{value, title, description} <- @benefit_kind_options}
          class={[
            "flex flex-col gap-0.5 rounded-md border p-3 cursor-pointer transition-colors",
            if(@benefit_kind == value,
              do: "border-zinc-800 bg-zinc-50 ring-1 ring-zinc-800",
              else: "border-zinc-200 hover:border-zinc-300"
            )
          ]}
        >
          <input
            type="radio"
            name="entitlement[benefit_kind]"
            value={value}
            checked={@benefit_kind == value}
            class="sr-only"
          />
          <span class="text-sm font-semibold text-zinc-800">{title}</span>
          <span class="text-xs text-zinc-500">{description}</span>
        </label>
      </div>
    </fieldset>

    <div class="grid grid-cols-1 md:grid-cols-2 gap-3 mt-4">
      <.input
        field={@form[:property]}
        type="select"
        label="Property"
        options={@property_options}
      />
      <.input
        field={@form[:expires_on]}
        type="date"
        label="Expires (optional)"
      />

      <%= if @benefit_kind == "free_nights" do %>
        <.input
          field={@form[:free_nights]}
          type="number"
          label="Free nights count"
        />
        <.input
          field={@form[:max_guests]}
          type="number"
          label="Max guests (optional)"
        />
      <% end %>

      <%= if @benefit_kind == "percent_off" do %>
        <.input
          field={@form[:percent_off]}
          type="text"
          label="Percent off (e.g. 50)"
        />
        <.input
          field={@form[:buyout_max_discount]}
          type="text"
          label="Buyout max discount (USD)"
        />
      <% end %>

      <%= if @benefit_kind == "fixed_amount_off" do %>
        <.input
          field={@form[:amount_off]}
          type="text"
          label="Fixed amount off (USD)"
        />
      <% end %>
    </div>
    <.input
      field={@form[:internal_note]}
      type="textarea"
      label="Internal note (optional)"
      class="mt-3 w-full min-h-16 border border-zinc-300 rounded-md px-3 py-2 text-sm"
    />
    """
  end

  # ---------------------------------------------------------------------------
  # QuickBooks sync status (admin money / ledgers)
  # ---------------------------------------------------------------------------

  @doc """
  Maps a QuickBooks sync status string to a `<.badge>` type.

  Used by `admin_quickbooks_sync_status/1` and available for custom layouts.
  """
  def quickbooks_sync_status_badge_type(status) do
    case String.downcase(to_string(status || "")) do
      "pending" -> "yellow"
      "synced" -> "green"
      "failed" -> "red"
      "processing" -> "default"
      _ -> "dark"
    end
  end

  @doc """
  Formats a QuickBooks sync error for display (string, map, or nil).
  """
  def format_quickbooks_sync_error(nil), do: ""
  def format_quickbooks_sync_error(error) when is_binary(error), do: error

  def format_quickbooks_sync_error(error) when is_map(error) do
    case Jason.encode(error, pretty: true) do
      {:ok, json} -> json
      {:error, _} -> inspect(error)
    end
  end

  def format_quickbooks_sync_error(error), do: inspect(error)

  @doc """
  Renders QuickBooks sync status badge with optional sync error hint.

  Use in admin money tables and detail panels. `default_label` is shown when
  status is nil (expense reports use `"unknown"`, ledger entities use `"not_synced"`).
  """
  attr :status, :string, default: nil
  attr :error, :any, default: nil
  attr :default_label, :string, default: "not_synced"
  attr :layout, :atom, default: :stack, values: [:stack, :inline]
  attr :error_hint, :atom, default: :truncate, values: [:truncate, :label]

  def admin_quickbooks_sync_status(assigns) do
    label = String.capitalize(assigns.status || assigns.default_label)
    badge_type = quickbooks_sync_status_badge_type(assigns.status)
    error_text = format_quickbooks_sync_error(assigns.error)

    assigns =
      assigns
      |> assign(:label, label)
      |> assign(:badge_type, badge_type)
      |> assign(:error_text, error_text)

    ~H"""
    <%= if @layout == :inline do %>
      <.badge type={@badge_type}>{@label}</.badge>
    <% else %>
      <div class="flex flex-col items-start">
        <.badge type={@badge_type}>{@label}</.badge>
        <%= if @error do %>
          <.tooltip
            tooltip_text={@error_text}
            max_width="max-w-md"
            text_align="text-left"
          >
            <span class={error_hint_classes(@error_hint)}>
              {error_hint_content(@error_hint, @error_text)}
            </span>
          </.tooltip>
        <% end %>
      </div>
    <% end %>
    """
  end

  defp error_hint_classes(:label),
    do: "text-xs text-red-600 mt-1 cursor-help"

  defp error_hint_classes(:truncate),
    do: "text-xs text-red-600 mt-1 truncate max-w-xs cursor-help"

  defp error_hint_content(:label, _error_text), do: "Error"
  defp error_hint_content(:truncate, error_text), do: error_text

  # ---------------------------------------------------------------------------
  # admin_check_in_sticky_bar
  # ---------------------------------------------------------------------------

  @doc """
  Sticky header shell for admin check-in LiveViews.

  Use `width={:wide}` for event check-in (`max-w-7xl`); default is membership layout
  (`max-w-5xl`). Place back link, title, counter, and action buttons in the slot.
  """
  attr :width, :atom, default: :standard, values: [:standard, :wide]

  slot :inner_block, required: true

  def admin_check_in_sticky_bar(assigns) do
    ~H"""
    <div class="bg-white border-b border-zinc-200 sticky top-0 z-10">
      <div class={check_in_container_classes(@width)}>
        <div class="flex items-center justify-between h-16 gap-4">
          {render_slot(@inner_block)}
        </div>
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_check_in_search_section
  # ---------------------------------------------------------------------------

  @doc """
  Bordered search panel below the check-in sticky bar (search form + keyboard hints).
  """
  attr :width, :atom, default: :standard, values: [:standard, :wide]

  slot :inner_block, required: true

  def admin_check_in_search_section(assigns) do
    ~H"""
    <div class="bg-white border-b border-zinc-200">
      <div class={[check_in_container_classes(@width), "pt-3 pb-2"]}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_check_in_content
  # ---------------------------------------------------------------------------

  @doc """
  Main scrollable content area for admin check-in pages.
  """
  attr :width, :atom, default: :standard, values: [:standard, :wide]
  attr :class, :any, default: nil

  slot :inner_block, required: true

  def admin_check_in_content(assigns) do
    ~H"""
    <div class={[
      check_in_container_classes(@width),
      "py-6 space-y-8",
      @class
    ]}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_loading_panel
  # ---------------------------------------------------------------------------

  @doc """
  Centered loading spinner for admin pages (check-in flows, etc.).

  Use inside content areas while async data is loading.
  """
  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the outer container"

  attr :spinner_class, :any,
    default: "w-8 h-8 text-zinc-400",
    doc: "Classes passed to the inner `<.spinner>`"

  def admin_loading_panel(assigns) do
    ~H"""
    <div class={["flex items-center justify-center py-24", @class]}>
      <.spinner class={@spinner_class} />
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_flop_loading_state
  # ---------------------------------------------------------------------------

  @doc """
  Centered spinner shown while Flop list `@meta` is still loading (async assign).

  Pair with `<div :if={@meta}>` for the loaded table content. Prefer
  `<.admin_table_skeleton>` instead for list/table pages where the column layout
  is already known — it better matches the loaded shape and reduces layout shift.
  """
  attr :message, :string, required: true

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the outer container"

  def admin_flop_loading_state(assigns) do
    ~H"""
    <div class={["py-16 text-center", @class]} role="status" aria-live="polite">
      <.icon
        name="hero-arrow-path"
        class="w-8 h-8 text-zinc-300 mx-auto mb-4 animate-spin"
        aria-hidden="true"
      />
      <p class="text-zinc-500 font-medium">{@message}</p>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_table_skeleton
  # ---------------------------------------------------------------------------

  @doc """
  Thin admin-namespaced alias for `YscWeb.CoreComponents.table_skeleton/1`, kept
  so admin list pages can keep using the `admin_*` naming convention.

  ## Examples

      <.admin_table_skeleton :if={is_nil(@meta)} rows={8} columns={5} />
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

  def admin_table_skeleton(assigns) do
    ~H"""
    <.table_skeleton id={@id} rows={@rows} columns={@columns} class={@class} />
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_check_in_table_header
  # ---------------------------------------------------------------------------

  @doc """
  Column header row for the event check-in desktop ticket table.

  Shared by `AdminEventCheckInLive` and the check-in help ghost preview.
  """
  def admin_event_check_in_table_header(assigns) do
    ~H"""
    <div class="grid grid-cols-12 gap-4 px-4 py-2.5 bg-zinc-50 border-b border-zinc-200 text-xs text-zinc-500 type-eyebrow">
      <div class="col-span-1"></div>
      <div class="col-span-3">Attendee</div>
      <div class="col-span-2">Email</div>
      <div class="col-span-2">Tier</div>
      <div class="col-span-2">Ticket</div>
      <div class="col-span-2">Order</div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_check_in_order_group_header
  # ---------------------------------------------------------------------------

  @doc """
  Order group header row for event check-in ticket tables.

  Shows the order reference, ticket count, and optional bulk check-in action.
  Use `variant={:desktop}` inside the 12-column table layout; `variant={:mobile}`
  for the stacked card list. Set `interactive={false}` for static ghost previews.
  """
  attr :order_ref, :string, required: true
  attr :ticket_count, :integer, required: true
  attr :order_id, :any, default: nil
  attr :id, :string, default: nil

  attr :variant, :atom,
    default: :desktop,
    values: [:desktop, :mobile]

  attr :interactive, :boolean,
    default: true,
    doc: "When false, renders a static bulk action (ghost preview)"

  def admin_event_check_in_order_group_header(assigns) do
    ~H"""
    <div class={order_group_header_container_class(@variant)}>
      <div class={order_group_header_info_class(@variant)}>
        <.icon
          name="hero-shopping-bag"
          class={[
            "w-3.5 h-3.5 text-zinc-400",
            @variant == :desktop && "shrink-0"
          ]}
        />
        <span class="text-xs font-semibold text-zinc-600">{@order_ref}</span>
        <span :if={@variant == :desktop} class="text-xs text-zinc-400">
          ({ticket_count_label(@ticket_count)})
        </span>
      </div>
      <div :if={@variant == :desktop} class="col-span-2 flex items-center gap-1.5">
        <.admin_check_in_all_button
          :if={@ticket_count > 1}
          id={@id}
          order_id={@order_id}
          variant={:desktop}
          interactive={@interactive}
        />
        <span
          :if={@ticket_count > 1 and @interactive}
          class="checkin-kbd-order-badge hidden select-none items-center gap-0.5"
          hidden
        ></span>
      </div>
      <.admin_check_in_all_button
        :if={@variant == :mobile and @ticket_count > 1}
        id={@id}
        order_id={@order_id}
        variant={:mobile}
        interactive={@interactive}
      />
    </div>
    """
  end

  defp order_group_header_container_class(:desktop),
    do: "grid grid-cols-12 gap-4 px-4 py-2 bg-zinc-50 border-b border-zinc-100"

  defp order_group_header_container_class(:mobile),
    do:
      "flex items-center justify-between px-4 py-2.5 bg-zinc-50 border-b border-zinc-100"

  defp order_group_header_info_class(:desktop),
    do: "col-span-10 flex items-center gap-2"

  defp order_group_header_info_class(:mobile),
    do: "flex items-center gap-2"

  defp ticket_count_label(count),
    do: "#{count} ticket" <> if(count != 1, do: "s", else: "")

  # ---------------------------------------------------------------------------
  # admin_check_in_all_button
  # ---------------------------------------------------------------------------

  @doc """
  Bulk check-in control for multi-ticket orders in event check-in flows.

  Renders a `phx-click="check-in-order"` button by default, or a static label when
  `interactive` is false (ghost preview).
  """
  attr :id, :string, default: nil
  attr :order_id, :any, default: nil

  attr :variant, :atom,
    default: :desktop,
    values: [:desktop, :mobile]

  attr :interactive, :boolean, default: true

  def admin_check_in_all_button(assigns) do
    ~H"""
    <%= if @interactive do %>
      <button
        :if={@variant == :desktop}
        id={@id}
        phx-click="check-in-order"
        phx-value-order-id={@order_id}
        data-checkin-all-btn
        class="inline-flex items-center gap-1 text-xs font-medium text-emerald-700 hover:text-emerald-900 bg-emerald-50 hover:bg-emerald-100 border border-emerald-200 rounded-sm px-2 py-1 transition-colors whitespace-nowrap"
      >
        <.icon name="hero-check-circle" class="w-3.5 h-3.5 shrink-0" /> Check in all
      </button>
      <button
        :if={@variant == :mobile}
        id={@id}
        phx-click="check-in-order"
        phx-value-order-id={@order_id}
        data-checkin-all-btn
        class="text-xs font-medium text-emerald-700 hover:text-emerald-900"
      >
        Check in all
      </button>
    <% else %>
      <span
        :if={@variant == :desktop}
        id={@id}
        class="inline-flex items-center gap-1 text-xs font-medium text-emerald-700 bg-emerald-50 border border-emerald-200 rounded-sm px-2 py-1 whitespace-nowrap"
      >
        <.icon name="hero-check-circle" class="w-3.5 h-3.5 shrink-0" /> Check in all
      </span>
    <% end %>
    """
  end

  # ---------------------------------------------------------------------------
  # attendee_answer_chips
  # ---------------------------------------------------------------------------

  @doc """
  Small labelled chips for an attendee's answers (dietary restrictions, a
  child's age, ...), so event staff see them right where they check people in.
  Renders nothing when there are no answers.
  """
  attr :answers, :list, default: []
  attr :id, :string, default: nil

  def attendee_answer_chips(assigns) do
    ~H"""
    <div
      :if={@answers != []}
      id={@id}
      class="mt-1 flex flex-wrap gap-1"
    >
      <span
        :for={answer <- @answers}
        class="inline-flex items-center gap-1 rounded-sm border border-amber-200 bg-amber-50 px-1.5 py-0.5 text-xs text-amber-900"
      >
        <span class="font-medium">{answer.label}:</span>
        <span>{answer.value}</span>
      </span>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_check_in_pending_row
  # ---------------------------------------------------------------------------

  @doc """
  Pending ticket row for event check-in lists.

  Use `variant={:desktop}` inside the 12-column table layout; `variant={:mobile}`
  for the stacked card list. Set `interactive={false}` for static ghost previews.
  """
  attr :variant, :atom, required: true, values: [:desktop, :mobile]
  attr :id, :string, default: nil
  attr :name, :string, required: true
  attr :email, :string, required: true
  attr :ticket_ref, :string, required: true
  attr :tier, :string, default: nil
  attr :order_ref, :string, default: nil
  attr :order_ref_tooltip, :string, default: nil
  attr :ticket_id, :any, default: nil

  attr :answers, :list,
    default: [],
    doc: "attendee answers as `[%{label:, value:}]`, e.g. dietary restrictions"

  attr :interactive, :boolean,
    default: true,
    doc: "When false, renders static controls (ghost preview)"

  def admin_event_check_in_pending_row(assigns) do
    ~H"""
    <%= case @variant do %>
      <% :desktop -> %>
        <div
          id={@id}
          data-checkin-row={@interactive}
          class={[
            "relative grid grid-cols-12 gap-4 px-4 py-3 border-b border-zinc-100 items-center last:border-0",
            @interactive &&
              "hover:bg-zinc-50/60 transition duration-100 ease-out"
          ]}
        >
          <div class="col-span-1 flex items-center justify-center">
            <%= if @interactive do %>
              <span class="relative flex items-center">
                <%!-- Keyboard shortcut badge floats in the left gutter so the
                     checkbox stays put whether or not a shortcut is shown. --%>
                <span
                  class="checkin-kbd-badge pointer-events-none absolute right-full mr-1.5 top-1/2 -translate-y-1/2 hidden select-none flex-col items-end gap-0.5"
                  hidden
                ></span>
                <button
                  phx-click="toggle-check-in"
                  phx-value-ticket-id={@ticket_id}
                  data-checkin-btn
                  class="w-5 h-5 rounded-sm border-2 border-zinc-300 hover:border-emerald-500 hover:bg-emerald-50 transition-colors flex items-center justify-center"
                  aria-label="Mark as checked in"
                ></button>
              </span>
            <% else %>
              <span
                class="w-5 h-5 rounded-sm border-2 border-zinc-300 flex items-center justify-center"
                aria-hidden="true"
              ></span>
            <% end %>
          </div>
          <div class="col-span-3">
            <p class="text-sm font-medium text-zinc-900">{@name}</p>
            <.attendee_answer_chips
              answers={@answers}
              id={"checkin-answers-#{@ticket_id}"}
            />
          </div>
          <div class="col-span-2">
            <p class="text-sm text-zinc-600 truncate">{@email}</p>
          </div>
          <div class="col-span-2">
            <.badge :if={@tier} type="sky">{@tier}</.badge>
          </div>
          <div class="col-span-2">
            <span class="text-xs font-mono text-zinc-500 whitespace-nowrap">
              {@ticket_ref}
            </span>
          </div>
          <div class="col-span-2">
            <%= if @order_ref_tooltip do %>
              <.tooltip tooltip_text={@order_ref_tooltip}>
                <span class="text-xs font-mono text-zinc-400 hover:text-zinc-600 cursor-default whitespace-nowrap">
                  {@order_ref}
                </span>
              </.tooltip>
            <% else %>
              <span
                :if={@order_ref}
                class="text-xs font-mono text-zinc-400 whitespace-nowrap"
              >
                {@order_ref}
              </span>
            <% end %>
          </div>
        </div>
      <% :mobile -> %>
        <div
          data-checkin-row
          class="flex items-center justify-between px-4 py-3 border-b border-zinc-100 last:border-0 transition duration-100 ease-out"
        >
          <div class="min-w-0 flex-1 mr-3">
            <p class="text-sm font-medium text-zinc-900">{@name}</p>
            <p class="text-xs text-zinc-500 truncate">{@email}</p>
            <.attendee_answer_chips
              answers={@answers}
              id={"checkin-answers-mobile-#{@ticket_id}"}
            />
            <div class="flex items-center gap-2 mt-1">
              <.badge :if={@tier} type="sky">{@tier}</.badge>
              <span class="text-xs font-mono text-zinc-400">{@ticket_ref}</span>
            </div>
          </div>
          <button
            phx-click="toggle-check-in"
            phx-value-ticket-id={@ticket_id}
            data-checkin-btn
            class="shrink-0 border border-zinc-300 hover:border-emerald-500 hover:bg-emerald-50 hover:text-emerald-700 text-zinc-400 transition-colors rounded-sm px-2.5 py-1.5 text-xs font-medium flex items-center gap-1"
            aria-label="Mark as checked in"
          >
            <.icon name="hero-check" class="w-3.5 h-3.5" /> Check in
          </button>
        </div>
    <% end %>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_event_check_in_checked_in_row
  # ---------------------------------------------------------------------------

  @doc """
  Checked-in ticket row for event check-in lists.

  Use `variant={:desktop}` inside the 12-column table layout; `variant={:mobile}`
  for the stacked card list. Set `interactive={false}` for static ghost previews.
  """
  attr :variant, :atom, required: true, values: [:desktop, :mobile]
  attr :id, :string, default: nil
  attr :name, :string, required: true
  attr :email, :string, required: true
  attr :ticket_ref, :string, required: true
  attr :tier, :string, default: nil
  attr :ticket_id, :any, default: nil

  attr :answers, :list,
    default: [],
    doc: "attendee answers as `[%{label:, value:}]`, e.g. dietary restrictions"

  attr :checked_in_at, :any, default: nil
  attr :checked_in_time_label, :string, default: nil

  attr :interactive, :boolean,
    default: true,
    doc: "When false, renders static controls (ghost preview)"

  def admin_event_check_in_checked_in_row(assigns) do
    ~H"""
    <%= case @variant do %>
      <% :desktop -> %>
        <div
          id={@id}
          class="grid grid-cols-12 gap-4 px-4 py-3 border-b border-zinc-100 items-center last:border-0 opacity-60 bg-zinc-50/50"
        >
          <div class="col-span-1 flex justify-center">
            <%= if @interactive do %>
              <.tooltip tooltip_text="Undo check-in">
                <button
                  phx-click="toggle-check-in"
                  phx-value-ticket-id={@ticket_id}
                  class="w-5 h-5 rounded-sm border-2 border-emerald-500 bg-emerald-500 hover:bg-red-500 hover:border-red-500 transition-colors flex items-center justify-center group"
                  aria-label="Undo check-in"
                >
                  <.icon
                    name="hero-check"
                    class="w-3 h-3 text-white group-hover:hidden"
                  />
                  <.icon
                    name="hero-x-mark"
                    class="w-3 h-3 text-white hidden group-hover:block"
                  />
                </button>
              </.tooltip>
            <% else %>
              <span
                class="w-5 h-5 rounded-sm border-2 border-emerald-500 bg-emerald-500 flex items-center justify-center"
                aria-hidden="true"
              >
                <.icon name="hero-check" class="w-3 h-3 text-white" />
              </span>
            <% end %>
          </div>
          <div class="col-span-3">
            <p class="text-sm font-medium text-zinc-400 line-through">{@name}</p>
            <.attendee_answer_chips
              answers={@answers}
              id={"checkin-answers-#{@ticket_id}"}
            />
          </div>
          <div class="col-span-2">
            <p class="text-sm text-zinc-400 truncate">{@email}</p>
          </div>
          <div class="col-span-2">
            <.badge :if={@tier} type="default">{@tier}</.badge>
          </div>
          <div class="col-span-2">
            <span class="text-xs font-mono text-zinc-400 whitespace-nowrap">
              {@ticket_ref}
            </span>
          </div>
          <div class="col-span-2">
            <.tooltip_special :if={@interactive and @checked_in_at}>
              <.icon
                name="hero-clock"
                class="w-3.5 h-3.5 text-zinc-400 cursor-default"
              />
              <:tooltip_body>
                Checked in:
                <.admin_local_time
                  id={"checkin-time-#{@ticket_id}"}
                  datetime={@checked_in_at}
                  phx-update="ignore"
                >
                  {@checked_in_time_label}
                </.admin_local_time>
              </:tooltip_body>
            </.tooltip_special>
          </div>
        </div>
      <% :mobile -> %>
        <div
          id={@id}
          class="bg-white rounded-sm border border-zinc-200 overflow-hidden"
        >
          <div class="flex items-center justify-between px-4 py-3">
            <div class="min-w-0 flex-1 mr-3">
              <p class="text-sm font-medium text-zinc-400 line-through">
                {@name}
              </p>
              <p class="text-xs text-zinc-400 truncate">{@email}</p>
              <.attendee_answer_chips
                answers={@answers}
                id={"checkin-answers-mobile-#{@ticket_id}"}
              />
              <div class="flex items-center gap-2 mt-1">
                <.badge :if={@tier} type="default">{@tier}</.badge>
                <span class="text-xs font-mono text-zinc-400">{@ticket_ref}</span>
              </div>
            </div>
            <button
              phx-click="toggle-check-in"
              phx-value-ticket-id={@ticket_id}
              class="shrink-0 border border-emerald-300 bg-emerald-50 text-emerald-700 hover:bg-red-50 hover:border-red-300 hover:text-red-600 transition-colors rounded-sm px-2.5 py-1.5 text-xs font-medium flex items-center gap-1"
              aria-label="Undo check-in"
            >
              <.icon name="hero-check" class="w-3.5 h-3.5" /> Undo
            </button>
          </div>
        </div>
    <% end %>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_responsive_icon_button
  # ---------------------------------------------------------------------------

  @doc """
  Action control with a labeled `<.button>` on `sm+` and an icon-only button on mobile.

  Used in check-in sticky headers (QR scanner, complete session, etc.).
  Pass LiveView attributes (`data-confirm`, `phx-value-*`, etc.) via `rest`.
  """
  attr :id, :string, default: nil
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :aria_label, :string, required: true
  attr :phx_click, :string, required: true

  attr :variant, :string,
    default: "solid",
    values: ["solid", "outline"],
    doc: "Desktop button variant"

  attr :color, :string,
    default: "blue",
    values: ["blue", "zinc"],
    doc: "Desktop button color"

  attr :mobile_tone, :atom,
    default: :primary,
    values: [:primary, :zinc],
    doc: "Icon-only mobile button text/hover colors"

  attr :rest, :global,
    include: ~w(data-confirm phx-value-id phx-value-order-id title)

  def admin_responsive_icon_button(assigns) do
    ~H"""
    <.button
      id={@id}
      phx-click={@phx_click}
      variant={@variant}
      color={@color}
      class="hidden sm:inline-flex"
      {@rest}
    >
      <.icon name={@icon} class="w-5 h-5" />
      {@label}
    </.button>
    <button
      phx-click={@phx_click}
      class={["sm:hidden p-2", responsive_icon_button_mobile_classes(@mobile_tone)]}
      aria-label={@aria_label}
      {@rest}
    >
      <.icon name={@icon} class="w-6 h-6" />
    </button>
    """
  end

  defp responsive_icon_button_mobile_classes(:primary),
    do: "text-blue-700 hover:text-blue-900"

  defp responsive_icon_button_mobile_classes(:zinc),
    do: "text-zinc-500 hover:text-zinc-700"

  # ---------------------------------------------------------------------------
  # admin_responsive_clipboard_button
  # ---------------------------------------------------------------------------

  @doc """
  Clipboard control with a labeled `<.button>` on `sm+` and an icon-only button on mobile.

  Uses the `ClipboardCopy` LiveView hook. Provide `copy` for inline text or
  `copy_target` for an element id whose value/text should be copied.
  """
  attr :id, :string, required: true
  attr :icon, :string, default: "hero-clipboard"
  attr :label, :string, required: true
  attr :aria_label, :string, required: true
  attr :copy, :string, default: nil, doc: "Text copied via data-copy"

  attr :copy_target, :string,
    default: nil,
    doc: "Element id copied via data-copy-target"

  attr :variant, :string,
    default: "outline",
    values: ["solid", "outline"],
    doc: "Desktop button variant"

  attr :color, :string,
    default: "zinc",
    values: ["blue", "zinc"],
    doc: "Desktop button color"

  attr :mobile_tone, :atom,
    default: :zinc,
    values: [:primary, :zinc],
    doc: "Icon-only mobile button text/hover colors"

  attr :rest, :global, include: ~w(title)

  def admin_responsive_clipboard_button(assigns) do
    ~H"""
    <.button
      id={@id}
      type="button"
      phx-hook="ClipboardCopy"
      variant={@variant}
      color={@color}
      class="hidden sm:inline-flex"
      data-copy={@copy}
      data-copy-target={@copy_target}
      {@rest}
    >
      <.icon name={@icon} class="w-5 h-5" />
      {@label}
    </.button>
    <button
      type="button"
      phx-hook="ClipboardCopy"
      class={["sm:hidden p-2", responsive_icon_button_mobile_classes(@mobile_tone)]}
      aria-label={@aria_label}
      data-copy={@copy}
      data-copy-target={@copy_target}
      {@rest}
    >
      <.icon name={@icon} class="w-6 h-6" />
    </button>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_clipboard_button
  # ---------------------------------------------------------------------------

  @doc """
  Copy-to-clipboard button using the `ClipboardCopy` hook.

  ## Variants

  - `:icon` — compact icon-only control (e.g. booking reference IDs)
  - `:labeled_feedback` — labeled button with inline "Copied" feedback (e.g. media library)
  """
  attr :id, :string, required: true
  attr :variant, :atom, required: true, values: [:icon, :labeled_feedback]
  attr :copy, :string, default: nil, doc: "Text copied via data-copy"

  attr :copy_target, :string,
    default: nil,
    doc: "Element id copied via data-copy-target"

  attr :icon, :string, default: "hero-clipboard"
  attr :label, :string, default: nil
  attr :title, :string, default: nil
  attr :aria_label, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the button"

  def admin_clipboard_button(assigns) do
    feedback_id = "#{assigns.id}-feedback"

    assigns =
      assigns
      |> assign(:feedback_id, feedback_id)
      |> assign(
        :aria_label,
        assigns.aria_label || assigns.title || assigns.label
      )
      |> assign(:icon_class, clipboard_button_icon_class(assigns.variant))

    ~H"""
    <%= case @variant do %>
      <% :icon -> %>
        <button
          type="button"
          id={@id}
          phx-hook="ClipboardCopy"
          data-copy={@copy}
          data-copy-target={@copy_target}
          class={[
            "inline-flex items-center justify-center p-1.5 text-zinc-500 hover:text-zinc-700 border border-zinc-300 hover:border-zinc-400 hover:bg-zinc-50 rounded-sm transition-colors shrink-0",
            @class
          ]}
          title={@title}
          aria-label={@aria_label}
        >
          <.icon name={@icon} class={@icon_class} />
        </button>
      <% :labeled_feedback -> %>
        <button
          type="button"
          id={@id}
          phx-hook="ClipboardCopy"
          data-copy={@copy}
          data-copy-target={@copy_target}
          data-copy-feedback={@feedback_id}
          class={[
            "flex items-center gap-1.5 px-3 py-1.5 text-xs font-medium border border-zinc-300 hover:border-zinc-400 hover:bg-zinc-50 rounded-sm transition-colors",
            @class
          ]}
          title={@title}
        >
          <.icon name={@icon} class={@icon_class} />
          {@label}
          <span
            id={@feedback_id}
            class="hidden items-center gap-1 text-green-700"
            aria-live="polite"
          >
            <.icon name="hero-check" class="h-3.5 w-3.5" />
            <span data-copy-feedback-label>Copied</span>
          </span>
        </button>
    <% end %>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_copyable
  # ---------------------------------------------------------------------------

  @doc """
  Wraps a table value (reference id, QuickBooks bill id, ...) with a small copy
  button that appears on hover or keyboard focus, and always on touch screens.

  The click is kept from reaching a clickable table row, so copying never
  navigates away. `value` is the full text to copy, which may be longer than
  what the cell displays.

  ## Examples

      <.admin_copyable id={"copy-payment-\#{payment.id}"} value={payment.reference_id} label="reference">
        {payment.reference_id}
      </.admin_copyable>
  """
  attr :id, :string, required: true, doc: "DOM id for the copy button"
  attr :value, :string, required: true, doc: "Text placed on the clipboard"
  attr :label, :string, default: "value", doc: "Noun used in the tooltip"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def admin_copyable(assigns) do
    ~H"""
    <span class={["group/copy inline-flex min-w-0 items-center gap-1.5", @class]}>
      {render_slot(@inner_block)}
      <button
        type="button"
        id={@id}
        phx-hook="ClipboardCopy"
        data-copy={@value}
        data-copy-stop
        title={"Copy #{@label}"}
        aria-label={"Copy #{@label}"}
        class="shrink-0 rounded-sm p-0.5 text-zinc-400 opacity-0 transition-opacity hover:text-zinc-700 focus-visible:opacity-100 group-hover/copy:opacity-100 group-focus-within/copy:opacity-100 pointer-coarse:opacity-100"
      >
        <.icon name="hero-clipboard" class="h-3.5 w-3.5" />
      </button>
    </span>
    """
  end

  defp clipboard_button_icon_class(:icon), do: "w-4 h-4"
  defp clipboard_button_icon_class(:labeled_feedback), do: "w-3.5 h-3.5"

  # ---------------------------------------------------------------------------
  # admin_readonly_copy_field
  # ---------------------------------------------------------------------------

  @doc """
  Read-only text field with a copy-to-clipboard button.

  Used for shareable admin URLs (e.g. event photo upload links). Provide `value`
  for inline copy text or `copy_target` to copy from the readonly input id.
  """
  attr :id, :string, required: true, doc: "DOM id for the readonly input"
  attr :value, :string, required: true, doc: "Displayed and copied text value"

  attr :copy_button_id, :string,
    required: true,
    doc: "DOM id for the copy button"

  attr :label, :string, default: "Copy link", doc: "Copy button label"
  attr :input_class, :string, default: nil, doc: "Optional extra input classes"

  attr :button_variant, :string,
    default: "outline",
    values: ["solid", "outline"],
    doc: "Copy button variant"

  attr :button_color, :string,
    default: "zinc",
    values: ["blue", "zinc"],
    doc: "Copy button color"

  def admin_readonly_copy_field(assigns) do
    input_class =
      assigns.input_class ||
        "flex-1 rounded-sm border border-zinc-300 bg-white px-3 py-2 text-sm text-zinc-800"

    assigns = assign(assigns, :input_class, input_class)

    ~H"""
    <div class="flex flex-col sm:flex-row gap-2 items-stretch sm:items-center">
      <input
        type="text"
        readonly
        id={@id}
        value={@value}
        class={@input_class}
      />
      <.button
        id={@copy_button_id}
        type="button"
        variant={@button_variant}
        color={@button_color}
        phx-hook="ClipboardCopy"
        data-copy={@value}
        class="shrink-0"
      >
        <.icon name="hero-clipboard" class="w-5 h-5" /> {@label}
      </.button>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_check_in_qr_scanner
  # ---------------------------------------------------------------------------

  @doc """
  Responsive QR scanner control: full label on `sm+`, icon-only button on mobile.

  Used on event and membership check-in sticky headers.
  """
  attr :id, :string, default: nil, doc: "Optional DOM id for the desktop button"
  attr :phx_click, :string, default: "launch-scanner"

  def admin_check_in_qr_scanner(assigns) do
    ~H"""
    <.admin_responsive_icon_button
      id={@id}
      icon="hero-qr-code"
      label="QR Scanner"
      aria_label="Open QR Scanner"
      phx_click={@phx_click}
    />
    """
  end

  defp check_in_container_classes(:standard),
    do: "max-w-5xl mx-auto px-4 sm:px-6 lg:px-8"

  defp check_in_container_classes(:wide),
    do: "max-w-7xl mx-auto px-4 sm:px-6 lg:px-8"

  # ---------------------------------------------------------------------------
  # admin_dashed_more_button
  # ---------------------------------------------------------------------------

  @doc """
  Full-width dashed outline control for secondary actions such as “show more” rows
  in admin pickers (e.g. newsletter post and event grids).

  Pass LiveView attributes (`phx-click`, `phx-target`, etc.) via `rest`. Label
  content goes in the default slot.
  """
  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the button"

  attr :rest, :global, include: ~w(phx-click phx-target id disabled aria-label)

  slot :inner_block, required: true

  def admin_dashed_more_button(assigns) do
    ~H"""
    <button
      type="button"
      class={[
        "mt-3 w-full text-center text-xs font-medium text-zinc-500 hover:text-zinc-800",
        "py-1.5 border border-dashed border-zinc-200 hover:border-zinc-400 rounded-lg transition-colors",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_ordered_thumbnail_picker
  # ---------------------------------------------------------------------------

  @doc """
  Card with an ordered thumbnail grid for picking featured items.

  Used by the newsletter editor for posts and events. The outer chrome is
  `admin_form_card`. Clicking a tile toggles selection; order is shown as
  numbered badges on tiles and as a list below the grid. Pass thumbnail
  contents via the `:image` slot.

  ## Examples

      <.admin_ordered_thumbnail_picker
        id="newsletter-posts-picker"
        title="Latest news (posts)"
        hint="Click to select or deselect posts to feature. Selected order is preserved."
        items={@post_results}
        selected_ids={@selected_post_ids}
        visible_count={@post_visible_count}
        loaded?={@picker_data_loaded?}
        readonly?={@readonly?}
        toggle_event="toggle-post"
        show_more_event="show-more-posts"
        loading_label="Loading posts…"
      >
        <:image :let={post}>
          <img
            :if={post.featured_image}
            src={image_url(post.featured_image)}
            alt=""
            class="w-full h-full object-cover"
          />
        </:image>
      </.admin_ordered_thumbnail_picker>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :hint, :string, required: true
  attr :items, :list, required: true
  attr :selected_ids, :list, default: []
  attr :visible_count, :integer, required: true
  attr :loaded?, :boolean, required: true
  attr :readonly?, :boolean, default: false
  attr :toggle_event, :string, required: true
  attr :show_more_event, :string, required: true
  attr :loading_label, :string, required: true
  attr :skeleton_count, :integer, default: 10

  slot :image, required: true

  def admin_ordered_thumbnail_picker(assigns) do
    remaining = max(length(assigns.items) - assigns.visible_count, 0)

    visible_tiles =
      assigns.items
      |> Enum.take(assigns.visible_count)
      |> Enum.map(fn item ->
        %{
          item: item,
          selected?: to_string(item.id) in assigns.selected_ids,
          position:
            ordered_thumbnail_selected_position(assigns.selected_ids, item.id)
        }
      end)

    assigns =
      assigns
      |> assign(:remaining, remaining)
      |> assign(:selected_count, length(assigns.selected_ids))
      |> assign(:visible_tiles, visible_tiles)
      |> assign(
        :selected_items,
        ordered_thumbnail_selected_items(assigns.items, assigns.selected_ids)
      )

    ~H"""
    <.admin_form_card id={@id}>
      <h2 class="text-lg text-zinc-800 mb-2 type-subhead">
        {@title}
      </h2>
      <p :if={!@readonly?} class="text-sm text-zinc-500 mb-3">
        {@hint}
      </p>
      <div
        :if={!@loaded? && !@readonly?}
        id={"#{@id}-loading"}
        role="status"
        aria-live="polite"
      >
        <span class="sr-only">{@loading_label}</span>
        <.thumbnail_grid_skeleton count={@skeleton_count} />
      </div>
      <div :if={@loaded? && !@readonly?}>
        <div class="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 gap-3">
          <button
            :for={tile <- @visible_tiles}
            type="button"
            id={"#{@id}-item-#{tile.item.id}"}
            phx-click={@toggle_event}
            phx-value-id={tile.item.id}
            class={[
              "group text-left transition focus:outline-hidden rounded-xl",
              if(tile.selected?,
                do: "ring-2 ring-blue-500 ring-offset-2",
                else: "hover:ring-2 hover:ring-zinc-300 hover:ring-offset-1"
              )
            ]}
          >
            <div class="relative aspect-square rounded-lg overflow-hidden bg-zinc-100">
              {render_slot(@image, tile.item)}
              <div class={[
                "absolute inset-0 transition-opacity duration-150",
                if(tile.selected?, do: "bg-blue-600/20", else: "opacity-0")
              ]} />
              <span
                :if={tile.position}
                class="absolute top-1.5 right-1.5 flex h-5 w-5 items-center justify-center rounded-full bg-blue-600 text-[10px] font-bold text-white shadow-xs"
              >
                {tile.position}
              </span>
            </div>
            <p class={[
              "mt-1.5 px-0.5 text-[11px] leading-tight line-clamp-2",
              if(tile.selected?,
                do: "font-semibold text-blue-700",
                else: "font-medium text-zinc-600"
              )
            ]}>
              {tile.item.title}
            </p>
          </button>
        </div>
        <.admin_dashed_more_button
          :if={@remaining > 0}
          phx-click={@show_more_event}
        >
          Show more ({@remaining} remaining)
        </.admin_dashed_more_button>
      </div>
      <div
        :if={@selected_count > 0 && @loaded?}
        class="mt-3 pt-3 border-t border-zinc-100 flex flex-col gap-1.5"
      >
        <p class="text-xs text-zinc-500 type-eyebrow">
          Selected ({@selected_count})
        </p>
        <div
          :for={{pos, item} <- @selected_items}
          class="flex items-center gap-2 text-sm text-zinc-700"
        >
          <span class="flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-blue-100 text-blue-600 text-xs font-bold tabular-nums">
            {pos}
          </span>
          <span class="truncate">{item.title}</span>
        </div>
      </div>
    </.admin_form_card>
    """
  end

  @doc """
  1-based position of `item_id` in `selected_ids`, or `nil` if not selected.
  """
  def ordered_thumbnail_selected_position(ids, item_id) when is_list(ids) do
    case Enum.find_index(ids, &(&1 == to_string(item_id))) do
      nil -> nil
      idx -> idx + 1
    end
  end

  @doc """
  Returns `[{1-based_position, item}, ...]` in selection order.

  Items that are not present in `all_items` (not yet loaded) are skipped.
  """
  def ordered_thumbnail_selected_items(all_items, selected_ids)
      when is_list(all_items) and is_list(selected_ids) do
    selected_ids
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {id, pos} ->
      case Enum.find(all_items, &(to_string(&1.id) == id)) do
        nil -> []
        item -> [{pos, item}]
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # admin_volunteer_help_banner
  # ---------------------------------------------------------------------------

  @doc """
  Blue help banner shown to volunteer admins on the dashboard and in ghost previews.

  ## Examples

      <.admin_volunteer_help_banner :if={@admin_role == :volunteer} />

      <%!-- Ghost preview uses a non-link action stub --%>
      <.admin_volunteer_help_banner interactive?={false} />
  """
  attr :id, :string, default: "volunteer-help-banner"
  attr :class, :any, default: "mb-6"
  attr :interactive?, :boolean, default: true

  def admin_volunteer_help_banner(assigns) do
    ~H"""
    <.callout
      id={@id}
      type="info"
      layout="banner"
      icon="hero-question-mark-circle"
      class={@class}
    >
      <:title>Volunteer guides</:title>
      Step-by-step help for posts, events, newsletters, media, and check-in.
      <:actions>
        <.link
          :if={@interactive?}
          navigate={~p"/admin/help"}
          class="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-4 py-2 text-sm font-semibold text-white hover:bg-blue-700 transition-colors shrink-0"
        >
          Open Help <.icon name="hero-arrow-right" class="w-4 h-4" />
        </.link>
        <span
          :if={!@interactive?}
          class="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-4 py-2 text-sm font-semibold text-white shrink-0"
        >
          Open Help <.icon name="hero-arrow-right" class="w-4 h-4" />
        </span>
      </:actions>
    </.callout>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_table_message
  # ---------------------------------------------------------------------------

  @doc """
  Centered status text below admin data tables (loading placeholders, empty filters).

  ## Examples

      <.admin_table_message :if={@loading?} id="entitlements-loading">
        Loading entitlements…
      </.admin_table_message>

      <.admin_table_message :if={@empty?}>
        No outstanding entitlements for this filter.
      </.admin_table_message>
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the message paragraph"

  slot :inner_block, required: true

  def admin_table_message(assigns) do
    ~H"""
    <p
      id={@id}
      class={["px-4 py-8 text-center text-zinc-500 text-sm", @class]}
    >
      {render_slot(@inner_block)}
    </p>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_table_empty_row
  # ---------------------------------------------------------------------------

  @doc """
  Full-width empty row for hand-built admin `<table>`s.

  Gives every "nothing here" table body the same icon and muted message instead
  of each page styling its own `<td colspan>`.

  ## Examples

      <tbody>
        <.admin_table_empty_row :if={@payments == []} colspan={7}>
          No payments found for the selected date range.
        </.admin_table_empty_row>
      </tbody>
  """
  attr :id, :string, default: nil
  attr :colspan, :integer, required: true, doc: "Number of columns to span"
  attr :icon, :string, default: "hero-inbox"
  slot :inner_block, required: true

  def admin_table_empty_row(assigns) do
    ~H"""
    <tr id={@id} data-admin-table-empty>
      <td colspan={@colspan} class="px-6 py-10 text-center text-sm text-zinc-500">
        <.icon name={@icon} class="mx-auto mb-2 block h-8 w-8 text-zinc-300" />
        {render_slot(@inner_block)}
      </td>
    </tr>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_th
  # ---------------------------------------------------------------------------

  @doc """
  Shared admin table header cell.

  Delegates to `YscWeb.CoreComponents.table_th/1` so admin and member tables
  share the same `type-eyebrow` caption chrome. Prefer this name on admin
  pages. Pass `align={:right}` for numeric/action columns and
  `align={:center}` for status/toggle columns.

  ## Densities

    * `:comfortable` — `px-6 py-3` (default; full-page tables)
    * `:medium` — `px-4 py-3` (scanner and user-detail tables)
    * `:compact` — `px-4 py-2` (inbox and modal tables)
    * `:tight` — `px-2 py-2` (dense nested tables)

  ## Examples

      <.admin_th>Reference</.admin_th>
      <.admin_th align={:right}>Amount</.admin_th>
      <.admin_th density={:compact}>User</.admin_th>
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

  def admin_th(assigns) do
    ~H"""
    <.table_th align={@align} density={@density} class={@class} {@rest}>
      {render_slot(@inner_block)}
    </.table_th>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_table_card
  # ---------------------------------------------------------------------------

  @doc """
  Bordered admin table section: heading, optional subtitle, scrollable table,
  and optional footer (typically `<.admin_prev_next_pagination>`).

  ## Examples

      <.admin_table_card id="recent-payments-section" title="Recent Payments">
        <table class="min-w-full divide-y divide-zinc-200">...</table>
        <:footer>
          <.admin_prev_next_pagination ... />
        </:footer>
      </.admin_table_card>
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the card container"

  slot :inner_block, required: true
  slot :footer

  def admin_table_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "bg-white shadow-xs border border-zinc-100 rounded-lg overflow-hidden mb-8",
        @class
      ]}
    >
      <div class="px-6 py-4 border-b border-zinc-100">
        <h2 class="text-lg text-zinc-900 type-subhead">{@title}</h2>
        <p :if={@subtitle} class="text-sm text-zinc-500 mt-1">
          {@subtitle}
        </p>
      </div>
      <div class="overflow-x-auto">
        {render_slot(@inner_block)}
      </div>
      {render_slot(@footer)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_form_card
  # ---------------------------------------------------------------------------

  @doc """
  Bordered white card for admin forms and inset content panels.

  Unlike `admin_table_card`, padding is on the card itself — there is no
  header bar or overflow wrapper. Use this for grant forms, editor loading
  skeletons, newsletter compose panels, and similar short panels.

  - `padding={:compact}` — `p-4` (grant forms, newsletter editor, scanner
    loading skeletons)
  - `padding={:comfortable}` — `p-6` (full-page loading skeletons)

  Omit `title` when the panel already has its own heading (newsletter cover
  photo, ordered thumbnail picker). Do not convert overflow-hidden Trix
  editors, hover list rows, or zinc-filled empty notices onto this card.

  ## Examples

      <.admin_form_card id="grant-benefit-card" title="Grant new benefit" class="max-w-4xl">
        <.form for={@form} id="grant-entitlement-form" phx-submit="grant">
          ...
        </.form>
      </.admin_form_card>

      <.admin_form_card id="newsletter-cover-card">
        <h2 class="text-lg text-zinc-800 mb-4 type-subhead">Cover photo</h2>
        ...
      </.admin_form_card>

      <.admin_form_card padding={:comfortable} class="space-y-4">
        <.skeleton_block :for={_ <- 1..8} class="h-4 w-full rounded-sm" />
      </.admin_form_card>
  """
  attr :id, :string, default: nil
  attr :title, :string, default: nil

  attr :title_level, :integer,
    default: 2,
    values: [2, 3],
    doc:
      "Heading level for `title` (`h2` on index pages, `h3` in nested panels)"

  attr :padding, :atom,
    default: :compact,
    values: [:compact, :comfortable]

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the card"

  slot :inner_block, required: true

  def admin_form_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-lg border border-zinc-200 bg-white",
        @padding == :compact && "p-4",
        @padding == :comfortable && "p-6",
        @class
      ]}
    >
      <h2
        :if={@title && @title_level == 2}
        class="text-sm text-zinc-800 mb-3 type-subhead"
      >
        {@title}
      </h2>
      <h3
        :if={@title && @title_level == 3}
        class="text-sm text-zinc-800 mb-3 type-subhead"
      >
        {@title}
      </h3>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_form_section
  # ---------------------------------------------------------------------------

  @doc """
  Bordered editor section with a `text-xl` heading.

  This is the event-editor layout (`rounded-sm py-6 px-4`, optional muted
  subtitle). Use it instead of hand-rolling the same chrome on stacked admin
  editor panels.

  Unlike `admin_form_card` (compact `text-sm` title, `rounded-lg`, `p-4`/`p-6`),
  this is a full-width editor block. Do not convert statistics cards
  (`shadow-xs rounded-lg`) or compact grant forms onto this component.

  ## Examples

      <.admin_form_section title="Cover Image" class="max-w-3xl">
        <.live_component module={MediaPickerComponent} id={:event_cover} ... />
      </.admin_form_section>

      <.admin_form_section
        id="event-photo-upload-link-card"
        title="Event photo uploads"
        subtitle="Share this link with attendees so they can contribute photos after the event."
      >
        <.admin_readonly_copy_field ... />
      </.admin_form_section>
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true

  attr :subtitle, :string,
    default: nil,
    doc: "Optional muted helper copy under the title"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the section"

  attr :collapsible, :boolean,
    default: false,
    doc:
      "Render as a `<details>` disclosure so rarely used sections stay out of the way"

  attr :open, :boolean,
    default: false,
    doc:
      "Initial state when `collapsible`. Later toggles are kept client-side across LiveView patches"

  slot :inner_block, required: true

  def admin_form_section(%{collapsible: true} = assigns) do
    ~H"""
    <details
      id={@id}
      open={@open}
      phx-mounted={JS.ignore_attributes(["open"])}
      class={[
        "group border border-zinc-200 rounded-sm bg-white",
        @class
      ]}
    >
      <summary class="list-none cursor-pointer select-none flex items-start justify-between gap-4 py-6 px-4 [&::-webkit-details-marker]:hidden">
        <div>
          <h2 class="text-xl type-subhead">{@title}</h2>
          <p :if={@subtitle} class="text-zinc-600 text-sm">{@subtitle}</p>
        </div>
        <.icon
          name="hero-chevron-down"
          class="w-5 h-5 mt-1 shrink-0 text-zinc-500 transition-transform duration-200 group-open:-rotate-180"
        />
      </summary>
      <div class="px-4 pb-6 space-y-4">
        {render_slot(@inner_block)}
      </div>
    </details>
    """
  end

  def admin_form_section(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "border border-zinc-200 rounded-sm py-6 px-4 space-y-4 bg-white",
        @class
      ]}
    >
      <div>
        <h2 class="text-xl type-subhead">{@title}</h2>
        <p :if={@subtitle} class="text-zinc-600 text-sm">{@subtitle}</p>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_list_empty_state
  # ---------------------------------------------------------------------------

  @doc """
  Centered Viking empty state for admin Flop list pages (mobile + desktop table views).

  Wraps `<.empty_viking_state>` in the standard `py-16` container. Optionally renders a
  "Clear filters" action below the illustration.

  ## Examples

      <.admin_list_empty_state
        :if={@empty}
        title="No results found"
        suggestion="Try adjusting your search term and filters."
        clear_id="admin-users-clear-filters-empty"
        clear_patch={~p"/admin/users"}
      />

      <.admin_list_empty_state
        :if={@reservation_empty}
        title="No reservations found"
        suggestion="Try adjusting your search term and filters."
        clear_event="clear-reservation-filters"
      />
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true
  attr :suggestion, :string, default: nil
  attr :viking, :integer, default: 4

  attr :clear_id, :string,
    default: nil,
    doc:
      "DOM id for the clear-filters control (required when using clear_patch)"

  attr :clear_patch, :any,
    default: nil,
    doc: "LiveView patch path; renders outline `<.button>` clear filters"

  attr :clear_event, :string,
    default: nil,
    doc:
      "phx-click event name; renders legacy text button clear filters (bookings)"

  attr :class, :any,
    default: nil,
    doc: "Additional classes on the outer py-16 container"

  def admin_list_empty_state(assigns) do
    ~H"""
    <div id={@id} class={["py-16", @class]}>
      <.empty_viking_state title={@title} suggestion={@suggestion} viking={@viking} />
      <div
        :if={@clear_patch || @clear_event}
        class="px-4 py-4 flex items-center align-center justify-center"
      >
        <.button
          :if={@clear_patch}
          id={@clear_id}
          patch={@clear_patch}
          variant="outline"
          color="zinc"
          class="mx-auto w-36 justify-center gap-2 py-2 px-3 text-sm font-semibold"
        >
          <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" /> Clear filters
        </.button>
        <button
          :if={@clear_event}
          id={@clear_id}
          type="button"
          class="rounded-sm mx-auto hover:bg-zinc-100 w-36 py-2 px-3 transition duration-200 ease-in-out text-sm font-semibold leading-6 text-zinc-800 active:text-zinc-100/80"
          phx-click={@clear_event}
          phx-disable-with="Clearing..."
        >
          <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" /> Clear filters
        </button>
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_mobile_list
  # ---------------------------------------------------------------------------

  @doc """
  Mobile-only stacked list for admin index pages (posts, events, newsletters, users).

  Hidden from `md` and up, where the corresponding table is shown. Put cards,
  empty states, and compact pagination in the default slot.

  ## Examples

      <.admin_mobile_list id="admin-posts-mobile">
        <.admin_mobile_list_card
          :for={post <- @post_list}
          id={"admin-post-card-\#{post.id}"}
          clickable
          phx-click={JS.navigate(~p"/admin/posts/\#{post.id}")}
        >
          <h3 class="text-base text-zinc-900 truncate type-subhead">{post.title}</h3>
        </.admin_mobile_list_card>
      </.admin_mobile_list>
  """
  attr :id, :string, required: true

  attr :class, :any,
    default: nil,
    doc:
      "Additional classes merged onto the `block md:hidden space-y-4` wrapper"

  slot :inner_block, required: true

  def admin_mobile_list(assigns) do
    ~H"""
    <div id={@id} class={["block md:hidden space-y-4", @class]}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_mobile_list_card
  # ---------------------------------------------------------------------------

  @doc """
  Card inside `<.admin_mobile_list>`.

  `interactive` (default true) adds hover shadow. `clickable` adds
  `cursor-pointer` when the whole card is the hit target (`phx-click`).

  `:footer` renders a top-bordered action row. Use `footer_align={:between}`
  when the footer has a status badge on the left and actions on the right.

  ## Examples

      <.admin_mobile_list_card id="edition-1">
        <h3 class="text-base text-zinc-900 truncate type-subhead">{@edition.title}</h3>
        <:footer>
          <.edition_actions_dropdown edition={@edition} menu_id="edition-actions-mob-1" />
        </:footer>
      </.admin_mobile_list_card>
  """
  attr :id, :string, default: nil

  attr :interactive, :boolean,
    default: true,
    doc: "When true, hover adds a shadow (list rows that navigate)"

  attr :clickable, :boolean,
    default: false,
    doc: "When true, shows a pointer cursor (whole-card phx-click)"

  attr :footer_align, :atom,
    default: :end,
    values: [:end, :between],
    doc: ":end for action-only footers; :between for badge + actions"

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the card"

  attr :rest, :global, include: ~w(phx-click phx-value-id)

  slot :inner_block, required: true
  slot :footer

  def admin_mobile_list_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "bg-white rounded-lg border border-zinc-200 p-4",
        @interactive && "hover:shadow-md transition-shadow",
        @clickable && "cursor-pointer",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
      <div
        :if={@footer != []}
        class={[
          "flex items-center gap-2 pt-3 mt-3 border-t border-zinc-200",
          if(@footer_align == :between, do: "justify-between", else: "justify-end")
        ]}
      >
        {render_slot(@footer)}
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_empty_panel
  # ---------------------------------------------------------------------------

  @doc """
  Dashed-outline panel for empty admin detail sections (booking payments, refunds, etc.).

  Pass the message in the default slot. Use `:if` on the component to show only when a list is empty.

  ## Examples

      <.admin_empty_panel :if={@payments == []}>
        No payments found for this booking.
      </.admin_empty_panel>
  """
  attr :id, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the panel container"

  slot :inner_block, required: true

  def admin_empty_panel(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-lg border-2 border-dashed border-zinc-300 p-4 text-center",
        @class
      ]}
    >
      <p class="text-sm text-zinc-500">
        {render_slot(@inner_block)}
      </p>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_text_empty
  # ---------------------------------------------------------------------------

  @doc """
  Plain centered empty copy for admin lists that don't need a hero icon or dashed panel.

  Use this for ticket lists, ticket tiers, and similar "nothing here yet" sections
  that already share `text-center py-8` plus a semibold title. Prefer
  `admin_empty_panel` for dashed detail-section placeholders and
  `admin_icon_empty_state` when a hero icon belongs in the empty state.

  ## Examples

      <.admin_text_empty
        id="ticket-list-empty"
        title="No tickets yet."
        description="Tickets will appear here once users start buying tickets."
      />

      <.admin_text_empty
        id="cancellation-refund-empty"
        class="mt-6"
        title="No ticket orders for this event."
        description="There's nothing to refund."
      />
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true
  attr :description, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the outer container"

  def admin_text_empty(assigns) do
    ~H"""
    <div id={@id} class={["text-center py-8 text-zinc-500", @class]}>
      <p class="font-semibold">{@title}</p>
      <p :if={@description} class="text-sm">{@description}</p>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_icon_empty_state
  # ---------------------------------------------------------------------------

  @doc """
  Centered hero icon + title empty state for admin pages.

  Used on scanner sessions, check-in flows, and dashboard widgets. Pass `title` as an
  attribute or override with the `title` slot for dynamic copy.

  ## Variants

  - `:default` — `py-16`, large icon, prominent title (scanner, event check-in)
  - `:compact` — `py-10`, medium icon (search no-results, stream empty lists)
  - `:dashed` — dashed border panel for dashboard widgets (default `py-12`)
  - `:success` — bordered success panel with emerald icon (all attendees checked in)

  ## Examples

      <.admin_icon_empty_state
        icon="hero-qr-code"
        title="No scan sessions yet"
        description="Start a new scan session to begin."
      />

      <.admin_icon_empty_state
        variant={:dashed}
        icon="hero-calendar"
        title="No upcoming events"
        class="py-8"
        icon_class="w-7 h-7 text-zinc-200 mx-auto mb-2"
      />

      <.admin_icon_empty_state
        id="checked-in-members-empty"
        variant={:compact}
        icon="hero-identification"
        title="No members checked in yet"
        description="Use the search bar above to find and check in members"
        class="hidden only:flex flex-col items-center"
      />
  """
  attr :id, :string, default: nil
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil

  attr :variant, :atom,
    default: :default,
    values: [:default, :compact, :dashed, :success],
    doc:
      "Layout density; :dashed adds a bordered panel; :success uses emerald icon styling"

  attr :icon_class, :any,
    default: nil,
    doc: "Override default icon Tailwind classes for the variant"

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the outer container"

  slot :action,
    doc: "Optional CTA below the description (e.g. upload button on media page)"

  def admin_icon_empty_state(assigns) do
    icon_class =
      assigns.icon_class || icon_empty_state_icon_class(assigns.variant)

    assigns = assign(assigns, :icon_class, icon_class)

    ~H"""
    <div id={@id} class={icon_empty_state_container_class(@variant, @class)}>
      <.icon name={@icon} class={@icon_class} />
      <p :if={@title} class={icon_empty_state_title_class(@variant)}>
        {@title}
      </p>
      <p :if={@description} class={icon_empty_state_description_class(@variant)}>
        {@description}
      </p>
      <div :if={@action != []} class="mt-4">
        {render_slot(@action)}
      </div>
    </div>
    """
  end

  defp icon_empty_state_container_class(:default, extra),
    do: ["py-16 text-center text-zinc-500", extra]

  defp icon_empty_state_container_class(:compact, extra),
    do: ["py-10 text-center text-zinc-500", extra]

  defp icon_empty_state_container_class(:dashed, extra),
    do: [
      "text-center py-12 border-2 border-dashed border-zinc-100 rounded-lg",
      extra
    ]

  defp icon_empty_state_container_class(:success, extra),
    do: [
      "bg-white rounded-sm border border-zinc-200 py-12 text-center text-zinc-500",
      extra
    ]

  defp icon_empty_state_icon_class(:default),
    do: "w-12 h-12 mx-auto mb-3 text-zinc-300"

  defp icon_empty_state_icon_class(:compact),
    do: "w-10 h-10 mx-auto mb-2 text-zinc-300"

  defp icon_empty_state_icon_class(:dashed),
    do: "w-8 h-8 text-zinc-200 mx-auto mb-2"

  defp icon_empty_state_icon_class(:success),
    do: "w-10 h-10 mx-auto mb-2 text-emerald-400"

  defp icon_empty_state_title_class(:default), do: "text-lg font-medium"
  defp icon_empty_state_title_class(:compact), do: "font-medium"
  defp icon_empty_state_title_class(:dashed), do: "text-sm text-zinc-400"
  defp icon_empty_state_title_class(:success), do: "font-medium"

  defp icon_empty_state_description_class(:default), do: "text-sm mt-1"

  defp icon_empty_state_description_class(:compact),
    do: "text-sm mt-1 text-zinc-400"

  defp icon_empty_state_description_class(:dashed),
    do: "text-sm mt-1 text-zinc-400"

  defp icon_empty_state_description_class(:success),
    do: "text-sm mt-1 text-zinc-400"

  # ---------------------------------------------------------------------------
  # admin_tabs / admin_tab
  # ---------------------------------------------------------------------------

  @doc """
  Underline tab bar wrapper for admin list pages (events, newsletters, bookings).

  Place `<.admin_tab>` children inside the default slot. Set `role="tablist"` when tabs
  use WAI-ARIA tab semantics on each `<.admin_tab>`.

  The bar scrolls horizontally on narrow viewports instead of widening the page.

  - `density={:compact}` — `py-3 px-4`, rounded top, active tab has white background
    (newsletters, events, user detail).
  - `density={:spacious}` — `py-4 px-1`, no rounded top (bookings property/section tabs).
  """
  attr :id, :string, default: nil
  attr :aria_label, :string, required: true
  attr :role, :string, default: nil
  attr :density, :atom, default: :compact, values: [:compact, :spacious]

  attr :class, :any,
    default: nil,
    doc: "Additional classes on the outer bordered container"

  slot :inner_block, required: true

  def admin_tabs(assigns) do
    ~H"""
    <div class={["border-b border-zinc-200 mb-6 w-full min-w-0", @class]}>
      <nav
        id={@id}
        class={
          [
            admin_tabs_nav_class(@density),
            # pt/pe keep notification badges (-top-2/-end-2) inside the scrollport
            # so overflow-y-hidden does not clip them
            "admin-tabs-nav flex-nowrap min-w-0 overflow-x-auto overflow-y-hidden pt-2 pe-2"
          ]
        }
        aria-label={@aria_label}
        role={@role}
      >
        {render_slot(@inner_block)}
      </nav>
    </div>
    """
  end

  @doc """
  A single tab in `<.admin_tabs>`. Renders a `<button>` by default, or a `<.link>` when
  `patch` or `navigate` is set.

  Pass `phx-click`, `role="tab"`, `aria-selected`, etc. via `rest` on button tabs.
  """
  attr :active, :boolean, default: false
  attr :density, :atom, default: :compact, values: [:compact, :spacious]
  attr :patch, :any, default: nil
  attr :navigate, :any, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the tab control"

  attr :rest, :global,
    include:
      ~w(phx-click phx-value-tab phx-value-section phx-value-filter role aria-selected id type)

  slot :inner_block, required: true

  def admin_tab(assigns) do
    ~H"""
    <%= if @patch || @navigate do %>
      <.link
        patch={@patch}
        navigate={@navigate}
        class={admin_tab_class(@active, @density, @class)}
      >
        {render_slot(@inner_block)}
      </.link>
    <% else %>
      <button
        type="button"
        class={admin_tab_class(@active, @density, @class)}
        {@rest}
      >
        {render_slot(@inner_block)}
      </button>
    <% end %>
    """
  end

  defp admin_tabs_nav_class(:compact), do: "-mb-px flex gap-0"
  defp admin_tabs_nav_class(:spacious), do: "-mb-px flex space-x-8"

  defp admin_tab_class(active, density, extra) do
    [admin_tab_base(density), admin_tab_state(active, density), extra]
  end

  defp admin_tab_base(:compact),
    do:
      "shrink-0 whitespace-nowrap py-3 px-4 border-b-2 font-medium text-sm transition-colors rounded-t"

  defp admin_tab_base(:spacious),
    do:
      "shrink-0 whitespace-nowrap py-4 px-1 border-b-2 font-medium text-sm transition-colors"

  defp admin_tab_state(true, :compact),
    do: "border-blue-500 text-blue-600 bg-white"

  defp admin_tab_state(false, :compact),
    do:
      "border-transparent text-zinc-500 hover:text-zinc-700 hover:border-zinc-300"

  defp admin_tab_state(true, :spacious), do: "border-blue-500 text-blue-600"

  defp admin_tab_state(false, :spacious),
    do:
      "border-transparent text-zinc-500 hover:text-zinc-700 hover:border-zinc-300"

  # ---------------------------------------------------------------------------
  # admin_sending_badge
  # ---------------------------------------------------------------------------

  @doc """
  Inline pill with spinner for in-progress sends (newsletter editions, etc.).
  """
  attr :label, :string, default: "Sending…"

  def admin_sending_badge(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-1.5 rounded-full px-2.5 py-0.5 text-xs font-semibold bg-blue-100 text-blue-700">
      <span class="inline-block w-3 h-3 border-2 border-blue-400 border-t-transparent rounded-full animate-spin"></span>
      {@label}
    </span>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_stat_card
  # ---------------------------------------------------------------------------

  @doc """
  Metric summary card for admin dashboards (membership counts, KPI tiles).

  ## Examples

      <.admin_stat_card label="Total" value={42} subtitle="Active primary accounts" />
  """
  attr :id, :string, default: nil
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :subtitle, :string, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional classes on the card container"

  attr :value_class, :any,
    default: nil,
    doc:
      "Overrides the default value text color (e.g. for positive/negative amounts)"

  def admin_stat_card(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "bg-white p-6 rounded-lg shadow-xs border border-zinc-100",
        @class
      ]}
    >
      <p class="text-xs text-zinc-400 mb-3 type-eyebrow">
        {@label}
      </p>
      <p class={["text-3xl type-title", @value_class || "text-zinc-900"]}>
        {@value}
      </p>
      <p :if={@subtitle} class="text-xs text-zinc-500 mt-1 font-medium">
        {@subtitle}
      </p>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_dashboard_link_card
  # ---------------------------------------------------------------------------

  @doc """
  Clickable summary card chrome used on the admin dashboard.

  Volunteer shortcuts, the memberships tile, occupancy snapshots, and ghost
  previews all share this border, hover ring, and footer CTA. Pass `navigate`
  for a LiveView link; omit it for a static (non-clickable) preview card.

  ## Examples

      <.admin_dashboard_link_card
        id="volunteer-events-card"
        navigate={~p"/admin/events"}
        action="Manage events →"
      >
        <p class="text-3xl text-zinc-900 type-title">3</p>
      </.admin_dashboard_link_card>
  """
  attr :id, :string, default: nil

  attr :navigate, :any,
    default: nil,
    doc: "LiveView path. Omit for a static card."

  attr :action, :string,
    required: true,
    doc: "Footer CTA label, e.g. `Manage events →`"

  attr :accent, :atom,
    default: :default,
    values: [:default, :warning],
    doc:
      "`:warning` uses the amber pending-applications treatment; `:default` is zinc"

  slot :inner_block, required: true

  def admin_dashboard_link_card(assigns) do
    interactive? = not is_nil(assigns.navigate)

    assigns =
      assign(
        assigns,
        :class,
        dashboard_link_card_class(assigns.accent, interactive?)
      )

    ~H"""
    <%= if @navigate do %>
      <.link id={@id} navigate={@navigate} class={@class}>
        {render_slot(@inner_block)}
        <p class="text-xs text-blue-600 font-medium mt-3 group-hover:underline">
          {@action}
        </p>
      </.link>
    <% else %>
      <div id={@id} class={@class}>
        {render_slot(@inner_block)}
        <p class="text-xs text-blue-600 font-medium mt-3">
          {@action}
        </p>
      </div>
    <% end %>
    """
  end

  defp dashboard_link_card_class(accent, interactive?) do
    [
      "p-5 rounded-sm border flex flex-col justify-between transition",
      interactive? && "group",
      dashboard_link_card_accent_class(accent, interactive?)
    ]
  end

  defp dashboard_link_card_accent_class(:warning, true),
    do:
      "bg-white border-amber-300 shadow-xs shadow-amber-50 hover:ring-2 hover:ring-amber-200"

  defp dashboard_link_card_accent_class(:warning, false),
    do: "bg-white border-amber-300 shadow-xs shadow-amber-50"

  defp dashboard_link_card_accent_class(:default, true),
    do: "bg-white border-zinc-200 hover:ring-2 hover:ring-zinc-300"

  defp dashboard_link_card_accent_class(:default, false),
    do: "bg-white border-zinc-200"

  # ---------------------------------------------------------------------------
  # admin_dashboard_panel
  # ---------------------------------------------------------------------------

  @doc """
  Bordered dashboard section used on the admin home page and its ghost preview.

  Unlike `admin_form_card` (rounded-lg, compact title) and `admin_table_card`
  (header bar + overflow), this is the dashboard's `rounded-sm` + `shadow-xs`
  panel with an optional title row and "View all" action.

  - `padding={:compact}` — `p-5` (sidebar financials, newsletters, discussions)
  - `padding={:comfortable}` — `p-5 sm:p-6` (events timeline, applications)
  - `title_style={:section}` — `h2` `text-lg type-subhead` with a header divider
  - `title_style={:eyebrow}` — compact `type-eyebrow` title, no divider

  Pass `navigate` for a LiveView action link; omit it and keep `action` for a
  static ghost preview label. Omit `title` when the section has a custom header
  (icon + badge, subtitle) and put that markup in the inner block.

  ## Examples

      <.admin_dashboard_panel
        id="dashboard-events-timeline"
        title="Upcoming events"
        padding={:comfortable}
        navigate={~p"/admin/events"}
        action="View all"
      >
        ...
      </.admin_dashboard_panel>

      <.admin_dashboard_panel
        id="dashboard-recent-discussions"
        title="Recent discussions"
        title_style={:eyebrow}
        title_level={3}
        navigate={~p"/admin/posts"}
        action="View all posts"
        class="mb-8"
      >
        ...
      </.admin_dashboard_panel>
  """
  attr :id, :string, default: nil
  attr :title, :string, default: nil

  attr :title_style, :atom,
    default: :section,
    values: [:section, :eyebrow],
    doc:
      "`:section` is the events-timeline heading; `:eyebrow` is the compact discussions heading"

  attr :title_level, :integer,
    default: 2,
    values: [2, 3],
    doc: "Heading level for `title` (`h2` by default, `h3` for nested panels)"

  attr :padding, :atom,
    default: :compact,
    values: [:compact, :comfortable]

  attr :navigate, :any,
    default: nil,
    doc: "LiveView path for the action link. Omit for a static action label."

  attr :action, :string,
    default: nil,
    doc:
      "Title-row CTA, e.g. `View all`. Rendered as a link when `navigate` is set."

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the panel"

  slot :inner_block, required: true

  def admin_dashboard_panel(assigns) do
    title_class =
      case assigns.title_style do
        :section -> "text-lg text-zinc-900 type-subhead"
        :eyebrow -> "text-sm text-zinc-900 type-eyebrow"
      end

    assigns =
      assigns
      |> assign(:header_divider?, assigns.title_style == :section)
      |> assign(:title_class, title_class)
      |> assign(:show_header?, not is_nil(assigns.title))

    ~H"""
    <div
      id={@id}
      class={[
        "bg-white rounded-sm border border-zinc-200 shadow-xs",
        @padding == :compact && "p-5",
        @padding == :comfortable && "p-5 sm:p-6",
        @class
      ]}
    >
      <div
        :if={@show_header?}
        class={[
          "flex items-center justify-between",
          @header_divider? && "mb-6 border-b border-zinc-100 pb-3",
          !@header_divider? && "mb-4"
        ]}
      >
        <h2 :if={@title_level == 2} class={@title_class}>{@title}</h2>
        <h3 :if={@title_level == 3} class={@title_class}>{@title}</h3>
        <.link
          :if={@navigate && @action}
          navigate={@navigate}
          class="text-xs font-bold text-blue-600 hover:underline shrink-0"
        >
          {@action}
        </.link>
        <span
          :if={!@navigate && @action}
          class="text-xs font-bold text-blue-600 shrink-0"
        >
          {@action}
        </span>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_property_occupancy_card
  # ---------------------------------------------------------------------------

  @doc """
  Occupancy snapshot card for a cabin property on the admin dashboard.

  Used for Tahoe and Clear Lake: guests staying now, today's check-ins/outs,
  and the next 14 days of bookings.

  ## Examples

      <.admin_property_occupancy_card
        id="dashboard-property-tahoe"
        navigate={~p"/admin/bookings?property=tahoe"}
        label="Tahoe"
        accent={:sky}
        stats={@property_stats.tahoe}
      />
  """
  attr :id, :string, default: nil
  attr :navigate, :any, required: true
  attr :label, :string, required: true

  attr :accent, :atom,
    required: true,
    values: [:sky, :teal],
    doc: "Header/hover color: `:sky` for Tahoe, `:teal` for Clear Lake"

  attr :stats, :map,
    required: true,
    doc:
      "Map with `:staying`, `:checkins_today`, `:checkouts_today`, `:upcoming_bookings`, `:upcoming_guests`"

  attr :view_label, :string,
    default: nil,
    doc: "Footer CTA. Defaults to `View {label} bookings →`"

  def admin_property_occupancy_card(assigns) do
    {label_class, value_hover_class} = occupancy_accent_classes(assigns.accent)

    assigns =
      assigns
      |> assign(:occupied?, assigns.stats.staying > 0)
      |> assign(:label_class, label_class)
      |> assign(:value_hover_class, value_hover_class)
      |> assign(
        :view_label,
        assigns.view_label || "View #{assigns.label} bookings →"
      )

    ~H"""
    <.admin_dashboard_link_card id={@id} navigate={@navigate} action={@view_label}>
      <div>
        <div class="flex items-center justify-between mb-2">
          <p class={[
            "flex items-center gap-1.5 text-xs type-eyebrow",
            @label_class
          ]}>
            <.icon name="hero-map-pin" class="w-3.5 h-3.5" /> {@label}
          </p>
          <span class="flex items-center gap-1.5">
            <span class={[
              "w-1.5 h-1.5 rounded-full",
              if(@occupied?, do: "bg-emerald-500", else: "bg-zinc-300")
            ]}></span>
            <span class="text-[10px] text-zinc-400 type-eyebrow">
              {if(@occupied?, do: "Active", else: "Empty")}
            </span>
          </span>
        </div>
        <div class="flex items-baseline gap-2">
          <p class={[
            "text-3xl font-bold font-mono text-zinc-900 transition-colors",
            @value_hover_class
          ]}>
            {@stats.staying}
          </p>
          <span class="text-xs font-bold text-zinc-400">staying now</span>
        </div>
        <div class="mt-3 grid grid-cols-2 gap-2 text-xs">
          <div class="rounded-lg bg-emerald-50 p-2 flex items-center gap-2">
            <.icon
              name="hero-arrow-right-circle"
              class="w-6 h-6 text-emerald-500 shrink-0"
            />
            <div>
              <p class="text-emerald-700 text-[10px] type-eyebrow">
                Checking in
              </p>
              <p class="font-bold font-mono text-emerald-800 text-lg leading-tight">
                {@stats.checkins_today}
              </p>
            </div>
          </div>
          <div class="rounded-lg bg-amber-50 p-2 flex items-center gap-2">
            <.icon
              name="hero-arrow-left-circle"
              class="w-6 h-6 text-amber-500 shrink-0"
            />
            <div>
              <p class="text-amber-700 text-[10px] type-eyebrow">
                Checking out
              </p>
              <p class="font-bold font-mono text-amber-800 text-lg leading-tight">
                {@stats.checkouts_today}
              </p>
            </div>
          </div>
        </div>
      </div>
      <div class="mt-3 rounded-lg bg-zinc-50 p-3 grid grid-cols-2 gap-3 text-xs">
        <div>
          <p class="text-zinc-400 text-[10px] type-eyebrow">
            Next 14 days
          </p>
          <p class="font-bold font-mono text-zinc-800 mt-0.5">
            {upcoming_bookings_label(@stats.upcoming_bookings)}
          </p>
        </div>
        <div>
          <p class="text-zinc-400 text-[10px] type-eyebrow">
            Expected guests
          </p>
          <p class="font-bold font-mono text-zinc-800 mt-0.5">
            {@stats.upcoming_guests}
          </p>
        </div>
      </div>
    </.admin_dashboard_link_card>
    """
  end

  defp occupancy_accent_classes(:sky),
    do: {"text-sky-600", "group-hover:text-sky-600"}

  defp occupancy_accent_classes(:teal),
    do: {"text-teal-600", "group-hover:text-teal-600"}

  defp upcoming_bookings_label(1), do: "1 booking"
  defp upcoming_bookings_label(count), do: "#{count} bookings"

  # ---------------------------------------------------------------------------
  # admin_toggle_pill
  # ---------------------------------------------------------------------------

  @doc """
  Segmented filter control (e.g. subscriber status All / Active / Inactive).

  - `variant={:muted}` — zinc active state (default; newsletter subscriber filters).
  - `variant={:primary}` — blue active state (URL patch filters such as membership type).
  - `variant={:dark}` — dark active state (compact media-library year filters).
  - `size={:compact}` — smaller text and padding (media-library year pills).
  - `shape={:pill}` — fully rounded pill shape.

  Use `patch` or `navigate` for LiveView URL-driven filters; pass `phx-click` and
  `phx-value-*` via `rest` for event-driven filters.
  """
  attr :id, :string, default: nil
  attr :active, :boolean, default: false

  attr :variant, :atom,
    default: :muted,
    values: [:muted, :primary, :dark],
    doc: ":primary uses blue background when active (patch-based list filters)"

  attr :size, :atom,
    default: :default,
    values: [:default, :compact],
    doc: ":compact for smaller media-library year pills"

  attr :shape, :atom,
    default: :rounded,
    values: [:rounded, :pill],
    doc: ":pill for fully rounded filter pills"

  attr :patch, :any, default: nil
  attr :navigate, :any, default: nil

  attr :class, :any,
    default: nil,
    doc: "Additional classes merged onto the pill control"

  attr :rest, :global,
    include:
      ~w(phx-click phx-target phx-value-filter phx-value-section phx-value-year id disabled aria-label)

  slot :inner_block, required: true

  def admin_toggle_pill(assigns) do
    ~H"""
    <%= if @patch || @navigate do %>
      <.link
        id={@id}
        patch={@patch}
        navigate={@navigate}
        class={admin_toggle_pill_class(@active, @variant, @size, @shape, @class)}
      >
        {render_slot(@inner_block)}
      </.link>
    <% else %>
      <button
        id={@id}
        type="button"
        class={admin_toggle_pill_class(@active, @variant, @size, @shape, @class)}
        {@rest}
      >
        {render_slot(@inner_block)}
      </button>
    <% end %>
    """
  end

  defp admin_toggle_pill_class(active, variant, size, shape, extra) do
    [
      admin_toggle_pill_shape(shape),
      admin_toggle_pill_size(size),
      "font-medium transition-colors",
      admin_toggle_pill_state(active, variant),
      extra
    ]
  end

  defp admin_toggle_pill_shape(:rounded), do: "rounded-sm"
  defp admin_toggle_pill_shape(:pill), do: "rounded-full"

  defp admin_toggle_pill_size(:default), do: "px-3 py-1.5 text-sm"
  defp admin_toggle_pill_size(:compact), do: "px-2.5 py-1 text-xs"

  defp admin_toggle_pill_state(true, :muted), do: "bg-zinc-200 text-zinc-800"

  defp admin_toggle_pill_state(false, :muted),
    do: "bg-zinc-100 text-zinc-600 hover:bg-zinc-200"

  defp admin_toggle_pill_state(true, :primary), do: "bg-blue-600 text-white"

  defp admin_toggle_pill_state(false, :primary),
    do: "bg-zinc-100 text-zinc-600 hover:bg-zinc-200"

  defp admin_toggle_pill_state(true, :dark), do: "bg-zinc-800 text-white"

  defp admin_toggle_pill_state(false, :dark),
    do: "bg-zinc-100 text-zinc-600 hover:bg-zinc-200"

  # ---------------------------------------------------------------------------
  # admin_media_library_browser
  # ---------------------------------------------------------------------------

  @doc """
  Searchable, year-filtered media library grid for admin image pickers.

  Used by `YscWeb.MediaPickerComponent` and `YscWeb.TrixImagePickerComponent`.
  Parent LiveComponents must handle `search-media`, `filter-year`, `load-more-media`,
  and `select-image` events. Infinite scroll uses the
  `MediaLibraryBrowserInfiniteScroll` hook on the scroll container.

  ## Examples

      <.admin_media_library_browser
        id={@id}
        target={@myself}
        search={@search}
        selected_year={@selected_year}
        available_years={@available_years}
        picker_images={@streams.picker_images}
        end_of_timeline?={@end_of_timeline?}
      />
  """
  attr :id, :string, required: true

  attr :grid_id, :string,
    required: true,
    doc: "DOM id for the stream grid container"

  attr :target, :any, required: true, doc: "phx-target (typically @myself)"
  attr :search, :string, required: true
  attr :selected_year, :any, default: nil
  attr :available_years, :list, required: true
  attr :picker_images, :any, required: true, doc: "LiveView stream of images"
  attr :end_of_timeline?, :boolean, default: false

  def admin_media_library_browser(assigns) do
    ~H"""
    <div class="space-y-3">
      <form
        id={"#{@id}-search-form"}
        phx-change="search-media"
        phx-target={@target}
        class="w-full min-w-0"
      >
        <.input
          type="text"
          name="search"
          value={@search}
          placeholder="Search by title or alt text..."
          phx-debounce="300"
        />
      </form>

      <.admin_year_filter_pills
        target={@target}
        selected_year={@selected_year}
        available_years={@available_years}
      />

      <div
        id={"#{@id}-scroll"}
        phx-hook="MediaLibraryBrowserInfiniteScroll"
        phx-target={@target}
        data-load-more-enabled={to_string(!@end_of_timeline?)}
        data-load-more-footer-id={"#{@id}-load-more-footer"}
        class="max-h-[60vh] overflow-y-auto pr-1"
      >
        <div
          id={@grid_id}
          phx-update="stream"
          class="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 gap-2"
        >
          <button
            :for={{dom_id, image} <- @picker_images}
            type="button"
            id={dom_id}
            phx-click="select-image"
            phx-target={@target}
            phx-value-image-id={image.id}
            class="group relative aspect-square rounded-lg overflow-hidden border-2 border-transparent hover:border-blue-500 focus:border-blue-500 focus:outline-hidden transition p-0"
          >
            <img
              src={media_library_thumbnail_url(image)}
              alt={image.alt_text || image.title || "Image"}
              loading="lazy"
              class="absolute inset-0 w-full h-full object-cover"
            />
            <div
              :if={image.title}
              class="absolute inset-x-0 bottom-0 bg-linear-to-t from-black/60 to-transparent p-1.5 opacity-0 group-hover:opacity-100 transition"
            >
              <p class="text-xs text-white truncate">{image.title}</p>
            </div>
          </button>
        </div>
        <div
          :if={!@end_of_timeline?}
          id={"#{@id}-load-more-footer"}
          class="flex flex-col items-center justify-center gap-1 py-4 text-zinc-500"
          aria-live="polite"
        >
          <.icon name="hero-chevron-down" class="h-5 w-5 animate-bounce" />
          <p class="text-sm font-medium">Scroll down for more images</p>
        </div>
      </div>
    </div>
    """
  end

  attr :target, :any, required: true
  attr :selected_year, :any, default: nil
  attr :available_years, :list, required: true

  defp admin_year_filter_pills(assigns) do
    ~H"""
    <div class="-mx-1 px-1 overflow-x-auto">
      <div class="flex w-max min-w-full flex-nowrap gap-1.5 items-center pb-0.5">
        <.admin_toggle_pill
          active={@selected_year == nil}
          variant={:dark}
          size={:compact}
          shape={:pill}
          phx-click="filter-year"
          phx-target={@target}
          phx-value-year=""
        >
          All
        </.admin_toggle_pill>
        <.admin_toggle_pill
          :for={year <- @available_years}
          active={@selected_year == year}
          variant={:dark}
          size={:compact}
          shape={:pill}
          phx-click="filter-year"
          phx-target={@target}
          phx-value-year={year}
        >
          {year}
        </.admin_toggle_pill>
      </div>
    </div>
    """
  end

  @doc """
  Resolves the best available thumbnail URL for a media library image.
  """
  def media_library_thumbnail_url(%{thumbnail_path: path})
      when is_binary(path) and path != "",
      do: path

  def media_library_thumbnail_url(%{optimized_image_path: path})
      when is_binary(path) and path != "",
      do: path

  def media_library_thumbnail_url(%{raw_image_path: path})
      when is_binary(path) and path != "",
      do: path

  def media_library_thumbnail_url(_), do: "/images/ysc_logo.webp"

  # ---------------------------------------------------------------------------
  # side_menu
  # ---------------------------------------------------------------------------

  attr :active_page, :string

  attr :user, :any,
    default: nil,
    doc: "User struct; when provided, derives email/name/user_id/country/avatar"

  attr :email, :string, default: nil
  attr :first_name, :string, default: nil
  attr :last_name, :string, default: nil
  attr :user_id, :string, default: nil
  attr :most_connected_country, :string, default: nil
  attr :board_position, :any, default: nil
  attr :role, :atom, default: :admin
  slot :inner_block, required: true

  def side_menu(assigns) do
    assigns =
      assigns
      |> derive_side_menu_user()
      |> assign(:query_console_url, Ysc.QueryConsole.url())
      |> assign(:query_console_host, Ysc.QueryConsole.host())

    ~H"""
    <button
      class="inline-flex items-center mb-2 p-2 mt-2 ms-3 text-sm text-zinc-500 rounded-sm :hidden hover:bg-zinc-100 focus:outline-hidden focus:ring-2 focus:ring-zinc-200"
      aria-controls="sidebar navigation"
      type="button"
      phx-click={show_sidebar("#admin-navigation")}
    >
      <span class="sr-only">Open sidebar navigation</span>
      <.icon name="hero-bars-3" class="w-8 h-8" />
    </button>

    <aside
      id="admin-navigation"
      class="fixed top-0 left-0 z-40 w-72 h-screen overflow-hidden transition-transform -translate-x-full lg:translate-x-0"
      aria-label="Sidebar"
      phx-click-away={hide_sidebar("#admin-navigation")}
    >
      <div class="h-full flex flex-col bg-zinc-900">
        <%!-- Fixed top: logo always visible --%>
        <div id="admin-nav-header" class="shrink-0 px-5 pt-8 pb-4 relative">
          <%!-- Expanded logo --%>
          <div id="admin-nav-logo-expanded">
            <.link navigate="/" class="items-center group ps-2.5 inline-block">
              <div class="flex items-center gap-2">
                <.ysc_logo class="h-20 me-3" width={80} height={80} decorative />
                <span class="text-xs font-bold bg-blue-600 text-blue-50 px-2 py-0.5 rounded-sm">
                  ADMIN
                </span>
              </div>
              <span class="block group-hover:underline text-sm font-bold text-zinc-400 py-4">
                Go to site <.icon name="hero-arrow-right" class="h-4 w-4" />
              </span>
            </.link>
          </div>

          <%!-- Collapsed logo (hidden by default, shown via CSS when sidebar-collapsed) --%>
          <div
            id="admin-nav-logo-collapsed"
            class="hidden flex-col items-center justify-center pt-2 pb-1 gap-1"
          >
            <.link navigate="/" aria-label="Go to site">
              <.ysc_logo width={36} height={36} decorative />
            </.link>
          </div>

          <%!-- Collapse toggle button (desktop only) — placed after logos so it flows below in collapsed mode --%>
          <button
            type="button"
            class="hidden lg:flex absolute right-3 top-3 items-center justify-center w-7 h-7 text-zinc-500 hover:text-white hover:bg-zinc-700 rounded-sm transition-colors"
            phx-click={toggle_sidebar_collapse()}
            aria-label="Toggle sidebar width"
          >
            <.icon
              id="admin-collapse-chevron"
              name="hero-chevron-left"
              class="w-4 h-4"
            />
          </button>
        </div>

        <%!-- Scrollable: menu items only --%>
        <div class="flex-1 min-h-0 relative">
          <div
            id="admin-sidebar-menu-scroll"
            phx-hook="ScrollMoreIndicator"
            class="h-full overflow-y-auto px-5 pt-4 pb-4"
          >
            <div class="min-h-full flex flex-col">
              <ul class="space-y-2 leading-6 font-medium">
                <li>
                  <.link
                    navigate="/admin"
                    title="Overview"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :dashboard,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :dashboard}
                  >
                    <.icon
                      :if={@active_page == :dashboard}
                      name="hero-chart-pie"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :dashboard}
                      name="hero-chart-pie"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :dashboard && "font-semibold"
                    ]}>
                      Overview
                    </span>
                  </.link>
                </li>

                <li>
                  <.link
                    navigate="/admin/posts"
                    title="Posts"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :news,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :news}
                  >
                    <.icon
                      :if={@active_page == :news}
                      name="hero-document-text"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :news}
                      name="hero-document-text"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :news && "font-semibold"
                    ]}>
                      Posts
                    </span>
                  </.link>
                </li>

                <li>
                  <.link
                    navigate="/admin/events"
                    title="Events"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :events,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :events}
                  >
                    <.icon
                      :if={@active_page == :events}
                      name="hero-calendar"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :events}
                      name="hero-calendar"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :events && "font-semibold"
                    ]}>
                      Events
                    </span>
                  </.link>
                </li>

                <li>
                  <.link
                    navigate="/admin/newsletters"
                    title="Newsletters"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :newsletters,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :newsletters}
                  >
                    <.icon
                      :if={@active_page == :newsletters}
                      name="hero-envelope"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :newsletters}
                      name="hero-envelope"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :newsletters && "font-semibold"
                    ]}>
                      Newsletters
                    </span>
                  </.link>
                </li>

                <li :if={can?(@role, :admin_panel_manage)}>
                  <.link
                    navigate="/admin/bookings"
                    title="Bookings"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :bookings,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :bookings}
                  >
                    <.icon
                      :if={@active_page == :bookings}
                      name="hero-home"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :bookings}
                      name="hero-home"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :bookings && "font-semibold"
                    ]}>
                      Bookings
                    </span>
                  </.link>
                </li>

                <li :if={can?(@role, :admin_panel_manage)}>
                  <.link
                    navigate="/admin/merch"
                    title="Merch"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :merch,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :merch}
                  >
                    <.icon
                      :if={@active_page == :merch}
                      name="hero-shopping-bag"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :merch}
                      name="hero-shopping-bag"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :merch && "font-semibold"
                    ]}>
                      Merch
                    </span>
                  </.link>
                </li>

                <li :if={can?(@role, :admin_panel_manage)}>
                  <.link
                    navigate="/admin/users"
                    title="Users"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :members,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :members}
                  >
                    <.icon
                      :if={@active_page == :members}
                      name="hero-users"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :members}
                      name="hero-users"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :members && "font-semibold"
                    ]}>
                      Users
                    </span>
                  </.link>
                </li>

                <li :if={
                  can?(@role, :admin_panel_manage) &&
                    @board_position == :membership_director
                }>
                  <.link
                    navigate="/admin/memberships"
                    title="Memberships"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :memberships,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :memberships}
                  >
                    <.icon
                      :if={@active_page == :memberships}
                      name="hero-identification"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :memberships}
                      name="hero-identification"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :memberships && "font-semibold"
                    ]}>
                      Memberships
                    </span>
                  </.link>
                </li>

                <li :if={
                  can?(@role, :admin_panel_manage) && @board_position == :treasurer
                }>
                  <.link
                    navigate="/admin/money"
                    title="Money"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :money,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :money}
                  >
                    <.icon
                      :if={@active_page == :money}
                      name="hero-wallet"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :money}
                      name="hero-wallet"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :money && "font-semibold"
                    ]}>
                      Money
                    </span>
                  </.link>
                </li>

                <li>
                  <.link
                    navigate="/admin/media"
                    title="Media"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :media,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :media}
                  >
                    <.icon
                      :if={@active_page == :media}
                      name="hero-photo"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :media}
                      name="hero-photo"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :media && "font-semibold"
                    ]}>
                      Media
                    </span>
                  </.link>
                </li>

                <li>
                  <.link
                    navigate="/admin/help"
                    title="Help"
                    class={[
                      "admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors",
                      if(@active_page == :help,
                        do:
                          "bg-linear-to-r from-blue-600/20 to-transparent border-l-4 border-blue-500 text-white",
                        else: "text-zinc-300 hover:bg-zinc-800 hover:text-white"
                      )
                    ]}
                    aria-current={@active_page == :help}
                  >
                    <.icon
                      :if={@active_page == :help}
                      name="hero-question-mark-circle"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-400"
                    />
                    <.icon
                      :if={@active_page != :help}
                      name="hero-question-mark-circle"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class={[
                      "admin-nav-label ms-3",
                      @active_page == :help && "font-semibold"
                    ]}>
                      Help
                    </span>
                  </.link>
                </li>
              </ul>

              <ul
                :if={can?(@role, :admin_panel_manage) && @query_console_url}
                id="admin-nav-query-console-list"
                class="mt-auto pt-4 space-y-2 leading-6 font-medium"
              >
                <li>
                  <.link
                    id="admin-nav-query-console"
                    href={@query_console_url}
                    target="_blank"
                    rel="noopener noreferrer"
                    title={"Opens #{@query_console_host} in a new tab"}
                    class="admin-nav-link flex items-center px-3 py-4 rounded-sm group transition-colors text-zinc-300 hover:bg-zinc-800 hover:text-white"
                  >
                    <.icon
                      name="hero-circle-stack"
                      class="w-5 h-5 shrink-0 transition duration-75 text-blue-500"
                    />
                    <span class="admin-nav-label ms-3">
                      Query Console
                    </span>
                    <.icon
                      name="hero-arrow-top-right-on-square"
                      class="admin-nav-label w-3.5 h-3.5 shrink-0 ms-1.5 opacity-70"
                    />
                  </.link>
                </li>
              </ul>
            </div>
          </div>
          <div
            data-scroll-indicator
            class="pointer-events-none absolute bottom-0 left-0 right-0 h-12 bg-linear-to-t from-zinc-900 to-transparent opacity-0 transition-opacity duration-200"
            aria-hidden="true"
          >
          </div>
        </div>

        <%!-- Fixed bottom user card (expanded) --%>
        <div
          id="admin-nav-user-full"
          class="shrink-0 px-5 py-4 border-t border-zinc-800 bg-zinc-900"
        >
          <.user_card
            user={@user}
            email={@email}
            user_id={@user_id}
            most_connected_country={@most_connected_country}
            first_name={@first_name}
            last_name={@last_name}
            class="[&_.text-zinc-800]:text-zinc-300 [&_.text-zinc-500]:text-zinc-400"
          />
        </div>

        <%!-- Fixed bottom user avatar (collapsed, hidden by default) --%>
        <div
          id="admin-nav-user-collapsed"
          class="hidden shrink-0 py-4 border-t border-zinc-700 bg-zinc-900 items-center justify-center"
        >
          <.user_avatar_image
            user={@user}
            email={@email}
            user_id={@user_id}
            country={@most_connected_country}
            class="w-8 h-8 rounded-full ring-2 ring-zinc-600"
          />
        </div>
      </div>
    </aside>

    <main
      id="admin-main"
      class="px-4 lg:px-10 lg:ml-72 mt-0 lg:-mt-14 min-h-screen min-w-0 overflow-x-clip"
    >
      {render_slot(@inner_block)}
    </main>

    <div
      id="drawer-backdrop"
      class="hidden bg-zinc-900/50 fixed inset-0 z-30"
      drawer-backdrop=""
    >
    </div>
    """
  end

  defp toggle_sidebar_collapse(js \\ %JS{}) do
    js
    |> JS.dispatch("admin:toggle-sidebar")
  end

  # ---------------------------------------------------------------------------
  # notification_badge
  # ---------------------------------------------------------------------------

  @doc """
  Renders a notification badge component that wraps content with a badge overlay.

  The badge appears in the top-right corner of the wrapped content.
  Only displays if count is provided and greater than 0.

  ## Examples

      <.notification_badge count={5}>
        <button>Notifications</button>
      </.notification_badge>

      <.notification_badge count={@pending_count} badge_color="red">
        <.button>Pending Items</.button>
      </.notification_badge>
  """
  attr :count, :integer, default: 0, doc: "The count to display in the badge"

  attr :badge_color, :string,
    default: "red",
    doc: "Color scheme for the badge (red, blue, green, yellow)"

  attr :class, :string,
    default: nil,
    doc: "Additional CSS classes for the wrapper"

  slot :inner_block,
    required: true,
    doc: "The content to wrap with the notification badge"

  def notification_badge(assigns) do
    badge_classes = %{
      "red" => "bg-red-500 text-white border-red-600",
      "blue" => "bg-blue-500 text-white border-blue-600",
      "green" => "bg-green-500 text-white border-green-600",
      "yellow" => "bg-yellow-500 text-white border-yellow-600"
    }

    badge_class = badge_classes[assigns.badge_color] || badge_classes["red"]

    assigns =
      assigns
      |> assign(:badge_class, badge_class)
      |> assign(:show_badge, assigns.count && assigns.count > 0)

    ~H"""
    <div class={["relative inline-flex shrink-0", @class]}>
      {render_slot(@inner_block)}
      <div
        :if={@show_badge}
        class={[
          "absolute z-10 inline-flex items-center justify-center w-6 h-6 text-xs font-bold",
          "border-2 rounded-full -top-2 -inset-e-2",
          @badge_class
        ]}
      >
        {if @count > 99, do: "99+", else: @count}
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # spinner
  # ---------------------------------------------------------------------------

  attr :class, :string, default: nil

  def spinner(assigns) do
    ~H"""
    <div role="status">
      <svg
        aria-hidden="true"
        class={"text-zinc-200 animate-spin fill-blue-600 #{@class}"}
        viewBox="0 0 100 101"
        fill="none"
        xmlns="http://www.w3.org/2000/svg"
      >
        <path
          d="M100 50.5908C100 78.2051 77.6142 100.591 50 100.591C22.3858 100.591 0 78.2051 0 50.5908C0 22.9766 22.3858 0.59082 50 0.59082C77.6142 0.59082 100 22.9766 100 50.5908ZM9.08144 50.5908C9.08144 73.1895 27.4013 91.5094 50 91.5094C72.5987 91.5094 90.9186 73.1895 90.9186 50.5908C90.9186 27.9921 72.5987 9.67226 50 9.67226C27.4013 9.67226 9.08144 27.9921 9.08144 50.5908Z"
          fill="currentColor"
        />
        <path
          d="M93.9676 39.0409C96.393 38.4038 97.8624 35.9116 97.0079 33.5539C95.2932 28.8227 92.871 24.3692 89.8167 20.348C85.8452 15.1192 80.8826 10.7238 75.2124 7.41289C69.5422 4.10194 63.2754 1.94025 56.7698 1.05124C51.7666 0.367541 46.6976 0.446843 41.7345 1.27873C39.2613 1.69328 37.813 4.19778 38.4501 6.62326C39.0873 9.04874 41.5694 10.4717 44.0505 10.1071C47.8511 9.54855 51.7191 9.52689 55.5402 10.0491C60.8642 10.7766 65.9928 12.5457 70.6331 15.2552C75.2735 17.9648 79.3347 21.5619 82.5849 25.841C84.9175 28.9121 86.7997 32.2913 88.1811 35.8758C89.083 38.2158 91.5421 39.6781 93.9676 39.0409Z"
          fill="currentFill"
        />
      </svg>
      <span class="sr-only">Loading...</span>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # progress_bar
  # ---------------------------------------------------------------------------

  attr :progress, :integer, required: true

  @spec progress_bar(map()) :: Phoenix.LiveView.Rendered.t()
  def progress_bar(assigns) do
    ~H"""
    <div class="w-full bg-zinc-200 rounded-sm h-2">
      <div
        class="transition duration-100 ease-in-out bg-blue-600 h-2 rounded-sm"
        style={"width: #{@progress}%"}
      >
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_filter_dropdown
  # ---------------------------------------------------------------------------

  @doc """
  Renders the standard admin Flop filter dropdown: funnel trigger, filter form slot,
  and a full-width "Clear filters" footer button.

  Put a `<.filter_form>` (and optional extra fields) in the default slot.

  ## Examples

      <.admin_filter_dropdown
        id="filter-events-dropdown"
        clear_patch={~p"/admin/events"}
        clear_id="admin-events-clear-filters"
      >
        <.filter_form fields={[...]} meta={@meta} id="events-filter-form">
          ...
        </.filter_form>
      </.admin_filter_dropdown>
  """
  attr :id, :string, required: true

  attr :clear_patch, :any,
    required: true,
    doc: "Verified route to reset filters"

  attr :clear_id, :string,
    default: nil,
    doc: "DOM id for the clear-filters button"

  attr :wide, :boolean, default: false, doc: "Passed through to `<.dropdown>`"

  slot :inner_block, required: true

  def admin_filter_dropdown(assigns) do
    ~H"""
    <.dropdown id={@id} class="group hover:bg-zinc-100" wide={@wide}>
      <:button_block>
        <.icon
          name="hero-funnel"
          class="mr-1 text-zinc-600 w-5 h-5 group-hover:text-zinc-800 -mt-0.5"
        /> Filters
      </:button_block>

      <div class="w-full px-4 py-3">
        {render_slot(@inner_block)}
      </div>

      <div class="px-4 py-4">
        <.button
          id={@clear_id}
          patch={@clear_patch}
          variant="outline"
          color="zinc"
          class="w-full justify-center gap-2 py-2 px-3 text-sm font-semibold"
        >
          <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" /> Clear filters
        </.button>
      </div>
    </.dropdown>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_list_summary
  # ---------------------------------------------------------------------------

  @doc """
  Result count plus removable chips for every active list filter.

  Sits beside the filter dropdown so admins can see what is narrowing a list
  and drop one filter with a click. `fields` is the same keyword list handed to
  `<.filter_form>`; chip labels come from it. Without `fields` (and no date
  range) only the count is shown, which suits lists that have their own
  filtering UI.

  ## Examples

      <.admin_list_summary
        id="admin-events-summary"
        meta={@meta}
        params={@params}
        path={~p"/admin/events"}
        fields={event_filter_fields(assigns)}
        noun="event"
        date_label="Event date"
        date_from={@date_from}
        date_to={@date_to}
      />
  """
  attr :id, :string, required: true
  attr :meta, :any, required: true, doc: "Flop.Meta; nothing renders when nil"
  attr :params, :map, default: %{}, doc: "Current route params"
  attr :path, :string, required: true, doc: "Route the chip links patch to"
  attr :fields, :list, default: []
  attr :noun, :string, default: "result"
  attr :noun_plural, :string, default: nil

  attr :date_label, :string,
    default: nil,
    doc: "Chip label for the date range; omit when the list has none"

  attr :date_from, :any, default: ""
  attr :date_to, :any, default: ""

  def admin_list_summary(assigns) do
    meta = assigns.meta

    chips =
      AdminFlopHelpers.active_filter_chips(meta, assigns.fields)
      |> Enum.map(fn chip ->
        Map.put(
          chip,
          :patch,
          AdminFlopHelpers.path_with_params(
            assigns.path,
            AdminFlopHelpers.params_without_filter_value(
              assigns.params,
              meta,
              chip.field,
              chip.value
            )
          )
        )
      end)

    date_chips =
      if assigns.date_label do
        for {key, prefix, value} <- [
              {"date_from", "From", assigns.date_from},
              {"date_to", "To", assigns.date_to}
            ],
            value not in ["", nil] do
          %{
            key: key,
            label: assigns.date_label,
            value_label: "#{prefix} #{format_chip_date(value)}",
            patch:
              AdminFlopHelpers.path_with_params(
                assigns.path,
                AdminFlopHelpers.params_without_date(assigns.params, key)
              )
          }
        end
      else
        []
      end

    clear_patch =
      AdminFlopHelpers.path_with_params(
        assigns.path,
        AdminFlopHelpers.params_without_filters(
          assigns.params,
          meta,
          assigns.fields
        )
      )

    assigns =
      assigns
      |> assign(:chips, chips)
      |> assign(:date_chips, date_chips)
      |> assign(:clear_patch, clear_patch)
      |> assign(:count_label, list_count_label(meta, assigns))

    ~H"""
    <div
      :if={@meta}
      id={@id}
      class="flex min-w-0 flex-wrap items-center gap-2 text-sm text-zinc-600"
    >
      <span :if={@count_label} id={"#{@id}-count"} class="font-medium text-zinc-700">
        {@count_label}
      </span>
      <.link
        :for={chip <- @chips}
        id={"#{@id}-chip-#{chip.field}-#{chip.value}"}
        patch={chip.patch}
        aria-label={"Remove filter #{chip.label}: #{chip.value_label}"}
        class="inline-flex items-center gap-1 rounded-full bg-zinc-100 px-2.5 py-0.5 text-xs text-zinc-700 transition-colors hover:bg-zinc-200"
      >
        <span class="text-zinc-500">{chip.label}:</span>
        {chip.value_label}
        <.icon name="hero-x-mark" class="h-3 w-3 text-zinc-500" />
      </.link>
      <.link
        :for={chip <- @date_chips}
        id={"#{@id}-chip-#{chip.key}"}
        patch={chip.patch}
        aria-label={"Remove filter #{chip.label}: #{chip.value_label}"}
        class="inline-flex items-center gap-1 rounded-full bg-zinc-100 px-2.5 py-0.5 text-xs text-zinc-700 transition-colors hover:bg-zinc-200"
      >
        <span class="text-zinc-500">{chip.label}:</span>
        {chip.value_label}
        <.icon name="hero-x-mark" class="h-3 w-3 text-zinc-500" />
      </.link>
      <.link
        :if={@chips != [] or @date_chips != []}
        id={"#{@id}-clear"}
        patch={@clear_patch}
        class="text-xs font-medium text-blue-600 hover:underline"
      >
        Clear all
      </.link>
    </div>
    """
  end

  defp list_count_label(%{total_count: count}, assigns)
       when is_integer(count) do
    singular = assigns.noun
    plural = assigns.noun_plural || singular <> "s"

    delimited =
      count
      |> Integer.to_string()
      |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, ",")

    "#{delimited} #{if count == 1, do: singular, else: plural}"
  end

  defp list_count_label(_meta, _assigns), do: nil

  defp format_chip_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Calendar.strftime(date, "%b %-d, %Y")
      _ -> value
    end
  end

  defp format_chip_date(value), do: to_string(value)

  # ---------------------------------------------------------------------------
  # filter_form
  # ---------------------------------------------------------------------------

  attr :fields, :list, required: true
  attr :meta, Flop.Meta, required: true
  attr :id, :string, default: nil
  attr :on_change, :string, default: "update-filter"
  attr :target, :string, default: nil

  slot :inner_block

  @spec filter_form(map()) :: Phoenix.LiveView.Rendered.t()
  def filter_form(%{meta: meta} = assigns) do
    assigns =
      assigns
      |> assign(:form, Phoenix.Component.to_form(meta))
      |> assign(:meta, nil)
      |> then(fn assigns ->
        if is_nil(assigns.id),
          do: assign(assigns, :id, filter_form_id(assigns)),
          else: assigns
      end)

    ~H"""
    <.form
      for={@form}
      id={@id}
      phx-target={@target}
      phx-change={@on_change}
      phx-submit={@on_change}
    >
      <.filter_fields :let={i} form={@form} fields={@fields}>
        <.input
          field={i.field}
          label={i.label}
          type={i.type}
          phx-debounce={120}
          {i.rest}
        />
      </.filter_fields>
      {render_slot(@inner_block)}
    </.form>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_filter_date_range
  # ---------------------------------------------------------------------------

  @doc """
  Renders From/To date inputs for admin Flop list filter dropdowns.

  Place inside `<.filter_form>` after the Flop fields. Submitted as `date_from`
  / `date_to` query params (not Flop filters) and merged into the URL by
  `YscWeb.AdminFlopHelpers.list_filter_params/3`.

  Input ids are `{id}-date-from` and `{id}-date-to`.

  ## Examples

      <.admin_filter_date_range
        id="filter-newsletters"
        label="Date Created"
        date_from={@date_from}
        date_to={@date_to}
      />
  """
  attr :id, :string,
    required: true,
    doc: "Prefix for From/To input ids (`{id}-date-from`, `{id}-date-to`)"

  attr :label, :string,
    required: true,
    doc: "Section heading above the date inputs (e.g. \"Date Created\")"

  attr :date_from, :any, default: "", doc: "ISO date string for the From input"
  attr :date_to, :any, default: "", doc: "ISO date string for the To input"

  attr :from_name, :string, default: "date_from"
  attr :to_name, :string, default: "date_to"

  def admin_filter_date_range(assigns) do
    ~H"""
    <div class="mt-4">
      <p class="block text-sm font-semibold leading-6 text-zinc-800 mb-1">
        {@label}
      </p>
      <div class="space-y-2">
        <.input
          type="date"
          name={@from_name}
          value={@date_from}
          label="From"
          id={"#{@id}-date-from"}
          phx-debounce="300"
        />
        <.input
          type="date"
          name={@to_name}
          value={@date_to}
          label="To"
          id={"#{@id}-date-to"}
          phx-debounce="300"
        />
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_flop_pagination
  # ---------------------------------------------------------------------------

  attr :meta, :any,
    required: true,
    doc: "Flop.Meta from the query; when nil, nothing is rendered"

  attr :path, :any,
    required: true,
    doc: "Path or verified route passed to Flop.Phoenix"

  attr :density, :atom,
    values: [:compact, :comfortable],
    default: :comfortable,
    doc:
      ":compact is for mobile toolbars (py-4, fewer page links); :comfortable matches desktop tables"

  defp filter_form_id(%{fields: fields}) when is_list(fields) do
    fields
    |> Enum.map_join("-", fn
      {key, _} when is_atom(key) -> Atom.to_string(key)
      {key, _} when is_binary(key) -> key
      key when is_atom(key) -> Atom.to_string(key)
      key when is_binary(key) -> key
    end)
    |> then(&"filter-form-#{&1}")
  end

  def admin_flop_pagination(assigns) do
    assigns =
      case assigns.density do
        :compact ->
          assign(assigns,
            pagination_class: "flex items-center justify-center py-4 text-base",
            page_links_count: 3
          )

        :comfortable ->
          assign(assigns,
            pagination_class:
              "flex items-center justify-center py-10 text-base",
            page_links_count: 5
          )
      end

    ~H"""
    <Flop.Phoenix.pagination
      :if={@meta}
      meta={@meta}
      path={@path}
      class={@pagination_class}
      page_list_attrs={[class: "flex gap-1 order-2 justify-center items-center"]}
      page_list_item_attrs={[class: "list-none"]}
      page_link_attrs={[
        class:
          "flex items-center justify-center w-9 h-9 text-sm font-medium text-zinc-600 rounded-sm hover:bg-zinc-100 hover:text-zinc-900 transition-colors"
      ]}
      current_page_link_attrs={[
        class:
          "flex items-center justify-center w-9 h-9 text-sm font-semibold text-white bg-zinc-800 rounded-sm pointer-events-none"
      ]}
      page_links={@page_links_count}
    >
      <:previous attrs={[
        class:
          "order-1 flex justify-center items-center w-9 h-9 text-sm font-semibold text-zinc-500 hover:text-zinc-800 rounded-sm hover:bg-zinc-100 transition-colors"
      ]}>
        <.icon name="hero-chevron-left" class="w-4 h-4" />
      </:previous>
      <:next attrs={[
        class:
          "order-3 flex justify-center items-center w-9 h-9 text-sm font-semibold text-zinc-500 hover:text-zinc-800 rounded-sm hover:bg-zinc-100 transition-colors"
      ]}>
        <.icon name="hero-chevron-right" class="w-4 h-4" />
      </:next>
    </Flop.Phoenix.pagination>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_prev_next_pagination
  # ---------------------------------------------------------------------------

  @doc """
  Previous/Next footer for offset-paginated admin tables (e.g. Money Management).

  Fires `phx-click` on the parent LiveView with `prev_event` / `next_event`.
  """
  attr :page, :integer, required: true
  attr :entry_count, :integer, required: true
  attr :prev_event, :string, required: true
  attr :next_event, :string, required: true
  attr :prev_disabled?, :boolean, required: true
  attr :next_disabled?, :boolean, required: true

  def admin_prev_next_pagination(assigns) do
    ~H"""
    <div class="flex items-center justify-between px-6 py-4 border-t border-zinc-200">
      <div class="text-sm text-zinc-600">
        Page {@page} • Showing {@entry_count} entries
      </div>
      <div class="flex gap-2">
        <.button
          phx-click={@prev_event}
          disabled={@prev_disabled?}
          class={prev_next_button_class(@prev_disabled?)}
        >
          Previous
        </.button>
        <.button
          phx-click={@next_event}
          disabled={@next_disabled?}
          class={prev_next_button_class(@next_disabled?)}
        >
          Next
        </.button>
      </div>
    </div>
    """
  end

  defp prev_next_button_class(true),
    do: "bg-zinc-300 text-zinc-500 cursor-not-allowed opacity-50"

  defp prev_next_button_class(false), do: "bg-blue-600 hover:bg-blue-700"

  # ---------------------------------------------------------------------------
  # admin_magic_search_section / admin_magic_search_link
  # ---------------------------------------------------------------------------

  @doc """
  A labeled group of results in the admin header magic search dropdown.

  Renders nothing when `show?` is false (e.g. when the result list is empty).
  """
  attr :id, :string, default: nil
  attr :title, :string, required: true
  attr :show?, :boolean, default: true

  slot :inner_block, required: true

  def admin_magic_search_section(assigns) do
    ~H"""
    <div :if={@show?} id={@id} class="p-2">
      <div class="px-3 py-2 text-xs text-zinc-500 type-eyebrow">
        {@title}
      </div>
      <div class="space-y-1">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  A single navigable row in the admin header magic search dropdown.
  """
  attr :navigate, :string, required: true
  slot :inner_block, required: true

  def admin_magic_search_link(assigns) do
    ~H"""
    <.link
      data-result-item
      navigate={@navigate}
      class="block px-3 py-2 text-sm text-zinc-800 hover:bg-zinc-50 rounded-sm"
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_search_bar
  # ---------------------------------------------------------------------------

  attr :id, :string, default: nil
  attr :input_id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, default: ""
  attr :placeholder, :string, default: "Search..."
  attr :on_change, :string, default: "change"
  attr :debounce, :string, default: "200"
  attr :clear_event, :string, default: nil
  attr :rest, :global, include: ~w(phx-submit phx-submit-disable phx-hook)

  def admin_search_bar(assigns) do
    assigns =
      if is_nil(assigns.id) do
        assign(assigns, :id, "#{assigns.input_id}-form")
      else
        assigns
      end

    ~H"""
    <form
      id={@id}
      action=""
      novalidate=""
      role="search"
      phx-change={@on_change}
      class="relative"
      {@rest}
    >
      <div class="absolute inset-y-0 rtl:inset-r-0 inset-s-0 flex items-center ps-3 pointer-events-none">
        <.icon name="hero-magnifying-glass" class="w-5 h-5 text-zinc-500" />
      </div>
      <input
        id={@input_id}
        type="search"
        name={@name}
        autocomplete="off"
        autocorrect="off"
        autocapitalize="off"
        enterkeyhint="search"
        spellcheck="false"
        placeholder={@placeholder}
        value={@value}
        tabindex="0"
        phx-debounce={@debounce}
        class="block pt-3 pb-3 ps-10 text-sm text-zinc-800 border border-zinc-200 rounded-sm w-full bg-zinc-50 focus:ring-blue-500 focus:border-blue-500"
      />
      <button
        :if={@clear_event && @value != ""}
        type="button"
        phx-click={@clear_event}
        phx-value-input-id={@input_id}
        class="absolute inset-y-0 inset-e-0 flex items-center pe-3 text-zinc-400 hover:text-zinc-600"
        aria-label="Clear search"
      >
        <.icon name="hero-x-mark" class="w-4 h-4" />
      </button>
    </form>
    """
  end

  # ---------------------------------------------------------------------------
  # trix_editor
  # ---------------------------------------------------------------------------

  @default_trix_prose_class "prose prose-zinc prose-base prose-a:text-blue-600 max-w-none"

  @doc """
  Trix rich-text editor chrome shared by admin post, event, and newsletter editors.

  Renders the hidden LiveView input (with `TrixHook`), optional image-library
  picker, and a `phx-update="ignore"` wrapper around `<trix-editor>`. Pass
  `phx-debounce` and `data-*` attributes through to the hidden input.

  ## Examples

      <.trix_editor
        id="post[raw_body]"
        field={@form[:raw_body]}
        wrapper_id="richtext"
        image_picker_id={:post_body_image_picker}
        editor_class="trix-content block px-4 py-2 bg-white border-zinc-200 text-wrap"
      />

      <.trix_editor
        id="edition_intro_text"
        field={@form[:intro_text]}
        wrapper_id="newsletter-intro-richtext"
        wrapper_class="relative"
        image_picker_id={:newsletter_intro_image_picker}
        readonly?={@readonly?}
        editor_class="trix-content block px-4 py-2 min-h-[200px]"
      >
        <button type="button" phx-click="open-notice-picker">Insert saved notice</button>
      </.trix_editor>
  """
  attr :id, :string,
    required: true,
    doc: "DOM id of the hidden input; also the `<trix-editor input>` value"

  attr :field, :any,
    required: true,
    doc:
      "a %Phoenix.HTML.Form{}/field name tuple, for example: @form[:raw_body]"

  attr :wrapper_id, :string,
    required: true,
    doc: "id of the `phx-update=\"ignore\"` wrapper around `<trix-editor>`"

  attr :placeholder, :string, default: "Write something delightful and nice..."

  attr :editor_class, :any,
    required: true,
    doc: "Tailwind classes for the `<trix-editor>` element"

  attr :wrapper_class, :any,
    default: nil,
    doc: "Optional classes on the `phx-update=\"ignore\"` wrapper"

  attr :class, :any,
    default: @default_trix_prose_class,
    doc: "Classes on the outer prose wrapper"

  attr :image_picker_id, :any,
    default: nil,
    doc:
      "LiveComponent id for `<.live_component module={TrixImagePickerComponent}>`"

  attr :image_picker_disabled?, :boolean, default: false

  attr :readonly?, :boolean,
    default: false,
    doc: "When true, overlays a non-interactive shield on the editor"

  attr :labelledby, :string,
    default: nil,
    doc: "Optional `aria-labelledby` for the `<trix-editor>`"

  attr :rest, :global,
    include: ~w(phx-debounce),
    doc: "Forwarded to the hidden input (`phx-debounce`, `data-*`, …)"

  slot :inner_block,
    doc:
      "Optional controls between the hidden input and the editor (e.g. notice picker)"

  def trix_editor(assigns) do
    ~H"""
    <div class={@class}>
      <.input type="hidden" id={@id} field={@field} phx-hook="TrixHook" {@rest} />
      {render_slot(@inner_block)}
      <.live_component
        :if={@image_picker_id}
        module={YscWeb.TrixImagePickerComponent}
        id={@image_picker_id}
        target_input_id={@id}
        disabled?={@image_picker_disabled?}
      />
      <div id={@wrapper_id} class={@wrapper_class} phx-update="ignore">
        <trix-editor
          input={@id}
          aria-labelledby={@labelledby}
          class={@editor_class}
          placeholder={@placeholder}
        >
        </trix-editor>
        <div
          :if={@readonly?}
          class="absolute inset-0 z-10 cursor-not-allowed"
          aria-hidden="true"
        />
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_quoted_answer
  # ---------------------------------------------------------------------------

  @doc """
  Italic boxed long-form answer used on membership application review screens.

  ## Examples

      <.admin_quoted_answer label="Link to Scandinavia">
        {@application.link_to_scandinavia}
      </.admin_quoted_answer>
  """
  attr :label, :string, required: true
  attr :id, :string, default: nil
  slot :inner_block, required: true

  def admin_quoted_answer(assigns) do
    ~H"""
    <div class="pt-1">
      <p class="text-sm font-semibold text-zinc-600 mb-1">
        {@label}
      </p>
      <div
        id={@id}
        class="mt-1 p-3 bg-white border border-zinc-200 rounded-md text-sm text-zinc-800 italic min-h-10"
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # admin_application_header
  # ---------------------------------------------------------------------------

  @doc """
  Title, submitted/reviewed subtitle, and review-status badge for a membership
  application.

  Shared by the users-list review modal and the user-detail application tab.
  Pending applications show **Pending Review**; reviewed applications show the
  outcome badge (`Approved` / `Rejected`) when `review_outcome` is set.

  ## Examples

      <.admin_application_header
        id="review-application-header"
        user={@selected_user}
        application={@selected_user_application}
        class="mb-6"
      >
        Review Application
      </.admin_application_header>
  """
  attr :id, :string, default: nil

  attr :user, :map,
    required: true,
    doc: "The applicant `%User{}` (uses `:state`)"

  attr :application, :map,
    required: true,
    doc:
      "The `%SignupApplication{}` (uses `:completed`, `:reviewed_at`, `:review_outcome`)"

  attr :class, :any,
    default: nil,
    doc: "Additional Tailwind classes merged onto the outer container"

  slot :inner_block, required: true

  def admin_application_header(assigns) do
    pending? = assigns.user.state == :pending_approval
    outcome = assigns.application.review_outcome

    assigns =
      assign(assigns,
        pending?: pending?,
        show_outcome?: not pending? and not is_nil(outcome),
        outcome: outcome,
        subtitle: application_header_subtitle(assigns.user, assigns.application)
      )

    ~H"""
    <div
      id={@id}
      class={[
        "flex items-center justify-between border-b border-zinc-200 pb-4 gap-4",
        @class
      ]}
    >
      <div class="min-w-0">
        <.admin_page_title level={2} variant={:emphasis}>
          {render_slot(@inner_block)}
        </.admin_page_title>
        <p class="text-sm text-zinc-500 mt-0.5">{@subtitle}</p>
      </div>
      <span :if={@pending?} class="shrink-0">
        <.badge type="default">Pending Review</.badge>
      </span>
      <span :if={@show_outcome?} class="shrink-0">
        <.badge type={AdminBadgeHelpers.review_outcome_badge_type(@outcome)}>
          {String.capitalize("#{@outcome}")}
        </.badge>
      </span>
    </div>
    """
  end

  defp application_header_subtitle(user, application) do
    if user.state != :pending_approval and not is_nil(application.reviewed_at) do
      "Reviewed #{DateTimeDisplay.format_utc_date(application.reviewed_at)}"
    else
      "Submitted #{application_header_submitted_label(application.completed)}"
    end
  end

  defp application_header_submitted_label(nil), do: "N/A"

  defp application_header_submitted_label(completed),
    do: Timex.from_now(completed)

  # ---------------------------------------------------------------------------
  # admin_signup_application
  # ---------------------------------------------------------------------------

  @doc """
  Applicant details and written answers from a membership signup application.

  Shared by the users-list review modal and the user-detail application tab.
  Pass a user with `family_members` loaded when family members should be listed.

  Country-flag IDs stay `application-place-of-birth`, `application-citizenship`,
  and `application-most-connected-nordic-country` so existing LiveView tests keep
  working. The "how did you hear about the club?" answer uses
  `review-application-hear-about-the-club`.

  ## Examples

      <.admin_signup_application
        user={@selected_user}
        application={@selected_user_application}
      />
  """
  attr :id, :string, default: "admin-signup-application"

  attr :user, :map,
    required: true,
    doc: "The applicant `%User{}` (optionally with `:family_members` loaded)"

  attr :application, :map,
    required: true,
    doc: "The `%SignupApplication{}` being reviewed"

  def admin_signup_application(assigns) do
    assigns =
      assign(assigns,
        family_members:
          loaded_assoc_list(Map.get(assigns.user, :family_members)),
        eligibility:
          loaded_assoc_list(
            Map.get(assigns.application, :membership_eligibility)
          )
      )

    ~H"""
    <section id={"#{@id}-details"}>
      <.application_review_heading>Applicant Details</.application_review_heading>
      <dl class="grid grid-cols-1 gap-x-4 sm:grid-cols-2">
        <.application_definition label="Full Name">
          {@user.first_name} {@user.last_name}
        </.application_definition>
        <.application_definition
          label="Email"
          value_class="mt-0.5 text-sm text-zinc-900 underline decoration-zinc-200"
        >
          {@user.email}
        </.application_definition>
        <.application_definition label="Birth Date">
          {UserDisplay.birth_date_label(@application.birth_date)}
        </.application_definition>
        <.application_definition
          :if={@family_members != []}
          label="Family members"
          span?
          value_class="mt-1 text-sm text-zinc-900"
        >
          <ul class="space-y-1 list-disc list-inside">
            <li :for={family_member <- @family_members}>
              <span class="text-xs font-medium me-2 px-2.5 py-1 rounded-sm bg-blue-100 text-blue-800">
                {String.capitalize("#{family_member.type}")}
              </span>
              {family_member.first_name} {family_member.last_name} ({UserDisplay.birth_date_label(
                family_member.birth_date
              )})
            </li>
          </ul>
        </.application_definition>
      </dl>
    </section>

    <section id={"#{@id}-answers"}>
      <.application_review_heading>Answers</.application_review_heading>
      <div class="space-y-4">
        <div class="py-2">
          <p class="text-sm font-semibold text-zinc-600 mb-1.5">
            Membership type
          </p>
          <.badge type={family_membership_badge_type(@application.membership_type)}>
            {String.capitalize("#{@application.membership_type}")}
          </.badge>
        </div>
        <div class="bg-zinc-50 rounded-lg p-4 ring-1 ring-zinc-200/50">
          <p class="text-sm font-semibold text-zinc-700 mb-2">
            Eligibility & Connections
          </p>
          <ul class="text-sm space-y-1 list-disc list-inside text-zinc-600">
            <li :for={reason <- @eligibility}>
              {Map.get(SignupApplication.eligibility_lookup(), reason)}
            </li>
          </ul>
        </div>

        <dl class="grid grid-cols-1 gap-x-4 sm:grid-cols-2">
          <.application_definition label="Occupation">
            {@application.occupation}
          </.application_definition>
          <.application_definition
            label="Place of birth"
            value_class="mt-0.5 text-sm text-zinc-900 flex items-center gap-2"
          >
            <.admin_country_with_flag
              id="application-place-of-birth"
              country={@application.place_of_birth}
            />
          </.application_definition>
          <.application_definition
            label="Citizenship"
            value_class="mt-0.5 text-sm text-zinc-900 flex items-center gap-2"
          >
            <.admin_country_with_flag
              id="application-citizenship"
              country={@application.citizenship}
            />
          </.application_definition>
          <.application_definition
            label="Most connected Nordic country"
            value_class="mt-0.5 text-sm text-zinc-900 flex items-center gap-2"
          >
            <.admin_country_with_flag
              id="application-most-connected-nordic-country"
              country={@application.most_connected_nordic_country}
            />
          </.application_definition>
        </dl>

        <.admin_quoted_answer label="Link to Scandinavia">
          {@application.link_to_scandinavia}
        </.admin_quoted_answer>
        <.admin_quoted_answer label="Lived in Scandinavia">
          {@application.lived_in_scandinavia}
        </.admin_quoted_answer>
        <.admin_quoted_answer label="Spoken languages">
          {@application.spoken_languages}
        </.admin_quoted_answer>
        <.admin_quoted_answer
          id="review-application-hear-about-the-club"
          label="How did you hear about the club?"
        >
          {@application.hear_about_the_club}
        </.admin_quoted_answer>
      </div>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :span?, :boolean, default: false
  attr :value_class, :any, default: nil
  slot :inner_block, required: true

  defp application_definition(assigns) do
    ~H"""
    <div class={["py-2", @span? && "sm:col-span-2"]}>
      <dt class="text-sm font-semibold text-zinc-600">{@label}</dt>
      <dd class={@value_class || "mt-0.5 text-sm text-zinc-900"}>
        {render_slot(@inner_block)}
      </dd>
    </div>
    """
  end

  slot :inner_block, required: true

  defp application_review_heading(assigns) do
    ~H"""
    <h3 class="text-sm text-zinc-400 mb-3 type-eyebrow">
      {render_slot(@inner_block)}
    </h3>
    """
  end

  defp family_membership_badge_type(type) when type in [:family, "family"],
    do: "green"

  defp family_membership_badge_type(_), do: "default"

  defp loaded_assoc_list(value) when is_list(value), do: value
  defp loaded_assoc_list(_), do: []

  # ---------------------------------------------------------------------------
  # admin_application_reviewer
  # ---------------------------------------------------------------------------

  @doc """
  Linked card showing the admin who reviewed a membership application.

  Preload the reviewer's `:current_avatar` so their uploaded avatar is shown.
  """
  attr :id, :string, required: true
  attr :reviewer, :map, required: true, doc: "The reviewing `%User{}`"

  def admin_application_reviewer(assigns) do
    ~H"""
    <section id={@id}>
      <.application_review_heading>Reviewed by</.application_review_heading>
      <.link
        id={"#{@id}-link"}
        navigate={~p"/admin/users/#{@reviewer.id}/details"}
        class="flex items-center gap-4 p-4 bg-zinc-50 rounded-lg hover:bg-zinc-100 transition-colors"
      >
        <.user_avatar_image user={@reviewer} class="w-10 h-10 rounded-full" />
        <div class="flex-1 min-w-0">
          <div class="font-semibold text-zinc-900 truncate">
            {@reviewer.first_name} {@reviewer.last_name}
          </div>
          <div class="text-sm text-zinc-600 truncate">{@reviewer.email}</div>
        </div>
        <.icon name="hero-chevron-right" class="w-4 h-4 text-zinc-400 shrink-0" />
      </.link>
    </section>
    """
  end

  # ---------------------------------------------------------------------------
  # phone_mockup
  # ---------------------------------------------------------------------------

  attr :class, :string, default: ""
  slot :inner_block, required: true

  def phone_mockup(assigns) do
    ~H"""
    <div class={"relative mx-auto border-zinc-800 bg-zinc-800 border-14 rounded-xl h-[600px] w-[300px] shadow-xl #{@class}"}>
      <div class="w-[148px] h-[18px] bg-zinc-800 top-0 rounded-b-2xl left-1/2 -translate-x-1/2 absolute">
      </div>
      <div class="h-[32px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[72px] rounded-s-lg">
      </div>
      <div class="h-[46px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[124px] rounded-s-lg">
      </div>
      <div class="h-[46px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[178px] rounded-s-lg">
      </div>
      <div class="h-[64px] w-[3px] bg-zinc-800 absolute inset-e-[-17px] top-[142px] rounded-e-lg">
      </div>
      <div class="rounded-xl overflow-y-auto w-[272px] h-[572px] bg-white">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # tablet_mockup
  # ---------------------------------------------------------------------------

  attr :class, :string, default: ""
  slot :inner_block, required: true

  def tablet_mockup(assigns) do
    ~H"""
    <div class={"relative mx-auto border-zinc-800 bg-zinc-800 border-14 rounded-[2.5rem] h-[454px] max-w-[341px] md:h-[682px] md:max-w-[512px] #{@class}"}>
      <div class="h-[32px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[72px] rounded-s-lg">
      </div>
      <div class="h-[46px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[124px] rounded-s-lg">
      </div>
      <div class="h-[46px] w-[3px] bg-zinc-800 absolute inset-s-[-17px] top-[178px] rounded-s-lg">
      </div>
      <div class="h-[64px] w-[3px] bg-zinc-800 absolute inset-e-[-17px] top-[142px] rounded-e-lg">
      </div>
      <div class="rounded-4xl overflow-y-auto h-[426px] md:h-[654px] bg-white">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  defp derive_side_menu_user(%{user: user} = assigns) when not is_nil(user) do
    assigns
    |> assign(:email, Map.get(user, :email))
    |> assign(
      :user_id,
      case Map.get(user, :id) do
        nil -> nil
        id -> to_string(id)
      end
    )
    |> assign(:most_connected_country, Map.get(user, :most_connected_country))
    |> assign(:first_name, Map.get(user, :first_name))
    |> assign(:last_name, Map.get(user, :last_name))
    |> assign(:board_position, Map.get(user, :board_position))
  end

  defp derive_side_menu_user(assigns), do: assigns
end
