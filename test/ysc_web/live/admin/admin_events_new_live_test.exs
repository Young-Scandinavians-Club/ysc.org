defmodule YscWeb.AdminEventsNewLiveTest do
  use YscWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures
  import Ysc.EventsFixtures
  import Ysc.MerchFixtures
  import Ysc.ScanningFixtures

  alias Ysc.Agendas
  alias Ysc.Bookings
  alias Ysc.EventPhotos
  alias Ysc.Events
  alias Ysc.Events.Event
  alias Ysc.MessagePassingEvents
  alias Ysc.Repo
  alias YscWeb.Admin.DateTimeDisplay

  defp create_admin(%{conn: conn}) do
    user = user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), admin: user}
  end

  # The editor's date picker treats "today" as today in Pacific time (the
  # club's timezone), which differs from `Date.utc_today()` for several hours
  # every day. Dates the tests click must be computed from the same "today",
  # or they can land in a different month than the one the picker shows.
  defp pacific_today do
    DateTime.now!("America/Los_Angeles") |> DateTime.to_date()
  end

  # Opening the calendar focuses the visible month on the event's existing
  # start_date, not on today - so any date button computed relative to
  # `pacific_today()` may fall outside that view whenever the event's start
  # date and "today" land in different calendar months (which depends on
  # what day of the month the suite happens to run on). Jump to the current
  # month via the picker's own "Today" button before looking for such a
  # button, mirroring how a real user would navigate there. The button is
  # disabled (a no-op click) when already showing the current month.
  defp go_to_today(view, id \\ "event_date") do
    if has_element?(view, ~s|##{id}-go-to-today:not([disabled])|) do
      view |> element(~s|##{id}-go-to-today|) |> render_click()
    end

    view
  end

  # Like `go_to_today/2`, then pages forward until `date`'s button is on
  # screen. A month's grid ends with the week containing its last day, so a date
  # a few days after "today" is not visible from today's month near month end.
  defp go_to_date(view, date, id \\ "event_date") do
    go_to_today(view, id)

    button =
      ~s|##{id}_calendar button[phx-value-date="#{Date.to_iso8601(date)}T00:00:00Z"]|

    Enum.reduce_while(1..2, view, fn _, view ->
      if has_element?(view, button) do
        {:halt, view}
      else
        view |> element("##{id}-next-month") |> render_click()
        {:cont, view}
      end
    end)
  end

  describe "mount" do
    setup [:create_admin]

    test "static HTML shows loading shell before websocket connects", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{organizer_id: admin.id, title: "Deferred Load Event"})

      conn = get(conn, ~p"/admin/events/#{event.id}/edit")
      html = html_response(conn, 200)

      assert html =~ ~s|id="admin-event-loading"|
      refute html =~ "Deferred Load Event"
      refute html =~ ~s|id="event-header-bar"|
    end
  end

  describe "event without an end date" do
    setup [:create_admin]

    test "header shows only the start", %{conn: conn, admin: admin} do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :draft,
          start_date: ~U[2030-08-17 00:00:00Z],
          start_time: ~T[18:00:00],
          end_date: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      header = view |> element(".event-header-date p") |> render()
      assert header =~ "Aug 17, 2030 at 6:00 PM"
      refute header =~ " to "
    end

    test "header shows the end time when only the date is missing", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :draft,
          start_date: ~U[2030-08-17 00:00:00Z],
          start_time: ~T[18:00:00],
          end_date: nil,
          end_time: ~T[21:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert view |> element(".event-header-date p") |> render() =~
               "Aug 17, 2030 at 6:00 PM to 9:00 PM"
    end

    test "the event can still be edited", %{conn: conn, admin: admin} do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :draft,
          start_date: ~U[2030-08-17 00:00:00Z],
          end_date: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> form("#new_event_form", %{"event" => %{"title" => "Open-ended"}})
      |> render_change()

      assert has_element?(view, ".event-header-date p", "Aug 17, 2030")
      assert Repo.get!(Event, event.id).title == "Open-ended"
    end
  end

  describe "check-in navigation" do
    setup [:create_admin]

    test "check-in button joins open membership session", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      session = event_membership_session_fixture(event, admin)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               "a[href='/admin/membership-check-in/#{session.id}']"
             )

      refute has_element?(
               view,
               "a[href='/admin/events/#{event.id}/check-in']"
             )

      assert has_element?(view, "#admin-event-header-state-badge")
    end
  end

  describe "hosts - create_event defaults" do
    setup [:create_admin]

    test "newly created event has organizer as default host", %{admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      hosts = Events.list_event_hosts(event)

      assert length(hosts) == 1
      assert hd(hosts).id == admin.id
    end
  end

  describe "new event mount" do
    setup [:create_admin]

    test "disconnected render does not insert a draft event", %{conn: conn} do
      count_before = Repo.aggregate(Event, :count)

      html =
        conn
        |> get(~p"/admin/events/new")
        |> html_response(200)

      assert html =~ "admin-event-loading"
      assert Repo.aggregate(Event, :count) == count_before
    end

    test "connected mount inserts one draft and redirects to edit", %{
      conn: conn
    } do
      count_before = Repo.aggregate(Event, :count)

      assert {:error, {:live_redirect, %{to: path}}} =
               live(conn, ~p"/admin/events/new")

      assert path =~ ~r{/admin/events/.+/edit}
      assert Repo.aggregate(Event, :count) == count_before + 1
    end
  end

  describe "editor date picker" do
    setup [:create_admin]

    test "picking a date and closing the calendar persists start/end dates", %{
      conn: conn,
      admin: admin
    } do
      old_start =
        DateTime.utc_now()
        |> DateTime.add(10, :day)
        |> DateTime.to_date()
        |> then(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))

      old_end = DateTime.add(old_start, 1, :day)

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Date Edit Event",
          start_date: old_start,
          end_date: old_end,
          start_time: ~T[18:00:00],
          end_time: ~T[20:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      new_date = Date.add(pacific_today(), 3)
      new_iso = "#{Date.to_iso8601(new_date)}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      assert has_element?(view, "#event_date_calendar")

      go_to_date(view, new_date)

      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{new_iso}"]|)
      |> render_click()

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)

      assert DateTime.to_date(reloaded.start_date) == new_date
      assert DateTime.to_date(reloaded.end_date) == new_date
    end

    test "date change after validate auto-save still persists", %{
      conn: conn,
      admin: admin
    } do
      old_start =
        DateTime.utc_now()
        |> DateTime.add(10, :day)
        |> DateTime.to_date()
        |> then(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Date After Validate",
          description: "Summary text",
          start_date: old_start,
          end_date: DateTime.add(old_start, 1, :day),
          start_time: ~T[18:00:00],
          end_time: ~T[20:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#new_event_form")
      |> render_change(%{
        "event" => %{
          "title" => "Date After Validate Updated",
          "description" => "Summary text",
          "start_date" => DateTime.to_iso8601(old_start),
          "end_date" => DateTime.to_iso8601(DateTime.add(old_start, 1, :day)),
          "start_time" => "18:00:00",
          "end_time" => "20:00:00"
        }
      })

      new_date = Date.add(pacific_today(), 4)
      new_iso = "#{Date.to_iso8601(new_date)}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      go_to_date(view, new_date)

      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{new_iso}"]|)
      |> render_click()

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)
      assert DateTime.to_date(reloaded.start_date) == new_date
      assert DateTime.to_date(reloaded.end_date) == new_date
    end

    test "in-progress date pick survives a concurrent form validate", %{
      conn: conn,
      admin: admin
    } do
      old_start =
        DateTime.utc_now()
        |> DateTime.add(20, :day)
        |> DateTime.to_date()
        |> then(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Concurrent Validate",
          description: "Summary text",
          start_date: old_start,
          end_date: DateTime.add(old_start, 1, :day),
          start_time: ~T[18:00:00],
          end_time: ~T[20:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      new_date = Date.add(pacific_today(), 2)
      new_iso = "#{Date.to_iso8601(new_date)}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      go_to_date(view, new_date)

      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{new_iso}"]|)
      |> render_click()

      # Parent re-render while calendar is open (previously wiped the pick)
      view
      |> element("#new_event_form")
      |> render_change(%{
        "event" => %{
          "title" => "Concurrent Validate",
          "description" => "Summary text changed",
          "start_date" => DateTime.to_iso8601(old_start),
          "end_date" => DateTime.to_iso8601(DateTime.add(old_start, 1, :day)),
          "start_time" => "18:00:00",
          "end_time" => "20:00:00"
        }
      })

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)
      assert DateTime.to_date(reloaded.start_date) == new_date
      assert DateTime.to_date(reloaded.end_date) == new_date
    end

    test "can move an existing later date back to an earlier single day", %{
      conn: conn,
      admin: admin
    } do
      later =
        Date.add(Date.utc_today(), 20)
        |> then(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Move Earlier",
          description: "Summary text",
          start_date: later,
          end_date: later,
          start_time: ~T[18:31:00],
          end_time: ~T[20:30:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      earlier = pacific_today()
      earlier_iso = "#{Date.to_iso8601(earlier)}T00:00:00Z"
      later_iso = "#{Date.to_iso8601(DateTime.to_date(later))}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      # Mimic clicking the currently selected day first (enters :set_end), then
      # choosing an earlier day — previously those earlier days were disabled.
      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{later_iso}"]|)
      |> render_click()

      # The calendar is still showing `later`'s month; jump to today's month
      # before looking for `earlier`'s button.
      go_to_today(view)

      assert has_element?(
               view,
               ~s|#event_date_calendar button[phx-value-date="#{earlier_iso}"]:not([disabled])|
             )

      view
      |> element(
        ~s|#event_date_calendar button[phx-value-date="#{earlier_iso}"]|
      )
      |> render_click()

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)
      assert DateTime.to_date(reloaded.start_date) == earlier
      assert DateTime.to_date(reloaded.end_date) == earlier
    end

    test "single-day pick clears overnight end_time so the update can persist",
         %{
           conn: conn,
           admin: admin
         } do
      old_start =
        DateTime.utc_now()
        |> DateTime.add(15, :day)
        |> DateTime.to_date()
        |> then(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Overnight Event",
          description: "Summary text",
          start_date: old_start,
          end_date: DateTime.add(old_start, 1, :day),
          start_time: ~T[18:00:00],
          # Next-morning end time is valid across two days, invalid on one day
          end_time: ~T[02:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      new_date = Date.add(pacific_today(), 5)
      new_iso = "#{Date.to_iso8601(new_date)}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      go_to_date(view, new_date)

      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{new_iso}"]|)
      |> render_click()

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)
      assert DateTime.to_date(reloaded.start_date) == new_date
      assert DateTime.to_date(reloaded.end_date) == new_date
      assert reloaded.start_time == ~T[18:00:00]
      assert reloaded.end_time == nil
    end

    test "published event with stale publish_at can move start earlier", %{
      conn: conn,
      admin: admin
    } do
      old_start =
        Date.utc_today()
        |> Date.add(20)
        |> then(&DateTime.new!(&1, ~T[18:31:00], "Etc/UTC"))

      # Historical schedule still on the event after it was published.
      publish_at =
        Date.utc_today()
        |> Date.add(12)
        |> then(&DateTime.new!(&1, ~T[15:45:00], "Etc/UTC"))

      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Stale Publish At Event",
          description: "Summary text",
          start_date: old_start,
          end_date: old_start,
          start_time: ~T[18:31:00],
          end_time: ~T[20:30:00],
          state: :published,
          publish_at: publish_at
        })

      assert event.publish_at

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      # Move earlier than publish_at (same class of bug as Aug 7/8 on a
      # published event that still has publish_at set).
      new_date = Date.add(pacific_today(), 3)
      new_iso = "#{Date.to_iso8601(new_date)}T00:00:00Z"

      view
      |> element("#event_date [phx-click=open-calendar]")
      |> render_click()

      go_to_date(view, new_date)

      view
      |> element(~s|#event_date_calendar button[phx-value-date="#{new_iso}"]|)
      |> render_click()

      view
      |> element(~s|#event_date_calendar button[phx-click="close-calendar"]|)
      |> render_click()

      _ = render(view)

      reloaded = Events.get_event!(event.id)
      assert DateTime.to_date(reloaded.start_date) == new_date
      assert DateTime.to_date(reloaded.end_date) == new_date
      assert reloaded.publish_at == publish_at
    end
  end

  describe "editor validate auto-save" do
    setup [:create_admin]

    test "validate ignores client-supplied rendered_details", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Safe Overview",
          raw_details: "<p>Original overview</p>",
          rendered_details: "<p>Original overview</p>"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#new_event_form")
      |> render_change(%{
        "event" => %{
          "title" => "Safe Overview",
          "description" => event.description,
          "rendered_details" =>
            "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"
        }
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.rendered_details == "<p>Original overview</p>"
    end
  end

  describe "hosts - edit page UI" do
    setup [:create_admin]

    test "add agenda inserts an agenda card", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      refute has_element?(view, "#agendas .drag-handle")

      assert view |> element("#add-agenda-button") |> render_click()

      assert has_element?(view, "#agendas .drag-handle")

      html = render(view)
      {:ok, doc} = Floki.parse_fragment(html)
      agenda_cards = Floki.find(doc, "#agendas > li")

      assert length(agenda_cards) == 1,
             "expected a single agenda stream item (no duplicate PubSub + handler insert)"
    end

    test "delete-agenda from another event is refused and toasts", %{
      conn: conn,
      admin: admin
    } do
      event_a =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Owner A"})

      event_b =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Owner B"})

      {:ok, agenda_b} =
        Agendas.create_agenda(event_b, %{title: "Victim Day"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")

      html = render_click(view, "delete-agenda", %{"id" => agenda_b.id})

      assert html =~ "That agenda does not belong to this event."
      assert Agendas.get_agenda!(agenda_b.id).id == agenda_b.id
      assert [%{id: id}] = Agendas.list_agendas_for_event(event_b.id)
      assert id == agenda_b.id
    end

    test "reposition of another event's agenda track is refused", %{
      conn: conn,
      admin: admin
    } do
      event_a =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Track A"})

      event_b =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Track B"})

      {:ok, agenda_b} =
        Agendas.create_agenda(event_b, %{title: "Victim Track"})

      original_position = agenda_b.position

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")

      assert is_binary(
               render_click(view, "reposition", %{
                 "id" => agenda_b.id,
                 "new" => 0,
                 "old" => 0
               })
             )

      reloaded = Agendas.get_agenda!(agenda_b.id)
      assert reloaded.event_id == event_b.id
      assert reloaded.position == original_position
      assert Agendas.list_agendas_for_event(event_a.id) == []
    end

    test "Sortable move of an item onto another event's agenda is refused", %{
      conn: conn,
      admin: admin
    } do
      event_a =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Item Move A"})

      event_b =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Item Move B"})

      {:ok, agenda_a} = Agendas.create_agenda(event_a, %{title: "Day A"})
      {:ok, agenda_b} = Agendas.create_agenda(event_b, %{title: "Day B"})

      {:ok, item} =
        Agendas.create_agenda_item(event_a.id, agenda_a, %{title: "Keep me"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")

      assert has_element?(view, "#agenda-edit-#{agenda_a.id}")
      assert has_element?(view, "#form-#{agenda_a.id}-#{item.id}")

      view
      |> with_target("#agenda-edit-#{agenda_a.id}")
      |> render_hook("reposition", %{
        "id" => item.id,
        "new" => 0,
        "old" => 0,
        "to" => %{"agenda_id" => agenda_b.id}
      })

      reloaded = Agendas.get_agenda_item!(item.id)
      assert reloaded.agenda_id == agenda_a.id
      assert Agendas.get_agenda!(agenda_b.id).agenda_items == []
      assert has_element?(view, "#form-#{agenda_a.id}-#{item.id}")
    end

    test "Sortable move of another event's item onto this agenda is refused", %{
      conn: conn,
      admin: admin
    } do
      event_a =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Item Steal A"})

      event_b =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Item Steal B"})

      {:ok, agenda_a} = Agendas.create_agenda(event_a, %{title: "Day A"})
      {:ok, agenda_b} = Agendas.create_agenda(event_b, %{title: "Day B"})

      {:ok, item_b} =
        Agendas.create_agenda_item(event_b.id, agenda_b, %{title: "Stay put"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")

      assert has_element?(view, "#agenda-edit-#{agenda_a.id}")

      view
      |> with_target("#agenda-edit-#{agenda_a.id}")
      |> render_hook("reposition", %{
        "id" => item_b.id,
        "new" => 0,
        "old" => 0,
        "to" => %{"agenda_id" => agenda_a.id}
      })

      reloaded = Agendas.get_agenda_item!(item_b.id)
      assert reloaded.agenda_id == agenda_b.id
      assert Agendas.get_agenda!(agenda_a.id).agenda_items == []
    end

    test "saving an agenda item ignores a forged agenda_id", %{
      conn: conn,
      admin: admin
    } do
      event_a =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Save A"})

      event_b =
        event_fixture(%{organizer_id: admin.id, title: "Agenda Save B"})

      {:ok, agenda_a} = Agendas.create_agenda(event_a, %{title: "Day A"})
      {:ok, agenda_b} = Agendas.create_agenda(event_b, %{title: "Day B"})

      {:ok, item} =
        Agendas.create_agenda_item(event_a.id, agenda_a, %{title: "Talk"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")

      view
      |> with_target("#agenda-edit-#{agenda_a.id}")
      |> render_click("save", %{
        "id" => item.id,
        "agenda_item" => %{
          "title" => "Talk updated",
          "agenda_id" => agenda_b.id
        }
      })

      reloaded = Agendas.get_agenda_item!(item.id)
      assert reloaded.agenda_id == agenda_a.id
      assert reloaded.title == "Talk updated"
      assert Agendas.get_agenda!(agenda_b.id).agenda_items == []
    end

    test "shows Hosts section on edit tab", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#hosts-section")
      assert has_element?(view, "#host-search-input")
    end

    test "renders shared editor form sections on the details tab", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#event-cover-section")
      assert has_element?(view, "#event-cover-section", "Cover Image")
      assert has_element?(view, "#event-basics-section", "Basics")
      assert has_element?(view, "#event-date-section", "Date and Location")
      assert has_element?(view, "#event-overview-section", "Overview")
    end

    test "shows host search input", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#host-search-input")
    end

    test "renders organizer as a host pill on mount", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#host-#{admin.id}")
    end

    test "renders each current host with a remove button", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#host-#{admin.id}")

      assert has_element?(
               view,
               "#host-#{admin.id} button[phx-click='remove-host']"
             )
    end

    test "does not show hosts section on tickets tab", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      refute html =~ "event-hosts-manager"
      assert has_element?(view, "#event-capacity-section", "Event Capacity")
    end
  end

  describe "updates tab - event photo uploads" do
    setup [:create_admin]

    test "shows photo upload link when patching to updates on a published event",
         %{
           conn: conn,
           admin: admin
         } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      assert {:ok, _} = EventPhotos.ensure_collection_for_event(event)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html = render_patch(view, ~p"/admin/events/#{event.id}/updates")

      assert html =~ "Event photo uploads"
      assert has_element?(view, "#event-photo-upload-link-card")
      assert has_element?(view, "#copy-photo-upload-url-btn")
    end

    test "shows photo upload link when opening updates directly", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      assert {:ok, _} = EventPhotos.ensure_collection_for_event(event)
      {:ok, view, html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      assert html =~ "Event photo uploads"
      assert has_element?(view, "#event-photo-upload-link-card")
    end
  end

  describe "updates tab - communication timeline" do
    setup [:create_admin]

    test "shows communication timeline", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      assert has_element?(view, "#communication-timeline")

      assert has_element?(
               view,
               "#event-update-composer",
               "Send Update to Attendees"
             )

      assert has_element?(view, "#preview-event-update-btn")
    end

    test "includes media library trigger for the update Trix editor", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      assert has_element?(
               view,
               ~s([data-trix-library-trigger="update[raw_body]"])
             )
    end

    test "shows event update in timeline after send", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})

      {:ok, update} =
        Events.create_event_update(event, %{
          title: "Venue Change",
          raw_body: "<div>Please use the side entrance.</div>",
          rendered_body: "<div>Please use the side entrance.</div>",
          sent_by_id: admin.id
        })

      {:ok, _} = Events.mark_event_update_sent(update, 3)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      assert has_element?(view, "#timeline-item-update-#{update.id}")

      assert has_element?(
               view,
               "#timeline-item-update-#{update.id}",
               "Venue Change"
             )
    end

    test "shows publication notification in timeline when marked sent", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, event} = Events.mark_event_notification_sent(event, 25)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      assert has_element?(view, "#timeline-item-publication-#{event.id}")

      assert has_element?(
               view,
               "#timeline-item-publication-#{event.id}",
               "New Event Announcement"
             )

      assert has_element?(
               view,
               "#timeline-item-publication-#{event.id}",
               "25 member(s) notified"
             )
    end

    test "preview modal opens with message body", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      render_click(view, "editor-update", %{
        "field" => "update[raw_body]",
        "value" => "<div>Preview body content</div>"
      })

      view |> element("#preview-event-update-btn") |> render_click()

      assert has_element?(view, "#event-update-preview-modal")
      assert has_element?(view, "#event-update-preview-iframe")
    end

    test "preview shows error when body is empty", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      view |> element("#preview-event-update-btn") |> render_click()

      refute has_element?(view, "#event-update-preview-modal")
    end
  end

  describe "updates tab - SMS preview" do
    setup [:create_admin]

    test "shows SMS preview and segment warning when send_sms is checked", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      long_body = "<p>" <> String.duplicate("a", 200) <> "</p>"

      render_click(view, "editor-update", %{
        "field" => "update[raw_body]",
        "value" => long_body
      })

      view
      |> form("#event-update-form", %{
        "update" => %{
          "send_sms" => "true",
          "title" => "Update",
          "raw_body" => long_body
        }
      })
      |> render_change()

      assert has_element?(view, "#event-update-sms-preview")
      assert has_element?(view, "#sms-recipient-count")
      assert has_element?(view, "#event-update-sms-segment-warning")
    end

    test "hides SMS preview when send_sms is unchecked", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/updates")

      render_click(view, "editor-update", %{
        "field" => "update[raw_body]",
        "value" => "<p>Short update</p>"
      })

      view
      |> form("#event-update-form", %{
        "update" => %{
          "send_sms" => "true",
          "title" => "Update",
          "raw_body" => "<p>Short update</p>"
        }
      })
      |> render_change()

      assert has_element?(view, "#event-update-sms-preview")

      view
      |> form("#event-update-form", %{
        "update" => %{
          "send_sms" => "false",
          "title" => "Update",
          "raw_body" => "<p>Short update</p>"
        }
      })
      |> render_change()

      refute has_element?(view, "#event-update-sms-preview")
    end
  end

  describe "agendas - PubSub when switching events" do
    setup [:create_admin]

    test "does not apply agenda updates from a previous event after live-patching to another event",
         %{conn: conn, admin: admin} do
      event_a = event_fixture(%{organizer_id: admin.id})
      event_b = event_fixture(%{organizer_id: admin.id})

      {:ok, agenda_a} =
        Agendas.create_agenda(event_a, %{title: "Agenda on event A only"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event_a.id}/edit")
      assert has_element?(view, "#agendas li[data-id='#{agenda_a.id}']")

      _html = render_patch(view, ~p"/admin/events/#{event_b.id}/edit")
      refute has_element?(view, "#agendas li[data-id='#{agenda_a.id}']")

      Phoenix.PubSub.broadcast(
        Ysc.PubSub,
        "agendas:#{event_a.id}",
        {Ysc.Agendas, %MessagePassingEvents.AgendaAdded{agenda: agenda_a}}
      )

      _html = render(view)
      refute has_element?(view, "#agendas li[data-id='#{agenda_a.id}']")
    end
  end

  describe "hosts - search-hosts event" do
    setup [:create_admin]

    test "empty query returns no results and clears dropdown", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      element(view, "#host-search-input") |> render_keyup(%{"value" => ""})

      refute has_element?(view, "#host-search-results")
    end

    test "query matching a user shows them in the dropdown", %{
      conn: conn,
      admin: admin
    } do
      other_user = user_fixture(%{first_name: "Solvieg", last_name: "Eriksson"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      element(view, "#host-search-input")
      |> render_keyup(%{"value" => "Solvieg"})

      assert has_element?(view, "#host-result-#{other_user.id}")
      assert has_element?(view, "#host-result-#{other_user.id}", "Solvieg")
    end

    test "query matching no user shows no-results message", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      element(view, "#host-search-input")
      |> render_keyup(%{"value" => "zzznomatch99xyz"})

      refute has_element?(view, "#host-search-results")
      assert has_element?(view, "#event-hosts-manager", "No members found")
    end

    test "matching user who is already a host shows check-circle icon", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      element(view, "#host-search-input")
      |> render_keyup(%{"value" => admin.first_name})

      assert has_element?(view, "#host-result-#{admin.id} .host-status-icon")
    end
  end

  describe "hosts - add-host event" do
    setup [:create_admin]

    test "adds a new user as host and shows them in the list", %{
      conn: conn,
      admin: admin
    } do
      other_user = user_fixture(%{first_name: "Bjorn", last_name: "Lindqvist"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      render_click(view, "add-host", %{"user-id" => other_user.id})

      assert has_element?(view, "#host-#{other_user.id}")
    end

    test "persists the added host to the database", %{conn: conn, admin: admin} do
      other_user = user_fixture(%{first_name: "Astrid", last_name: "Berg"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      render_click(view, "add-host", %{"user-id" => other_user.id})

      hosts = Events.list_event_hosts(event)
      host_ids = Enum.map(hosts, & &1.id)
      assert other_user.id in host_ids
    end

    test "adding same user twice does not duplicate them", %{
      conn: conn,
      admin: admin
    } do
      other_user = user_fixture(%{first_name: "Ingrid", last_name: "Holm"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      render_click(view, "add-host", %{"user-id" => other_user.id})
      render_click(view, "add-host", %{"user-id" => other_user.id})

      hosts = Events.list_event_hosts(event)
      assert length(Enum.filter(hosts, &(&1.id == other_user.id))) == 1
    end

    test "clears search query and results after adding a host", %{
      conn: conn,
      admin: admin
    } do
      other_user = user_fixture(%{first_name: "Gunnar", last_name: "Strand"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      element(view, "#host-search-input")
      |> render_keyup(%{"value" => "Gunnar"})

      element(view, "#host-result-#{other_user.id} button") |> render_click()

      refute has_element?(view, "#host-search-results")
    end

    test "does nothing for a nonexistent user id", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      initial_hosts = Events.list_event_hosts(event)

      render_click(view, "add-host", %{"user-id" => Ecto.ULID.generate()})

      assert Events.list_event_hosts(event) == initial_hosts
    end
  end

  describe "hosts - remove-host event" do
    setup [:create_admin]

    test "removes a host from the list", %{conn: conn, admin: admin} do
      other_user = user_fixture(%{first_name: "Freya", last_name: "Dahl"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, _} = Events.add_event_host(event, other_user)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#host-#{other_user.id}")

      element(view, "#host-#{other_user.id} button[phx-click='remove-host']")
      |> render_click()

      refute has_element?(view, "#host-#{other_user.id}")
    end

    test "persists the removal to the database", %{conn: conn, admin: admin} do
      other_user = user_fixture(%{first_name: "Leif", last_name: "Carlsson"})
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, _} = Events.add_event_host(event, other_user)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      render_click(view, "remove-host", %{"user-id" => other_user.id})

      hosts = Events.list_event_hosts(event)
      refute Enum.any?(hosts, &(&1.id == other_user.id))
    end

    test "can remove the organizer from hosts", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      render_click(view, "remove-host", %{"user-id" => admin.id})

      refute has_element?(view, "#host-#{admin.id}")
      assert Events.list_event_hosts(event) == []
    end
  end

  describe "Admin Events New/Edit - Stale Entry Bug Fix" do
    setup [:create_admin]

    test "reproduces original bug: concurrent detail edits during capacity change",
         %{
           conn: conn,
           admin: admin
         } do
      # This test reproduces the EXACT scenario from the bug report:
      # User is editing event details (title, description, etc.) which auto-saves,
      # then tries to edit ticket tier capacity, which would fail with stale entry error

      event =
        event_fixture(%{
          title: "Original Title",
          description: "Original description",
          organizer_id: admin.id,
          max_attendees: 100
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      # Simulate what happens when editing event details on the "Event Details" tab
      # (the auto-save increments lock_version multiple times)
      {:ok, event} = Events.update_event(event, %{title: "Auto-save 1"})
      {:ok, event} = Events.update_event(event, %{description: "Auto-save 2"})
      {:ok, _event} = Events.update_event(event, %{title: "Auto-save 3"})

      # Now on the "Tickets" tab, try to change capacity
      # Before the fix, this would fail with Ecto.StaleEntryError because
      # socket.assigns[:event] had lock_version from mount time
      form = element(view, "#capacity_form")

      # This should NOT crash with stale entry error
      result =
        form
        |> render_change(%{
          "event" => %{
            "max_attendees" => "250"
          }
        })

      # Verify it worked
      assert result
      reloaded_event = Events.get_event!(event.id)
      assert reloaded_event.max_attendees == 250
      assert reloaded_event.title == "Auto-save 3"
    end

    test "handles concurrent event updates without stale entry error on capacity toggle",
         %{
           conn: conn,
           admin: admin
         } do
      # This test reproduces the original bug: editing event details while also
      # editing capacity would cause a stale entry error because the capacity
      # handlers weren't reloading the event before updating.

      event =
        event_fixture(%{
          title: "Test Event",
          description: "Original description",
          organizer_id: admin.id,
          max_attendees: 100
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      # Simulate a background update (like another tab or auto-save)
      # This increments lock_version in the database
      {:ok, _updated_event} =
        Events.update_event(event, %{
          title: "Updated Title",
          description: "Updated description"
        })

      # Now try to toggle capacity - this would have raised Ecto.StaleEntryError
      # before the fix, but should work now because we reload the event
      view
      |> element("input[type='checkbox'][name='event[unlimited_capacity]']")
      |> render_click()

      # Verify the capacity was updated (should be nil now for unlimited)
      reloaded_event = Events.get_event!(event.id)
      assert is_nil(reloaded_event.max_attendees)

      # Verify no crash occurred - the view is still functional
      assert render(view) =~ "Event Capacity"
    end

    test "handles validate-capacity with concurrent updates", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          title: "Capacity Test",
          organizer_id: admin.id,
          max_attendees: 100
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      # Simulate background update
      {:ok, _} = Events.update_event(event, %{title: "Background Update"})

      # Try to change capacity - should not raise stale entry error
      form = element(view, "#capacity_form")

      assert form
             |> render_change(%{
               "event" => %{
                 "max_attendees" => "150"
               }
             })

      # Verify the capacity was updated
      reloaded_event = Events.get_event!(event.id)
      assert reloaded_event.max_attendees == 150
    end

    test "validate-capacity ignores client-supplied rendered_details", %{
      conn: conn,
      admin: admin
    } do
      original_html = "<p>Original overview</p>"

      event =
        event_fixture(%{
          title: "Capacity Mass Assignment",
          organizer_id: admin.id,
          max_attendees: 100,
          raw_details: original_html,
          rendered_details: original_html
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      render_change(view, "validate-capacity", %{
        "event" => %{
          "max_attendees" => "150",
          "title" => "Hacked Title",
          "rendered_details" =>
            "<p>Injected</p><script>document.cookie</script>"
        }
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 150
      assert reloaded.title == "Capacity Mass Assignment"
      assert reloaded.rendered_details == original_html
    end

    test "save-capacity ignores client-supplied rendered_details", %{
      conn: conn,
      admin: admin
    } do
      original_html = "<p>Original overview</p>"

      event =
        event_fixture(%{
          title: "Save Capacity Mass Assignment",
          organizer_id: admin.id,
          max_attendees: 50,
          raw_details: original_html,
          rendered_details: original_html
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      render_submit(view, "save-capacity", %{
        "event" => %{
          "max_attendees" => "75",
          "title" => "Hacked Title",
          "rendered_details" =>
            "<p>Injected</p><script>document.cookie</script>"
        }
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 75
      assert reloaded.title == "Save Capacity Mass Assignment"
      assert reloaded.rendered_details == original_html
    end

    test "handles save-capacity with concurrent updates", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          title: "Save Capacity Test",
          organizer_id: admin.id,
          max_attendees: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      # Simulate background update
      {:ok, _} = Events.update_event(event, %{description: "Background change"})

      # Try to save capacity
      form = element(view, "#capacity_form")

      assert form
             |> render_submit(%{
               "event" => %{
                 "max_attendees" => "75"
               }
             })

      # Verify the capacity was updated successfully
      reloaded_event = Events.get_event!(event.id)
      assert reloaded_event.max_attendees == 75
    end

    test "multiple rapid capacity changes with concurrent event updates", %{
      conn: conn,
      admin: admin
    } do
      # This test simulates the real-world scenario where a user is editing
      # multiple fields rapidly while auto-save is updating in the background

      event =
        event_fixture(%{
          title: "Rapid Changes Test",
          organizer_id: admin.id,
          max_attendees: 100
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      form = element(view, "#capacity_form")

      # Make a capacity change
      form |> render_change(%{"event" => %{"max_attendees" => "150"}})

      # Background update happens
      {:ok, _} =
        Events.update_event(Events.get_event!(event.id), %{title: "Update 1"})

      # Another capacity change
      form |> render_change(%{"event" => %{"max_attendees" => "200"}})

      # Another background update
      {:ok, _} =
        Events.update_event(Events.get_event!(event.id), %{title: "Update 2"})

      # Final capacity change
      form |> render_change(%{"event" => %{"max_attendees" => "250"}})

      # Verify the final value is correct and no stale entry errors occurred
      reloaded_event = Events.get_event!(event.id)
      assert reloaded_event.max_attendees == 250
      assert reloaded_event.title == "Update 2"
    end
  end

  describe "location presets" do
    setup [:create_admin]

    test "renders preset pill buttons on edit tab", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#location-presets")
      assert has_element?(view, "#location-preset-swedish_american_hall")
      assert has_element?(view, "#location-preset-clear_lake")
      assert has_element?(view, "#location-preset-norwegian_club")
      assert has_element?(view, "#event-location-search")
      assert has_element?(view, "span", "Frequent Venues")
      assert has_element?(view, "#event-location-search[data-presets]")

      assert has_element?(
               view,
               "#location-preset-swedish_american_hall",
               "Swedish American Hall"
             )
    end

    test "renders hidden latitude and longitude inputs", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "input[name='event[latitude]'][type='hidden']")
      assert has_element?(view, "input[name='event[longitude]'][type='hidden']")
      refute has_element?(view, "summary", "Advanced (Coordinates)")
    end

    test "apply-location-preset updates event location fields", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#location-preset-swedish_american_hall")
      |> render_click()

      reloaded = Events.get_event!(event.id)
      assert reloaded.location_name == "Swedish American Hall"
      assert reloaded.address == "2174 Market St, San Francisco, CA 94114"
      assert reloaded.latitude == 37.76667619093857
      assert reloaded.longitude == -122.4304435827406

      assert has_element?(view, "#location-display-details")

      assert has_element?(
               view,
               "input[name='event[location_name]'][value='Swedish American Hall']"
             )

      assert has_element?(
               view,
               "input[name='event[address]'][value='2174 Market St, San Francisco, CA 94114']"
             )
    end

    test "apply-location-preset clears stale place_id from prior search", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#event-location-search")
      |> render_hook("location-selected", %{
        "location_name" => "Test Venue",
        "address" => "123 Main St, San Francisco, CA",
        "latitude" => "37.77",
        "longitude" => "-122.42",
        "place_id" => "radar-place-123"
      })

      view
      |> element("#location-preset-swedish_american_hall")
      |> render_click()

      reloaded = Events.get_event!(event.id)
      assert reloaded.place_id == nil
      assert reloaded.location_name == "Swedish American Hall"
    end

    test "location-selected updates event location fields", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#event-location-search")
      |> render_hook("location-selected", %{
        "location_name" => "Test Venue",
        "address" => "123 Main St, San Francisco, CA",
        "latitude" => "37.77",
        "longitude" => "-122.42",
        "place_id" => "radar-place-123"
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.location_name == "Test Venue"
      assert reloaded.address == "123 Main St, San Francisco, CA"
      assert reloaded.latitude == 37.77
      assert reloaded.longitude == -122.42
      assert reloaded.place_id == "radar-place-123"
    end
  end

  describe "tickets tab - grant tickets" do
    setup [:create_admin]

    test "admin can grant tickets to a member from the tickets tab", %{
      conn: conn,
      admin: admin
    } do
      member =
        user_fixture(%{
          first_name: "Migrated",
          last_name: "Member",
          email: "migrated-#{System.unique_integer()}@example.com"
        })

      event = event_fixture(%{organizer_id: admin.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Migration",
          quantity: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#grant-tickets-modal")

      view
      |> element("#ticket-tier-actions-#{tier.id}-grant")
      |> render_click()

      assert has_element?(view, "#grant-tickets-modal")
      assert has_element?(view, "#ticket-grant-form")

      view
      |> element("#ticket-grant-user-autocomplete-input")
      |> render_keyup(%{"value" => "Migrated"})

      view
      |> element(
        "#ticket-grant-user-autocomplete button[phx-click='select-user'][phx-value-id='#{member.id}']"
      )
      |> render_click()

      view
      |> element("#ticket-grant-form")
      |> render_submit(%{
        "ticket_grant" => %{
          "ticket_tier_id" => tier.id,
          "quantity" => "2",
          "override_limits" => "false",
          "send_email" => "false",
          "admin_grant_notes" => "Legacy purchase"
        }
      })

      summary = Events.get_ticket_purchase_summary(event.id)
      purchase = Enum.find(summary, &(&1.user_id == member.id))
      assert purchase.ticket_count == 2

      tickets = Events.list_tickets_for_user(member.id)
      assert length(tickets) == 2
      assert Enum.all?(tickets, &(&1.status == :confirmed))

      order_id = tickets |> List.first() |> Map.fetch!(:ticket_order_id)

      assert has_element?(view, "#ticket-order-#{order_id}", member.email)
      assert has_element?(view, "#ticket-order-#{order_id}", "GA Migration")
      assert has_element?(view, "#ticket-order-#{order_id}", "2 tickets")
    end

    test "volunteer cannot grant tickets from the tickets tab (Finding 46)", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)
      member = user_fixture()
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Volunteer Grant",
          quantity: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-grant")

      view
      |> element("#ticket-tier-grant-event-#{event.id}")
      |> render_click(%{"id" => tier.id})

      refute has_element?(view, "#grant-tickets-modal")
      assert Events.list_tickets_for_user(member.id) == []
    end

    test "volunteer cannot reserve discounted tickets from the tickets tab (Finding 50)",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)
      member = user_fixture()
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Volunteer Reserve",
          quantity: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-reserve")

      view
      |> element("#ticket-tier-reserve-event-#{event.id}")
      |> render_click(%{"id" => tier.id})

      refute has_element?(view, "#reserve-tickets-modal")
      assert Events.list_all_ticket_reservations_for_user(member.id) == []
      assert Events.list_all_ticket_reservations_for_user(volunteer.id) == []
    end

    test "volunteer cannot add or edit ticket tiers from the tickets tab (Finding 54)",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Volunteer Tier Edit",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#add-ticket-tier-btn-#{event.id}")
      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-edit")
      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-delete")

      view
      |> element("#ticket-tier-add-event-#{event.id}")
      |> render_click()

      refute has_element?(view, "#add-ticket-tier-modal")
      assert length(Events.list_ticket_tiers_for_event(event.id)) == 1
    end

    test "admin can open the reserve tickets modal", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Admin Reserve",
          quantity: 50
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      assert has_element?(view, "#ticket-tier-actions-#{tier.id}-reserve")

      view
      |> element("#ticket-tier-actions-#{tier.id}-reserve")
      |> render_click()

      assert has_element?(view, "#reserve-tickets-modal")
      assert has_element?(view, "#ticket-reservation-form")
    end
  end

  describe "tickets tab - ticket tier form" do
    setup [:create_admin]

    test "type selector renders as a segmented control with all options", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      view
      |> element("#add-ticket-tier-btn-#{event.id}")
      |> render_click()

      assert has_element?(view, "#ticket-tier-type-options[role='radiogroup']")

      for value <- ~w(free paid donation) do
        assert has_element?(
                 view,
                 "#ticket-tier-type-options input[type='radio'][name='ticket_tier[type]'][value='#{value}']"
               )
      end
    end

    test "keeps an entered price when switching tier type away and back", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      form_sel = "#ticket-tier-form-#{event.id}"
      price_sel = "#ticket_tier_price[value='$50.00']"

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      view
      |> element("#add-ticket-tier-btn-#{event.id}")
      |> render_click()

      # Switch to a paid tier so the price input appears.
      view
      |> form(form_sel, %{"ticket_tier" => %{"type" => "paid", "name" => "VIP"}})
      |> render_change()

      # Enter a price.
      view
      |> form(form_sel, %{
        "ticket_tier" => %{
          "type" => "paid",
          "name" => "VIP",
          "price" => "$50.00"
        }
      })
      |> render_change()

      assert has_element?(view, price_sel)

      # Detour through Free (price input is hidden).
      view
      |> form(form_sel, %{"ticket_tier" => %{"type" => "free", "name" => "VIP"}})
      |> render_change()

      refute has_element?(view, "#ticket_tier_price")

      # Back to Paid: the previously entered price is restored.
      view
      |> form(form_sel, %{
        "ticket_tier" => %{"type" => "paid", "name" => "VIP"}
      })
      |> render_change()

      assert has_element?(view, price_sel)
    end

    test "switching an existing tier to Donation clears quantity and sale dates",
         %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          type: :paid,
          price: Money.new(2000, :USD),
          quantity: 40,
          start_date: ~U[2026-09-01 00:00:00Z],
          end_date: ~U[2026-09-10 00:00:00Z]
        })

      form_sel = "#edit-ticket-tier-form-#{tier.id}"

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/tickets")

      view
      |> element("#ticket-tier-actions-#{tier.id}-edit")
      |> render_click()

      view
      |> form(form_sel, %{
        "ticket_tier" => %{"type" => "donation", "name" => tier.name}
      })
      |> render_submit()

      updated = Events.get_ticket_tier!(tier.id)
      assert updated.type == :donation
      assert is_nil(updated.quantity)
      assert is_nil(updated.start_date)
      assert is_nil(updated.end_date)
    end
  end

  describe "history tab" do
    setup [:create_admin]

    test "shows who changed the capacity and what it changed from", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "History Event",
          max_attendees: 80
        })

      editor = user_fixture(%{first_name: "Elsa", last_name: "Putur"})

      {:ok, _} =
        Events.update_event_editor(event, %{max_attendees: 82},
          updated_by_id: editor.id
        )

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/history")

      assert has_element?(view, "#event-audit-history")
      refute has_element?(view, "#event-audit-history-empty")

      [log | _] = Ysc.Events.Audit.list_for_event(event.id)
      assert log.changes == %{"max_attendees" => [80, 82]}

      row = view |> element("#audit-log-#{log.id}") |> render()
      assert row =~ "Elsa Putur"
      assert row =~ "Maximum attendees"
      assert row =~ "80"
      assert row =~ "82"
    end

    test "shows ticket tier edits", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      tier = ticket_tier_fixture(%{event_id: event.id, name: "Member"})

      {:ok, _} =
        Events.update_ticket_tier(tier, %{quantity: 10}, actor: admin)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/history")

      assert render(view) =~ "ticket tier “Member”"
    end

    test "the tab is linked from the editor", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               ~s|a[href="/admin/events/#{event.id}/history"]|
             )
    end
  end

  describe "statistics tab" do
    setup [:create_admin]

    test "loads statistics content asynchronously", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Stats Event"})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")

      render_async(view, 2000)

      assert has_element?(view, "#event-statistics-content")
      refute has_element?(view, "#event-statistics-loading")
      assert has_element?(view, "#event-stats-kpis")
    end

    test "the linked expense reports table hides members' drafts", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Stats Event"})
      member = user_fixture()

      submitted =
        Repo.insert!(%Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          event_id: event.id,
          status: "submitted",
          purpose: "Filed",
          reimbursement_method: "bank_transfer",
          certification_accepted: true
        })

      draft =
        Repo.insert!(%Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          event_id: event.id,
          status: "draft",
          purpose: "Half typed",
          reimbursement_method: "bank_transfer"
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/events/#{event.id}/statistics")

      render_async(view, 2000)

      assert has_element?(view, "#expense-report-#{submitted.id}")
      refute has_element?(view, "#expense-report-#{draft.id}")
    end

    test "volunteers do not see per-report expense rows (Finding 76)", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)
      member = user_fixture(%{first_name: "Nils", last_name: "VolunteerStats"})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: "Volunteer Stats Event"
        })

      report =
        Repo.insert!(%Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          event_id: event.id,
          status: "submitted",
          purpose: "Volunteer should not see this purpose",
          reimbursement_method: "bank_transfer",
          certification_accepted: true
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/events/#{event.id}/statistics")

      render_async(view, 2000)

      refute has_element?(view, "#event-expense-reports-section")
      refute has_element?(view, "#expense-report-#{report.id}")
    end
  end

  describe "statistics tab merch costs" do
    setup [:create_admin]

    defp card_text(view, id),
      do:
        view
        |> element(id)
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.text()

    test "shows an empty state with no merch", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view, 2000)

      assert has_element?(view, "#stat-merch-costs", "$0.00")
      assert has_element?(view, "#event-merch-empty")
    end

    test "adds club-paid merch to the event's total costs", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})

      order =
        admin_order_fixture(admin, %{
          event_id: event.id,
          status: :submitted,
          estimated_cost: Money.new(:USD, "50"),
          purpose: "Happy hour stickers",
          items: [{variant_fixture(), 20}, {variant_fixture(), 5}]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view, 2000)

      assert has_element?(view, "#stat-merch-costs", "$50.00")
      assert has_element?(view, "#stat-total-costs", "$50.00")
      assert has_element?(view, "#stat-net-revenue", "$50.00")

      assert has_element?(
               view,
               "#merch-order-#{order.id}",
               "Happy hour stickers"
             )

      assert has_element?(view, "#merch-order-#{order.id}", "25")
      assert has_element?(view, "#merch-order-#{order.id}", "(est.)")
    end

    test "uses Printful's actual charge once known", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})

      order =
        admin_order_fixture(admin, %{
          event_id: event.id,
          status: :shipped,
          estimated_cost: Money.new(:USD, "50"),
          printful_cost: Money.new(:USD, "42.50")
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view, 2000)

      assert has_element?(view, "#stat-merch-costs", "$42.50")
      refute has_element?(view, "#merch-order-#{order.id}", "(est.)")
      refute card_text(view, "#stat-total-costs") =~ "$50.00"
    end

    test "does not count failed or canceled orders", %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id})

      failed =
        admin_order_fixture(admin, %{event_id: event.id, status: :failed})

      canceled =
        admin_order_fixture(admin, %{event_id: event.id, status: :canceled})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view, 2000)

      assert has_element?(view, "#stat-merch-costs", "$0.00")
      refute has_element?(view, "#merch-order-#{failed.id}")
      refute has_element?(view, "#merch-order-#{canceled.id}")
    end

    test "volunteers see the aggregate but not the order rows", %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      conn = log_in_user(conn, volunteer)
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: volunteer.id})

      order =
        admin_order_fixture(admin, %{event_id: event.id, status: :submitted})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view, 2000)

      assert has_element?(view, "#stat-merch-costs", "$50.00")
      refute has_element?(view, "#event-merch-section")
      refute has_element?(view, "#merch-order-#{order.id}")
    end
  end

  describe "editing presence" do
    setup [:create_admin]

    test "shows an avatar for another admin currently editing", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Presence Event"})
      other_admin = user_fixture(%{role: "admin", first_name: "Jamie"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "other-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          other_admin
        )

      {:ok, _view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert html =~ "Jamie"
      assert html =~ "is editing"
    end

    test "does not show the current admin's own presence", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Self Presence"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "self-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          admin
        )

      {:ok, _view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      refute html =~ "is editing"
    end

    test "updates avatars live when another admin starts editing", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, title: "Live Presence"})

      {:ok, view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")
      refute html =~ "is editing"

      other_admin = user_fixture(%{role: "admin", first_name: "Taylor"})

      {:ok, _ref} =
        YscWeb.Admin.EditingPresence.track(
          %{id: "live-tab-#{System.unique_integer([:positive])}"},
          :event,
          event.id,
          other_admin
        )

      send(view.pid, %Phoenix.Socket.Broadcast{
        topic: YscWeb.Admin.EditingPresence.topic(:event),
        event: "presence_diff",
        payload: %{}
      })

      html = render(view)
      assert html =~ "Taylor"
      assert html =~ "is editing"
    end
  end

  describe "last edited by" do
    setup [:create_admin]

    test "shows who last edited the event", %{conn: conn, admin: admin} do
      editor = user_fixture(%{role: "admin", first_name: "Morgan"})
      event = event_fixture(%{organizer_id: admin.id, title: "Edited event"})

      {:ok, _event} =
        Events.update_event_editor(event, %{"title" => "Edited event!"},
          updated_by_id: editor.id
        )

      {:ok, _view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert html =~ "Last edited by"
      assert html =~ "Morgan"
    end

    test "falls back to the organizer when the event has never been re-edited",
         %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, title: "Never re-edited"})

      {:ok, _view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert html =~ "Last edited by"
    end

    test "formats the timestamp in Pacific time, not UTC", %{
      conn: conn,
      admin: admin
    } do
      # 05:00 UTC on Mar 15 is still Mar 14 10:00pm PDT.
      edited_at = ~U[2024-03-15 05:00:00Z]
      event = event_fixture(%{organizer_id: admin.id, title: "Timezone event"})
      stamp_updated_at(Event, event.id, edited_at)

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "p", pacific_last_edited_label(edited_at))
      refute has_element?(view, "p", utc_last_edited_label(edited_at))
    end
  end

  describe "event preview link" do
    setup [:create_admin]

    test "labels the public page link Preview for draft events", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :draft,
          title: "Draft preview"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               ~s|a[href="/events/#{event.id}"][target="_blank"]|,
               "Preview"
             )

      refute has_element?(
               view,
               ~s|a[href="/events/#{event.id}"]|,
               "View Event"
             )
    end

    test "labels the public page link View Event for published events", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :published,
          title: "Published view"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               ~s|a[href="/events/#{event.id}"][target="_blank"]|,
               "View Event"
             )
    end
  end

  @cabin_start ~U[2030-07-05 07:00:00Z]
  @cabin_end ~U[2030-07-07 07:00:00Z]

  defp cabin_event(admin, overrides \\ %{}) do
    event_fixture(
      Map.merge(
        %{
          organizer_id: admin.id,
          state: :draft,
          title: "Cabin Retreat",
          location_name: "Clear Lake Cabin",
          address: "9325 Bass Road, Kelseyville, CA 95451",
          start_date: @cabin_start,
          end_date: @cabin_end
        },
        overrides
      )
    )
  end

  describe "publish - event notification checkbox" do
    setup [:create_admin]

    test "defaults to off and publishes without notification", %{
      conn: conn,
      admin: admin
    } do
      event =
        cabin_event(admin, %{
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#publish-send-notification")
      refute has_element?(view, "#publish-send-notification[checked]")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=publish-event]")
               |> render_click()

      refute Repo.get!(Event, event.id).send_notification
    end

    test "shows the spam-awareness note only while the box is checked", %{
      conn: conn,
      admin: admin
    } do
      event =
        cabin_event(admin, %{
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      refute has_element?(view, "#publish-send-notification-note")

      view |> element("#publish-send-notification") |> render_click()
      assert has_element?(view, "#publish-send-notification-note")

      view |> element("#publish-send-notification") |> render_click()
      refute has_element?(view, "#publish-send-notification-note")
    end

    test "checking the box publishes with notification", %{
      conn: conn,
      admin: admin
    } do
      event =
        cabin_event(admin, %{
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("#publish-send-notification") |> render_click()
      assert has_element?(view, "#publish-send-notification[checked]")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=publish-event]")
               |> render_click()

      assert Repo.get!(Event, event.id).send_notification
    end
  end

  describe "unified publish menu" do
    setup [:create_admin]

    defp non_cabin_event(admin) do
      cabin_event(admin, %{
        location_name: "Swedish American Hall",
        address: "2174 Market St, San Francisco, CA 94114"
      })
    end

    test "holds the notification checkbox, publish now and schedule form", %{
      conn: conn,
      admin: admin
    } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#publish-menu #publish-send-notification")
      assert has_element?(view, "#publish-menu #publish-now-btn")
      assert has_element?(view, "#publish-menu #schedule_form-#{event.id}")
    end

    test "schedules without notification by default", %{
      conn: conn,
      admin: admin
    } do
      event = non_cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view
      |> element("#schedule_form-#{event.id}")
      |> render_submit(%{"event" => %{"publish_at" => "2030-07-01T09:00"}})

      # ScheduleEventForm save only sends {:schedule_requested, ...}; flush it.
      render(view)

      reloaded = Repo.get!(Event, event.id)
      assert reloaded.state == :scheduled
      refute reloaded.send_notification
    end

    test "scheduling honors the notification checkbox", %{
      conn: conn,
      admin: admin
    } do
      event = non_cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("#publish-send-notification") |> render_click()

      view
      |> element("#schedule_form-#{event.id}")
      |> render_submit(%{"event" => %{"publish_at" => "2030-07-01T09:00"}})

      # ScheduleEventForm save only sends {:schedule_requested, ...}; flush it.
      render(view)

      reloaded = Repo.get!(Event, event.id)
      assert reloaded.state == :scheduled
      assert reloaded.send_notification
    end
  end

  describe "external ticketing - collapsed section" do
    setup [:create_admin]

    test "stays collapsed on a regular YSC event", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Regular Event Editor",
          description: "Summary text"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "details#event-external-ticketing-section")

      refute has_element?(
               view,
               "details#event-external-ticketing-section[open]"
             )
    end

    test "opens when the event already has a ticket link", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "External Event Editor",
          description: "Summary text",
          external_ticket_url: "https://example.org/tickets",
          external_organizer: "SWEA"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               "details#event-external-ticketing-section[open]"
             )
    end

    test "opens when only the organizer name is set", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Organizer Only Editor",
          description: "Summary text",
          external_organizer: "Norwegian Club"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(
               view,
               "details#event-external-ticketing-section[open]"
             )
    end
  end

  describe "external ticketing - editor auto-save" do
    setup [:create_admin]

    test "persists ticket link and organizer, and clears them when blanked", %{
      conn: conn,
      admin: admin
    } do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "External Ticketing Editor",
          description: "Summary text"
        })

      {:ok, view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#event-external-ticketing-section")

      refute has_element?(
               view,
               "details#event-external-ticketing-section[open]"
             )

      assert html =~ "Ticket Link (Optional)"

      view
      |> element("#new_event_form")
      |> render_change(%{
        "event" => %{
          "title" => "External Ticketing Editor",
          "description" => "Summary text",
          "external_ticket_url" => "  https://example.org/fair/tickets  ",
          "external_organizer" => "  SWEA San Francisco  "
        }
      })

      saved = Events.get_event!(event.id)
      assert saved.external_ticket_url == "https://example.org/fair/tickets"
      assert saved.external_organizer == "SWEA San Francisco"

      html =
        view
        |> element("#new_event_form")
        |> render_change(%{
          "event" => %{
            "title" => "External Ticketing Editor",
            "description" => "Summary text",
            "external_ticket_url" => "javascript:alert(1)",
            "external_organizer" => "SWEA San Francisco"
          }
        })

      assert html =~ "must be a valid http(s) URL"

      assert has_element?(
               view,
               "details#event-external-ticketing-section[open]"
             )

      unchanged = Events.get_event!(event.id)
      assert unchanged.external_ticket_url == "https://example.org/fair/tickets"

      view
      |> element("#new_event_form")
      |> render_change(%{
        "event" => %{
          "title" => "External Ticketing Editor",
          "description" => "Summary text",
          "external_ticket_url" => "   ",
          "external_organizer" => "   "
        }
      })

      cleared = Events.get_event!(event.id)
      assert cleared.external_ticket_url == nil
      assert cleared.external_organizer == nil
    end
  end

  describe "publish - cabin blackout prompt" do
    setup [:create_admin]

    test "clicking Publish on a cabin event opens the blackout prompt instead of publishing",
         %{conn: conn, admin: admin} do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "Block the booking calendar?"
      assert html =~ "Clear Lake Cabin"
      assert has_element?(view, "#event-blackout-prompt-modal")

      # Event is not published until the admin resolves the prompt.
      assert Repo.get!(Event, event.id).state == :draft
      assert Bookings.list_blackouts_from_db(:clear_lake) == []
    end

    test "Add blackout & publish creates the blackout and publishes the event",
         %{
           conn: conn,
           admin: admin
         } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("button[phx-click=publish-event]") |> render_click()

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=confirm-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published

      assert [blackout] = Bookings.list_blackouts_from_db(:clear_lake)
      assert blackout.property == :clear_lake
      assert blackout.start_date == ~D[2030-07-05]
      assert blackout.end_date == ~D[2030-07-07]
      assert blackout.reason =~ "Cabin Retreat"
    end

    test "Publish without blackout publishes the event and adds no blackout", %{
      conn: conn,
      admin: admin
    } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("button[phx-click=publish-event]") |> render_click()

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=skip-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
      assert Bookings.list_blackouts_from_db(:clear_lake) == []
    end

    test "non-cabin event publishes immediately without a prompt", %{
      conn: conn,
      admin: admin
    } do
      event =
        cabin_event(admin, %{
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=publish-event]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
    end

    test "no duplicate blackout when one is added while the prompt is open", %{
      conn: conn,
      admin: admin
    } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("button[phx-click=publish-event]") |> render_click()
      assert has_element?(view, "#event-blackout-prompt-modal")

      # Another admin adds an overlapping blackout before this one confirms.
      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "Beat you to it",
          "start_date" => ~D[2030-07-05],
          "end_date" => ~D[2030-07-07]
        })

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=confirm-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published

      assert [%{reason: "Beat you to it"}] =
               Bookings.list_blackouts_from_db(:clear_lake)
    end

    test "prompt is skipped when a blackout already covers the event dates", %{
      conn: conn,
      admin: admin
    } do
      event = cabin_event(admin)

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "Existing hold",
          "start_date" => ~D[2030-07-04],
          "end_date" => ~D[2030-07-08]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=publish-event]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
      # No duplicate blackout was created.
      assert [%{reason: "Existing hold"}] =
               Bookings.list_blackouts_from_db(:clear_lake)
    end

    test "prompt still opens when an overlapping blackout misses event nights",
         %{
           conn: conn,
           admin: admin
         } do
      event = cabin_event(admin)

      # Ends on the event start date: calendar overlap, but occupies no event
      # nights (same-day turnaround). Event Jul 5–7 needs nights Jul 5 and 6.
      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "Previous weekend",
          "start_date" => ~D[2030-07-01],
          "end_date" => ~D[2030-07-05]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "Block the booking calendar?"
      assert has_element?(view, "#event-blackout-prompt-modal")
      assert has_element?(view, "button[phx-click=confirm-blackout]")
      assert Repo.get!(Event, event.id).state == :draft

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=confirm-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published

      reasons =
        :clear_lake
        |> Bookings.list_blackouts_from_db()
        |> Enum.map(& &1.reason)
        |> Enum.sort()

      assert "Previous weekend" in reasons
      assert Enum.any?(reasons, &(&1 =~ "Cabin Retreat"))

      assert Bookings.has_blackout?(:clear_lake, ~D[2030-07-04], ~D[2030-07-05])
      assert Bookings.has_blackout?(:clear_lake, ~D[2030-07-05], ~D[2030-07-06])
      assert Bookings.has_blackout?(:clear_lake, ~D[2030-07-06], ~D[2030-07-07])
      refute Bookings.has_blackout?(:clear_lake, ~D[2030-07-07], ~D[2030-07-08])
    end

    test "prompt still opens when a blackout covers only the first event night",
         %{
           conn: conn,
           admin: admin
         } do
      event = cabin_event(admin)

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "First night only",
          "start_date" => ~D[2030-07-05],
          "end_date" => ~D[2030-07-06]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "Block the booking calendar?"
      assert has_element?(view, "button[phx-click=confirm-blackout]")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=confirm-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
      assert Bookings.has_blackout?(:clear_lake, ~D[2030-07-06], ~D[2030-07-07])
    end

    test "confirm still adds a blackout when a concurrent one only partially covers",
         %{
           conn: conn,
           admin: admin
         } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      view |> element("button[phx-click=publish-event]") |> render_click()
      assert has_element?(view, "#event-blackout-prompt-modal")

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "Partial overlap",
          "start_date" => ~D[2030-07-05],
          "end_date" => ~D[2030-07-06]
        })

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=confirm-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published

      reasons =
        :clear_lake
        |> Bookings.list_blackouts_from_db()
        |> Enum.map(& &1.reason)

      assert "Partial overlap" in reasons
      assert Enum.any?(reasons, &(&1 =~ "Cabin Retreat"))
      assert Bookings.has_blackout?(:clear_lake, ~D[2030-07-06], ~D[2030-07-07])
    end
  end

  describe "publish - existing cabin booking warning" do
    setup [:create_admin]

    defp clear_lake_booking(dates \\ {~D[2030-07-05], ~D[2030-07-07]}) do
      {checkin, checkout} = dates

      booking_fixture(%{
        property: :clear_lake,
        status: :complete,
        checkin_date: checkin,
        checkout_date: checkout
      })
    end

    test "warns about an overlapping booking but still lets the event publish",
         %{conn: conn, admin: admin} do
      event = cabin_event(admin)
      _booking = clear_lake_booking()
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "existing cabin booking"
      assert html =~ "contact the cabin master"
      assert Repo.get!(Event, event.id).state == :draft

      # The warning does not block: skip-blackout still publishes.
      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=skip-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
    end

    test "still prompts when a blackout already covers the dates but a booking overlaps",
         %{conn: conn, admin: admin} do
      event = cabin_event(admin)
      _booking = clear_lake_booking()

      {:ok, _blackout} =
        Bookings.create_blackout(%{
          "property" => :clear_lake,
          "reason" => "Existing hold",
          "start_date" => ~D[2030-07-04],
          "end_date" => ~D[2030-07-08]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "existing cabin booking"
      # No "add blackout" button — one already covers the dates.
      refute has_element?(view, "button[phx-click=confirm-blackout]")
      assert has_element?(view, "button[phx-click=skip-blackout]")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=skip-blackout]")
               |> render_click()

      assert Repo.get!(Event, event.id).state == :published
    end

    test "a booking that only abuts the event dates is not a conflict", %{
      conn: conn,
      admin: admin
    } do
      event = cabin_event(admin)
      # Checkout on the event's start day — same-day turnaround, no overlap.
      _booking = clear_lake_booking({~D[2030-07-02], ~D[2030-07-05]})

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      refute html =~ "existing cabin booking"
      assert html =~ "Block the booking calendar?"
    end
  end

  describe "schedule publish - cabin blackout prompt" do
    setup [:create_admin]

    defp submit_schedule(view, event, publish_at \\ "2030-07-01T09:00") do
      view
      |> element("#schedule_form-#{event.id}")
      |> render_submit(%{"event" => %{"publish_at" => publish_at}})
    end

    test "submitting the schedule form on a cabin event opens the blackout prompt",
         %{conn: conn, admin: admin} do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      submit_schedule(view, event)

      # The component hands off to the parent via send/2; the modal renders
      # once that message is processed.
      html = render(view)
      assert html =~ "Block the booking calendar?"
      assert html =~ "Add blackout &amp; schedule"
      assert has_element?(view, "#event-blackout-prompt-modal")
      assert Repo.get!(Event, event.id).state == :draft
      assert Bookings.list_blackouts_from_db(:clear_lake) == []
    end

    test "Add blackout & schedule creates the blackout and schedules the event",
         %{conn: conn, admin: admin} do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      submit_schedule(view, event)

      view |> element("button[phx-click=confirm-blackout]") |> render_click()

      reloaded = Repo.get!(Event, event.id)
      assert reloaded.state == :scheduled
      assert reloaded.publish_at

      assert [blackout] = Bookings.list_blackouts_from_db(:clear_lake)
      assert blackout.start_date == ~D[2030-07-05]
      assert blackout.end_date == ~D[2030-07-07]
    end

    test "Schedule without blackout schedules the event and adds no blackout",
         %{
           conn: conn,
           admin: admin
         } do
      event = cabin_event(admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      submit_schedule(view, event)
      view |> element("button[phx-click=skip-blackout]") |> render_click()

      assert Repo.get!(Event, event.id).state == :scheduled
      assert Bookings.list_blackouts_from_db(:clear_lake) == []
    end

    test "non-cabin event schedules immediately without a prompt", %{
      conn: conn,
      admin: admin
    } do
      event =
        cabin_event(admin, %{
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114"
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      submit_schedule(view, event)

      refute has_element?(view, "#event-blackout-prompt-modal")
      assert Repo.get!(Event, event.id).state == :scheduled
    end
  end

  describe "agenda chronological warning after PubSub" do
    setup [:create_admin]

    test "clears a false warning after a drag-reorder that restores chronological order",
         %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, title: "Agenda resync"})
      {:ok, agenda} = Agendas.create_agenda(event, %{title: "Day 1"})

      {:ok, late} =
        Agendas.create_agenda_item(event.id, agenda, %{
          title: "Late first",
          start_time: ~T[11:00:00]
        })

      {:ok, early} =
        Agendas.create_agenda_item(event.id, agenda, %{
          title: "Early second",
          start_time: ~T[09:00:00]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")
      assert has_element?(view, "h3", "Chronological Warning")

      # Moving the 09:00 item to the top shifts sibling positions in the DB.
      # The old in-memory patch only updated this one item, so the warning
      # stayed up even though the agenda is now in order.
      assert :ok = Agendas.update_agenda_item_position(event.id, early, 0)

      html = render_agenda_item_event(view, early)
      refute html =~ "Chronological Warning"
      assert html =~ late.title
    end

    test "shows a warning after a drag-reorder that breaks chronological order",
         %{conn: conn, admin: admin} do
      event = event_fixture(%{organizer_id: admin.id, title: "Agenda break"})
      {:ok, agenda} = Agendas.create_agenda(event, %{title: "Day 1"})

      {:ok, _morning} =
        Agendas.create_agenda_item(event.id, agenda, %{
          title: "Morning",
          start_time: ~T[09:00:00]
        })

      {:ok, afternoon} =
        Agendas.create_agenda_item(event.id, agenda, %{
          title: "Afternoon",
          start_time: ~T[11:00:00]
        })

      {:ok, view, html} = live(conn, ~p"/admin/events/#{event.id}/edit")
      refute html =~ "Chronological Warning"

      assert :ok = Agendas.update_agenda_item_position(event.id, afternoon, 0)

      html = render_agenda_item_event(view, afternoon)
      assert html =~ "Chronological Warning"
    end
  end

  # send_update from handle_info is applied on the following render.
  defp render_agenda_item_event(view, agenda_item) do
    send(
      view.pid,
      {Ysc.Agendas,
       %MessagePassingEvents.AgendaItemRepositioned{agenda_item: agenda_item}}
    )

    _ = render(view)
    render(view)
  end

  defp stamp_updated_at(schema, id, datetime) do
    {1, _} =
      Repo.update_all(from(r in schema, where: r.id == ^id),
        set: [updated_at: datetime]
      )

    :ok
  end

  defp pacific_last_edited_label(datetime) do
    DateTimeDisplay.format_pacific_datetime_at(datetime)
  end

  defp utc_last_edited_label(datetime) do
    Timex.format!(datetime, "{Mshort} {D}, {YYYY} at {h12}:{m}{am}")
  end
end
