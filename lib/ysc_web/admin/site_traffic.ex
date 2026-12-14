defmodule YscWeb.Admin.SiteTraffic do
  @moduledoc """
  How `Ysc.Analytics` counts appear in the admin: the website panel on the
  dashboard and the views cell in the Events and Posts lists.
  """
  use Phoenix.Component

  import YscWeb.AdminComponents, only: [admin_dashboard_panel: 1]

  @section_labels %{
    "hero" => "Hero",
    "about" => "Welcome",
    "community" => "All ages",
    "cabins" => "Cabins",
    "events" => "Upcoming events",
    "news" => "Latest news",
    "pricing" => "Membership pricing",
    "newsletter" => "Newsletter sign-up"
  }

  @placement_labels %{
    "header" => "Header",
    "home_about" => "Home, welcome section",
    "home_pricing" => "Home, pricing section",
    "event_tickets" => "Event tickets",
    "cabin" => "Cabin pages",
    "login" => "Sign-in page",
    "history" => "History page"
  }

  @funnel_labels %{
    visited: "Visited the site",
    apply_click: "Clicked an Apply button",
    form_opened: "Opened the application",
    about_you: "Reached About you",
    questions: "Reached Questions",
    submitted: "Submitted"
  }

  @doc "Views of one event or post, split by who viewed it."
  attr :counts, :map, default: nil, doc: "`%{member: n, visitor: n}` or nil"

  def view_count(assigns) do
    counts = assigns.counts || %{member: 0, visitor: 0}

    assigns =
      assigns
      |> assign(:total, counts.member + counts.visitor)
      |> assign(:counts, counts)

    ~H"""
    <span class="tabular-nums">
      <span class="text-sm font-medium text-zinc-900">{@total}</span>
      <span :if={@total > 0} class="block text-xs text-zinc-500">
        {@counts.member} members · {@counts.visitor} visitors
      </span>
    </span>
    """
  end

  @doc """
  Visits a newsletter edition sent to the site, from
  `Ysc.Analytics.campaign_visits/1`. Shows nothing without any, since an
  edition sent before its links were tagged would otherwise read as "no one
  clicked".
  """
  attr :visits, :map,
    default: nil,
    doc: "`%{visits: n, events: n, posts: n}` or nil"

  attr :class, :string, default: "text-xs text-zinc-500"

  def edition_visits(assigns) do
    assigns = assign(assigns, :days, Ysc.Analytics.retention_days())

    ~H"""
    <span :if={@visits} class={[@class, "tabular-nums"]}>
      Last {@days} days: {@visits.visits} visits to the site · {@visits.events} events · {@visits.posts} articles
    </span>
    """
  end

  @doc "The dashboard panel over `Ysc.Analytics.site_summary/0`."
  attr :summary, :map, required: true

  def panel(assigns) do
    assigns =
      assign(
        assigns,
        :funnel,
        for(
          {step, count} <- assigns.summary.funnel,
          do: {@funnel_labels[step], count}
        )
      )

    ~H"""
    <.admin_dashboard_panel
      id="dashboard-website"
      title="Website, last 30 days"
      title_style={:eyebrow}
      class="mb-6"
    >
      <p :if={@summary.visitors == 0} class="py-6 text-center text-sm text-zinc-500">
        No visits counted yet.
      </p>

      <div :if={@summary.visitors > 0} class="space-y-8">
        <dl class="grid grid-cols-3 gap-3 sm:gap-6">
          <.figure id="website-visitors" label="Visitors" value={@summary.visitors} />
          <.figure
            id="website-home-views"
            label="Home page views"
            value={@summary.home_views}
          />
          <.figure
            id="website-applications"
            label="Applications"
            value={@summary.applications}
          />
        </dl>

        <section id="website-funnel">
          <h3 class="text-sm text-zinc-900 mb-3 type-subhead">Path to applying</h3>
          <ul class="space-y-3">
            <.bar
              :for={{label, count} <- @funnel}
              label={label}
              count={count}
              of={@summary.visitors}
            />
          </ul>
          <p
            :if={@summary.apply_placements != []}
            id="website-apply-buttons"
            class="mt-4 text-xs text-zinc-500"
          >
            Apply clicks came from
            <span :for={
              {{placement, count}, i} <- Enum.with_index(@summary.apply_placements)
            }>
              <span :if={i > 0}>, </span>{placement_label(placement)} ({count})
            </span>
          </p>
        </section>

        <section id="website-sources">
          <h3 class="text-sm text-zinc-900 mb-3 type-subhead">
            Where visitors came from
          </h3>
          <ul id="website-sources-list" class="sm:hidden divide-y divide-zinc-100">
            <li :for={source <- @summary.sources} class="py-2.5 first:pt-0">
              <div class="flex items-baseline justify-between gap-3 text-sm">
                <span class="min-w-0 text-zinc-700 break-words">{source.name}</span>
                <span class="shrink-0 tabular-nums font-medium text-zinc-900">
                  {source.visitors}
                </span>
              </div>
              <p class="mt-0.5 text-xs tabular-nums text-zinc-500">
                {source.tickets} tickets · {source.started} started · {source.applications} applied
              </p>
            </li>
          </ul>
          <table id="website-sources-table" class="hidden w-full text-sm sm:table">
            <thead>
              <tr class="text-xs text-zinc-500 type-eyebrow">
                <th scope="col" class="text-left pb-2">Source</th>
                <th scope="col" class="text-right pb-2 pl-3">Visitors</th>
                <th scope="col" class="text-right pb-2 pl-3">Tickets</th>
                <th scope="col" class="text-right pb-2 pl-3">Started</th>
                <th scope="col" class="text-right pb-2 pl-3">Applied</th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={source <- @summary.sources}
                class="border-t border-zinc-100"
              >
                <th
                  scope="row"
                  class="py-2 text-left font-normal text-zinc-700 break-words"
                >
                  {source.name}
                </th>
                <td class="py-2 pl-3 text-right tabular-nums font-medium text-zinc-900">
                  {source.visitors}
                </td>
                <.source_cell value={source.tickets} />
                <.source_cell value={source.started} />
                <.source_cell value={source.applications} />
              </tr>
            </tbody>
          </table>
        </section>

        <section id="website-home">
          <h3 class="text-sm text-zinc-900 mb-1 type-subhead">
            How far down the home page
          </h3>
          <p class="text-xs text-zinc-500 mb-3">
            Share of {@summary.home_visitors} home page visitors.
          </p>
          <ul class="grid gap-x-10 gap-y-3 lg:grid-cols-2">
            <.bar
              :for={{section, count} <- @summary.sections}
              label={section_label(section)}
              count={count}
              of={@summary.home_visitors}
              muted
            />
            <.bar
              :for={{depth, count} <- @summary.scroll}
              label={"Scrolled #{depth}%"}
              count={count}
              of={@summary.home_visitors}
              muted
            />
          </ul>
        </section>

        <details id="website-notes" class="text-xs text-zinc-500">
          <summary class="cursor-pointer select-none text-zinc-600 hover:text-zinc-900">
            How this is counted
          </summary>
          <div class="mt-2 space-y-2 max-w-prose">
            <p>
              Only people who were not signed in. A visitor is counted once per
              day, so someone who comes back on another day counts again.
            </p>
            <p>
              Each step of the path counts everyone who did it, so people who
              open the application directly appear from that step on.
            </p>
            <p>
              Tickets: opened the ticket modal. Started: opened the membership
              application. Visitors are credited to where their first visit of
              the day came from; Instagram and Facebook are recognised even when
              their app sends no referrer.
            </p>
          </div>
        </details>
      </div>
    </.admin_dashboard_panel>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true

  defp figure(assigns) do
    ~H"""
    <div id={@id} class="min-w-0">
      <dt class="text-xs text-zinc-500 type-eyebrow break-words">{@label}</dt>
      <dd class="text-3xl text-zinc-900 mt-1 type-title tabular-nums">{@value}</dd>
    </div>
    """
  end

  attr :value, :integer, required: true

  # Zeros fade back so the sources that did something stand out.
  defp source_cell(assigns) do
    ~H"""
    <td class={[
      "py-2 pl-3 text-right tabular-nums",
      if(@value == 0, do: "text-zinc-500", else: "text-zinc-900")
    ]}>
      {@value}
    </td>
    """
  end

  attr :label, :string, required: true
  attr :count, :integer, required: true
  attr :of, :integer, required: true
  attr :muted, :boolean, default: false, doc: "Secondary data: a quieter bar"

  # One series, so one hue and no legend; the value is always written out.
  defp bar(assigns) do
    assigns =
      assign(assigns, :percent, percent(assigns.count, assigns.of))

    ~H"""
    <li>
      <div class="flex justify-between gap-3 text-sm">
        <span class="min-w-0 text-zinc-700">{@label}</span>
        <span class="shrink-0 tabular-nums font-medium text-zinc-900">
          {@count}
          <span class="font-normal text-zinc-500">{@percent}%</span>
        </span>
      </div>
      <div class="mt-1 h-1.5 bg-zinc-100 rounded-r-sm" aria-hidden="true">
        <div
          class={[
            "h-full rounded-r-sm",
            if(@muted, do: "bg-zinc-400", else: "bg-blue-600")
          ]}
          style={"width: #{@percent}%"}
        >
        </div>
      </div>
    </li>
    """
  end

  defp percent(_count, 0), do: 0
  defp percent(count, of), do: min(round(count * 100 / of), 100)

  defp section_label(section), do: Map.get(@section_labels, section, section)

  defp placement_label(placement),
    do: Map.get(@placement_labels, placement, placement)
end
