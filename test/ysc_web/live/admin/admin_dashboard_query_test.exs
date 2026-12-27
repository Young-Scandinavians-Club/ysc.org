defmodule YscWeb.AdminDashboardQueryTest do
  @moduledoc """
  Query-count assertions for admin dashboard pending-application preview loading.
  """
  use YscWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.ScanningFixtures

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Repo

  describe "pending application preview queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard preview loads at most three pending users with a window count",
         %{conn: conn} do
      Repo.update_all(from(u in User, where: u.state == :pending_approval),
        set: [state: :active]
      )

      for idx <- 1..5 do
        user_fixture(%{
          state: :pending_approval,
          first_name: "Preview",
          last_name: "Applicant#{idx}",
          email: "preview-applicant-#{idx}@example.com"
        })
      end

      assert Accounts.count_pending_approval_users() == 5

      {html, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          patterns: [
            pending_users:
              ~r/FROM "users" AS u0 WHERE \(u0\."state" = 'pending_approval'\)/i,
            pending_count_only:
              ~r/SELECT count\(u0\."id"\) FROM "users" AS u0 WHERE \(u0\."state" = 'pending_approval'\)/i,
            window_count: ~r/count\(u0\."id"\) OVER \(\)/i
          ]
        )

      # One LIMIT 3 list query; the badge count is count(*) OVER().
      assert counts.pending_users == 1
      assert counts.pending_count_only == 0
      assert counts.window_count == 1

      assert html =~ "5 pending"
      assert html =~ "Preview Applicant1"
      refute html =~ "Preview Applicant5"
    end
  end

  describe "check-in session queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard check-in links omit session name and operator columns", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Dash Slim Check-in #{System.unique_integer([:positive])}",
          start_date:
            DateTime.add(DateTime.utc_now(), 2, :day)
            |> DateTime.truncate(:second),
          end_date:
            DateTime.add(DateTime.utc_now(), 3, :day)
            |> DateTime.truncate(:second)
        })

      session = event_membership_session_fixture(event, admin)

      {html, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern:
            ~r/FROM "scan_sessions".*s0\."name"|s0\."name".*FROM "scan_sessions"/is
        )

      assert html =~ event.title

      assert html =~
               ~s|href="/admin/membership-check-in/#{session.id}"|

      assert fat_cols == 0
    end
  end

  describe "property stats queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard property stats use a single grouped bookings query", %{
      conn: conn
    } do
      bookings_pattern = ~r/FROM "bookings" AS b0.*GROUP BY b0\."property"/i

      {_result, bookings_query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: bookings_pattern
        )

      assert bookings_query_count == 1
    end
  end

  describe "application statistics queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard application statistics use a single filtered count query",
         %{
           conn: conn
         } do
      pattern = ~r/count\(u0\."id"\) FILTER \(WHERE u0\."inserted_at"/i

      {_result, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: pattern
        )

      assert query_count == 1
    end
  end

  describe "newsletter dashboard counts" do
    test "admin dashboard subscriber stats use a single filtered count query",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      conn = log_in_user(conn, admin)

      pattern =
        ~r/SELECT[\s\S]*FILTER \(WHERE[\s\S]*FROM "newsletter_subscribers"/i

      {_result, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: pattern
        )

      assert query_count == 1
    end

    test "volunteer dashboard edition stats use a single filtered count query",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)

      pattern =
        ~r/SELECT[\s\S]*FILTER \(WHERE[\s\S]*FROM "newsletter_editions"/i

      {_result, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: pattern
        )

      assert query_count == 1
    end

    test "volunteer dashboard post stats use a single filtered count query",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)

      pattern =
        ~r/count\(p0\."id"\) FILTER \(WHERE NOT \(p0\."published_on" IS NULL\)\)/i

      {_result, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: pattern
        )

      assert query_count == 1
    end
  end

  describe "revenue aggregation queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard revenue uses grouped SUM queries instead of loading rows",
         %{conn: conn} do
      grouped_pattern =
        ~r/FROM "ledger_entries" AS l0[\s\S]*GROUP BY/i

      row_pattern =
        ~r/SELECT l0\."account_id", ABS\(\(l0\."amount"\)\.amount\)/i

      {_result, grouped_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: grouped_pattern
        )

      {_result, row_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: row_pattern
        )

      # One period-totals aggregate plus one daily sparkline aggregate.
      assert grouped_count == 2
      assert row_count == 0
    end
  end

  describe "admin magic search queries" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "typing in magic search does not SELECT password hashes or event HTML",
         %{conn: conn} do
      organizer =
        user_fixture(%{first_name: "MagicOrg", last_name: "Host"})

      event =
        event_fixture(%{
          title: "MagicSearchToastEvent XYZ",
          organizer_id: organizer.id,
          raw_details: "<p>toast body that dashboard search must not load</p>",
          rendered_details:
            "<p>toast body that dashboard search must not load</p>"
        })

      {:ok, view, _html} = live(conn, ~p"/admin")

      {_html, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            view
            |> form("#admin-search-admin-search-form", %{
              "query" => "MagicSearchToastEvent"
            })
            |> render_change()
          end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self(), view.pid]
        )

      {_html, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            view
            |> form("#admin-search-admin-search-form", %{
              "query" => "MagicSearchToastEvent"
            })
            |> render_change()
          end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self(), view.pid]
        )

      html =
        view
        |> form("#admin-search-admin-search-form", %{
          "query" => "MagicSearchToastEvent"
        })
        |> render_change()

      assert html =~ event.title
      assert html =~ "MagicOrg Host"
      refute html =~ "toast body that dashboard search must not load"
      assert password_cols == 0
      assert html_cols == 0
    end
  end

  describe "recent discussion comments" do
    setup %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "dashboard comments omit post raw_body and still show author names", %{
      conn: conn,
      admin: admin
    } do
      marker = "dash-#{System.unique_integer([:positive])}"

      {:ok, post} =
        Ysc.Posts.create_post(
          %{
            "title" => "Dashboard #{marker}",
            "body" => "<p>secret toast #{marker}</p>",
            "url_name" => "dash-comments-#{marker}",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          admin
        )

      commenter =
        user_fixture(%{first_name: "Dash", last_name: "Commenter#{marker}"})

      Ysc.Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Please review #{marker}"},
        commenter
      )

      {html, raw_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, view, _html} = live(conn, ~p"/admin")
            render_async(view)
            render(view)
          end,
          pattern: ~r/FROM "posts".*raw_body|raw_body.*FROM "posts"/is
        )

      assert html =~ "Dashboard #{marker}"
      assert html =~ "Please review #{marker}"
      assert html =~ "Dash Commenter#{marker}"
      refute html =~ "secret toast #{marker}"
      assert raw_cols == 0
    end
  end
end
