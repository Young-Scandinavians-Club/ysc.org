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
      <p class="text-xs text-zinc-500 mb-4">
        People who were not signed in. A visitor is counted once per day, so
        someone who comes back on another day counts again.
      </p>

      <p :if={@summary.visitors == 0} class="py-6 text-center text-sm text-zinc-500">
        No visits counted yet.
      </p>

      <div :if={@summary.visitors > 0} class="space-y-6">
        <dl class="grid grid-cols-3 gap-3 sm:gap-4">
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

        <div class="grid gap-8 lg:grid-cols-2">
          <section id="website-funnel">
            <h3 class="text-sm text-zinc-900 mb-3 type-subhead">
              Path to applying
            </h3>
            <ul class="space-y-3">
              <.bar
                :for={{label, count} <- @funnel}
                label={label}
                count={count}
                of={@summary.visitors}
              />
            </ul>
            <p class="text-xs text-zinc-500 mt-3">
              Each step counts everyone who did it, so people who open the
              application directly appear from that step on.
            </p>

            <div :if={@summary.apply_placements != []} class="mt-5">
              <h3 class="text-sm text-zinc-900 mb-2 type-subhead">
                Which Apply button
              </h3>
              <dl class="space-y-1 text-sm">
                <div
                  :for={{placement, count} <- @summary.apply_placements}
                  class="flex justify-between gap-3"
                >
                  <dt class="min-w-0 text-zinc-700">
                    {placement_label(placement)}
                  </dt>
                  <dd class="tabular-nums font-medium text-zinc-900">{count}</dd>
                </div>
              </dl>
            </div>
          </section>

          <section id="website-home">
            <h3 class="text-sm text-zinc-900 mb-1 type-subhead">
              How far down the home page
            </h3>
            <p class="text-xs text-zinc-500 mb-3">
              Share of {@summary.home_visitors} home page visitors.
            </p>
            <ul class="space-y-3">
              <.bar
                :for={{section, count} <- @summary.sections}
                label={section_label(section)}
                count={count}
                of={@summary.home_visitors}
              />
            </ul>
            <h3 class="text-sm text-zinc-900 mt-5 mb-3 type-subhead">
              Scroll depth
            </h3>
            <ul class="space-y-3">
              <.bar
                :for={{depth, count} <- @summary.scroll}
                label={"Scrolled #{depth}%"}
                count={count}
                of={@summary.home_visitors}
              />
            </ul>
          </section>

          <section id="website-sources" class="lg:col-span-2">
            <h3 class="text-sm text-zinc-900 mb-3 type-subhead">
              Where visitors came from
            </h3>
            <ul id="website-sources-list" class="sm:hidden divide-y divide-zinc-100">
              <li :for={source <- @summary.sources} class="py-2.5 first:pt-0">
                <p class="text-sm text-zinc-700 break-words">{source.name}</p>
                <dl class="mt-1.5 grid grid-cols-4 gap-2">
                  <.source_stat label="Visitors" value={source.visitors} />
                  <.source_stat label="Tickets" value={source.tickets} />
                  <.source_stat label="Started" value={source.started} />
                  <.source_stat label="Applied" value={source.applications} />
                </dl>
              </li>
            </ul>
            <table class="hidden w-full text-sm sm:table" id="website-sources-table">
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
                    class="py-1.5 text-left font-normal text-zinc-700 break-words"
                  >
                    {source.name}
                  </th>
                  <td class="py-1.5 pl-3 text-right tabular-nums text-zinc-900">
                    {source.visitors}
                  </td>
                  <td class="py-1.5 pl-3 text-right tabular-nums text-zinc-900">
                    {source.tickets}
                  </td>
                  <td class="py-1.5 pl-3 text-right tabular-nums text-zinc-900">
                    {source.started}
                  </td>
                  <td class="py-1.5 pl-3 text-right tabular-nums text-zinc-900">
                    {source.applications}
                  </td>
                </tr>
              </tbody>
            </table>
            <p class="text-xs text-zinc-500 mt-3">
              Tickets: opened the ticket modal. Started: opened the membership
              application. Visitors are credited to where their first visit of
              the day came from; Instagram and Facebook are recognised even
              when their app sends no referrer.
            </p>
          </section>
        </div>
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
      <dd class="text-2xl text-zinc-900 mt-1 type-title tabular-nums">{@value}</dd>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, required: true

  # One source's figure on narrow screens, where the table has no room.
  defp source_stat(assigns) do
    ~H"""
    <div class="min-w-0">
      <dt class="text-xs text-zinc-500">{@label}</dt>
      <dd class="text-sm font-medium tabular-nums text-zinc-900">{@value}</dd>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :count, :integer, required: true
  attr :of, :integer, required: true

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
        <div class="h-full bg-blue-600 rounded-r-sm" style={"width: #{@percent}%"}>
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
