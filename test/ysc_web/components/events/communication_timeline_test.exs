defmodule YscWeb.Components.Events.CommunicationTimelineTest do
  use Ysc.DataCase, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Ysc.EventsFixtures

  alias Ysc.EventPhotos
  alias Ysc.Events
  alias Ysc.Events.EventUpdate
  alias YscWeb.Components.Events.CommunicationTimeline

  # The ticket reminder entry depends on how far away the event is, so the
  # tests below that are about other entries leave it out; it has its own
  # describe block.
  defp entries_without_ticket_reminder(event, updates, collection) do
    event
    |> CommunicationTimeline.build_entries(updates, collection)
    |> Enum.reject(&(&1.type == :ticket_reminder))
  end

  describe "build_entries/3" do
    test "includes sent event update" do
      organizer = Ysc.AccountsFixtures.user_fixture()
      event = event_fixture(%{organizer_id: organizer.id, state: :published})

      {:ok, update} =
        Events.create_event_update(event, %{
          title: "Venue Change",
          raw_body: "<p>Moved indoors</p>",
          rendered_body: "<p>Moved indoors</p>",
          sent_by_id: organizer.id
        })

      {:ok, update} = Events.mark_event_update_sent(update, 12)

      [entry] = entries_without_ticket_reminder(event, [update], nil)

      assert entry.type == :event_update
      assert entry.title == "Venue Change"
      assert entry.status == :sent
      assert entry.recipient_label == "12 email(s)"
      assert "Email" in entry.badges
    end

    test "includes SMS badge and recipient label when send_sms is enabled" do
      organizer = Ysc.AccountsFixtures.user_fixture()
      event = event_fixture(%{organizer_id: organizer.id, state: :published})

      {:ok, update} =
        Events.create_event_update(event, %{
          title: "Gate code",
          raw_body: "<p>Code is 1234</p>",
          rendered_body: "<p>Code is 1234</p>",
          send_sms: true,
          sms_body: "[YSC] Gate code: Code is 1234",
          sent_by_id: organizer.id
        })

      {:ok, update} = Events.mark_event_update_sent(update, 12)

      {:ok, update} =
        Events.mark_event_update_sms_sent(update, 5, update.sms_body)

      [entry] = entries_without_ticket_reminder(event, [update], nil)

      assert "Email" in entry.badges
      assert "SMS" in entry.badges
      assert entry.recipient_label == "12 email(s) · 5 SMS"
    end

    test "includes pending event update" do
      organizer = Ysc.AccountsFixtures.user_fixture()
      event = event_fixture(%{organizer_id: organizer.id, state: :published})

      {:ok, update} =
        Events.create_event_update(event, %{
          title: nil,
          raw_body: "<p>Pending</p>",
          rendered_body: "<p>Pending</p>",
          sent_by_id: organizer.id
        })

      [entry] = entries_without_ticket_reminder(event, [update], nil)

      assert entry.status == :pending
      assert entry.title == "Event Update"
    end

    test "includes sent publication notification" do
      organizer = Ysc.AccountsFixtures.user_fixture()
      event = event_fixture(%{organizer_id: organizer.id, state: :published})

      {:ok, event} = Events.mark_event_notification_sent(event, 42)

      [entry] = entries_without_ticket_reminder(event, [], nil)

      assert entry.type == :event_published
      assert entry.title == "New Event Announcement"
      assert entry.recipient_label == "42 member(s) notified"
    end

    test "includes scheduled publication notification when not yet sent" do
      organizer = Ysc.AccountsFixtures.user_fixture()

      published_at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          published_at: published_at,
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      [entry] = entries_without_ticket_reminder(event, [], nil)

      assert entry.type == :event_published
      assert entry.status == :scheduled
      assert "Scheduled" in entry.badges
    end

    test "includes sent photo reminder" do
      organizer = Ysc.AccountsFixtures.user_fixture()
      event = event_fixture(%{organizer_id: organizer.id, state: :published})
      {:ok, collection} = EventPhotos.ensure_collection_for_event(event)
      {:ok, collection} = EventPhotos.mark_reminder_sent(collection, 8)

      [entry] = entries_without_ticket_reminder(event, [], collection)

      assert entry.type == :photo_reminder
      assert entry.title == "Photo Upload Reminder"
      assert entry.preview =~ "8 attendee(s)"
    end

    test "sorts sent entries newest first with scheduled at bottom" do
      organizer = Ysc.AccountsFixtures.user_fixture()

      published_at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          published_at: published_at,
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      older =
        %EventUpdate{
          id: Ecto.ULID.generate(),
          title: "Older",
          rendered_body: "<p>old</p>",
          sent_at: DateTime.add(DateTime.utc_now(), -3600, :second),
          inserted_at: DateTime.add(DateTime.utc_now(), -7200, :second),
          recipient_count: 1,
          show_on_event_page: false
        }

      newer =
        %EventUpdate{
          id: Ecto.ULID.generate(),
          title: "Newer",
          rendered_body: "<p>new</p>",
          sent_at: DateTime.utc_now(),
          inserted_at: DateTime.utc_now(),
          recipient_count: 2,
          show_on_event_page: false
        }

      entries = entries_without_ticket_reminder(event, [older, newer], nil)

      assert Enum.at(entries, 0).title == "Newer"
      assert List.last(entries).status == :scheduled
    end
  end

  describe "communication_timeline/1" do
    test "shows times on the Pacific clock, not UTC" do
      # 18:00 UTC in December is 10:00 AM Pacific (PST).
      entry = %{
        id: "photo-reminder-scheduled-1",
        type: :photo_reminder,
        status: :scheduled,
        occurred_at: ~U[2026-12-07 18:00:00Z],
        sort_at: ~U[2026-12-07 18:00:00Z],
        title: "Photo Upload Reminder",
        preview: "Attendees will receive photo upload links.",
        icon: "hero-camera",
        badges: ["Automated Email", "Scheduled"],
        recipient_label: nil,
        sent_by_name: nil
      }

      html =
        render_component(
          &CommunicationTimeline.communication_timeline/1,
          entries: [entry]
        )

      assert html =~ "Scheduled for Dec 07, 2026 at 10:00 AM"
      refute html =~ "06:00 PM"
    end
  end

  describe "ticket reminder entry" do
    defp published_event(attrs) do
      organizer = Ysc.AccountsFixtures.user_fixture()

      event_fixture(
        Map.merge(
          %{organizer_id: organizer.id, state: :published},
          attrs
        )
      )
    end

    defp reminder_entry(event) do
      event
      |> CommunicationTimeline.build_entries([], nil)
      |> Enum.find(&(&1.type == :ticket_reminder))
    end

    test "is scheduled while the reminder time is still ahead" do
      event =
        published_event(%{
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      entry = reminder_entry(event)

      assert entry.status == :scheduled
      assert entry.title == "Event Reminder"
      assert "Scheduled" in entry.badges
      assert entry.occurred_at == Ysc.Events.TicketReminders.scheduled_at(event)
    end

    test "shows who was reminded once sent" do
      event =
        published_event(%{
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      sent_at = DateTime.truncate(DateTime.utc_now(), :second)

      event = %{
        event
        | ticket_reminder_sent_at: sent_at,
          ticket_reminder_recipient_count: 14
      }

      entry = reminder_entry(event)

      assert entry.status == :sent
      assert entry.occurred_at == sent_at
      assert entry.recipient_label == "14 ticket holder(s) queued"
      assert entry.preview =~ "queued reminder emails"
      refute entry.preview =~ "reminded"
    end

    test "is not shown for events that are not published" do
      event =
        published_event(%{
          state: :draft,
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      assert reminder_entry(event) == nil
    end

    test "renders with the reminder icon styling" do
      event =
        published_event(%{
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      html =
        render_component(
          &CommunicationTimeline.communication_timeline/1,
          entries: [reminder_entry(event)]
        )

      assert html =~ "Event Reminder"
      assert html =~ "bg-amber-100"
      assert html =~ "text-amber-600"
    end

    test "is not shown for an event without a start date" do
      event = %{published_event(%{}) | start_date: nil}

      assert reminder_entry(event) == nil
    end

    test "omits the recipient count when it was not recorded" do
      event =
        published_event(%{
          start_date:
            DateTime.add(DateTime.utc_now(), 7, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      event = %{
        event
        | ticket_reminder_sent_at:
            DateTime.truncate(DateTime.utc_now(), :second)
      }

      assert reminder_entry(event).recipient_label == nil
    end

    test "is not shown once the reminder time has passed unsent" do
      event =
        published_event(%{
          start_date:
            DateTime.add(DateTime.utc_now(), -2, :day)
            |> DateTime.truncate(:second),
          start_time: ~T[18:00:00]
        })

      assert reminder_entry(event) == nil
    end
  end
end
