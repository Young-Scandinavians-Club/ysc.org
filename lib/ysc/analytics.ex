defmodule Ysc.Analytics do
  @moduledoc """
  First-party, cookieless page view counting for the public site.

  A visitor is `HMAC(salt_of_the_day, ip | user_agent)`. The salt is random,
  changes at local midnight and is then deleted (`Ysc.Analytics.RetentionWorker`),
  so a visitor can be counted once per day but not followed across days.
  Nothing is stored on the visitor's device, and no IP address, user agent or
  user id is written. Signed-in people are only marked as `:member`.

  Raw rows live for `retention_days/0`; after that only daily counts remain
  (`Ysc.Analytics.DailyTotal`). "Visitors" over a range of days is therefore a
  count of daily visitors.

  Writes are best effort: a failure is logged and never reaches the page.
  `YscWeb.AnalyticsTracker` is what calls them.
  """
  import Ecto.Query, warn: false

  require Ysc.Logging

  alias Ysc.Analytics.{Action, DailySalt, DailyTotal, PageView}
  alias Ysc.Repo
  alias Ysc.ReportingPeriods

  @retention_days 90
  @report_days 30

  @sections ~w(hero about community cabins events news pricing newsletter)
  @apply_placements ~w(header home_about home_pricing event_tickets cabin login history)
  @scroll_depths [25, 50, 75, 100]

  @bot_regex ~r/bot|crawl|spider|slurp|headless|lighthouse|pingdom|monitor|preview|facebookexternalhit|curl|wget|python|http/i

  @type visitor :: %{
          ip: String.t(),
          user_agent: String.t(),
          audience: :visitor | :member
        }

  def retention_days, do: @retention_days
  def report_days, do: @report_days
  def sections, do: @sections
  def apply_placements, do: @apply_placements
  def scroll_depths, do: @scroll_depths

  @doc "Whether a user agent looks like a person's browser."
  @spec browser?(term()) :: boolean()
  def browser?(user_agent) when is_binary(user_agent) and user_agent != "",
    do: not Regex.match?(@bot_regex, user_agent)

  def browser?(_), do: false

  @doc "`mobile`, `tablet` or `desktop`, from the user agent."
  def device(user_agent) when is_binary(user_agent) do
    cond do
      String.contains?(user_agent, ["iPad", "Tablet"]) -> "tablet"
      String.contains?(user_agent, ["Mobi", "Android", "iPhone"]) -> "mobile"
      true -> "desktop"
    end
  end

  @doc "Today's hash for a visitor."
  @spec visitor_hash(visitor(), Date.t()) :: binary()
  def visitor_hash(%{ip: ip, user_agent: user_agent}, %Date{} = day) do
    :hmac
    |> :crypto.mac(:sha256, salt_for(day), [ip, "|", user_agent])
    |> binary_part(0, 16)
  end

  defp salt_for(day) do
    case :persistent_term.get({__MODULE__, :salt}, nil) do
      {^day, salt} ->
        salt

      _ ->
        salt = fetch_or_create_salt(day)
        :persistent_term.put({__MODULE__, :salt}, {day, salt})
        salt
    end
  end

  # Every node ends up with the row that was inserted first.
  defp fetch_or_create_salt(day) do
    Repo.insert_all(
      DailySalt,
      [%{day: day, salt: :crypto.strong_rand_bytes(32)}],
      on_conflict: :nothing,
      conflict_target: :day
    )

    Repo.one!(from s in DailySalt, where: s.day == ^day, select: s.salt)
  end

  @doc """
  Records a page view. `view` needs `:id`, `:page` and `:path`, and may carry
  `:subject_id`, `:referrer_host`, `:utm_source`, `:utm_medium`,
  `:utm_campaign` and `:entry`. Recording the same `:id` again does nothing.
  """
  @spec record_view(visitor(), map()) :: :ok
  def record_view(visitor, view) do
    store_view(visitor, view)
    :ok
  end

  @doc """
  Like `record_view/2`, but says whether the view was stored: `{:ok, hash}`
  with the visitor hash it was stored under, or `:error`. The hash comes from
  the same day as the row, so progress can find the view even after midnight.
  """
  @spec store_view(visitor(), map()) :: {:ok, binary()} | :error
  def store_view(visitor, %{id: id, page: page, path: path} = view) do
    attempt("page view", fn ->
      day = ReportingPeriods.today()
      hash = visitor_hash(visitor, day)

      Repo.insert_all(
        PageView,
        [
          %{
            id: id,
            day: day,
            visitor_hash: hash,
            audience: visitor.audience,
            page: page,
            subject_id: view[:subject_id],
            path: truncate(path),
            referrer_host: truncate(view[:referrer_host]),
            utm_source: truncate(view[:utm_source]),
            utm_medium: truncate(view[:utm_medium]),
            utm_campaign: truncate(view[:utm_campaign]),
            entry: view[:entry] == true,
            device: device(visitor.user_agent),
            inserted_at: DateTime.utc_now()
          }
        ],
        on_conflict: :nothing,
        conflict_target: :id
      )

      hash
    end)
  end

  @doc """
  Today's hash for a visitor, or `:error` if the day's salt cannot be read.
  For progress on a view this process did not store itself.
  """
  @spec current_hash(visitor()) :: {:ok, binary()} | :error
  def current_hash(visitor) do
    attempt("visitor hash", fn ->
      visitor_hash(visitor, ReportingPeriods.today())
    end)
  end

  @doc """
  Raises how far down a view got and adds the sections it has seen. Only the
  visitor who made the view can change it: `visitor_hash` is the hash the view
  was stored with.
  """
  @spec record_progress(binary(), Ecto.UUID.t(), integer(), [String.t()]) ::
          :ok
  def record_progress(visitor_hash, view_id, scroll, sections)
      when is_binary(visitor_hash) do
    scroll = scroll |> max(0) |> min(100)
    sections = Enum.filter(sections, &(&1 in @sections))

    best_effort("scroll progress", fn ->
      from(v in PageView,
        where: v.id == ^view_id and v.visitor_hash == ^visitor_hash,
        update: [
          set: [
            max_scroll: fragment("GREATEST(?, ?)", v.max_scroll, ^scroll),
            sections:
              fragment(
                "ARRAY(SELECT DISTINCT unnest(? || ?::varchar[]))",
                v.sections,
                ^sections
              )
          ]
        ]
      )
      |> Repo.update_all([])
    end)
  end

  @doc """
  Records an action, such as `apply_click` with the button's placement, or
  `tickets_opened` for the event whose id is `subject_id`.
  """
  @spec record_action(visitor(), String.t(), String.t(), String.t() | nil) ::
          :ok
  def record_action(visitor, name, placement \\ "", subject_id \\ nil) do
    store_action(visitor, name, placement, subject_id)
    :ok
  end

  @doc "Like `record_action/4`, but returns `:error` if nothing was stored."
  @spec store_action(visitor(), String.t(), String.t(), String.t() | nil) ::
          :ok | :error
  def store_action(visitor, name, placement \\ "", subject_id \\ nil) do
    case attempt("action", fn ->
           day = ReportingPeriods.today()

           Repo.insert!(%Action{
             day: day,
             visitor_hash: visitor_hash(visitor, day),
             audience: visitor.audience,
             name: name,
             placement: placement,
             subject_id: subject_id
           })
         end) do
      {:ok, _action} -> :ok
      :error -> :error
    end
  end

  @doc """
  Views of one event or article for each day since it was first seen, split by
  audience, with the days in between filled in. Days older than
  `retention_days/0` come from the daily totals.
  """
  @spec daily_views(String.t(), String.t()) :: %{
          days: [%{date: Date.t(), member: integer(), visitor: integer()}],
          member: non_neg_integer(),
          visitor: non_neg_integer()
        }
  def daily_views(page, subject_id) do
    # A day is either raw or rolled up, never both.
    by_day =
      page
      |> daily_views_query(subject_id)
      |> Repo.all()
      |> Enum.reduce(%{}, fn %{day: day, audience: audience, count: count},
                             acc ->
        Map.update(
          acc,
          day,
          Map.put(%{member: 0, visitor: 0}, audience, count),
          &Map.update!(&1, audience, fn n -> n + count end)
        )
      end)

    days =
      case Map.keys(by_day) do
        [] ->
          []

        dates ->
          first = Enum.min(dates, Date)

          first
          |> Date.range(Enum.max([ReportingPeriods.today() | dates], Date))
          |> Enum.map(fn date ->
            Map.merge(%{date: date, member: 0, visitor: 0}, by_day[date] || %{})
          end)
      end

    %{
      days: days,
      member: days |> Enum.map(& &1.member) |> Enum.sum(),
      visitor: days |> Enum.map(& &1.visitor) |> Enum.sum()
    }
  end

  @doc """
  How many people looked at an event and how many of those opened its ticket
  modal, split by audience. Both count daily visitors, over the event's whole
  life.
  """
  @spec event_reach(String.t()) :: %{
          viewed: %{member: non_neg_integer(), visitor: non_neg_integer()},
          tickets_opened: %{
            member: non_neg_integer(),
            visitor: non_neg_integer()
          }
        }
  def event_reach(event_id) do
    %{
      viewed: sum_by_audience(Repo.all(event_reach_views_query(event_id))),
      tickets_opened:
        sum_by_audience(Repo.all(event_reach_opens_query(event_id)))
    }
  end

  defp daily_views_query(page, subject_id) do
    raw =
      from v in PageView,
        where: v.page == ^page and v.subject_id == ^subject_id,
        group_by: [v.day, v.audience],
        select: %{day: v.day, audience: v.audience, count: count(v.id)}

    rolled =
      from t in DailyTotal,
        where:
          t.metric == "views" and t.page == ^page and
            t.subject_id == ^subject_id,
        select: %{day: t.day, audience: t.audience, count: t.count}

    union_all(raw, ^rolled)
  end

  defp event_reach_views_query(event_id) do
    raw =
      from v in PageView,
        where: v.page == "event" and v.subject_id == ^event_id,
        group_by: [v.day, v.audience],
        select: %{
          audience: v.audience,
          count: count(v.visitor_hash, :distinct)
        }

    rolled =
      from t in DailyTotal,
        where:
          t.metric == "views" and t.page == "event" and
            t.subject_id == ^event_id,
        select: %{audience: t.audience, count: t.visitors}

    union_all(raw, ^rolled)
  end

  defp event_reach_opens_query(event_id) do
    raw =
      from a in Action,
        where: a.name == "tickets_opened" and a.subject_id == ^event_id,
        group_by: [a.day, a.audience],
        select: %{
          audience: a.audience,
          count: count(a.visitor_hash, :distinct)
        }

    rolled =
      from t in DailyTotal,
        where:
          t.metric == "action" and t.page == "event" and
            t.subject_id == ^event_id and t.dimension == "tickets_opened:",
        select: %{audience: t.audience, count: t.visitors}

    union_all(raw, ^rolled)
  end

  defp sum_by_audience(rows) do
    Enum.reduce(rows, %{member: 0, visitor: 0}, fn %{
                                                     audience: audience,
                                                     count: count
                                                   },
                                                   acc ->
      Map.update!(acc, audience, &(&1 + count))
    end)
  end

  @doc """
  Visits that came from newsletter editions, by edition id: the page views
  that landed through a link tagged with that edition, and how many of them
  were events and articles. Only raw rows from the last `retention_days/0`
  are read, so an edition's visits fade out after that, whether or not the
  nightly roll-up has run yet.
  """
  @spec campaign_visits([String.t()]) :: %{
          String.t() => %{
            visits: non_neg_integer(),
            events: non_neg_integer(),
            posts: non_neg_integer()
          }
        }
  def campaign_visits([]), do: %{}

  def campaign_visits(campaign_ids) do
    campaign_ids
    |> campaign_visits_query(
      Date.add(ReportingPeriods.today(), -@retention_days)
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {campaign, page, count}, acc ->
      Map.update(
        acc,
        campaign,
        campaign_row(page, count),
        &merge_campaign_row(&1, campaign_row(page, count))
      )
    end)
  end

  defp campaign_visits_query(campaign_ids, since) do
    from v in PageView,
      where:
        v.utm_campaign in ^campaign_ids and v.page in ["event", "post"] and
          v.day >= ^since,
      group_by: [v.utm_campaign, v.page],
      select: {v.utm_campaign, v.page, count(v.id)}
  end

  defp campaign_row(page, count) do
    %{
      visits: count,
      events: if(page == "event", do: count, else: 0),
      posts: if(page == "post", do: count, else: 0)
    }
  end

  defp merge_campaign_row(a, b),
    do: Map.merge(a, b, fn _key, x, y -> x + y end)

  @doc """
  Views of each of `subject_ids` over the last `report_days/0` days, split by
  audience. Ids without views are left out.
  """
  @spec view_counts(String.t(), [String.t()]) :: %{
          String.t() => %{
            member: non_neg_integer(),
            visitor: non_neg_integer()
          }
        }
  def view_counts(_page, []), do: %{}

  def view_counts(page, subject_ids) do
    page
    |> view_counts_query(subject_ids, report_start())
    |> Repo.all()
    |> Enum.reduce(%{}, fn {id, audience, count}, acc ->
      acc
      |> Map.put_new(id, %{member: 0, visitor: 0})
      |> put_in([id, audience], count)
    end)
  end

  defp view_counts_query(page, subject_ids, since) do
    from v in PageView,
      where:
        v.page == ^page and v.subject_id in ^subject_ids and v.day >= ^since,
      group_by: [v.subject_id, v.audience],
      select: {v.subject_id, v.audience, count(v.id)}
  end

  @doc """
  What the admin dashboard shows about people who were not signed in, over the
  last `report_days/0` days. Every figure but `:home_views` counts daily
  visitors.
  """
  @spec site_summary() :: map()
  def site_summary do
    since = report_start()
    stats = Repo.one!(visitor_stats_query(since))

    actions =
      since
      |> action_counts_query()
      |> Repo.all()

    submitted = action_total(actions, "application_submitted")

    %{
      visitors: stats.visitors,
      home_visitors: stats.home_visitors,
      home_views: stats.home_views,
      scroll: [
        {25, stats.scroll_25},
        {50, stats.scroll_50},
        {75, stats.scroll_75},
        {100, stats.scroll_100}
      ],
      sections: section_reach(home_query(since)),
      apply_placements:
        for(
          {"apply_click", placement, count} <- actions,
          placement not in [nil, ""],
          do: {placement, count}
        )
        |> Enum.sort_by(&elem(&1, 1), :desc),
      funnel: [
        visited: stats.visitors,
        apply_click: action_total(actions, "apply_click"),
        form_opened: stats.form_opened,
        about_you: step_count(actions, "1"),
        questions: step_count(actions, "2"),
        submitted: submitted
      ],
      applications: submitted,
      sources: sources(since)
    }
  end

  defp report_start,
    do: Date.add(ReportingPeriods.today(), -(@report_days - 1))

  defp visitor_views_query(since) do
    from v in PageView, where: v.audience == :visitor and v.day >= ^since
  end

  defp home_query(since) do
    from v in visitor_views_query(since), where: v.page == "home"
  end

  # One pass over the 30-day visitor rows: distinct people, home traffic,
  # apply-form opens, and the four home scroll depths. Depths are the same
  # integers as `@scroll_depths`.
  defp visitor_stats_query(since) do
    from v in visitor_views_query(since),
      select: %{
        visitors: count(v.visitor_hash, :distinct),
        home_visitors:
          count(v.visitor_hash, :distinct) |> filter(v.page == "home"),
        home_views: count(v.id) |> filter(v.page == "home"),
        form_opened:
          count(v.visitor_hash, :distinct) |> filter(v.page == "apply"),
        scroll_25:
          count(v.visitor_hash, :distinct)
          |> filter(v.page == "home" and v.max_scroll >= 25),
        scroll_50:
          count(v.visitor_hash, :distinct)
          |> filter(v.page == "home" and v.max_scroll >= 50),
        scroll_75:
          count(v.visitor_hash, :distinct)
          |> filter(v.page == "home" and v.max_scroll >= 75),
        scroll_100:
          count(v.visitor_hash, :distinct)
          |> filter(v.page == "home" and v.max_scroll >= 100)
      }
  end

  defp section_reach(home) do
    counts =
      from(v in home,
        inner_lateral_join:
          s in fragment("SELECT unnest(?) AS name", v.sections),
        on: true,
        group_by: s.name,
        select: {s.name, count(v.visitor_hash, :distinct)}
      )
      |> Repo.all()
      |> Map.new()

    for section <- @sections, count = counts[section], do: {section, count}
  end

  # `placement` is "" in the row that totals one action across placements.
  defp action_counts_query(since) do
    from a in Action,
      where: a.audience == :visitor and a.day >= ^since,
      group_by:
        fragment("GROUPING SETS ((?), (?, ?))", a.name, a.name, a.placement),
      select: {a.name, a.placement, count(a.visitor_hash, :distinct)}
  end

  # With GROUPING SETS the per-name total comes back with a nil placement.
  defp action_total(actions, name) do
    Enum.find_value(actions, 0, fn
      {^name, nil, count} -> count
      _ -> nil
    end)
  end

  defp step_count(actions, step) do
    Enum.find_value(actions, 0, fn
      {"application_step", ^step, count} -> count
      _ -> nil
    end)
  end

  # Each visitor is credited to where their first visit of the day came from.
  defp sources(since) do
    first_visits = first_visits_query(visitor_views_query(since))

    opened_tickets =
      from a in Action,
        where:
          a.audience == :visitor and a.name == "tickets_opened" and
            a.day >= ^since,
        distinct: true,
        select: %{visitor_hash: a.visitor_hash}

    started =
      from v in visitor_views_query(since),
        where: v.page == "apply",
        distinct: true,
        select: %{visitor_hash: v.visitor_hash}

    submitted =
      from a in Action,
        where: a.name == "application_submitted" and a.day >= ^since,
        distinct: true,
        select: %{visitor_hash: a.visitor_hash}

    from(f in subquery(first_visits),
      left_join: t in subquery(opened_tickets),
      on: t.visitor_hash == f.visitor_hash,
      left_join: st in subquery(started),
      on: st.visitor_hash == f.visitor_hash,
      left_join: s in subquery(submitted),
      on: s.visitor_hash == f.visitor_hash,
      group_by: [f.utm_source, f.referrer_host],
      select:
        {f.utm_source, f.referrer_host, count(f.visitor_hash),
         count(t.visitor_hash), count(st.visitor_hash), count(s.visitor_hash)}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {utm, referrer, visitors, tickets, started,
                            applications},
                           acc ->
      row = %{
        visitors: visitors,
        tickets: tickets,
        started: started,
        applications: applications
      }

      Map.update(
        acc,
        source_name(utm, referrer),
        row,
        &Map.merge(&1, row, fn _key, a, b -> a + b end)
      )
    end)
    |> Enum.map(fn {name, row} -> Map.put(row, :name, name) end)
    |> Enum.sort_by(&{-&1.visitors, &1.name})
    |> Enum.take(8)
  end

  # The first visit of each visitor's day that came from outside the site.
  defp first_visits_query(views) do
    from v in views,
      where: v.entry,
      distinct: v.visitor_hash,
      order_by: [v.visitor_hash, v.inserted_at],
      select: %{
        visitor_hash: v.visitor_hash,
        utm_source: v.utm_source,
        referrer_host: v.referrer_host
      }
  end

  @doc """
  Where people who looked at an event came from, and how many of each opened
  its ticket modal. Members and visitors are both counted. Only raw rows are
  read, so this covers `retention_days/0` days.
  """
  @spec event_sources(String.t()) :: [
          %{
            name: String.t(),
            viewers: non_neg_integer(),
            tickets_opened: non_neg_integer()
          }
        ]
  def event_sources(event_id) do
    event_id
    |> event_sources_query()
    |> Repo.all()
    |> Enum.reduce(%{}, fn {utm, referrer, viewers, opened}, acc ->
      row = %{viewers: viewers, tickets_opened: opened}

      Map.update(
        acc,
        source_name(utm, referrer),
        row,
        &Map.merge(&1, row, fn _key, a, b -> a + b end)
      )
    end)
    |> Enum.map(fn {name, row} -> Map.put(row, :name, name) end)
    |> Enum.sort_by(&{-&1.viewers, &1.name})
  end

  defp event_sources_query(event_id) do
    viewers =
      from v in PageView,
        where: v.page == "event" and v.subject_id == ^event_id,
        distinct: true,
        select: %{visitor_hash: v.visitor_hash}

    first_visits =
      first_visits_query(
        from v in PageView,
          where:
            v.visitor_hash in subquery(
              from(w in PageView,
                where: w.page == "event" and w.subject_id == ^event_id,
                select: w.visitor_hash
              )
            )
      )

    opened =
      from a in Action,
        where: a.name == "tickets_opened" and a.subject_id == ^event_id,
        distinct: true,
        select: %{visitor_hash: a.visitor_hash}

    from w in subquery(viewers),
      left_join: f in subquery(first_visits),
      on: f.visitor_hash == w.visitor_hash,
      left_join: o in subquery(opened),
      on: o.visitor_hash == w.visitor_hash,
      group_by: [f.utm_source, f.referrer_host],
      select:
        {f.utm_source, f.referrer_host, count(w.visitor_hash),
         count(o.visitor_hash)}
  end

  @known_sources [
    {"google", "Google"},
    {"bing", "Bing"},
    {"duckduckgo", "DuckDuckGo"},
    {"facebook", "Facebook"},
    {"instagram", "Instagram"},
    {"linkedin", "LinkedIn"},
    {"reddit", "Reddit"},
    {"partiful", "Partiful"},
    {"newsletter", "Newsletter"}
  ]

  @doc """
  Where a visit came from when the link was not tagged and the referrer may be
  missing: Instagram and Facebook open links in their own browsers, which say
  so in the user agent, and Facebook and Instagram add a click id to links
  leaving the app. `nil` if neither says.
  """
  @spec inferred_source(String.t() | nil, map()) :: String.t() | nil
  def inferred_source(user_agent, params) do
    app_source(user_agent) || click_id_source(params)
  end

  defp app_source(user_agent) when is_binary(user_agent) do
    cond do
      String.contains?(user_agent, "Instagram") -> "instagram"
      String.contains?(user_agent, ["FBAN", "FBAV", "FB_IAB"]) -> "facebook"
      true -> nil
    end
  end

  defp app_source(_), do: nil

  defp click_id_source(%{"igshid" => id}) when is_binary(id) and id != "",
    do: "instagram"

  defp click_id_source(%{"igsh" => id}) when is_binary(id) and id != "",
    do: "instagram"

  defp click_id_source(%{"fbclid" => id}) when is_binary(id) and id != "",
    do: "facebook"

  defp click_id_source(_), do: nil

  @doc """
  A readable source for a visit: the campaign tag if there is one, else the
  referring site.
  """
  def source_name(utm_source, referrer_host) do
    case utm_source || referrer_host do
      nil ->
        "Direct or unknown"

      raw ->
        host = raw |> String.downcase() |> String.replace_prefix("www.", "")
        labels = String.split(host, ".")

        Enum.find_value(@known_sources, host, fn {key, name} ->
          if key in labels, do: name
        end)
    end
  end

  @doc """
  Replaces every day older than `retention_days/0` with its counts, and
  deletes salts from before today.
  """
  @spec purge(Date.t()) :: :ok
  def purge(today \\ ReportingPeriods.today()) do
    cutoff = Date.add(today, -@retention_days)

    days =
      Repo.all(
        from v in PageView,
          where: v.day < ^cutoff,
          select: v.day,
          union: ^from(a in Action, where: a.day < ^cutoff, select: a.day)
      )

    Enum.each(days, &roll_up_day/1)

    Repo.delete_all(from s in DailySalt, where: s.day < ^today)
    :ok
  end

  # Writing the totals and dropping the raw rows commit together, so a rerun
  # cannot count a day twice.
  defp roll_up_day(day) do
    {:ok, _} =
      Repo.transaction(fn ->
        views = Repo.all(from v in PageView, where: v.day == ^day)
        actions = Repo.all(from a in Action, where: a.day == ^day)

        totals =
          day
          |> daily_totals(views, actions)
          |> Enum.map(&Map.put(&1, :id, Ecto.ULID.generate()))

        totals
        |> Enum.chunk_every(1_000)
        |> Enum.each(&Repo.insert_all(DailyTotal, &1))

        Repo.delete_all(from v in PageView, where: v.day == ^day)
        Repo.delete_all(from a in Action, where: a.day == ^day)
      end)
  end

  defp daily_totals(day, views, actions) do
    # A visitor is credited to the first place they arrived from that day, as
    # `sources/1` does.
    first_entries =
      views
      |> Enum.filter(& &1.entry)
      |> Enum.group_by(& &1.visitor_hash)
      |> Map.new(fn {_hash, entries} ->
        {Enum.min_by(entries, & &1.inserted_at, DateTime).id, true}
      end)

    view_rows =
      Enum.flat_map(views, fn v ->
        page = {v.page, v.subject_id}

        source =
          if first_entries[v.id],
            do: [
              {"source", {"", nil}, source_name(v.utm_source, v.referrer_host)}
            ],
            else: []

        sections = Enum.map(v.sections, &{"section", page, &1})

        scroll =
          for depth <- @scroll_depths, v.max_scroll >= depth do
            {"scroll", page, Integer.to_string(depth)}
          end

        [{"views", page, ""} | source ++ sections ++ scroll]
        |> Enum.map(&{&1, v.audience, v.visitor_hash})
      end)

    action_rows =
      Enum.map(actions, fn a ->
        page = if a.subject_id, do: {"event", a.subject_id}, else: {"", nil}

        {{"action", page, "#{a.name}:#{a.placement}"}, a.audience,
         a.visitor_hash}
      end)

    (view_rows ++ action_rows)
    |> Enum.group_by(
      fn {key, audience, _hash} -> {key, audience} end,
      fn {_key, _audience, hash} -> hash end
    )
    |> Enum.map(fn {{{metric, {page, subject_id}, dimension}, audience}, hashes} ->
      %{
        day: day,
        metric: metric,
        page: page,
        subject_id: subject_id,
        audience: audience,
        dimension: dimension,
        count: length(hashes),
        visitors: hashes |> Enum.uniq() |> length()
      }
    end)
  end

  defp best_effort(what, fun) do
    attempt(what, fun)
    :ok
  end

  # Analytics never breaks the page it counts: a failure is logged and `:error`
  # tells the caller nothing was stored.
  defp attempt(what, fun) do
    {:ok, fun.()}
  rescue
    error ->
      Ysc.Logging.warning("Could not record analytics #{what}", error: error)
      :error
  end

  defp truncate(nil), do: nil
  defp truncate(value), do: String.slice(value, 0, 255)

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    view_counts_query("event", [Fixtures.ulid()], Fixtures.today())
  end

  @doc false
  def ci_query_explain_actions_query do
    action_counts_query(Ysc.Ci.QueryExplain.Fixtures.today())
  end

  @doc false
  def ci_query_explain_event_sources_query do
    event_sources_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_campaign_query do
    campaign_visits_query(
      [Ysc.Ci.QueryExplain.Fixtures.ulid()],
      Ysc.Ci.QueryExplain.Fixtures.today()
    )
  end

  @doc false
  def ci_query_explain_visitor_stats_query do
    visitor_stats_query(Ysc.Ci.QueryExplain.Fixtures.today())
  end

  @doc false
  def ci_query_explain_daily_views_query do
    daily_views_query("event", Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_event_reach_views_query do
    event_reach_views_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_event_reach_opens_query do
    event_reach_opens_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
