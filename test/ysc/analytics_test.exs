defmodule Ysc.AnalyticsTest do
  # Not async: the day's salt is one row shared by every test.
  use Ysc.DataCase, async: false

  alias Ysc.Analytics
  alias Ysc.Analytics.{Action, DailySalt, DailyTotal, PageView}
  alias Ysc.ReportingPeriods

  @iphone "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Mobile/15E148"

  defp visitor(attrs \\ %{}) do
    Map.merge(
      %{ip: "203.0.113.7", user_agent: @iphone, audience: :visitor},
      attrs
    )
  end

  defp hash(visitor),
    do: Analytics.visitor_hash(visitor, ReportingPeriods.today())

  defp view(attrs \\ %{}) do
    Map.merge(
      %{id: Ecto.UUID.generate(), page: "home", path: "/", entry: true},
      attrs
    )
  end

  describe "visitor_hash/2" do
    test "is the same for a visitor within a day and different across days" do
      today = ReportingPeriods.today()

      assert Analytics.visitor_hash(visitor(), today) ==
               Analytics.visitor_hash(visitor(), today)

      refute Analytics.visitor_hash(visitor(), today) ==
               Analytics.visitor_hash(visitor(), Date.add(today, 1))
    end

    test "tells apart different addresses and browsers" do
      today = ReportingPeriods.today()
      hash = Analytics.visitor_hash(visitor(), today)

      refute hash ==
               Analytics.visitor_hash(visitor(%{ip: "203.0.113.8"}), today)

      refute hash ==
               Analytics.visitor_hash(visitor(%{user_agent: "Other"}), today)
    end
  end

  test "browser?/1 rejects bots and blank user agents" do
    assert Analytics.browser?(@iphone)

    refute Analytics.browser?("Mozilla/5.0 (compatible; Googlebot/2.1)")
    refute Analytics.browser?("Mozilla/5.0 HeadlessChrome/120.0")
    refute Analytics.browser?("curl/8.0")
    refute Analytics.browser?("")
    refute Analytics.browser?(nil)
  end

  test "source_name/2 prefers the campaign tag and tidies referrers" do
    assert Analytics.source_name("newsletter", "mail.google.com") ==
             "Newsletter"

    assert Analytics.source_name(nil, "www.google.se") == "Google"
    assert Analytics.source_name(nil, "l.facebook.com") == "Facebook"
    assert Analytics.source_name(nil, "sfgate.com") == "sfgate.com"
    assert Analytics.source_name(nil, nil) == "Direct or unknown"
  end

  describe "recording" do
    test "counts a view once however often it is reported" do
      view = view()

      :ok = Analytics.record_view(visitor(), view)
      :ok = Analytics.record_view(visitor(), view)

      assert [%PageView{audience: :visitor, device: "mobile", entry: true}] =
               Repo.all(PageView)
    end

    test "store_view/2 returns the hash the view was stored under" do
      view = view()

      assert {:ok, hash} = Analytics.store_view(visitor(), view)
      assert hash == hash(visitor())
      assert Repo.get!(PageView, view.id).visitor_hash == hash
    end

    test "store_action/4 and current_hash/1 report success" do
      assert :ok = Analytics.store_action(visitor(), "apply_click", "hero")
      assert {:ok, hash} = Analytics.current_hash(visitor())
      assert hash == hash(visitor())
      assert [%Action{name: "apply_click"}] = Repo.all(Action)
    end

    test "progress only goes up, merges sections and drops unknown ones" do
      view = view()
      :ok = Analytics.record_view(visitor(), view)

      :ok =
        Analytics.record_progress(hash(visitor()), view.id, 75, [
          "hero",
          "about"
        ])

      :ok =
        Analytics.record_progress(hash(visitor()), view.id, 25, [
          "about",
          "nonsense"
        ])

      stored = Repo.get!(PageView, view.id)
      assert stored.max_scroll == 75
      assert Enum.sort(stored.sections) == ["about", "hero"]
    end

    test "progress from another visitor changes nothing" do
      view = view()
      :ok = Analytics.record_view(visitor(), view)

      :ok =
        Analytics.record_progress(
          hash(visitor(%{ip: "198.51.100.1"})),
          view.id,
          100,
          ["pricing"]
        )

      assert %{max_scroll: 0, sections: []} = Repo.get!(PageView, view.id)
    end

    test "view_counts/2 splits members from visitors" do
      event_id = Ecto.ULID.generate()
      attrs = %{page: "event", path: "/events/x", subject_id: event_id}

      :ok = Analytics.record_view(visitor(), view(attrs))
      :ok = Analytics.record_view(visitor(), view(attrs))

      :ok =
        Analytics.record_view(visitor(%{audience: :member}), view(attrs))

      assert Analytics.view_counts("event", [event_id]) == %{
               event_id => %{member: 1, visitor: 2}
             }

      assert Analytics.view_counts("post", [event_id]) == %{}
      assert Analytics.view_counts("event", []) == %{}
    end
  end

  describe "events and newsletters" do
    test "daily_views/2 fills the days in and joins rolled-up days to raw ones" do
      today = ReportingPeriods.today()
      old = Date.add(today, -(Analytics.retention_days() + 5))
      event_id = Ecto.ULID.generate()
      attrs = %{page: "event", path: "/events/x", subject_id: event_id}

      assert %{days: [], member: 0, visitor: 0} =
               Analytics.daily_views("event", event_id)

      Repo.insert!(%DailyTotal{
        day: old,
        metric: "views",
        page: "event",
        subject_id: event_id,
        audience: :visitor,
        dimension: "",
        count: 4,
        visitors: 3
      })

      :ok = Analytics.record_view(visitor(), view(attrs))
      :ok = Analytics.record_view(visitor(%{audience: :member}), view(attrs))

      traffic = Analytics.daily_views("event", event_id)

      assert %{member: 1, visitor: 5} = traffic
      assert List.first(traffic.days) == %{date: old, member: 0, visitor: 4}
      assert List.last(traffic.days) == %{date: today, member: 1, visitor: 1}
      assert length(traffic.days) == Analytics.retention_days() + 6
    end

    test "event_reach/1 counts daily visitors who viewed and opened tickets" do
      event_id = Ecto.ULID.generate()
      attrs = %{page: "event", path: "/events/x", subject_id: event_id}

      for _ <- 1..3, do: :ok = Analytics.record_view(visitor(), view(attrs))
      :ok = Analytics.record_view(visitor(%{ip: "203.0.113.9"}), view(attrs))

      :ok = Analytics.record_action(visitor(), "tickets_opened", "", event_id)
      :ok = Analytics.record_action(visitor(), "tickets_opened", "", event_id)

      :ok =
        Analytics.record_action(
          visitor(),
          "tickets_opened",
          "",
          Ecto.ULID.generate()
        )

      assert %{
               viewed: %{visitor: 2, member: 0},
               tickets_opened: %{visitor: 1, member: 0}
             } = Analytics.event_reach(event_id)
    end

    test "campaign_visits/1 counts visits that arrived through an edition" do
      edition_id = Ecto.ULID.generate()
      tagged = %{utm_campaign: edition_id}

      :ok =
        Analytics.record_view(
          visitor(),
          view(Map.merge(tagged, %{page: "event"}))
        )

      :ok =
        Analytics.record_view(
          visitor(),
          view(Map.merge(tagged, %{page: "post"}))
        )

      :ok =
        Analytics.record_view(
          visitor(),
          view(Map.merge(tagged, %{page: "post"}))
        )

      :ok = Analytics.record_view(visitor(), view(%{page: "event"}))

      :ok =
        Analytics.record_view(
          visitor(),
          view(%{utm_campaign: "other", page: "post"})
        )

      assert Analytics.campaign_visits([edition_id]) == %{
               edition_id => %{visits: 3, events: 1, posts: 2}
             }

      assert Analytics.campaign_visits([]) == %{}
    end

    test "campaign_visits/1 ignores rows older than the retention window" do
      edition_id = Ecto.ULID.generate()
      old = view(%{utm_campaign: edition_id, page: "event"})

      :ok = Analytics.record_view(visitor(), old)

      :ok =
        Analytics.record_view(
          visitor(),
          view(%{utm_campaign: edition_id, page: "post"})
        )

      too_old =
        Date.add(ReportingPeriods.today(), -(Analytics.retention_days() + 1))

      Repo.update_all(from(v in PageView, where: v.id == ^old.id),
        set: [day: too_old]
      )

      assert Analytics.campaign_visits([edition_id]) == %{
               edition_id => %{visits: 1, events: 0, posts: 1}
             }
    end
  end

  describe "sources" do
    test "inferred_source/2 reads the in-app browsers and click ids" do
      instagram = "Mozilla/5.0 (iPhone) Mobile/15E148 Instagram 330.0.0"
      facebook = "Mozilla/5.0 (iPhone) Mobile [FBAN/FBIOS;FBAV/450.0]"

      assert Analytics.inferred_source(instagram, %{}) == "instagram"
      assert Analytics.inferred_source(facebook, %{}) == "facebook"
      assert Analytics.inferred_source(@iphone, %{}) == nil

      assert Analytics.inferred_source(@iphone, %{"fbclid" => "x"}) ==
               "facebook"

      assert Analytics.inferred_source(@iphone, %{"igshid" => "x"}) ==
               "instagram"

      # The app says more than a click id Meta added to an ad link.
      assert Analytics.inferred_source(instagram, %{"fbclid" => "x"}) ==
               "instagram"

      assert Analytics.inferred_source(nil, %{}) == nil
    end

    test "inferred_source/2 ignores empty click ids" do
      assert Analytics.inferred_source(@iphone, %{"fbclid" => ""}) == nil

      assert Analytics.inferred_source(@iphone, %{
               "igshid" => "",
               "fbclid" => "x"
             }) == "facebook"
    end

    test "event_sources/1 follows a viewer back to where their day began" do
      event_id = Ecto.ULID.generate()
      event = %{page: "event", path: "/events/x", subject_id: event_id}

      partiful = visitor(%{ip: "198.51.100.1"})
      direct = visitor(%{ip: "198.51.100.2"})
      member = visitor(%{ip: "198.51.100.3", audience: :member})

      :ok =
        Analytics.record_view(partiful, view(%{referrer_host: "partiful.com"}))

      :ok =
        Analytics.record_view(partiful, view(Map.merge(event, %{entry: false})))

      :ok = Analytics.record_action(partiful, "tickets_opened", "", event_id)

      :ok = Analytics.record_view(direct, view(event))

      :ok =
        Analytics.record_view(
          member,
          view(Map.merge(event, %{utm_source: "instagram"}))
        )

      assert Analytics.event_sources(event_id) == [
               %{name: "Direct or unknown", viewers: 1, tickets_opened: 0},
               %{name: "Instagram", viewers: 1, tickets_opened: 0},
               %{name: "Partiful", viewers: 1, tickets_opened: 1}
             ]
    end
  end

  describe "site_summary/0" do
    test "credits sources and counts each funnel step per daily visitor" do
      applicant = visitor()
      browser = visitor(%{ip: "198.51.100.2"})
      member = visitor(%{ip: "198.51.100.3", audience: :member})

      home = view(%{referrer_host: "google.com"})
      :ok = Analytics.record_view(applicant, home)

      :ok =
        Analytics.record_progress(hash(applicant), home.id, 75, [
          "hero",
          "pricing"
        ])

      :ok = Analytics.record_action(applicant, "apply_click", "home_pricing")
      :ok = Analytics.record_action(applicant, "apply_click", "header")

      :ok =
        Analytics.record_view(
          applicant,
          view(%{page: "apply", path: "/users/register", entry: false})
        )

      :ok = Analytics.record_action(applicant, "application_step", "1")
      :ok = Analytics.record_action(applicant, "application_submitted")

      :ok = Analytics.record_view(browser, view(%{utm_source: "newsletter"}))

      :ok =
        Analytics.record_action(
          browser,
          "tickets_opened",
          "",
          Ecto.ULID.generate()
        )

      :ok = Analytics.record_view(member, view())

      summary = Analytics.site_summary()

      assert summary.visitors == 2
      assert summary.home_visitors == 2
      assert summary.home_views == 2
      assert summary.applications == 1

      assert summary.funnel == [
               visited: 2,
               apply_click: 1,
               form_opened: 1,
               about_you: 1,
               questions: 0,
               submitted: 1
             ]

      assert Enum.sort(summary.apply_placements) == [
               {"header", 1},
               {"home_pricing", 1}
             ]

      assert summary.sections == [{"hero", 1}, {"pricing", 1}]
      assert summary.scroll == [{25, 1}, {50, 1}, {75, 1}, {100, 0}]

      assert summary.sources == [
               %{
                 name: "Google",
                 visitors: 1,
                 tickets: 0,
                 started: 1,
                 applications: 1
               },
               %{
                 name: "Newsletter",
                 visitors: 1,
                 tickets: 1,
                 started: 0,
                 applications: 0
               }
             ]
    end

    test "returns zeros when nothing has been counted yet" do
      summary = Analytics.site_summary()

      assert summary.visitors == 0
      assert summary.home_visitors == 0
      assert summary.home_views == 0
      assert summary.applications == 0
      assert summary.sections == []
      assert summary.scroll == [{25, 0}, {50, 0}, {75, 0}, {100, 0}]

      assert summary.funnel == [
               visited: 0,
               apply_click: 0,
               form_opened: 0,
               about_you: 0,
               questions: 0,
               submitted: 0
             ]
    end
  end

  describe "rolling up sources" do
    test "credits a visitor to the first place they arrived from that day" do
      old =
        Date.add(ReportingPeriods.today(), -(Analytics.retention_days() + 1))

      now = DateTime.utc_now()

      row = fn referrer, seconds_ago, entry ->
        Repo.insert!(%PageView{
          id: Ecto.UUID.generate(),
          day: old,
          visitor_hash: <<7>>,
          audience: :visitor,
          page: "home",
          path: "/",
          referrer_host: referrer,
          device: "desktop",
          max_scroll: 0,
          sections: [],
          entry: entry,
          inserted_at: DateTime.add(now, -seconds_ago)
        })
      end

      row.("google.com", 600, true)
      row.("mail.example.com", 300, true)
      row.(nil, 100, false)

      :ok = Analytics.purge()

      sources =
        Repo.all(
          from t in DailyTotal,
            where: t.day == ^old and t.metric == "source",
            select: {t.dimension, t.visitors}
        )

      assert sources == [{"Google", 1}]
    end
  end

  describe "Ysc.Analytics.RetentionWorker" do
    test "rolls up old days when it runs" do
      old =
        Date.add(ReportingPeriods.today(), -(Analytics.retention_days() + 1))

      Repo.insert!(%DailySalt{day: old, salt: <<2>>})

      assert :ok = Ysc.Analytics.RetentionWorker.perform(%Oban.Job{})

      refute Repo.get(DailySalt, old)
    end
  end

  describe "purge/1" do
    test "keeps counts for old days and drops their rows and old salts" do
      today = ReportingPeriods.today()
      old = Date.add(today, -(Analytics.retention_days() + 1))
      event_id = Ecto.ULID.generate()

      for _ <- 1..2 do
        Repo.insert!(%PageView{
          id: Ecto.UUID.generate(),
          day: old,
          visitor_hash: <<1>>,
          audience: :visitor,
          page: "event",
          subject_id: event_id,
          path: "/events/x",
          device: "desktop",
          max_scroll: 50,
          sections: [],
          entry: false
        })
      end

      Repo.insert!(%Action{
        day: old,
        visitor_hash: <<1>>,
        audience: :visitor,
        name: "apply_click",
        placement: "header"
      })

      Repo.insert!(%Action{
        day: old,
        visitor_hash: <<1>>,
        audience: :visitor,
        name: "tickets_opened",
        subject_id: event_id
      })

      Repo.insert!(%DailySalt{day: old, salt: <<2>>})
      :ok = Analytics.record_view(visitor(), view())

      :ok = Analytics.purge()
      :ok = Analytics.purge()

      assert [%PageView{day: ^today}] = Repo.all(PageView)
      assert Repo.all(Action) == []
      refute Repo.get(DailySalt, old)

      totals = Repo.all(from t in DailyTotal, where: t.day == ^old)

      assert [%{count: 2, visitors: 1, subject_id: ^event_id}] =
               Enum.filter(totals, &(&1.metric == "views"))

      assert ["25", "50"] =
               totals
               |> Enum.filter(&(&1.metric == "scroll"))
               |> Enum.map(& &1.dimension)
               |> Enum.sort()

      assert [%{dimension: "apply_click:header", count: 1}] =
               Enum.filter(
                 totals,
                 &(&1.metric == "action" and &1.dimension =~ "apply")
               )

      assert %{page: "event", subject_id: ^event_id, visitors: 1} =
               Enum.find(totals, &(&1.dimension == "tickets_opened:"))

      assert %{tickets_opened: %{visitor: 1}} = Analytics.event_reach(event_id)
    end
  end
end
