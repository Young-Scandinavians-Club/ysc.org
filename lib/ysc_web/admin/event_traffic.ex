defmodule YscWeb.Admin.EventTraffic do
  @moduledoc """
  The page views card on an event's Statistics tab: views by day from
  `Ysc.Analytics.daily_views/2`, and how far the people who looked got towards
  buying a ticket.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents, only: [icon: 1]

  @doc """
  `traffic` is `Ysc.Analytics.daily_views/2`, `reach` is
  `Ysc.Analytics.event_reach/1`, `buyers` the completed orders and `markers`
  the days an update email went out, by date.
  """
  attr :traffic, :map, required: true
  attr :reach, :map, required: true
  attr :buyers, :integer, required: true
  attr :markers, :map, default: %{}
  attr :sources, :list, default: []

  def panel(assigns) do
    viewed = assigns.reach.viewed.member + assigns.reach.viewed.visitor

    opened =
      assigns.reach.tickets_opened.member + assigns.reach.tickets_opened.visitor

    assigns =
      assigns
      |> assign(:viewed, viewed)
      |> assign(:funnel, [
        {"Viewed the event", viewed},
        {"Opened the ticket modal", opened},
        {"Bought tickets (orders)", assigns.buyers}
      ])
      |> assign(:max_views, max_views(assigns.traffic.days))

    ~H"""
    <div
      id="event-views-section"
      class="bg-white shadow-xs border border-zinc-100 rounded-lg p-6 space-y-4"
    >
      <div>
        <h2 class="text-xl type-subhead">Page Views</h2>
        <p class="text-zinc-600 text-sm">
          Views of the event page by day, since counting began. Staff are not counted.
        </p>
        <p
          :if={@markers != %{}}
          class="text-xs text-amber-700 flex items-center gap-1 mt-1"
        >
          <.icon name="hero-envelope" class="w-3.5 h-3.5" />
          marks a day an event update email was sent
        </p>
      </div>

      <p :if={@traffic.days == []} class="text-sm text-zinc-500">
        No views counted yet.
      </p>

      <div :if={@traffic.days != []} class="space-y-6">
        <div class="flex flex-wrap items-center gap-x-6 gap-y-1 text-sm">
          <span id="event-views-members" class="flex items-center gap-2">
            <span class="size-3 rounded-sm bg-blue-700" aria-hidden="true"></span>
            <span class="text-zinc-700">Members</span>
            <span class="tabular-nums font-medium text-zinc-900">
              {@traffic.member}
              <span class="font-normal text-zinc-500">views</span>
            </span>
          </span>
          <span id="event-views-visitors" class="flex items-center gap-2">
            <span class="size-3 rounded-sm bg-blue-400" aria-hidden="true"></span>
            <span class="text-zinc-700">Visitors</span>
            <span class="tabular-nums font-medium text-zinc-900">
              {@traffic.visitor}
              <span class="font-normal text-zinc-500">views</span>
            </span>
          </span>
        </div>

        <div class="flex gap-2">
          <div class="flex flex-col justify-between shrink-0 w-8 h-40 pb-6 text-right text-[10px] text-zinc-400 tabular-nums">
            <span>{@max_views}</span>
            <span>0</span>
          </div>

          <div
            id="event-views-chart"
            phx-hook="SalesChartTooltip"
            data-tooltip-target="event-views-tooltip-popup"
            class="flex-1 flex items-end gap-1 h-40 overflow-x-auto border-l border-zinc-100 pl-2 pb-2"
          >
            <div
              :for={day <- @traffic.days}
              class="flex flex-col items-center justify-end shrink-0 w-9 h-full cursor-default"
              data-tooltip={tooltip(day, @markers)}
            >
              <.icon
                :if={Map.has_key?(@markers, day.date)}
                name="hero-envelope-solid"
                class="w-3 h-3 text-amber-500 mb-0.5 shrink-0 pointer-events-none"
              />
              <div
                :if={day.member + day.visitor > 0}
                class="w-5 flex flex-col justify-end gap-0.5 pointer-events-none"
                style={"height: #{height_pct(day, @max_views)}%"}
              >
                <div
                  :if={day.visitor > 0}
                  class="bg-blue-400 rounded-t-sm min-h-px"
                  style={"flex: #{day.visitor} 1 0%"}
                >
                </div>
                <div
                  :if={day.member > 0}
                  class={[
                    "bg-blue-700 min-h-px",
                    day.visitor == 0 && "rounded-t-sm"
                  ]}
                  style={"flex: #{day.member} 1 0%"}
                >
                </div>
              </div>
              <span class="text-[10px] text-zinc-400 mt-1 whitespace-nowrap pointer-events-none">
                {Calendar.strftime(day.date, "%-m/%-d")}
              </span>
            </div>
          </div>
        </div>

        <div
          id="event-views-tooltip-popup"
          class="fixed z-50 hidden max-w-xs rounded-md bg-zinc-900 px-3 py-2 text-xs text-zinc-100 shadow-lg whitespace-pre-line"
          style="display: none;"
        >
        </div>

        <section id="event-ticket-funnel">
          <h3 class="text-sm text-zinc-900 mb-3 type-subhead">
            From viewing to buying
          </h3>
          <ul class="space-y-3">
            <.bar
              :for={{label, count} <- @funnel}
              label={label}
              count={count}
              of={@viewed}
            />
          </ul>
          <p class="text-xs text-zinc-500 mt-3">
            A person is counted once per day, so someone who comes back on
            another day counts again. Orders are completed ticket orders.
          </p>
        </section>

        <section id="event-sources">
          <h3 class="text-sm text-zinc-900 mb-3 type-subhead">
            Where viewers came from
          </h3>
          <p :if={@sources == []} class="text-sm text-zinc-500">
            No arrivals recorded yet.
          </p>
          <table :if={@sources != []} class="w-full text-sm">
            <thead>
              <tr class="text-xs text-zinc-500 type-eyebrow">
                <th scope="col" class="text-left pb-2">Source</th>
                <th scope="col" class="text-right pb-2 pl-4">Viewers</th>
                <th scope="col" class="text-right pb-2 pl-4">Opened tickets</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={source <- @sources} class="border-t border-zinc-100">
                <th
                  scope="row"
                  class="py-1.5 text-left font-normal text-zinc-700 break-words"
                >
                  {source.name}
                </th>
                <td class="py-1.5 pl-4 text-right tabular-nums text-zinc-900">
                  {source.viewers}
                </td>
                <td class="py-1.5 pl-4 text-right tabular-nums text-zinc-900">
                  {source.tickets_opened}
                </td>
              </tr>
            </tbody>
          </table>
          <p class="text-xs text-zinc-500 mt-3">
            Each person is credited to where their first visit of the day came
            from, so a viewer who came in through the home page is counted
            under that source. Covers the last {Ysc.Analytics.retention_days()} days.
          </p>
        </section>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :count, :integer, required: true
  attr :of, :integer, required: true

  defp bar(assigns) do
    percent = percent(assigns.count, assigns.of)
    assigns = assign(assigns, percent: percent, width: min(percent, 100))

    ~H"""
    <li>
      <div class="flex justify-between gap-3 text-sm">
        <span class="text-zinc-700">{@label}</span>
        <span class="tabular-nums font-medium text-zinc-900">
          {@count}
          <span class="font-normal text-zinc-500">{@percent}%</span>
        </span>
      </div>
      <div class="mt-1 h-1.5 bg-zinc-100 rounded-r-sm" aria-hidden="true">
        <div class="h-full bg-blue-600 rounded-r-sm" style={"width: #{@width}%"}>
        </div>
      </div>
    </li>
    """
  end

  defp percent(_count, 0), do: 0
  defp percent(count, of), do: round(count * 100 / of)

  defp max_views(days) do
    days |> Enum.map(&(&1.member + &1.visitor)) |> Enum.max(fn -> 0 end)
  end

  defp height_pct(day, max) when max > 0,
    do: max(round((day.member + day.visitor) * 100 / max), 4)

  defp height_pct(_day, _max), do: 4

  defp tooltip(day, markers) do
    update =
      case Map.get(markers, day.date) do
        nil ->
          []

        updates ->
          titles = Enum.map_join(updates, ", ", &(&1.title || "Event update"))
          ["Update sent: #{titles}"]
      end

    Enum.join(
      [
        Calendar.strftime(day.date, "%b %-d, %Y"),
        "#{day.member + day.visitor} views",
        "  Members: #{day.member}",
        "  Visitors: #{day.visitor}"
      ] ++ update,
      "\n"
    )
  end
end
