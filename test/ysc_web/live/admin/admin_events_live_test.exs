defmodule YscWeb.AdminEventsLiveTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.ScanningFixtures

  alias Ysc.Events

  defp create_admin(%{conn: conn}) do
    user = user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), admin: user}
  end

  describe "Admin Events" do
    setup [:create_admin]

    test "lists events", %{conn: conn, admin: admin} do
      event =
        event_fixture(%{title: "Grand Viking Feast", organizer_id: admin.id})

      {:ok, view, html} = live(conn, ~p"/admin/events")
      assert html =~ "Events"
      assert html =~ "Grand Viking Feast"
      assert has_element?(view, "#admin-events-mobile")
      assert has_element?(view, "#admin-event-card-#{event.id}")
      assert has_element?(view, "#admin-event-card-#{event.id}-state")
      assert has_element?(view, "#admin-event-row-#{event.id}-state")
      assert has_element?(view, "#admin-help-link-events-create")
    end

    test "shows the result count and removable filter chips", %{
      conn: conn,
      admin: admin
    } do
      event_fixture(%{
        title: "Chip Event #{System.unique_integer([:positive])}",
        organizer_id: admin.id
      })

      url =
        "/admin/events?tab=all&filters[0][field]=state&filters[0][op]=in&" <>
          "filters[0][value][]=published&filters[0][value][]=draft"

      {:ok, view, _html} = live(conn, url)

      assert has_element?(view, "#admin-events-summary-count")

      assert has_element?(
               view,
               "#admin-events-summary-chip-state-published",
               "Published"
             )

      assert has_element?(view, "#admin-events-summary-chip-state-draft")
      assert has_element?(view, "#admin-events-summary-clear")

      view
      |> element("#admin-events-summary-chip-state-published")
      |> render_click()

      assert_patch(view)
      refute has_element?(view, "#admin-events-summary-chip-state-published")
      assert has_element?(view, "#admin-events-summary-chip-state-draft")

      view
      |> element("#admin-events-summary-clear")
      |> render_click()

      assert_patch(view)
      refute has_element?(view, "#admin-events-summary-clear")
    end

    test "creator filter chip shows the name on first load, not the id", %{
      conn: conn
    } do
      organizer = user_fixture(%{first_name: "Selma", last_name: "Lagerlof"})

      event_fixture(%{
        title: "Named Chip #{System.unique_integer([:positive])}",
        organizer_id: organizer.id
      })

      url =
        "/admin/events?tab=all&filters[0][field]=organizer_id&filters[0][op]=in&" <>
          "filters[0][value][]=#{organizer.id}"

      {:ok, view, _html} = live(conn, url)

      assert has_element?(
               view,
               "#admin-events-summary-chip-organizer_id-#{organizer.id}",
               "Selma"
             )

      refute has_element?(
               view,
               "#admin-events-summary-chip-organizer_id-#{organizer.id}",
               organizer.id
             )
    end

    test "deleting a draft lowers the result count", %{conn: conn, admin: admin} do
      event =
        event_fixture(%{
          title: "Delete Count #{System.unique_integer([:positive])}",
          organizer_id: admin.id,
          state: :draft
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events?tab=drafts")
      before_count = view |> element("#admin-events-summary-count") |> render()

      render_click(view, "delete-event", %{"id" => event.id})

      after_count = view |> element("#admin-events-summary-count") |> render()
      refute before_count == after_count
    end

    test "event rows show the organizer as an avatar chip", %{conn: conn} do
      organizer = user_fixture(%{first_name: "Astrid", last_name: "Lindgren"})

      event =
        event_fixture(%{
          title: "Chip Row #{System.unique_integer([:positive])}",
          organizer_id: organizer.id
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      assert has_element?(
               view,
               "#admin_events_list [data-admin-user-chip=user]",
               "Astrid Lindgren"
             )

      assert has_element?(view, "#admin-event-card-#{event.id}")
    end

    test "lists events still show organizer name after slim organizer load", %{
      conn: conn
    } do
      organizer =
        user_fixture(%{first_name: "Astrid", last_name: "Lindgren"})

      title = "Organizer Slim #{System.unique_integer([:positive])}"

      event =
        event_fixture(%{title: title, organizer_id: organizer.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      assert has_element?(view, "#admin-event-card-#{event.id}", title)

      assert has_element?(
               view,
               "#admin-event-card-#{event.id}",
               "Astrid Lindgren"
             )

      assert has_element?(view, "#admin_events_list", title)
      assert has_element?(view, "#admin_events_list", "Astrid Lindgren")
    end

    test "renders date range filter inputs", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/admin/events")
      render_async(view, 5000)

      assert has_element?(view, "#filter-events-date-from")
      assert has_element?(view, "#filter-events-date-to")
    end

    test "date range filter patches URL with date_from, date_to, and tab", %{
      conn: conn
    } do
      {:ok, view, _} = live(conn, ~p"/admin/events")
      render_async(view, 5000)

      view
      |> form("#events-filter-form", %{
        date_from: "2026-01-01",
        date_to: "2026-03-31"
      })
      |> render_change()

      path = assert_patch(view)
      assert path =~ "date_from=2026-01-01"
      assert path =~ "date_to=2026-03-31"
      assert path =~ "tab=upcoming"
    end

    test "navigates to new event page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/events")

      view
      |> element(~s|a[href="/admin/events/new"]|)
      |> render_click()

      assert_redirected(view, ~p"/admin/events/new")
    end

    test "navigates to QR scanner", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/events")

      view
      |> element(~s|a[href="/admin/scanner"]|)
      |> render_click()

      assert_redirected(view, ~p"/admin/scanner")
    end

    test "navigates to edit event page", %{conn: conn, admin: admin} do
      event = event_fixture(%{title: "Edit Me", organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      view
      |> element("#admin_events_list a[href*=\"#{event.id}/edit\"]")
      |> render_click()

      assert_redirected(view, ~p"/admin/events/#{event.id}/edit")
    end

    test "patch switches to drafts tab", %{conn: conn, admin: admin} do
      draft_title = "Draft Only #{System.unique_integer([:positive])}"

      {:ok, _} =
        %Events.Event{}
        |> Events.Event.changeset(%{
          title: draft_title,
          description: "Draft description",
          state: :draft,
          organizer_id: admin.id,
          published_at: nil,
          start_date:
            DateTime.add(DateTime.utc_now(), 5, :day)
            |> DateTime.truncate(:second),
          end_date:
            DateTime.add(DateTime.utc_now(), 6, :day)
            |> DateTime.truncate(:second),
          max_attendees: 50
        })
        |> Ysc.Repo.insert()

      {:ok, _view, html} = live(conn, ~p"/admin/events?tab=drafts")
      assert html =~ draft_title
    end

    test "patch switches to past tab", %{conn: conn, admin: admin} do
      past_title = "Past Tab Event #{System.unique_integer([:positive])}"

      event_fixture(%{
        title: past_title,
        organizer_id: admin.id,
        start_date: DateTime.add(DateTime.utc_now(), -3, :day),
        end_date: DateTime.add(DateTime.utc_now(), -2, :day),
        state: :published
      })

      {:ok, view, _html} = live(conn, ~p"/admin/events?tab=past")
      html = render(view)
      assert html =~ past_title
    end

    test "search patches URL with title filter", %{conn: conn, admin: admin} do
      event_fixture(%{title: "UniqueSearchXYZ", organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      _html =
        view
        |> form("#events-search-form", %{q: "UniqueSearchXYZ"})
        |> render_submit()

      assert_patch(
        view,
        ~p"/admin/events?filters[0][field]=title&filters[0][op]=ilike&filters[0][value]=UniqueSearchXYZ&tab=upcoming"
      )
    end

    test "invalid flop params redirect to default events list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/events")

      render_patch(view, ~p"/admin/events?order_by=not_a_real_field")

      assert_patched(view, ~p"/admin/events")
    end

    test "renders pagination on the desktop table when results span pages", %{
      conn: conn,
      admin: admin
    } do
      # default_limit is 50, so 51 events forces a second page.
      for i <- 1..51 do
        event_fixture(%{title: "Paged Event #{i}", organizer_id: admin.id})
      end

      {:ok, view, _html} = live(conn, ~p"/admin/events")
      render_async(view, 5000)

      # The pagination nav must render inside the desktop-only table
      # container. The mobile list is `md:hidden`, so a nav that only lives
      # there is invisible on desktop.
      assert has_element?(
               view,
               "div.hidden.md\\:block nav[aria-label='Pagination'] a[aria-label='Go to page 2']"
             )
    end

    test "check-in link joins open membership session for the event", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{title: "Check-in Join Test", organizer_id: admin.id})

      session = event_membership_session_fixture(event, admin)

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      assert has_element?(
               view,
               "#event-actions-dt-#{event.id}-check-in[href='/admin/membership-check-in/#{session.id}']"
             )

      refute has_element?(
               view,
               "#event-actions-dt-#{event.id}-check-in[href='/admin/events/#{event.id}/check-in']"
             )
    end

    test "check-in link uses ticket desk when no open session exists", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{title: "Check-in Default Test", organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      assert has_element?(
               view,
               "#event-actions-dt-#{event.id}-check-in[href='/admin/events/#{event.id}/check-in']"
             )
    end

    test "copy event creates a draft and redirects to edit the new event", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{title: "To Copy", organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      view
      |> element(
        "#admin_events_list button[phx-click='copy-event'][phx-value-id='#{event.id}']"
      )
      |> render_click()

      {path, _flash} = assert_redirect(view)
      assert path =~ ~r|/admin/events/[^/]+/edit|

      # Copied event should exist as draft with "Copy of" title
      [copied] =
        Events.list_events(%{}) |> Enum.filter(&(&1.title == "Copy of To Copy"))

      assert copied.state == :draft
    end

    test "copy event sets the organizer to the admin performing the copy", %{
      conn: conn,
      admin: admin
    } do
      original_creator = user_fixture(%{role: "admin"})

      event =
        event_fixture(%{
          title: "Organizer Reset Test",
          organizer_id: original_creator.id
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      view
      |> element(
        "#admin_events_list button[phx-click='copy-event'][phx-value-id='#{event.id}']"
      )
      |> render_click()

      assert_redirect(view)

      [copied] =
        Events.list_events(%{})
        |> Enum.filter(&(&1.title == "Copy of Organizer Reset Test"))

      assert copied.organizer_id == admin.id
      refute copied.organizer_id == original_creator.id
    end

    test "delete option in dropdown removes a draft event", %{
      conn: conn,
      admin: admin
    } do
      draft_title = "Delete Me Draft #{System.unique_integer([:positive])}"

      {:ok, event} =
        %Events.Event{}
        |> Events.Event.changeset(%{
          title: draft_title,
          description: "Draft description",
          state: :draft,
          organizer_id: admin.id,
          published_at: nil,
          start_date:
            DateTime.add(DateTime.utc_now(), 5, :day)
            |> DateTime.truncate(:second),
          end_date:
            DateTime.add(DateTime.utc_now(), 6, :day)
            |> DateTime.truncate(:second),
          max_attendees: 50
        })
        |> Ysc.Repo.insert()

      {:ok, view, _html} = live(conn, ~p"/admin/events?tab=drafts")

      assert has_element?(
               view,
               "#event-actions-dt-#{event.id}-delete"
             )

      view
      |> element(
        "#admin_events_list button[phx-click='delete-event'][phx-value-id='#{event.id}']"
      )
      |> render_click()

      assert Events.get_event!(event.id).state == :deleted
    end

    test "delete option is not shown for published events", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{title: "Published, no delete", organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events")

      refute has_element?(view, "#event-actions-dt-#{event.id}-delete")
    end
  end

  describe "editing presence" do
    setup [:create_admin]

    test "shows an avatar on the row of an event currently being edited", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Being edited"})
      other_admin = user_fixture(%{role: "admin", first_name: "Jamie"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "row-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          other_admin
        )

      {:ok, _view, html} = live(conn, ~p"/admin/events")

      assert html =~ "Jamie"
      assert html =~ "is editing"
    end

    test "does not show the current admin's own presence", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Own tab open"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "self-row-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          admin
        )

      {:ok, _view, html} = live(conn, ~p"/admin/events")

      refute html =~ "is editing"
    end

    test "updates row avatars live when another admin starts editing", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Live update row"})

      {:ok, view, html} = live(conn, ~p"/admin/events")
      refute html =~ "is editing"

      other_admin = user_fixture(%{role: "admin", first_name: "Taylor"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "live-row-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          other_admin
        )

      send(view.pid, %Phoenix.Socket.Broadcast{
        topic: YscWeb.Admin.EditingPresence.topic(:event),
        event: "presence_diff",
        payload: %{
          joins: %{"k" => %{metas: [%{resource_id: event.id}]}},
          leaves: %{}
        }
      })

      html = render(view)
      assert html =~ "Taylor"
      assert html =~ "is editing"
    end
  end

  describe "last edited by" do
    setup [:create_admin]

    test "is not shown on the listing page", %{conn: conn, admin: admin} do
      event_fixture(%{organizer_id: admin.id, title: "Not on listing"})

      {:ok, _view, html} = live(conn, ~p"/admin/events")

      refute html =~ "Last edited"
    end
  end
end
