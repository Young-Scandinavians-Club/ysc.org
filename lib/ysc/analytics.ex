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
  def record_view(visitor, %{id: id, page: page, path: path} = view) do
    best_effort("page view", fn ->
      day = ReportingPeriods.today()

      Repo.insert_all(
        PageView,
        [
          %{
            id: id,
            day: day,
            visitor_hash: visitor_hash(visitor, day),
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
    end)
  end

  @doc """
  Raises how far down a view got and adds the sections it has seen. Only the
  visitor who made the view can change it.
  """
  @spec record_progress(visitor(), Ecto.UUID.t(), integer(), [String.t()]) ::
          :ok
  def record_progress(visitor, view_id, scroll, sections) do
    scroll = scroll |> max(0) |> min(100)
    sections = Enum.filter(sections, &(&1 in @sections))

    best_effort("scroll progress", fn ->
      hash = visitor_hash(visitor, ReportingPeriods.today())

      from(v in PageView,
        where: v.id == ^view_id and v.visitor_hash == ^hash,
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

  @doc "Records an action, such as `apply_click` with the button's placement."
  @spec record_action(visitor(), String.t(), String.t()) :: :ok
  def record_action(visitor, name, placement \\ "") do
    best_effort("action", fn ->
      day = ReportingPeriods.today()

      Repo.insert!(%Action{
        day: day,
        visitor_hash: visitor_hash(visitor, day),
        audience: visitor.audience,
        name: name,
        placement: placement
      })
    end)
  end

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
    home = home_query(since)

    actions =
      since
      |> action_counts_query()
      |> Repo.all()

    submitted = action_total(actions, "application_submitted")

    %{
      visitors: count_visitors(visitor_views_query(since)),
      home_visitors: count_visitors(home),
      home_views: Repo.aggregate(home, :count, :id),
      scroll: scroll_reach(home),
      sections: section_reach(home),
      apply_placements:
        for(
          {"apply_click", placement, count} <- actions,
          placement not in [nil, ""],
          do: {placement, count}
        )
        |> Enum.sort_by(&elem(&1, 1), :desc),
      funnel: [
        visited: count_visitors(visitor_views_query(since)),
        apply_click: action_total(actions, "apply_click"),
        form_opened:
          count_visitors(
            from v in visitor_views_query(since), where: v.page == "apply"
          ),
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

  defp count_visitors(query) do
    Repo.one(from v in query, select: count(v.visitor_hash, :distinct))
  end

  defp scroll_reach(home) do
    Enum.map(@scroll_depths, fn depth ->
      {depth, count_visitors(from v in home, where: v.max_scroll >= ^depth)}
    end)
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
    first_visits =
      from v in visitor_views_query(since),
        where: v.entry,
        distinct: v.visitor_hash,
        order_by: [v.visitor_hash, v.inserted_at],
        select: %{
          visitor_hash: v.visitor_hash,
          utm_source: v.utm_source,
          referrer_host: v.referrer_host
        }

    submitted =
      from a in Action,
        where: a.name == "application_submitted" and a.day >= ^since,
        distinct: true,
        select: %{visitor_hash: a.visitor_hash}

    from(f in subquery(first_visits),
      left_join: s in subquery(submitted),
      on: s.visitor_hash == f.visitor_hash,
      group_by: [f.utm_source, f.referrer_host],
      select:
        {f.utm_source, f.referrer_host, count(f.visitor_hash),
         count(s.visitor_hash)}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {utm, referrer, visitors, applications}, acc ->
      Map.update(
        acc,
        source_name(utm, referrer),
        {visitors, applications},
        fn {v, a} -> {v + visitors, a + applications} end
      )
    end)
    |> Enum.map(fn {name, {visitors, applications}} ->
      %{name: name, visitors: visitors, applications: applications}
    end)
    |> Enum.sort_by(&{-&1.visitors, &1.name})
    |> Enum.take(8)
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
    view_rows =
      Enum.flat_map(views, fn v ->
        page = {v.page, v.subject_id}

        source =
          if v.entry,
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
        {{"action", {"", nil}, "#{a.name}:#{a.placement}"}, a.audience,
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
    fun.()
    :ok
  rescue
    error ->
      Ysc.Logging.warning("Could not record analytics #{what}", error: error)
      :ok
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
end
