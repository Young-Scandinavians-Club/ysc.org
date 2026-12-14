defmodule Ysc.Events.TicketRemindersTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Events
  alias Ysc.Events.TicketReminders
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.AccessToken
  alias YscWeb.Emails.Helpers, as: EmailHelpers

  @la "America/Los_Angeles"

  # An event starting at the given UTC instant. Event dates are Pacific
  # calendar days stored as midnight UTC and times are Pacific wall-clock.
  defp event_starting_at(%DateTime{} = instant, attrs \\ %{}) do
    la = DateTime.shift_zone!(instant, @la)

    %{
      start_date: DateTime.new!(DateTime.to_date(la), ~T[00:00:00], "Etc/UTC"),
      start_time: la |> DateTime.to_time() |> Time.truncate(:second)
    }
    |> Map.merge(attrs)
    |> event_fixture()
  end

  defp in_hours(hours),
    do:
      DateTime.utc_now()
      |> DateTime.add(hours * 3600)
      |> DateTime.truncate(:second)

  defp grant(event, quantity \\ 1, opts \\ []) when is_list(opts) do
    Ysc.Ledgers.ensure_basic_accounts()
    admin = user_fixture()
    buyer = Keyword.get_lazy(opts, :buyer, fn -> user_fixture() end)
    tier = ticket_tier_fixture(%{event_id: event.id, quantity: 20})

    {:ok, order} =
      Tickets.grant_admin_tickets(
        admin.id,
        buyer.id,
        event.id,
        %{tier.id => quantity},
        skip_email: true
      )

    %{order: order, buyer: buyer, tier: tier}
  end

  describe "scheduled_at/1" do
    test "is 24 hours before a timed event starts" do
      start = ~U[2026-12-12 03:00:00Z]
      event = event_starting_at(start)

      assert TicketReminders.scheduled_at(event) == ~U[2026-12-11 03:00:00Z]
    end

    test "stays 24 hours before the start across a DST change" do
      # 10 AM Pacific on Sunday March 8 2026 (PDT) is 17:00 UTC; the day before
      # is still PST, so a wall-clock 10 AM would be 18:00 UTC.
      event =
        event_fixture(%{
          start_date: ~U[2026-03-08 00:00:00Z],
          start_time: ~T[10:00:00]
        })

      assert TicketReminders.scheduled_at(event) == ~U[2026-03-07 17:00:00Z]
    end

    test "is 9 AM Pacific the day before for an event without a start time" do
      event =
        event_fixture(%{start_date: ~U[2026-12-12 00:00:00Z], start_time: nil})

      # 9:00 AM PST on Dec 11 is 17:00 UTC.
      assert TicketReminders.scheduled_at(event) == ~U[2026-12-11 17:00:00Z]
    end

    test "accepts a plain calendar date as the start date" do
      event = %Events.Event{start_date: ~D[2026-12-12], start_time: nil}

      assert TicketReminders.scheduled_at(event) == ~U[2026-12-11 17:00:00Z]
    end

    test "is nil without a start date" do
      assert TicketReminders.scheduled_at(%Events.Event{start_date: nil}) == nil
    end
  end

  describe "due?/2" do
    setup do
      %{event: event_starting_at(~U[2026-12-12 20:00:00Z])}
    end

    test "is not due before the reminder time", %{event: event} do
      refute TicketReminders.due?(event, ~U[2026-12-11 19:59:00Z])
    end

    test "is due from the reminder time until an hour before the start", %{
      event: event
    } do
      assert TicketReminders.due?(event, ~U[2026-12-11 20:00:00Z])
      assert TicketReminders.due?(event, ~U[2026-12-12 12:00:00Z])
      assert TicketReminders.due?(event, ~U[2026-12-12 19:00:00Z])
    end

    test "is not due with under an hour to go or after the start", %{
      event: event
    } do
      refute TicketReminders.due?(event, ~U[2026-12-12 19:01:00Z])
      refute TicketReminders.due?(event, ~U[2026-12-12 21:00:00Z])
    end

    test "is not due once sent", %{event: event} do
      sent = %{event | ticket_reminder_sent_at: ~U[2026-12-11 20:05:00Z]}
      refute TicketReminders.due?(sent, ~U[2026-12-11 21:00:00Z])
    end

    test "is not due without a start date" do
      refute TicketReminders.due?(%Events.Event{
               state: :published,
               start_date: nil
             })
    end

    test "is not due for events that are not published", %{event: event} do
      refute TicketReminders.due?(
               %{event | state: :cancelled},
               ~U[2026-12-12 12:00:00Z]
             )

      refute TicketReminders.due?(
               %{event | state: :draft},
               ~U[2026-12-12 12:00:00Z]
             )
    end
  end

  describe "list_due_events/1" do
    test "returns published events inside their reminder window" do
      due = event_starting_at(in_hours(12))
      _too_early = event_starting_at(in_hours(48))
      _already_started = event_starting_at(in_hours(-5))
      _cancelled = event_starting_at(in_hours(12), %{state: :cancelled})
      _draft = event_starting_at(in_hours(12), %{state: :draft})

      assert [found] = TicketReminders.list_due_events()
      assert found.id == due.id
    end

    test "finds a late-evening event whose stored day started over a day ago" do
      # 10 PM Pacific on Dec 12 is stored as Dec 12 00:00 UTC but starts at
      # Dec 13 06:00 UTC; at Dec 13 01:00 UTC it is five hours away.
      event =
        event_fixture(%{
          start_date: ~U[2026-12-12 00:00:00Z],
          start_time: ~T[22:00:00]
        })

      assert [found] = TicketReminders.list_due_events(~U[2026-12-13 01:00:00Z])
      assert found.id == event.id
    end

    test "skips events that were already reminded" do
      event = event_starting_at(in_hours(12))

      event
      |> Ecto.Changeset.change(
        ticket_reminder_sent_at: DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

      assert TicketReminders.list_due_events() == []
    end
  end

  describe "list_recipients/1" do
    test "reminds the purchaser with a link to the whole order" do
      event = event_starting_at(in_hours(48))
      %{order: order, buyer: buyer} = grant(event, 2)

      assert [recipient] = TicketReminders.list_recipients(event)

      assert recipient.email == String.downcase(buyer.email)
      assert recipient.user_id == buyer.id
      assert recipient.first_name == buyer.first_name
      assert recipient.ticket_count == 2

      assert [link] = recipient.ticket_links
      assert link =~ EmailHelpers.absolute_url("/t/")
      token = String.replace_prefix(link, EmailHelpers.absolute_url("/t/"), "")
      assert {:ok, {:order, order_id}} = AccessToken.verify(token)
      assert order_id == order.id
    end

    test "reminds each attendee with their own tickets" do
      event = event_starting_at(in_hours(48))
      %{order: order} = grant(event, 3)

      [first, second, third] = Enum.sort_by(order.tickets, & &1.id)

      for {ticket, email} <- [
            {first, "guest@example.com"},
            {second, "guest@example.com"},
            {third, "other@example.com"}
          ] do
        {:ok, _} =
          Events.create_ticket_details([
            %{
              ticket_id: ticket.id,
              first_name: "Gus",
              last_name: "Guest",
              email: email
            }
          ])
      end

      recipients = TicketReminders.list_recipients(event)

      assert recipients |> Enum.map(& &1.email) |> Enum.sort() ==
               [
                 "guest@example.com",
                 "other@example.com",
                 String.downcase(
                   order.user_id && Repo.preload(order, :user).user.email
                 )
               ]
               |> Enum.sort()

      guest = Enum.find(recipients, &(&1.email == "guest@example.com"))
      assert guest.ticket_count == 2
      assert guest.user_id == nil
      assert guest.first_name == "Gus"

      [link] = guest.ticket_links
      token = String.replace_prefix(link, EmailHelpers.absolute_url("/t/"), "")

      assert {:ok, {:tickets, ids}} = AccessToken.verify(token)
      assert Enum.sort(ids) == Enum.sort([first.id, second.id])
    end

    test "sends one email to a person who appears on several orders" do
      event = event_starting_at(in_hours(48))
      buyer = user_fixture()
      grant(event, 1, buyer: buyer)
      grant(event, 2, buyer: buyer)

      assert [recipient] = TicketReminders.list_recipients(event)
      assert recipient.ticket_count == 3
      assert length(recipient.ticket_links) == 2
    end

    test "leaves out donations and cancelled tickets" do
      event = event_starting_at(in_hours(48))
      %{order: order} = grant(event, 2)

      [cancelled | _] = order.tickets

      cancelled
      |> Ecto.Changeset.change(status: :cancelled)
      |> Repo.update!()

      assert [%{ticket_count: 1}] = TicketReminders.list_recipients(event)

      donation_event = event_starting_at(in_hours(48))
      %{order: donation_order} = grant(donation_event)

      donation_tier =
        ticket_tier_fixture(%{event_id: donation_event.id, type: :donation})

      [donation_ticket] = donation_order.tickets

      donation_ticket
      |> Ecto.Changeset.change(ticket_tier_id: donation_tier.id)
      |> Repo.update!()

      assert TicketReminders.list_recipients(donation_event) == []
    end

    test "skips orders completed after the reminder time" do
      # The event starts in 10 hours, so its reminder time was 14 hours ago
      # and anyone buying now already has a fresh confirmation email.
      event = event_starting_at(in_hours(10))
      grant(event, 1)

      assert TicketReminders.list_recipients(event) == []
    end

    test "reminds a guest checkout buyer by email" do
      event = event_starting_at(in_hours(48))
      %{order: order} = grant(event, 1)

      order
      |> Ecto.Changeset.change(
        user_id: nil,
        guest_email: "Guest.Buyer@Example.com",
        guest_first_name: "Gus"
      )
      |> Repo.update!()

      assert [recipient] = TicketReminders.list_recipients(event)
      assert recipient.email == "guest.buyer@example.com"
      assert recipient.first_name == "Gus"
      assert recipient.user_id == nil
      assert recipient.ticket_count == 1
    end

    test "skips a purchaser whose email is blank" do
      event = event_starting_at(in_hours(48))
      %{order: order} = grant(event, 1)

      order
      |> Ecto.Changeset.change(user_id: nil, guest_email: "   ")
      |> Repo.update!()

      assert TicketReminders.list_recipients(event) == []
    end

    test "returns nothing for an event without a start date" do
      assert TicketReminders.list_recipients(%Events.Event{
               id: Ecto.ULID.generate(),
               start_date: nil
             }) == []
    end

    test "returns nothing for an event with no tickets" do
      assert TicketReminders.list_recipients(event_starting_at(in_hours(48))) ==
               []
    end

    test "omits grant notes, tier copy, and attendee-answer jsonb" do
      event = event_starting_at(in_hours(48))
      %{order: order, buyer: buyer, tier: tier} = grant(event, 1)

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes reminders must not load",
        cancellation_reason: "cancel copy reminders must not load"
      })
      |> Repo.update!()

      tier
      |> Ecto.Changeset.change(%{
        description: "tier description reminders must not load"
      })
      |> Repo.update!()

      [ticket] = order.tickets

      {:ok, _} =
        Events.create_ticket_details([
          %{
            ticket_id: ticket.id,
            first_name: "Gus",
            last_name: "Guest",
            email: "guest-attendee@example.com",
            answers: %{"q1" => %{"value" => "fat-json"}}
          }
        ])

      {{recipients, [loaded_order]}, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            recipients = TicketReminders.list_recipients(event)

            loaded =
              event.id
              |> TicketReminders.reminder_orders_query(
                TicketReminders.scheduled_at(event)
              )
              |> Repo.all()

            {recipients, loaded}
          end,
          pattern:
            ~r/admin_grant_notes|cancellation_reason|attendee_questions|"answers"|hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert fat_cols == 0
      assert loaded_order.admin_grant_notes == nil
      assert loaded_order.cancellation_reason == nil

      loaded_ticket = hd(loaded_order.tickets)
      assert loaded_ticket.ticket_tier.description == nil
      # `answers` defaults to `%{}` on the schema when the column is omitted.
      refute loaded_ticket.registration.answers == %{
               "q1" => %{"value" => "fat-json"}
             }

      assert loaded_ticket.registration.last_name == nil
      assert loaded_ticket.registration.first_name == "Gus"

      purchaser = Enum.find(recipients, &(&1.user_id == buyer.id))
      assert purchaser.email == String.downcase(buyer.email)
      assert purchaser.ticket_count == 1

      guest = Enum.find(recipients, &(&1.email == "guest-attendee@example.com"))
      assert guest.first_name == "Gus"
      assert guest.user_id == nil
    end
  end

  describe "query explain targets" do
    test "build queries without running them" do
      assert %Ecto.Query{} = TicketReminders.ci_query_explain_query()

      assert %Ecto.Query{} =
               TicketReminders.ci_query_explain_reminder_orders_query()
    end
  end

  describe "delivery_deadline/1" do
    test "is the minimum notice before the start" do
      event = event_starting_at(~U[2026-12-12 20:00:00Z])

      assert TicketReminders.delivery_deadline(event) ==
               ~U[2026-12-12 19:00:00Z]
    end
  end

  describe "claim_and_enqueue/2" do
    setup do
      event = event_starting_at(in_hours(48))
      grant(event, 2)
      %{event: event}
    end

    test "claims once, hands the recipients to the enqueue and records the count",
         %{event: event} do
      test_pid = self()

      assert {:ok, 2} =
               TicketReminders.claim_and_enqueue(event, fn recipients ->
                 send(test_pid, {:recipients, recipients})
                 [:job_one, :job_two]
               end)

      assert_received {:recipients, [%{ticket_count: 2}]}

      event = Repo.get!(Events.Event, event.id)
      assert event.ticket_reminder_sent_at
      assert event.ticket_reminder_recipient_count == 2

      assert :already_sent ==
               TicketReminders.claim_and_enqueue(event, fn _ ->
                 flunk("must not enqueue twice")
               end)
    end

    test "does not claim an event that was cancelled in the meantime", %{
      event: event
    } do
      Events.get_event!(event.id)
      |> Ecto.Changeset.change(state: :cancelled)
      |> Repo.update!()

      assert :already_sent ==
               TicketReminders.claim_and_enqueue(event, fn _ ->
                 flunk("must not enqueue for a cancelled event")
               end)
    end

    test "leaves an event with nobody to remind unclaimed" do
      empty = event_starting_at(in_hours(48))

      assert :no_recipients ==
               TicketReminders.claim_and_enqueue(empty, fn _ ->
                 flunk("must not enqueue without recipients")
               end)

      assert Repo.get!(Events.Event, empty.id).ticket_reminder_sent_at == nil
    end

    test "leaves the event unclaimed when enqueuing fails", %{event: event} do
      assert_raise RuntimeError, "boom", fn ->
        TicketReminders.claim_and_enqueue(event, fn _ -> raise "boom" end)
      end

      assert Repo.get!(Events.Event, event.id).ticket_reminder_sent_at == nil
    end
  end
end
