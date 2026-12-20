defmodule YscWeb.Admin.SiteTraffic do
  @moduledoc """
  How `Ysc.Analytics` counts appear in the admin: the website panel on the
  dashboard and the views cell in the Events and Posts lists.
  """
  use Phoenix.Component

  import YscWeb.AdminComponents, only: [admin_dashboard_panel: 1]
  import YscWeb.CoreComponents, only: [icon: 1]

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
    summary = assigns.summary

    assigns =
      assigns
      |> assign(:stages, funnel_stages(summary.funnel, summary.visitors))
      |> assign(
        :top_source,
        summary.sources |> Enum.map(& &1.visitors) |> Enum.max(fn -> 0 end)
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
        <dl class="grid grid-cols-2 gap-4 sm:grid-cols-4 sm:gap-6">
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
          <.figure
            id="website-conversion"
            label="Visit to application"
            value={"#{share(@summary.applications, @summary.visitors)}%"}
          />
        </dl>

        <div class="grid gap-8 lg:grid-cols-2 lg:gap-10">
          <section id="website-funnel">
            <h3 class="text-sm text-zinc-900 mb-1 type-subhead">
              Path to applying
            </h3>
            <p class="text-xs text-zinc-500 mb-4">
              How far visitors got. Percentages are of everyone who visited; the shape is stretched so small steps stay visible.
            </p>

            <div class="relative">
              <div
                class="absolute inset-y-0 left-28 right-[4.5rem] sm:left-[9.5rem] sm:right-20"
                aria-hidden="true"
              >
                <svg
                  id="website-funnel-shape"
                  class="h-full w-full"
                  viewBox={"0 0 100 #{length(@stages) * 10}"}
                  preserveAspectRatio="none"
                >
                  <polygon
                    :for={stage <- @stages}
                    :if={stage.width > 0}
                    points={stage.points}
                    class={[stage.fill, "stroke-white"]}
                    stroke-width="2"
                    vector-effect="non-scaling-stroke"
                  />
                </svg>
              </div>

              <ol id="website-funnel-steps">
                <li
                  :for={stage <- @stages}
                  id={"website-funnel-#{stage.step}"}
                  class="grid h-14 grid-cols-[7rem_minmax(0,1fr)_4.5rem] items-center sm:grid-cols-[9.5rem_minmax(0,1fr)_5rem]"
                >
                  <div class="min-w-0 pr-3">
                    <p class="text-xs leading-tight text-zinc-700 sm:text-sm">
                      {stage.label}
                    </p>
                    <p
                      :if={stage.kept}
                      class="mt-0.5 hidden text-xs tabular-nums text-zinc-500 sm:block"
                    >
                      {stage.kept}% of previous step
                    </p>
                  </div>
                  <div aria-hidden="true"></div>
                  <div class="pl-3 text-right tabular-nums">
                    <p class="text-base font-bold text-zinc-900 sm:text-lg">
                      {stage.count}
                    </p>
                    <p class="text-xs text-zinc-500">{stage.of_visitors}%</p>
                  </div>
                </li>
              </ol>
            </div>

            <div
              :if={@summary.apply_placements != []}
              id="website-apply-buttons"
              class="mt-5 flex flex-wrap items-center gap-2 text-xs text-zinc-500"
            >
              <span>Apply clicks came from</span>
              <span
                :for={{placement, count} <- @summary.apply_placements}
                class="inline-flex items-center gap-1.5 rounded-full bg-zinc-100 px-2.5 py-1 text-zinc-700"
              >
                {placement_label(placement)}
                <span class="tabular-nums font-bold text-zinc-900">{count}</span>
              </span>
            </div>
          </section>

          <section id="website-sources">
            <h3 class="text-sm text-zinc-900 mb-1 type-subhead">
              Where visitors came from
            </h3>
            <p class="text-xs text-zinc-500 mb-4">
              And what they did on the site.
            </p>
            <ul id="website-sources-list" class="divide-y divide-zinc-100">
              <li
                :for={source <- @summary.sources}
                class="py-3 first:pt-0 last:pb-0"
              >
                <div class="flex items-baseline justify-between gap-3 text-sm">
                  <span class="min-w-0 text-zinc-700 break-words">{source.name}</span>
                  <span class="shrink-0 tabular-nums font-bold text-zinc-900">
                    {source.visitors}
                    <span class="font-normal text-zinc-500">
                      {share(source.visitors, @summary.visitors)}%
                    </span>
                  </span>
                </div>
                <div class="mt-1.5 h-2 rounded-full bg-zinc-100" aria-hidden="true">
                  <div
                    class="h-full rounded-full bg-blue-600"
                    style={"width: #{max(percent(source.visitors, @top_source), 2)}%"}
                  >
                  </div>
                </div>
                <div class="mt-2 flex flex-wrap gap-1.5 text-xs">
                  <.outcome
                    :if={source.tickets > 0}
                    icon="hero-ticket"
                    count={source.tickets}
                    label="opened tickets"
                    tone={:blue}
                  />
                  <.outcome
                    :if={source.started > 0}
                    icon="hero-pencil-square"
                    count={source.started}
                    label="started applying"
                    tone={:blue}
                  />
                  <.outcome
                    :if={source.applications > 0}
                    icon="hero-check-circle"
                    count={source.applications}
                    label="applied"
                    tone={:green}
                  />
                  <span
                    :if={source.tickets + source.started + source.applications == 0}
                    class="text-zinc-400"
                  >
                    Just browsing
                  </span>
                </div>
              </li>
            </ul>
          </section>
        </div>

        <section id="website-home">
          <h3 class="text-sm text-zinc-900 mb-1 type-subhead">
            How far down the home page
          </h3>
          <p class="text-xs text-zinc-500 mb-4">
            Share of {@summary.home_visitors} home page visitors.
          </p>

          <div class="grid gap-6 lg:grid-cols-2 lg:items-start lg:gap-10">
            <ul id="website-scroll" class="grid grid-cols-4 gap-2">
              <li
                :for={{depth, count} <- @summary.scroll}
                class="rounded-sm border border-zinc-200 px-2 py-3 text-center"
              >
                <p class="text-lg font-bold tabular-nums text-zinc-900 sm:text-xl">
                  {share(count, @summary.home_visitors)}%
                </p>
                <p class="mt-0.5 text-xs text-zinc-500">Scrolled {depth}%</p>
                <div class="mt-2 h-1 rounded-full bg-zinc-100" aria-hidden="true">
                  <div
                    class="h-full rounded-full bg-blue-600"
                    style={"width: #{percent(count, @summary.home_visitors)}%"}
                  >
                  </div>
                </div>
              </li>
            </ul>

            <ul class="space-y-3">
              <.bar
                :for={{section, count} <- @summary.sections}
                label={section_label(section)}
                count={count}
                of={@summary.home_visitors}
                muted
              />
            </ul>
          </div>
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
              open the application directly appear from that step on. The
              funnel shape is not to scale: widths follow the logarithm of each
              count so small steps stay visible. The numbers are exact.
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
  attr :value, :any, required: true

  defp figure(assigns) do
    ~H"""
    <div id={@id} class="min-w-0">
      <dt class="text-xs text-zinc-500 type-eyebrow break-words">{@label}</dt>
      <dd class="text-3xl text-zinc-900 mt-1 type-title tabular-nums">{@value}</dd>
    </div>
    """
  end

  attr :icon, :string, required: true
  attr :count, :integer, required: true
  attr :label, :string, required: true
  attr :tone, :atom, values: [:blue, :green], required: true

  defp outcome(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center gap-1 rounded-full px-2 py-0.5",
      @tone == :blue && "bg-blue-50 text-blue-800",
      @tone == :green && "bg-green-50 text-green-800"
    ]}>
      <.icon name={@icon} class="h-3.5 w-3.5" />
      <span class="tabular-nums font-bold">{@count}</span>
      {@label}
    </span>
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

  # Each stage is a slice of one tapered silhouette: its top edge is as wide
  # as the stage, its bottom edge as wide as the next, so the stages join up.
  # Coordinates are in a 100-wide viewBox with 10 units per stage.
  @funnel_fills [
    "fill-blue-300",
    "fill-blue-400",
    "fill-blue-500",
    "fill-blue-600",
    "fill-blue-700",
    "fill-green-600"
  ]
  @min_funnel_width 8

  defp funnel_stages([], _visitors), do: []

  defp funnel_stages(funnel, visitors) do
    counts = Enum.map(funnel, &elem(&1, 1))
    widths = Enum.map(counts, &funnel_width(&1, visitors))
    next_widths = Enum.drop(widths, 1) ++ [List.last(widths)]
    previous = [nil | counts]
    last = length(funnel) - 1

    [funnel, widths, next_widths, previous]
    |> Enum.zip()
    |> Enum.with_index()
    |> Enum.map(fn {{{step, count}, width, next_width, prev}, index} ->
      %{
        step: step,
        label: @funnel_labels[step],
        count: count,
        width: width,
        of_visitors: share(count, visitors),
        kept: if(prev && prev > 0, do: share(count, prev)),
        points: funnel_points(index, width, next_width),
        fill:
          if(index == last,
            do: List.last(@funnel_fills),
            else: Enum.at(@funnel_fills, min(index, length(@funnel_fills) - 2))
          )
      }
    end)
  end

  defp funnel_width(0, _visitors), do: 0
  defp funnel_width(_count, 0), do: 0

  defp funnel_width(count, visitors) do
    (:math.log(count + 1) / :math.log(visitors + 1) * 100)
    |> min(100)
    |> max(@min_funnel_width)
  end

  defp funnel_points(index, top, bottom) do
    y0 = index * 10
    y1 = y0 + 10
    top_left = (100 - top) / 2
    bottom_left = (100 - bottom) / 2

    [
      {top_left, y0},
      {top_left + top, y0},
      {bottom_left + bottom, y1},
      {bottom_left, y1}
    ]
    |> Enum.map_join(" ", fn {x, y} ->
      "#{:erlang.float_to_binary(x * 1.0, decimals: 2)},#{y}"
    end)
  end

  # Not capped: a step can have more people than the one before it, since
  # some open the application directly. The shape's width is capped apart,
  # in `funnel_width/2`.
  #
  # Whole percents, with a decimal below 10 so a few in a thousand do not
  # read as zero.
  defp share(_count, 0), do: 0
  defp share(0, _of), do: 0

  defp share(count, of) do
    ratio = count * 100 / of

    cond do
      ratio >= 10 -> round(ratio)
      ratio < 0.1 -> 0.1
      true -> ratio |> Float.round(1) |> whole_if_round()
    end
  end

  defp whole_if_round(value) do
    if value == trunc(value), do: trunc(value), else: value
  end

  defp percent(_count, 0), do: 0
  defp percent(count, of), do: min(round(count * 100 / of), 100)

  defp section_label(section), do: Map.get(@section_labels, section, section)

  defp placement_label(placement),
    do: Map.get(@placement_labels, placement, placement)
end
