defmodule YscWeb.AnalyticsTrackingTest do
  # Not async: the day's salt is one row shared by every test.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Analytics.{Action, PageView}
  alias Ysc.Repo

  @browser "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) Safari/605.1.15"

  setup %{conn: conn} do
    Ysc.DataCase.invalidate_shared_caches()
    %{conn: put_req_header(conn, "user-agent", @browser)}
  end

  defp report_view(view, selector, params \\ %{}) do
    params =
      Map.merge(
        %{"id" => Ecto.UUID.generate(), "entry" => true, "referrer" => ""},
        params
      )

    view |> element(selector) |> render_hook("analytics:view", params)
    params["id"]
  end

  describe "the public home page" do
    test "records where a visitor came from and what they did", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/?utm_source=facebook")

      id =
        report_view(view, "#analytics-home", %{
          "referrer" => "https://www.google.com/search?q=nordic+club"
        })

      hook = element(view, "#analytics-home")

      render_hook(hook, "analytics:progress", %{
        "id" => id,
        "scroll" => 50,
        "sections" => ["hero", "about"]
      })

      assert [stored] = Repo.all(PageView)
      assert stored.id == id
      assert stored.page == "home"
      assert stored.path == "/"
      assert stored.audience == :visitor
      assert stored.referrer_host == "google.com"
      assert stored.utm_source == "facebook"
      assert stored.entry
      assert stored.max_scroll == 50
      assert Enum.sort(stored.sections) == ["about", "hero"]

      assert Repo.all(Action) == []
    end

    test "knows a visit from the Instagram app although it sends no referrer",
         %{conn: conn} do
      conn =
        put_req_header(
          conn,
          "user-agent",
          "Mozilla/5.0 (iPhone) Mobile/15E148 Instagram 330.0.0"
        )

      {:ok, view, _html} = live(conn, ~p"/")
      report_view(view, "#analytics-home")

      assert [%{utm_source: "instagram", referrer_host: nil, entry: true}] =
               Repo.all(PageView)
    end

    test "keeps a known referrer instead of guessing from the in-app browser",
         %{conn: conn} do
      conn =
        put_req_header(
          conn,
          "user-agent",
          "Mozilla/5.0 (iPhone) Mobile/15E148 Instagram 330.0.0"
        )

      {:ok, view, _html} = live(conn, ~p"/")

      report_view(view, "#analytics-home", %{
        "referrer" => "https://www.google.com/"
      })

      assert [%{utm_source: nil, referrer_host: "google.com"}] =
               Repo.all(PageView)
    end

    test "ignores an empty click id", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/?fbclid=")
      report_view(view, "#analytics-home")

      assert [%{utm_source: nil}] = Repo.all(PageView)
    end

    test "a repeated report of a view keeps the hash it was stored with", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      id = report_view(view, "#analytics-home")

      state = :sys.get_state(view.pid)
      %{views: %{^id => first}} = state.socket.private.analytics

      report_view(view, "#analytics-home", %{"id" => id})

      %{views: %{^id => second}} =
        :sys.get_state(view.pid).socket.private.analytics

      assert first == second
    end

    test "reads a Facebook click id when nothing else says", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/?fbclid=abc")
      report_view(view, "#analytics-home")

      assert [%{utm_source: "facebook"}] = Repo.all(PageView)
    end

    test "remembers the hash a view was stored with for its progress", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")
      id = report_view(view, "#analytics-home")

      stored = Repo.get!(PageView, id)
      %{views: views} = :sys.get_state(view.pid).socket.private.analytics

      assert views[id] == stored.visitor_hash
    end

    test "does not treat a visit from the site itself as an arrival", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      report_view(view, "#analytics-home", %{
        "referrer" => "http://www.example.com/events"
      })

      assert [%{referrer_host: nil, entry: false}] = Repo.all(PageView)
    end

    test "tells the application which Apply button was used", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(
               view,
               ~s(#membership-apply-link[href="/users/register?from=home_pricing"])
             )

      assert has_element?(
               view,
               ~s(a[href="/users/register?from=header"])
             )

      assert has_element?(view, "[data-analytics-section=pricing]")
    end
  end

  describe "what the browser may report" do
    test "ignores a view without a valid id", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      hook = element(view, "#analytics-home")

      render_hook(hook, "analytics:view", %{"id" => "nope", "entry" => true})

      assert Repo.all(PageView) == []
    end

    test "ignores malformed progress and unknown events", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      id = report_view(view, "#analytics-home")
      hook = element(view, "#analytics-home")

      render_hook(hook, "analytics:progress", %{"id" => id, "scroll" => "far"})

      render_hook(hook, "analytics:progress", %{
        "id" => "nope",
        "scroll" => 5,
        "sections" => []
      })

      render_hook(hook, "analytics:click", %{"id" => id})

      assert %{max_scroll: 0, sections: []} = Repo.get!(PageView, id)
    end

    test "progress for a view the socket has forgotten still reaches it", %{
      conn: conn
    } do
      {:ok, first, _html} = live(conn, ~p"/")
      id = report_view(first, "#analytics-home")

      # A reconnected page is a new process that never saw the view.
      {:ok, second, _html} = live(conn, ~p"/")

      render_hook(element(second, "#analytics-home"), "analytics:progress", %{
        "id" => id,
        "scroll" => 50,
        "sections" => ["hero"]
      })

      assert %{max_scroll: 50, sections: ["hero"]} = Repo.get!(PageView, id)
    end

    test "stops listening to a page that reports too much", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      for _ <- 1..205, do: report_view(view, "#analytics-home")

      assert Repo.aggregate(PageView, :count) == 200
    end
  end

  describe "who is counted" do
    test "not bots", %{conn: conn} do
      conn = put_req_header(conn, "user-agent", "Googlebot/2.1")
      {:ok, view, _html} = live(conn, ~p"/")

      refute has_element?(view, "[phx-hook=Analytics]")
    end

    test "not staff", %{conn: conn} do
      for role <- [:admin, :volunteer] do
        conn = log_in_user(conn, user_fixture(%{role: role}))
        {:ok, view, _html} = live(conn, ~p"/news")

        refute has_element?(view, "[phx-hook=Analytics]")
      end
    end

    test "signed-in members, as members", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())
      {:ok, view, _html} = live(conn, ~p"/news")

      report_view(view, "#analytics-news")

      assert [%{audience: :member, page: "news"}] = Repo.all(PageView)
    end

    test "nothing is written before the browser reports", %{conn: conn} do
      {:ok, _view, _html} = live(conn, ~p"/")

      assert Repo.all(PageView) == []
    end
  end

  describe "events" do
    test "a view is tied to the event", %{conn: conn} do
      event = event_fixture()
      {:ok, view, _html} = live(conn, ~p"/events/#{event.id}")

      report_view(view, "#analytics-event-#{event.id}")

      assert [%{page: "event", subject_id: subject_id}] = Repo.all(PageView)
      assert subject_id == event.id
    end

    test "opening the ticket modal is counted for the event", %{conn: conn} do
      event = event_fixture()
      {:ok, _view, _html} = live(conn, ~p"/events/#{event.id}/tickets")

      assert [%{name: "tickets_opened", subject_id: subject_id}] =
               Repo.all(Action)

      assert subject_id == event.id
    end

    test "viewing the event without opening tickets records no action", %{
      conn: conn
    } do
      event = event_fixture()
      {:ok, _view, _html} = live(conn, ~p"/events/#{event.id}")

      assert Repo.all(Action) == []
    end

    test "a draft preview is not counted", %{conn: conn} do
      event = event_fixture(%{state: :draft})
      conn = log_in_user(conn, user_fixture(%{role: :admin}))
      {:ok, view, _html} = live(conn, ~p"/events/#{event.id}")

      refute has_element?(view, "[phx-hook=Analytics]")
    end
  end

  describe "the application page" do
    test "records the Apply button that led to it", %{conn: conn} do
      {:ok, _view, _html} = live(conn, ~p"/users/register?from=home_pricing")

      assert [%Action{name: "apply_click", placement: "home_pricing"}] =
               Repo.all(Action)
    end

    test "ignores an unknown button and a dead render", %{conn: conn} do
      {:ok, _view, _html} = live(conn, ~p"/users/register?from=made_up")
      _ = get(conn, ~p"/users/register?from=header")

      assert Repo.all(Action) == []
    end
  end

  test "the application records how far an applicant got", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/users/register")

    report_view(view, "#analytics-apply")
    render_click(view, "next-step")

    assert [%{page: "apply"}] = Repo.all(PageView)
    assert [%{name: "application_step", placement: "1"}] = Repo.all(Action)
  end

  describe "in the admin" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture(%{role: :admin}))}
    end

    test "the events list shows views by audience", %{conn: conn} do
      event = event_fixture()

      :ok =
        Ysc.Analytics.record_view(
          %{ip: "203.0.113.7", user_agent: @browser, audience: :visitor},
          %{
            id: Ecto.UUID.generate(),
            page: "event",
            path: "/events/#{event.id}",
            subject_id: event.id
          }
        )

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      assert render(view) =~ "0 members · 1 visitors"
    end

    test "the event statistics tab shows views and the ticket funnel", %{
      conn: conn
    } do
      event = event_fixture()
      visitor = %{ip: "203.0.113.7", user_agent: @browser, audience: :visitor}

      :ok =
        Ysc.Analytics.record_view(visitor, %{
          id: Ecto.UUID.generate(),
          page: "event",
          path: "/events/#{event.id}",
          subject_id: event.id
        })

      :ok = Ysc.Analytics.record_action(visitor, "tickets_opened", "", event.id)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view)

      assert has_element?(view, "#event-views-chart")
      assert has_element?(view, "#event-views-visitors", "1")
      assert has_element?(view, "#event-views-members", "0")
      assert has_element?(view, "#event-ticket-funnel")
    end

    test "a sent edition shows the visits its links brought", %{conn: conn} do
      admin =
        Ysc.Accounts.get_user_by_email(user_fixture(%{role: :admin}).email)

      {:ok, edition} =
        Ysc.Newsletter.create_edition(
          %{"title" => "Winter news", "subject" => "Hi", "status" => :sent},
          created_by_id: admin.id
        )

      {:ok, edition} =
        Ysc.Newsletter.update_edition(edition, %{
          "sent_at" => DateTime.utc_now(),
          "sent_count" => 10
        })

      :ok =
        Ysc.Analytics.record_view(
          %{ip: "203.0.113.7", user_agent: @browser, audience: :member},
          %{
            id: Ecto.UUID.generate(),
            page: "post",
            path: "/news/x",
            subject_id: Ecto.ULID.generate(),
            utm_campaign: edition.id
          }
        )

      {:ok, view, _html} = live(conn, ~p"/admin/newsletters")
      html = render_async(view, 5000)

      assert html =~ "1 visits to the site · 0 events · 1 articles"
    end

    test "the dashboard shows the website panel", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin")
      # The dashboard loads its data in a message to itself.
      _ = :sys.get_state(view.pid)

      assert has_element?(view, "#dashboard-website", "No visits counted yet.")
    end
  end
end
