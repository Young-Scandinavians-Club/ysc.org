defmodule YscWeb.Emails.EventReminderTest do
  use Ysc.DataCase, async: true

  import Ysc.EventsFixtures

  alias YscWeb.Emails.EventReminder
  alias YscWeb.Emails.Notifier

  setup do
    event =
      event_fixture(%{
        location_name: "Golden Gate Park",
        address: "123 Main St, San Francisco, CA",
        start_time: ~T[14:00:00]
      })

    shared = EventReminder.prepare_shared_email_data(event)

    %{event: event, shared: shared}
  end

  defp recipient(attrs \\ %{}) do
    Map.merge(
      %{
        email: "pat@example.com",
        first_name: "Pat",
        user_id: nil,
        ticket_count: 1,
        ticket_links: ["https://ysc.test/t/abc"]
      },
      attrs
    )
  end

  test "template name, subject and registration", %{event: event} do
    assert EventReminder.get_template_name() == "event_reminder"

    assert EventReminder.get_subject(event) ==
             "Reminder: #{event.title} is coming up"

    assert Notifier.template_mappings()["event_reminder"] == EventReminder
  end

  test "subject falls back when the title is unknown" do
    assert EventReminder.get_subject(nil) =~ "coming up"
  end

  test "is transactional so it ignores event notification preferences" do
    assert Ysc.Accounts.EmailCategories.get_category("event_reminder") ==
             :account
  end

  test "prepare_shared_email_data omits per-recipient fields", %{
    event: event,
    shared: shared
  } do
    refute Map.has_key?(shared, :first_name)
    refute Map.has_key?(shared, :ticket_links)
    assert shared.event.title == event.title
    assert shared.event_date_time =~ "2:00 PM"
    assert shared.event_url =~ "/events/#{event.id}"
  end

  test "renders event details and the ticket link", %{shared: shared} do
    data = EventReminder.prepare_email_data(shared, recipient())
    html = EventReminder.render(data)

    assert html =~ "Hej Pat"
    assert html =~ "Golden Gate Park"
    assert html =~ "123 Main St"
    assert html =~ ~s(href="https://ysc.test/t/abc")
    assert html =~ "Open your ticket"
    assert html =~ "a ticket for"
  end

  test "pluralises for several tickets and labels extra links", %{
    shared: shared
  } do
    data =
      EventReminder.prepare_email_data(
        shared,
        recipient(%{
          ticket_count: 3,
          ticket_links: ["https://ysc.test/t/one", "https://ysc.test/t/two"]
        })
      )

    assert [
             %{url: "https://ysc.test/t/one", label: "Open your tickets →"},
             %{url: "https://ysc.test/t/two", label: "Open more tickets →"}
           ] = data.ticket_links

    html = EventReminder.render(data)
    assert html =~ "3 tickets for"
    assert html =~ "https://ysc.test/t/two"
  end

  test "omits location, address and age line when the event has none" do
    event =
      event_fixture(%{
        location_name: nil,
        address: nil,
        age_restriction: nil,
        start_time: ~T[14:00:00]
      })

    data =
      event
      |> EventReminder.prepare_shared_email_data()
      |> EventReminder.prepare_email_data(recipient())

    html = EventReminder.render(data)
    refute html =~ "Location:"
    refute html =~ "Address:"
    refute html =~ "or older"
  end

  test "shows the age requirement when the event has one" do
    event = event_fixture(%{age_restriction: 21, start_time: ~T[14:00:00]})

    html =
      event
      |> EventReminder.prepare_shared_email_data()
      |> EventReminder.prepare_email_data(recipient())
      |> EventReminder.render()

    assert html =~ "Must be 21 or older"
  end

  test "falls back to a generic greeting without a first name", %{
    shared: shared
  } do
    data =
      EventReminder.prepare_email_data(shared, recipient(%{first_name: nil}))

    assert data.first_name == YscWeb.Emails.Helpers.attendee_greeting_name(%{})
  end
end
