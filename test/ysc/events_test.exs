defmodule Ysc.EventsTest do
  use Ysc.DataCase, async: false

  alias Ysc.Accounts.User
  alias Ysc.Agendas
  alias Ysc.Avatars
  alias Ysc.Events
  alias Ysc.Events.{Event, EventPricingCache, FaqQuestion, Ticket, TicketTier}
  alias Ysc.Ledgers
  alias Ysc.Repo
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  setup do
    user = user_fixture()
    %{user: user}
  end

  describe "selling fast functionality" do
    test "is_event_selling_fast? returns true when 10+ tickets sold in last 3 days" do
      # Create a user and event
      user = user_fixture()

      # Create an event
      {:ok, event} =
        Events.create_event(%{
          title: "Test Event",
          description: "A test event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day),
          published_at: DateTime.utc_now()
        })

      # Create a ticket tier for the tickets
      {:ok, ticket_tier} =
        Events.create_ticket_tier(%{
          name: "General Admission",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      # Create 10 tickets with recent timestamps (within last 3 days)
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      # 1 day ago
      recent_time = DateTime.add(now, -1, :day)

      # Insert 10 confirmed tickets with ticket_tier_id
      for _i <- 1..10 do
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: ticket_tier.id,
          status: :confirmed,
          inserted_at: recent_time,
          expires_at:
            DateTime.add(
              DateTime.utc_now() |> DateTime.truncate(:second),
              1,
              :day
            )
        }
        |> Repo.insert!()
      end

      # Test the function
      assert Events.event_selling_fast?(event.id) == true
    end

    test "selling_fast_event_ids/1 returns only events at the threshold" do
      user = user_fixture()
      fast = event_fixture()
      slow = event_fixture()
      tier = ticket_tier_fixture(%{event_id: fast.id})

      recent_time =
        DateTime.add(DateTime.utc_now(), -1, :day) |> DateTime.truncate(:second)

      for _i <- 1..5 do
        Repo.insert!(%Ticket{
          id: Ecto.ULID.generate(),
          event_id: fast.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed,
          inserted_at: recent_time,
          expires_at:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second)
        })
      end

      ids = Events.selling_fast_event_ids([fast.id, slow.id, nil, fast.id])
      assert MapSet.member?(ids, fast.id)
      refute MapSet.member?(ids, slow.id)
    end

    test "selling_fast_event_ids/1 does not query for an empty list" do
      {ids, count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.selling_fast_event_ids([]) end,
          pattern: ~r/FROM "tickets"/i,
          caller_pids: [self()]
        )

      assert ids == MapSet.new()
      assert count == 0
    end

    test "is_event_selling_fast? returns false when less than 10 tickets sold in last 3 days" do
      # Create a user and event
      user = user_fixture()

      # Create an event
      {:ok, event} =
        Events.create_event(%{
          title: "Test Event 2",
          description: "A test event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day),
          published_at: DateTime.utc_now()
        })

      # Create only 5 tickets with recent timestamps
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      # 1 day ago
      recent_time = DateTime.add(now, -1, :day)

      # Insert 5 confirmed tickets
      for _i <- 1..5 do
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          status: :confirmed,
          inserted_at: recent_time,
          expires_at:
            DateTime.add(
              DateTime.utc_now() |> DateTime.truncate(:second),
              1,
              :day
            )
        }
        |> Repo.insert!()
      end

      # Test the function
      assert Events.event_selling_fast?(event.id) == false
    end

    test "is_event_selling_fast? returns false when tickets are older than 3 days" do
      # Create a user and event
      user = user_fixture()

      # Create an event
      {:ok, event} =
        Events.create_event(%{
          title: "Test Event 3",
          description: "A test event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day),
          published_at: DateTime.utc_now()
        })

      # Create 15 tickets with old timestamps (more than 3 days ago)
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      # 5 days ago
      old_time = DateTime.add(now, -5, :day)

      # Insert 15 confirmed tickets
      for _i <- 1..15 do
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          status: :confirmed,
          inserted_at: old_time,
          expires_at:
            DateTime.add(
              DateTime.utc_now() |> DateTime.truncate(:second),
              1,
              :day
            )
        }
        |> Repo.insert!()
      end

      # Test the function
      assert Events.event_selling_fast?(event.id) == false
    end

    test "count_recent_tickets_sold returns correct count excluding donations" do
      user = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Test Event 4",
          description: "A test event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, paid_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      recent_time = DateTime.add(now, -1, :day)
      old_time = DateTime.add(now, -5, :day)

      expires_at = DateTime.add(now, 1, :day)

      for _i <- 1..3 do
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: paid_tier.id,
          status: :confirmed,
          inserted_at: recent_time,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end

      for _i <- 1..2 do
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: paid_tier.id,
          status: :confirmed,
          inserted_at: old_time,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end

      %Ticket{
        id: Ecto.ULID.generate(),
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: donation_tier.id,
        status: :confirmed,
        inserted_at: recent_time,
        expires_at: expires_at
      }
      |> Repo.insert!()

      %Ticket{
        id: Ecto.ULID.generate(),
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: paid_tier.id,
        status: :pending,
        inserted_at: recent_time,
        expires_at: expires_at
      }
      |> Repo.insert!()

      assert Events.count_recent_tickets_sold(event.id) == 3
    end
  end

  describe "event changeset with tickets_tbd" do
    test "accepts tickets_tbd as true", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert event.tickets_tbd == true
    end

    test "defaults tickets_tbd to false when not set", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert event.tickets_tbd == false
    end
  end

  describe "event CRUD operations" do
    test "create_event/1 creates an event", %{user: user} do
      attrs = %{
        title: "New Event",
        description: "Event description",
        state: :published,
        organizer_id: user.id,
        start_date: DateTime.add(DateTime.utc_now(), 30, :day),
        published_at: DateTime.utc_now()
      }

      assert {:ok, %Ysc.Events.Event{} = event} = Events.create_event(attrs)
      assert event.title == "New Event"
      assert event.organizer_id == user.id
    end

    test "create_event/1 retries when reference_id is already taken", %{
      user: user
    } do
      {:ok, first} =
        Events.create_event(%{
          title: "First Collision Event",
          description: "Event description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert {:ok, second} =
               Events.create_event(%{
                 title: "Second Collision Event",
                 description: "Event description",
                 state: :published,
                 organizer_id: user.id,
                 start_date: DateTime.add(DateTime.utc_now(), 31, :day),
                 published_at: DateTime.utc_now(),
                 reference_id: first.reference_id
               })

      assert second.id != first.id
      assert second.reference_id != first.reference_id
      assert second.reference_id =~ ~r/^EVT-\d{6}-[A-Z0-9]{5}$/
    end

    test "create_event/1 returns error changeset when required fields are missing",
         %{
           user: user
         } do
      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_event(%{
                 organizer_id: user.id,
                 start_date: DateTime.add(DateTime.utc_now(), 30, :day),
                 published_at: DateTime.utc_now()
               })

      assert cs.errors[:title]
    end

    test "update_event/2 updates an event", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Original Title",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert {:ok, updated} =
               Events.update_event(event, %{title: "Updated Title"})

      assert updated.title == "Updated Title"
    end

    test "delete_event/1 marks draft event as deleted", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "To Delete",
          description: "Description",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:ok, deleted} = Events.delete_event(event, actor: :system)
      assert deleted.state == :deleted
    end

    test "delete_event/1 refuses published events", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Published Keep",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert {:error, :invalid_state} =
               Events.delete_event(event, actor: :system)

      assert Events.get_event!(event.id).state == :published
    end

    test "delete_event/2 lets a volunteer delete a draft", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Volunteer Draft Delete",
          description: "Description",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:ok, deleted} =
               Events.delete_event(event,
                 actor: user_fixture(%{role: :volunteer})
               )

      assert deleted.state == :deleted
    end

    test "delete_event/2 refuses every caller that gives no actor", %{
      user: user
    } do
      {:ok, draft} =
        Events.create_event(%{
          title: "No Actor Draft",
          description: "Description",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:error, :unauthorized} = Events.delete_event(draft)

      assert {:error, :unauthorized} =
               Events.delete_event(draft,
                 actor: user_fixture(%{role: :member})
               )

      assert Events.get_event!(draft.id).state == :draft
    end

    test "delete_event/2 refuses scheduled events for volunteers", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Scheduled Keep",
          description: "Description",
          state: :scheduled,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          publish_at: DateTime.add(DateTime.utc_now(), 1, :day),
          published_at: nil
        })

      assert {:error, :unauthorized} =
               Events.delete_event(event,
                 actor: user_fixture(%{role: :volunteer})
               )

      assert Events.get_event!(event.id).state == :scheduled
    end

    test "delete_event/2 allows scheduled deletes for full admins", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Scheduled Admin Delete",
          description: "Description",
          state: :scheduled,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          publish_at: DateTime.add(DateTime.utc_now(), 1, :day),
          published_at: nil
        })

      assert {:ok, deleted} =
               Events.delete_event(event, actor: user_fixture(%{role: :admin}))

      assert deleted.state == :deleted
    end
  end

  describe "copy_event/1" do
    test "creates a draft event with copied details and new reference_id", %{
      user: user
    } do
      {:ok, source} =
        Events.create_event(%{
          title: "Original Event",
          description: "Original description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert {:ok, copied} = Events.copy_event(source, user.id, actor: :system)

      assert copied.state == :draft
      assert copied.title == "Copy of Original Event"
      assert copied.description == source.description
      assert copied.organizer_id == source.organizer_id
      refute copied.reference_id == source.reference_id
      assert copied.published_at == nil
      assert copied.publish_at == nil
      assert copied.id != source.id
    end

    test "sets the organizer to the user performing the copy, not the original creator",
         %{user: original_creator} do
      copying_user = user_fixture()

      {:ok, source} =
        Events.create_event(%{
          title: "Original Event",
          description: "Original description",
          state: :published,
          organizer_id: original_creator.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert {:ok, copied} =
               Events.copy_event(source, copying_user.id, actor: :system)

      assert copied.organizer_id == copying_user.id
      refute copied.organizer_id == original_creator.id
    end

    test "copies agendas and agenda items", %{user: user} do
      {:ok, source} =
        Events.create_event(%{
          title: "Event With Agenda",
          description: "Desc",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, agenda} = Agendas.create_agenda(source, %{title: "Day 1"})

      {:ok, _item} =
        Agendas.create_agenda_item(source.id, agenda, %{
          title: "Opening Session"
        })

      source =
        Events.get_event!(source.id) |> Repo.preload(agendas: :agenda_items)

      assert {:ok, copied} = Events.copy_event(source, user.id, actor: :system)

      copied =
        Events.get_event!(copied.id) |> Repo.preload(agendas: :agenda_items)

      assert length(copied.agendas) == 1
      assert hd(copied.agendas).title == "Day 1"
      assert hd(copied.agendas).event_id == copied.id
      assert length(hd(copied.agendas).agenda_items) == 1
      assert hd(hd(copied.agendas).agenda_items).title == "Opening Session"
    end

    test "copies ticket tiers but not tickets", %{user: user} do
      {:ok, source} =
        Events.create_event(%{
          title: "Event With Tiers",
          description: "Desc",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "General",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: source.id
        })

      source = Events.get_event!(source.id) |> Repo.preload(:ticket_tiers)

      assert {:ok, copied} = Events.copy_event(source, user.id, actor: :system)

      copied = Events.get_event!(copied.id) |> Repo.preload(:ticket_tiers)
      assert length(copied.ticket_tiers) == 1
      assert hd(copied.ticket_tiers).name == "General"
      assert hd(copied.ticket_tiers).event_id == copied.id

      tickets = Events.list_tickets_for_event(copied.id)
      assert tickets == []
    end

    test "does not copy ticket tiers when the actor is a volunteer (Finding 55)",
         %{user: user} do
      {:ok, source} =
        Events.create_event(%{
          title: "Event With Free Tier",
          description: "Desc",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _free} =
        Events.create_ticket_tier(%{
          name: "RSVP",
          type: :free,
          quantity: 50,
          event_id: source.id
        })

      {:ok, _paid} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: source.id
        })

      source = Events.get_event!(source.id) |> Repo.preload(:ticket_tiers)

      assert {:ok, copied} =
               Events.copy_event(source, user.id,
                 actor: user_fixture(%{role: :volunteer})
               )

      copied = Events.get_event!(copied.id) |> Repo.preload(:ticket_tiers)
      assert copied.ticket_tiers == []
    end

    test "still copies ticket tiers when the actor is an admin", %{user: user} do
      {:ok, source} =
        Events.create_event(%{
          title: "Admin Copy Keeps Tiers",
          description: "Desc",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _free} =
        Events.create_ticket_tier(%{
          name: "RSVP",
          type: :free,
          quantity: 50,
          event_id: source.id
        })

      source = Events.get_event!(source.id) |> Repo.preload(:ticket_tiers)

      assert {:ok, copied} =
               Events.copy_event(source, user.id,
                 actor: user_fixture(%{role: :admin})
               )

      copied = Events.get_event!(copied.id) |> Repo.preload(:ticket_tiers)
      assert length(copied.ticket_tiers) == 1
      assert hd(copied.ticket_tiers).type == :free
    end

    test "does not copy ticket tiers when no actor is given", %{
      user: user
    } do
      {:ok, source} =
        Events.create_event(%{
          title: "Unknown Role Skips Tiers",
          description: "Desc",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _free} =
        Events.create_ticket_tier(%{
          name: "RSVP",
          type: :free,
          quantity: 50,
          event_id: source.id
        })

      source = Events.get_event!(source.id) |> Repo.preload(:ticket_tiers)

      assert {:ok, copied} =
               Events.copy_event(source, user.id)

      copied = Events.get_event!(copied.id) |> Repo.preload(:ticket_tiers)
      assert copied.ticket_tiers == []
    end

    test "copies FAQ questions", %{user: user} do
      {:ok, source} =
        Events.create_event(%{
          title: "Event With FAQ",
          description: "Desc",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      %FaqQuestion{}
      |> Ecto.Changeset.change(%{
        event_id: source.id,
        question: "When?",
        answer: "Tomorrow."
      })
      |> Repo.insert!()

      source = Events.get_event!(source.id) |> Repo.preload(:faq_questions)

      assert {:ok, copied} = Events.copy_event(source, user.id, actor: :system)

      copied = Events.get_event!(copied.id) |> Repo.preload(:faq_questions)
      assert length(copied.faq_questions) == 1
      faq = hd(copied.faq_questions)
      assert faq.question == "When?"
      assert faq.answer == "Tomorrow."
      assert faq.event_id == copied.id
    end
  end

  describe "ticket tier management" do
    test "create_ticket_tier/1 creates a tier", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event with Tiers",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      attrs = %{
        name: "VIP Tier",
        type: :paid,
        price: Money.new(100, :USD),
        quantity: 50,
        event_id: event.id
      }

      assert {:ok, %Ysc.Events.TicketTier{} = tier} =
               Events.create_ticket_tier(attrs)

      assert tier.name == "VIP Tier"
      assert tier.event_id == event.id
    end

    test "update_ticket_tier/2 updates a tier", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Original Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      assert {:ok, updated} =
               Events.update_ticket_tier(tier, %{name: "Updated Tier"})

      assert updated.name == "Updated Tier"
    end

    test "delete_ticket_tier/1 deletes a tier", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "To Delete",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      assert {:ok, _deleted} = Events.delete_ticket_tier(tier)
      assert Events.get_ticket_tier(tier.id) == nil
    end

    test "create_ticket_tier/1 normalizes 'nil' string in description to nil",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      attrs = %{
        name: "Tier",
        type: :paid,
        price: Money.new(100, :USD),
        quantity: 50,
        event_id: event.id,
        description: "nil"
      }

      assert {:ok, %Ysc.Events.TicketTier{} = tier} =
               Events.create_ticket_tier(attrs)

      assert tier.description == nil
    end
  end

  describe "tickets_tbd functionality" do
    test "set_tickets_tbd/2 sets flag to true", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event TBD",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert event.tickets_tbd == false

      assert {:ok, updated} = Events.set_tickets_tbd(event, true)
      assert updated.tickets_tbd == true
    end

    test "set_tickets_tbd/2 refuses to enable TBD when ticket tiers exist", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Event with tiers",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id
        })

      event = Events.get_event!(event.id)

      assert {:error, :ticket_tiers_exist} =
               Events.set_tickets_tbd(event, true)

      assert Events.get_event!(event.id).tickets_tbd == false
    end

    test "set_tickets_tbd/2 sets flag to false", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event TBD",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert {:ok, updated} = Events.set_tickets_tbd(event, false)
      assert updated.tickets_tbd == false
    end

    test "create_ticket_tier/1 auto-clears tickets_tbd flag when first tier is added",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event TBD",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _} = Events.set_tickets_tbd(event, true)
      event = Events.get_event!(event.id)
      assert event.tickets_tbd == true

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "First Tier",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id
        })

      event = Events.get_event!(event.id)
      assert event.tickets_tbd == false
    end

    test "create_ticket_tier/1 does not affect tickets_tbd if already false", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      assert event.tickets_tbd == false

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id
        })

      event = Events.get_event!(event.id)
      assert event.tickets_tbd == false
    end

    test "list_upcoming_events returns pricing_info display_text 'Tickets Coming Soon' when tickets_tbd is true",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event TBD Soon",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      [loaded | _] = Events.list_upcoming_events(10)
      assert loaded.id == event.id
      assert loaded.pricing_info.display_text == "Tickets Coming Soon"
    end
  end

  describe "ticket counting" do
    test "count_tickets_for_tier/1 returns correct count", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      # Create some tickets
      for _i <- 1..5 do
        %Ysc.Events.Ticket{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: user.id,
          status: :confirmed
        }
        |> Ysc.Repo.insert!()
      end

      count = Events.count_tickets_for_tier(tier.id)
      assert count == 5
    end

    test "count_total_tickets_sold_for_event/1 returns correct count", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      # Create some tickets
      for _i <- 1..3 do
        %Ysc.Events.Ticket{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: user.id,
          status: :confirmed
        }
        |> Ysc.Repo.insert!()
      end

      count = Events.count_total_tickets_sold_for_event(event.id)
      assert count == 3
    end
  end

  describe "event queries" do
    test "get_event/1 returns event by id" do
      {:ok, event} = create_event_fixture()
      found = Events.get_event(event.id)
      assert found.id == event.id
    end

    test "get_event/1 returns nil for non-existent event" do
      refute Events.get_event(Ecto.ULID.generate())
    end

    test "get_event_by_reference!/1 returns event by reference_id" do
      {:ok, event} = create_event_fixture()
      found = Events.get_event_by_reference!(event.reference_id)
      assert found.id == event.id
    end

    test "get_event_by_reference/1 returns nil for unknown reference_id" do
      assert Events.get_event_by_reference(
               "evt_missing_#{System.unique_integer([:positive])}"
             ) ==
               nil
    end

    test "list_events/1 returns all events" do
      {:ok, event1} = create_event_fixture()
      {:ok, event2} = create_event_fixture()

      events = Events.list_events()
      assert Enum.any?(events, &(&1.id == event1.id))
      assert Enum.any?(events, &(&1.id == event2.id))
    end

    test "list_events_paginated/1 returns paginated events" do
      {:ok, event1} = create_event_fixture()
      {:ok, _event2} = create_event_fixture()

      event1
      |> Ecto.Changeset.change(%{
        raw_details: "<p>admin list should not load this</p>",
        rendered_details: "<p>admin list should not load this</p>"
      })
      |> Repo.update!()

      params = %{page: 1, page_size: 10}

      # Function returns Flop result which is a tuple {:ok, {events, meta}} or error
      result = Events.list_events_paginated(params)
      assert {:ok, {events, meta}} = result
      assert is_list(events)
      assert meta.current_page == 1

      loaded = Enum.find(events, &(&1.id == event1.id))
      assert loaded
      assert loaded.title == event1.title
      assert loaded.description == event1.description
      assert loaded.raw_details == nil
      assert loaded.rendered_details == nil

      for event <- events do
        assert %{registrations: registrations, capacity: capacity} =
                 event.capacity_info

        assert is_integer(registrations)
        assert capacity == :unlimited or is_integer(capacity)
      end
    end

    test "list_events_paginated/1 slims organizer to chip columns" do
      organizer =
        user_fixture(%{
          first_name: "Astrid",
          last_name: "Lindgren"
        })

      {:ok, event} =
        create_event_fixture(%{
          organizer_id: organizer.id,
          title: "Organizer slim #{System.unique_integer([:positive])}"
        })

      params = %{page: 1, page_size: 50}

      {_result, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_events_paginated(params) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_result, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_events_paginated(params) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert {:ok, {events, _meta}} = Events.list_events_paginated(params)
      loaded = Enum.find(events, &(&1.id == event.id))

      assert password_cols == 0
      assert bio_cols == 0
      assert loaded
      assert Ecto.assoc_loaded?(loaded.organizer)
      assert loaded.organizer.first_name == "Astrid"
      assert loaded.organizer.last_name == "Lindgren"
      assert loaded.organizer.hashed_password == nil
      assert loaded.organizer.board_bio == nil
      # The chip falls back to the email, and the avatar is preloaded slim.
      assert loaded.organizer.email
      assert Ecto.assoc_loaded?(loaded.organizer.current_avatar)
    end

    test "list_events_paginated/2 search path slims organizer to name columns" do
      title = "UniqueOrganizerSearch#{System.unique_integer([:positive])}"

      organizer =
        user_fixture(%{
          first_name: "Selma",
          last_name: "Lagerlof"
        })

      {:ok, event} =
        create_event_fixture(%{
          organizer_id: organizer.id,
          title: title
        })

      params = %{page: 1, page_size: 20}

      {_result, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_events_paginated(params, title) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert {:ok, {events, _meta}} =
               Events.list_events_paginated(params, title)

      loaded = Enum.find(events, &(&1.id == event.id))

      assert password_cols == 0
      assert loaded
      assert loaded.organizer.first_name == "Selma"
      assert loaded.organizer.last_name == "Lagerlof"
      assert loaded.organizer.hashed_password == nil
      assert loaded.organizer.board_bio == nil
    end

    test "list_events_paginated/1 capacity_info registrations exclude donation tickets" do
      user = user_fixture()

      {:ok, event} =
        create_event_fixture(%{
          title: "Capacity batch #{System.unique_integer()}",
          max_attendees: 50,
          organizer_id: user.id
        })

      {:ok, paid_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      for _ <- 1..2 do
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: paid_tier.id,
          status: :confirmed
        })
      end

      for _ <- 1..4 do
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: donation_tier.id,
          status: :confirmed
        })
      end

      assert {:ok, {events, _meta}} =
               Events.list_events_paginated(%{page: 1, page_size: 50})

      listed = Enum.find(events, &(&1.id == event.id))
      assert listed.capacity_info.registrations == 2
    end

    test "list_events_paginated/2 filters drafts tab" do
      user = user_fixture()

      {:ok, draft} =
        Events.create_event(%{
          title: "Draft only #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: :drafts)

      assert Enum.any?(rows, &(&1.id == draft.id))
    end

    test "list_events_paginated/2 filters past tab" do
      user = user_fixture()

      {:ok, past} =
        Events.create_event(%{
          title: "Past event #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.utc_now()
            |> DateTime.add(-2, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: :past)

      assert Enum.any?(rows, &(&1.id == past.id))
    end

    test "list_events_paginated/2 filters upcoming tab" do
      user = user_fixture()

      {:ok, upcoming} =
        Events.create_event(%{
          title: "Upcoming tab #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 20, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: :upcoming)

      assert Enum.any?(rows, &(&1.id == upcoming.id))
    end

    test "list_events_paginated/2 accepts tab as string and filters drafts" do
      user = user_fixture()

      {:ok, draft} =
        Events.create_event(%{
          title: "Draft str tab #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 40, :day)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: "drafts")

      assert Enum.any?(rows, &(&1.id == draft.id))
    end

    test "list_events_paginated/2 filters by date_from and date_to" do
      user = user_fixture()
      day = Date.add(Date.utc_today(), 200)

      {:ok, ev} =
        Events.create_event(%{
          title: "Date filter #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.new!(day, ~T[15:00:00], "Etc/UTC"),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 20}
      from_str = Date.to_iso8601(Date.add(day, -1))
      to_str = Date.to_iso8601(Date.add(day, 1))

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params,
                 date_from: from_str,
                 date_to: to_str
               )

      assert Enum.any?(rows, &(&1.id == ev.id))
    end

    test "list_events_paginated/2 with search string opts uses fuzzy search path" do
      user = user_fixture()
      q = "UniqueSearchTitle#{System.unique_integer()}"

      {:ok, ev} =
        Events.create_event(%{
          title: q,
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 50, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} = Events.list_events_paginated(params, q)

      assert Enum.any?(rows, &(&1.id == ev.id))
    end

    test "list_events_paginated/2 treats LIKE wildcards in the query literally" do
      user = user_fixture()
      title = "WildcardEvent#{System.unique_integer([:positive])}"

      {:ok, ev} =
        Events.create_event(%{
          title: title,
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 50, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 50}

      # Without escape_like/1, "%" dumps every admin event list row.
      for wildcard <- ["%", "_", "%%"] do
        assert {:ok, {rows, _meta}} =
                 Events.list_events_paginated(params, wildcard)

        refute Enum.any?(rows, &(&1.id == ev.id))
      end

      assert {:ok, {rows, _meta}} = Events.list_events_paginated(params, title)
      assert Enum.any?(rows, &(&1.id == ev.id))
    end

    test "publish_event/1 returns missing_start_date when start_date is nil" do
      user = user_fixture()

      blank =
        Repo.insert!(%Ysc.Events.Event{
          title: "Has title",
          reference_id: "EVT-NODATE-#{System.unique_integer([:positive])}",
          state: :draft,
          organizer_id: user.id,
          start_date: nil
        })

      assert Events.publish_event(blank) == {:error, :missing_start_date}
    end

    test "list_upcoming_events_paginated/1 clamps page_size to max 100" do
      {rows, meta} =
        Events.list_upcoming_events_paginated(%{
          "page" => "1",
          "page_size" => "500"
        })

      assert meta.page_size == 100
      assert is_list(rows)
    end

    test "list_events_paginated/2 returns error for invalid Flop params" do
      _event = create_event_fixture()

      assert {:error, %Flop.Meta{errors: errors}} =
               Events.list_events_paginated(%{"limit" => "not_a_number"}, [])

      assert Keyword.has_key?(errors, :limit)
    end

    test "count_published_events/0 returns count of published events" do
      {:ok, _event1} = create_event_fixture(%{state: :published})
      {:ok, _event2} = create_event_fixture(%{state: :draft})

      count = Events.count_published_events()
      assert count >= 1
    end

    test "count_upcoming_events/0 returns count of upcoming events" do
      {:ok, _event1} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day)
        })

      count = Events.count_upcoming_events()
      assert count >= 1
    end

    test "has_more_past_events?/1 checks if more past events exist" do
      {:ok, _event1} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), -7, :day)
        })

      result = Events.has_more_past_events?(5)
      assert is_boolean(result)
    end

    test "list_upcoming_events/1 returns upcoming events" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day)
        })

      events = Events.list_upcoming_events(10)
      assert Enum.any?(events, &(&1.id == event.id))
    end

    test "list_upcoming_events_from_db/1 omits event body HTML" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day)
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>list cache should not load this</p>",
        rendered_details: "<p>list cache should not load this</p>"
      })
      |> Repo.update!()

      loaded =
        Events.list_upcoming_events_from_db(10)
        |> Enum.find(&(&1.id == event.id))

      assert loaded
      assert loaded.title == event.title
      refute Map.has_key?(loaded, :raw_details)
      refute Map.has_key?(loaded, :rendered_details)
      refute Map.has_key?(loaded, :publish_at)
      refute Map.has_key?(loaded, :organizer_id)
      refute Map.has_key?(loaded, :age_restriction)
      refute Map.has_key?(loaded, :show_participants)
      refute Map.has_key?(loaded, :place_id)
      refute Map.has_key?(loaded, :lock_version)
      refute Map.has_key?(loaded, :updated_at)
      refute Map.has_key?(loaded, :send_notification)
      assert Map.has_key?(loaded, :published_at)
      assert Map.has_key?(loaded, :inserted_at)
      assert Map.has_key?(loaded, :external_ticket_url)

      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Events.ci_query_explain_upcoming_events_list_query()
        )

      refute sql =~ "age_restriction"
      refute sql =~ "show_participants"
      refute sql =~ "place_id"
      refute sql =~ "lock_version"
      refute sql =~ "organizer_id"
      refute sql =~ ~s("publish_at")
      refute sql =~ "raw_details"
      refute sql =~ "rendered_details"
      assert sql =~ ~s("published_at")
      assert sql =~ "external_ticket_url"
    end

    test "list_upcoming_events_for_feed/1 includes rendered_details without pricing joins" do
      marker = "feed-html-#{System.unique_integer([:positive])}"

      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day)
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>raw #{marker}</p>",
        rendered_details: "<p>rendered #{marker}</p>"
      })
      |> Repo.update!()

      {loaded, html_query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_upcoming_events_for_feed(10)
            |> Enum.find(&(&1.id == event.id))
          end,
          pattern: ~r/FROM "events"/
        )

      assert loaded
      assert loaded.title == event.title
      assert loaded.rendered_details == "<p>rendered #{marker}</p>"
      refute Map.has_key?(loaded, :raw_details)
      refute Map.has_key?(loaded, :pricing_info)
      assert html_query_count == 1
    end

    test "list_past_events/1 returns past events" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), -7, :day)
        })

      events = Events.list_past_events(10)
      assert Enum.any?(events, &(&1.id == event.id))
    end

    test "list_past_events_from_db/1 omits event body HTML" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), -7, :day)
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>past list should not load this</p>",
        rendered_details: "<p>past list should not load this</p>"
      })
      |> Repo.update!()

      loaded =
        Events.list_past_events_from_db(10)
        |> Enum.find(&(&1.id == event.id))

      assert loaded
      refute Map.has_key?(loaded, :raw_details)
      refute Map.has_key?(loaded, :rendered_details)
      refute Map.has_key?(loaded, :publish_at)
      refute Map.has_key?(loaded, :organizer_id)
      refute Map.has_key?(loaded, :age_restriction)
      refute Map.has_key?(loaded, :show_participants)
      refute Map.has_key?(loaded, :place_id)
      refute Map.has_key?(loaded, :lock_version)
      refute Map.has_key?(loaded, :updated_at)
    end

    test "list_recent_and_upcoming_events/0 returns recent and upcoming events" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: DateTime.add(DateTime.utc_now(), 7, :day)
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>expense dropdown should not load this</p>",
        rendered_details: "<p>expense dropdown should not load this</p>"
      })
      |> Repo.update!()

      events = Events.list_recent_and_upcoming_events()
      assert is_list(events)

      loaded = Enum.find(events, &(&1.id == event.id))
      assert loaded
      assert loaded.title == event.title
      assert loaded.raw_details == nil
      assert loaded.rendered_details == nil
    end
  end

  describe "events page visibility window (PST-aware)" do
    defp pst_date(offset_days) do
      "America/Los_Angeles"
      |> DateTime.now!()
      |> DateTime.to_date()
      |> Date.add(offset_days)
    end

    defp bare_date(%Date{} = date) do
      DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
    end

    defp upcoming?(event) do
      Enum.any?(Events.list_upcoming_events(50), &(&1.id == event.id))
    end

    defp past?(event) do
      Enum.any?(Events.list_past_events(50), &(&1.id == event.id))
    end

    defp in_admin_tab?(event, tab) do
      params = %{page: 1, page_size: 50}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: tab)

      Enum.any?(rows, &(&1.id == event.id))
    end

    test "no-time event dated today (PST) is still upcoming" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(0))
        })

      assert upcoming?(event)
      refute past?(event)
      assert in_admin_tab?(event, :upcoming)
      refute in_admin_tab?(event, :past)
    end

    test "no-time event dated yesterday (PST) has moved to past" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(-1))
        })

      refute upcoming?(event)
      assert past?(event)
      refute in_admin_tab?(event, :upcoming)
      assert in_admin_tab?(event, :past)
    end

    test "multi-day event with no end time stays upcoming through the day after its end date" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(-2)),
          end_date: bare_date(pst_date(1))
        })

      assert upcoming?(event)
      refute past?(event)
      assert in_admin_tab?(event, :upcoming)
      refute in_admin_tab?(event, :past)
    end

    test "multi-day event moves to past once its end date and time pass" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(-3)),
          end_date: bare_date(pst_date(-2)),
          end_time: ~T[12:00:00]
        })

      refute upcoming?(event)
      assert past?(event)
      refute in_admin_tab?(event, :upcoming)
      assert in_admin_tab?(event, :past)
    end

    test "timed event with only a start time in the past has moved to past" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(-1)),
          start_time: ~T[08:00:00]
        })

      refute upcoming?(event)
      assert past?(event)
      refute in_admin_tab?(event, :upcoming)
      assert in_admin_tab?(event, :past)
    end

    test "timed event with only a start time that has passed today is still upcoming" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(0)),
          start_time: ~T[00:00:01]
        })

      assert upcoming?(event)
      refute past?(event)
      assert in_admin_tab?(event, :upcoming)
      refute in_admin_tab?(event, :past)
    end

    test "timed event with only a start time tomorrow (PST) is still upcoming" do
      {:ok, event} =
        create_event_fixture(%{
          state: :published,
          start_date: bare_date(pst_date(1)),
          start_time: ~T[08:00:00]
        })

      assert upcoming?(event)
      refute past?(event)
      assert in_admin_tab?(event, :upcoming)
      refute in_admin_tab?(event, :past)
    end
  end

  describe "ticket tier queries" do
    test "list_ticket_tiers_for_event/1 returns tiers for event" do
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      tiers = Events.list_ticket_tiers_for_event(event.id)
      found = Enum.find(tiers, &(&1.id == tier.id))
      assert found
      assert found.name == tier.name
      assert found.description == tier.description
      assert found.sold_tickets_count == 0
    end

    test "list_ticket_tiers_for_event/1 groups sold counts by primary key" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Events.ci_query_explain_ticket_tiers_with_sold_counts_query()
        )

      assert sql =~ ~r/GROUP BY t0\."id" ORDER BY/i
      refute sql =~ ~r/GROUP BY t0\."id",/i
      assert sql =~ "description"
      assert sql =~ "attendee_questions"
    end

    test "listing sold-count query groups by primary key" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Events.ci_query_explain_ticket_tiers_with_sold_counts_for_events_query()
        )

      assert sql =~ ~r/GROUP BY t0\."id" ORDER BY/i
      refute sql =~ ~r/GROUP BY t0\."id",/i
      assert sql =~ "description"
      refute sql =~ "attendee_questions"
    end

    test "list_ticket_tier_member_only_attrs/1 returns policy fields without sold counts" do
      {:ok, event} = create_event_fixture()

      {:ok, regular} =
        create_ticket_tier_fixture(%{event_id: event.id, member_only: false})

      {:ok, member_only} =
        Ysc.Events.create_ticket_tier(%{
          name: "Members",
          type: :paid,
          price: Money.new(20, :USD),
          quantity: 10,
          member_only: true,
          event_id: event.id
        })

      attrs =
        Events.list_ticket_tier_member_only_attrs([
          regular.id,
          member_only.id,
          Ecto.ULID.generate()
        ])

      by_id = Map.new(attrs, &{&1.id, &1})
      assert by_id[regular.id].member_only == false
      assert by_id[member_only.id].member_only == true
      assert Map.has_key?(by_id[regular.id], :type)
      refute Map.has_key?(by_id[regular.id], :sold_tickets_count)
      refute Map.has_key?(by_id[regular.id], :name)
      assert length(attrs) == 2
    end

    test "list_ticket_tier_member_only_attrs/1 is a PK lookup with no ticket join" do
      {:ok, tier} = create_ticket_tier_fixture()

      {_attrs, join_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_ticket_tier_member_only_attrs([tier.id]) end,
          pattern: ~r/JOIN ["']?tickets["']?/i,
          caller_pids: [self()]
        )

      assert join_count == 0
    end

    test "list_ticket_tier_member_only_attrs/1 skips the database for an empty list" do
      {attrs, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_ticket_tier_member_only_attrs([]) end,
          caller_pids: [self()]
        )

      assert attrs == []
      assert query_count == 0
    end

    test "non_donation_sold_count_from_tiers/1 excludes donation tier sales" do
      tiers = [
        %{type: :paid, sold_tickets_count: 3},
        %{type: :donation, sold_tickets_count: 5},
        %{"type" => "paid", "sold_tickets_count" => 2}
      ]

      assert Events.non_donation_sold_count_from_tiers(tiers) == 5
    end

    test "get_ticket_tier!/1 returns tier by id" do
      {:ok, tier} = create_ticket_tier_fixture()
      found = Events.get_ticket_tier!(tier.id)
      assert found.id == tier.id
    end

    test "get_ticket_tier/1 returns tier by id" do
      {:ok, tier} = create_ticket_tier_fixture()
      found = Events.get_ticket_tier(tier.id)
      assert found.id == tier.id
    end

    test "get_ticket_tier/1 returns nil for non-existent tier" do
      refute Events.get_ticket_tier(Ecto.ULID.generate())
    end
  end

  describe "ticket queries" do
    test "list_tickets_for_event/1 returns tickets for event" do
      {:ok, event} = create_event_fixture()
      user = user_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      tickets = Events.list_tickets_for_event(event.id)
      assert Enum.any?(tickets, &(&1.id == ticket.id))
    end

    test "list_tickets_for_user/1 returns tickets for user" do
      user = user_fixture()
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      tickets = Events.list_tickets_for_user(user.id)
      assert Enum.any?(tickets, &(&1.id == ticket.id))
    end

    test "list_upcoming_confirmed_tickets_for_user/2 excludes past events and non-confirmed tickets" do
      user = user_fixture()

      {:ok, upcoming_event} =
        Events.create_event(%{
          title: "Upcoming",
          description: "Soon",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 3, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, past_event} =
        Events.create_event(%{
          title: "Past",
          description: "Gone",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 5, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, upcoming_tier} =
        create_ticket_tier_fixture(%{event_id: upcoming_event.id})

      {:ok, past_tier} = create_ticket_tier_fixture(%{event_id: past_event.id})

      upcoming_ticket =
        create_ticket_fixture(%{
          event_id: upcoming_event.id,
          user_id: user.id,
          ticket_tier_id: upcoming_tier.id,
          status: :confirmed
        })

      past_ticket =
        create_ticket_fixture(%{
          event_id: past_event.id,
          user_id: user.id,
          ticket_tier_id: past_tier.id,
          status: :confirmed
        })

      past_start =
        DateTime.add(DateTime.utc_now(), -10, :day)
        |> DateTime.truncate(:second)

      {:ok, _} =
        past_event
        |> Ecto.Changeset.change(%{start_date: past_start})
        |> Repo.update()

      {:ok, _} =
        upcoming_event
        |> Ecto.Changeset.change(%{
          raw_details: "<p>home tickets should not load this</p>",
          rendered_details: "<p>home tickets should not load this</p>"
        })
        |> Repo.update()

      _pending_ticket =
        create_ticket_fixture(%{
          event_id: upcoming_event.id,
          user_id: user.id,
          ticket_tier_id: upcoming_tier.id,
          status: :pending
        })

      tickets = Events.list_upcoming_confirmed_tickets_for_user(user.id)
      ids = Enum.map(tickets, & &1.id)

      assert upcoming_ticket.id in ids
      refute past_ticket.id in ids
      assert Enum.all?(tickets, &(&1.status == :confirmed))

      loaded = Enum.find(tickets, &(&1.id == upcoming_ticket.id))
      assert loaded.event.title == "Upcoming"
      assert loaded.event.description == "Soon"
      assert loaded.event.raw_details == nil
      assert loaded.event.rendered_details == nil
    end

    # Event days are Pacific calendar days stored as midnight UTC.
    defp ticket_for_event_window(user, title, attrs) do
      {:ok, event} =
        Events.create_event(%{
          title: title,
          description: "Window test",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 5, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed
        })

      event
      |> Ecto.Changeset.change(attrs)
      |> Repo.update!()

      ticket
    end

    defp pacific_day_start(%Date{} = date),
      do: DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

    test "list_upcoming_confirmed_tickets_for_user/2 exclude_ended keeps timed events until their end time" do
      user = user_fixture()
      now = YscWeb.TimeZone.now()
      today = DateTime.to_date(now)
      yesterday = Date.add(today, -1)

      # Started earlier today, ends later today (or tomorrow if near midnight).
      underway =
        ticket_for_event_window(user, "Underway", %{
          start_date: pacific_day_start(today),
          start_time: ~T[00:00:00],
          end_date: pacific_day_start(Date.add(today, 1)),
          end_time: ~T[00:00:00]
        })

      # Ended a day ago.
      ended =
        ticket_for_event_window(user, "Ended", %{
          start_date: pacific_day_start(yesterday),
          start_time: ~T[10:00:00],
          end_date: pacific_day_start(yesterday),
          end_time: ~T[11:00:00]
        })

      # Multi-day event that started yesterday and ends tomorrow.
      multi_day =
        ticket_for_event_window(user, "Multi day", %{
          start_date: pacific_day_start(yesterday),
          start_time: ~T[10:00:00],
          end_date: pacific_day_start(Date.add(today, 1)),
          end_time: ~T[12:00:00]
        })

      ids =
        user.id
        |> Events.list_upcoming_confirmed_tickets_for_user(exclude_ended: true)
        |> Enum.map(& &1.id)

      assert underway.id in ids
      assert multi_day.id in ids
      refute ended.id in ids
    end

    test "list_upcoming_confirmed_tickets_for_user/2 exclude_ended keeps date-only events for the whole day" do
      user = user_fixture()
      today = YscWeb.TimeZone.today()

      todays =
        ticket_for_event_window(user, "Date only today", %{
          start_date: pacific_day_start(today),
          start_time: nil,
          end_date: nil,
          end_time: nil
        })

      yesterdays =
        ticket_for_event_window(user, "Date only yesterday", %{
          start_date: pacific_day_start(Date.add(today, -1)),
          start_time: nil,
          end_date: nil,
          end_time: nil
        })

      ids =
        user.id
        |> Events.list_upcoming_confirmed_tickets_for_user(exclude_ended: true)
        |> Enum.map(& &1.id)

      assert todays.id in ids
      refute yesterdays.id in ids
    end

    test "list_upcoming_confirmed_tickets_for_user/2 event_limit with exclude_ended skips ended events" do
      user = user_fixture()
      today = YscWeb.TimeZone.today()

      ended =
        ticket_for_event_window(user, "Ended earlier", %{
          start_date: pacific_day_start(Date.add(today, -1)),
          start_time: ~T[10:00:00],
          end_date: nil,
          end_time: ~T[11:00:00]
        })

      future_ids =
        for idx <- 1..2 do
          ticket =
            ticket_for_event_window(user, "Future #{idx}", %{
              start_date: pacific_day_start(Date.add(today, idx)),
              start_time: ~T[18:00:00]
            })

          ticket.event_id
        end

      tickets =
        Events.list_upcoming_confirmed_tickets_for_user(user.id,
          exclude_ended: true,
          event_limit: 2
        )

      returned_event_ids = tickets |> Enum.map(& &1.event.id) |> Enum.uniq()

      assert ended.event_id not in returned_event_ids
      assert returned_event_ids == future_ids
    end

    test "list_upcoming_confirmed_tickets_for_user/2 limits distinct events with event_limit" do
      user = user_fixture()

      event_ids =
        for idx <- 1..4 do
          {:ok, event} =
            Events.create_event(%{
              title: "Upcoming #{idx}",
              description: "Soon",
              state: :published,
              organizer_id: user.id,
              start_date:
                DateTime.add(DateTime.utc_now(), idx, :day)
                |> DateTime.truncate(:second),
              published_at: DateTime.utc_now() |> DateTime.truncate(:second)
            })

          {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

          create_ticket_fixture(%{
            event_id: event.id,
            user_id: user.id,
            ticket_tier_id: tier.id,
            status: :confirmed
          })

          event.id
        end

      tickets =
        Events.list_upcoming_confirmed_tickets_for_user(user.id, event_limit: 2)

      returned_event_ids = tickets |> Enum.map(& &1.event.id) |> Enum.uniq()

      assert length(returned_event_ids) == 2
      assert returned_event_ids == Enum.take(event_ids, 2)
    end

    test "list_upcoming_confirmed_tickets_for_user/2 slims tier and order columns" do
      data = Ysc.TestDataFactory.complete_ticket_order()
      user = data.user
      event = data.event
      order = data.order
      tier = hd(data.tiers)

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>home tickets should not load this</p>",
        rendered_details: "<p>home tickets should not load this</p>"
      })
      |> Repo.update!()

      tier
      |> Ecto.Changeset.change(%{
        description: "toast copy the home tickets list must not load"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes the home tickets list must not load",
        cancellation_reason: "cancel copy the home tickets list must not load",
        payment_intent_id: "pi_home_tickets_secret"
      })
      |> Repo.update!()

      from(t in Ticket, where: t.ticket_order_id == ^order.id)
      |> Repo.update_all(set: [status: :confirmed])

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_upcoming_confirmed_tickets_for_user(user.id,
              exclude_ended: true
            )
          end,
          pattern: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
          caller_pids: [self()]
        )

      {_loaded, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_upcoming_confirmed_tickets_for_user(user.id,
              exclude_ended: true
            )
          end,
          pattern:
            ~r/ticket_tiers.*description|t1\."description"|tt0\."description"/i,
          caller_pids: [self()]
        )

      tickets =
        Events.list_upcoming_confirmed_tickets_for_user(user.id,
          exclude_ended: true
        )

      loaded = Enum.find(tickets, &(&1.ticket_tier_id == tier.id))

      assert notes_cols == 0
      assert description_cols == 0
      assert loaded
      assert loaded.ticket_tier.name == tier.name
      assert loaded.ticket_tier.description == nil
      assert loaded.ticket_order.id == order.id
      assert loaded.ticket_order.admin_grant_notes == nil
      assert loaded.ticket_order.payment_intent_id == nil
      assert loaded.event.raw_details == nil
      assert loaded.event.rendered_details == nil
    end

    test "list_events_by_ids/2 returns events in id order" do
      user = user_fixture()
      event_a = event_fixture(%{organizer_id: user.id})
      event_b = event_fixture(%{organizer_id: user.id})

      events =
        Events.list_events_by_ids([event_b.id, event_a.id],
          preloads: [:cover_image]
        )

      assert Enum.map(events, & &1.id) == [event_b.id, event_a.id]
    end

    test "list_events_by_ids/2 omits event-body HTML columns" do
      event =
        event_fixture(%{
          title: "Newsletter slim event",
          raw_details: "<p>must not load this body</p>",
          rendered_details: "<p>must not load this html</p>"
        })

      {events, body_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_events_by_ids([event.id], preloads: [:cover_image])
          end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      [loaded] = events
      assert loaded.id == event.id
      assert loaded.title == "Newsletter slim event"
      assert loaded.description == event.description
      assert is_nil(loaded.raw_details)
      assert is_nil(loaded.rendered_details)
      assert body_cols == 0
    end

    test "list_events_by_ids/2 omits cover image upload_data" do
      image = fat_cover_image_fixture()
      event = event_fixture(%{image_id: image.id})

      {events, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_events_by_ids([event.id], preloads: [:cover_image])
          end,
          pattern: ~r/upload_data|content_hash/i,
          caller_pids: [self()]
        )

      [loaded] = events
      assert loaded.cover_image.id == image.id

      assert loaded.cover_image.optimized_image_path ==
               image.optimized_image_path

      assert loaded.cover_image.alt_text == image.alt_text
      assert is_nil(loaded.cover_image.upload_data)
      assert is_nil(loaded.cover_image.content_hash)
      assert fat_cols == 0
    end

    test "count_tickets_sold_excluding_donations/1 counts non-donation tickets" do
      {:ok, event} = create_event_fixture()
      user = user_fixture()

      {:ok, tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      for _i <- 1..3 do
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed
        })
      end

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: donation_tier.id,
        status: :confirmed
      })

      assert Events.count_tickets_sold_excluding_donations(event.id) == 3
    end

    test "enrich_single_event_with_pricing_from_db ticket_count excludes donations" do
      {:ok, event} = create_event_fixture()
      user = user_fixture()

      {:ok, paid_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: paid_tier.id,
        status: :confirmed
      })

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: donation_tier.id,
        status: :confirmed
      })

      enriched = Events.enrich_single_event_with_pricing_from_db(event)
      assert enriched.ticket_count == 1
    end

    test "enrich_single_event_with_pricing_from_db skips leftover tiers on external events" do
      {:ok, event} =
        create_event_fixture(%{
          external_ticket_url: "https://example.org/tickets",
          external_organizer: "Norwegian Club"
        })

      user = user_fixture()

      {:ok, leftover_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: leftover_tier.id,
        status: :confirmed
      })

      enriched = Events.enrich_single_event_with_pricing_from_db(event)

      assert enriched.ticket_tiers == []
      assert enriched.ticket_count == 0
      assert enriched.pricing_info.display_text == "External Tickets"
    end

    test "enrich_single_event_with_pricing_from_db omits image upload_data" do
      image = fat_cover_image_fixture()
      {:ok, event} = create_event_fixture(%{image_id: image.id})

      {enriched, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.enrich_single_event_with_pricing_from_db(event) end,
          pattern: ~r/upload_data|content_hash/i,
          caller_pids: [self()]
        )

      assert enriched.image.id == image.id
      assert enriched.cover_image.id == image.id
      assert enriched.image.optimized_image_path == image.optimized_image_path
      assert enriched.image.blur_hash == image.blur_hash
      assert enriched.image.width == image.width
      assert is_nil(enriched.image.upload_data)
      assert is_nil(enriched.image.content_hash)
      assert fat_cols == 0
    end

    test "enrich_events_with_pricing_from_db skips images query when none have covers" do
      {:ok, event} = create_event_fixture()

      {_enriched, image_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.enrich_events_with_pricing_from_db([event]) end,
          pattern: ~r/FROM "images"/i,
          caller_pids: [self()]
        )

      assert image_queries == 0
    end

    test "list_upcoming_events_for_user/1 omits cover image upload_data" do
      image = fat_cover_image_fixture()
      {:ok, event} = create_event_fixture(%{image_id: image.id})
      user = user_fixture()
      create_ticket_fixture(%{event_id: event.id, user_id: user.id})

      {tickets, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_upcoming_events_for_user(user.id) end,
          pattern: ~r/upload_data|content_hash/i,
          caller_pids: [self()]
        )

      loaded = Enum.find(tickets, &(&1.event_id == event.id))
      assert loaded
      assert loaded.event.cover_image.id == image.id
      assert loaded.event.cover_image.thumbnail_path == image.thumbnail_path
      assert is_nil(loaded.event.cover_image.upload_data)
      assert fat_cols == 0
    end

    test "list_unique_attendees_for_event/1 returns unique attendees" do
      {:ok, event} = create_event_fixture()
      user1 = user_fixture()
      user2 = user_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user1.id,
        ticket_tier_id: tier.id
      })

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user2.id,
        ticket_tier_id: tier.id
      })

      attendees = Events.list_unique_attendees_for_event(event.id)
      assert length(attendees) >= 2
    end

    test "get_ticket_counts_per_user/1 returns map of user_id to ticket count" do
      {:ok, event} = create_event_fixture()
      user = user_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id
      })

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id
      })

      counts = Events.get_ticket_counts_per_user(event.id)
      assert Map.get(counts, user.id) == 2
    end

    test "attendee_ticket_data_for_event/1 returns sold count, buyers, and per-user counts" do
      {:ok, event} = create_event_fixture()
      user1 = user_fixture()
      user2 = user_fixture()

      {:ok, tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user1.id,
        ticket_tier_id: tier.id,
        status: :confirmed
      })

      for _ <- 1..2 do
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user2.id,
          ticket_tier_id: tier.id,
          status: :confirmed
        })
      end

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user1.id,
        ticket_tier_id: donation_tier.id,
        status: :confirmed
      })

      data = Events.attendee_ticket_data_for_event(event.id)

      assert data.sold_count == 3
      assert Map.get(data.ticket_counts, user1.id) == 1
      assert Map.get(data.ticket_counts, user2.id) == 2
      assert Enum.map(data.ticket_buyers, & &1.id) == [user1.id, user2.id]
    end

    test "attendee_ticket_data_for_event/1 slims buyers to name and avatar columns" do
      {:ok, event} = create_event_fixture()

      user =
        user_fixture(%{
          first_name: "Astrid",
          last_name: "Buyer",
          board_bio: "bio the event page must not load"
        })

      {:ok, tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed
      })

      {_data, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.attendee_ticket_data_for_event(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_data, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.attendee_ticket_data_for_event(event.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      data = Events.attendee_ticket_data_for_event(event.id)
      [buyer] = data.ticket_buyers

      assert password_cols == 0
      assert bio_cols == 0
      assert buyer.first_name == "Astrid"
      assert buyer.last_name == "Buyer"
      assert buyer.hashed_password == nil
      assert buyer.board_bio == nil
      assert buyer.email == nil
      assert Ecto.assoc_loaded?(buyer.current_avatar)
    end

    test "list_event_hosts_by_event_id/1 slims hosts to name and avatar columns" do
      organizer =
        user_fixture(%{
          first_name: "Selma",
          last_name: "Host",
          board_bio: "bio the host chips must not load"
        })

      {:ok, event} = create_event_fixture(%{organizer_id: organizer.id})

      {_hosts, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_event_hosts_by_event_id(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_hosts, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_event_hosts_by_event_id(event.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      [host] = Events.list_event_hosts_by_event_id(event.id)

      assert password_cols == 0
      assert bio_cols == 0
      assert host.id == organizer.id
      assert host.first_name == "Selma"
      assert host.last_name == "Host"
      assert host.hashed_password == nil
      assert host.board_bio == nil
      assert host.email == nil
      assert Ecto.assoc_loaded?(host.current_avatar)
    end

    test "attendee_ticket_data_for_event/1 orders buyers by ticket ULID when inserted_at ties on the same second" do
      {:ok, event} = create_event_fixture()
      first_buyer = user_fixture()
      second_buyer = user_fixture()

      {:ok, tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :paid})

      ticket_first =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: first_buyer.id,
          ticket_tier_id: tier.id,
          status: :confirmed
        })

      ticket_second =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: second_buyer.id,
          ticket_tier_id: tier.id,
          status: :confirmed
        })

      tied_at = ~U[2026-06-15 12:00:00Z]

      Repo.update_all(
        from(t in Ticket, where: t.id in ^[ticket_first.id, ticket_second.id]),
        set: [inserted_at: tied_at, updated_at: tied_at]
      )

      data = Events.attendee_ticket_data_for_event(event.id)

      assert Enum.map(data.ticket_buyers, & &1.id) == [
               first_buyer.id,
               second_buyer.id
             ]
    end
  end

  # Helper functions
  defp create_event_fixture(attrs \\ %{}) do
    user = user_fixture()

    default_attrs = %{
      title: "Test Event #{System.unique_integer()}",
      description: "Test description",
      state: :published,
      organizer_id: user.id,
      start_date: DateTime.add(DateTime.utc_now(), 30, :day),
      published_at: DateTime.utc_now()
    }

    default_attrs
    |> Map.merge(attrs)
    |> Events.create_event()
  end

  defp create_ticket_tier_fixture(attrs \\ %{}) do
    {:ok, event} = create_event_fixture()

    default_attrs = %{
      name: "Test Tier #{System.unique_integer()}",
      type: :paid,
      price: Money.new(50, :USD),
      quantity: 100,
      event_id: event.id
    }

    default_attrs
    |> Map.merge(attrs)
    |> Events.create_ticket_tier()
  end

  defp insert_confirmed_ticket(attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %Ticket{
      id: Ecto.ULID.generate(),
      event_id: attrs.event_id,
      ticket_tier_id: attrs.ticket_tier_id,
      user_id: attrs.user_id,
      status: Map.get(attrs, :status, :confirmed),
      inserted_at: Map.get(attrs, :inserted_at, now),
      expires_at: Map.get(attrs, :expires_at, DateTime.add(now, 1, :day))
    }
    |> Repo.insert!()
  end

  defp create_ticket_fixture(attrs) do
    # Extract provided IDs (handle both atom and string keys)
    provided_event_id = attrs[:event_id] || attrs["event_id"]
    provided_user_id = attrs[:user_id] || attrs["user_id"]
    provided_tier_id = attrs[:ticket_tier_id] || attrs["ticket_tier_id"]

    # Use provided event_id or create a new event
    event =
      if provided_event_id do
        Ysc.Repo.get!(Ysc.Events.Event, provided_event_id)
      else
        {:ok, event} = create_event_fixture()
        event
      end

    # Use provided user_id or create a new user
    user =
      if provided_user_id do
        user = Ysc.Repo.get!(Ysc.Accounts.User, provided_user_id)

        # Ensure user has active membership (required for tickets)
        # Use update_all to ensure the change is committed immediately
        Ysc.Repo.update_all(
          from(u in Ysc.Accounts.User, where: u.id == ^user.id),
          set: [
            lifetime_membership_awarded_at:
              DateTime.truncate(DateTime.utc_now(), :second)
          ]
        )

        # Reload to get the updated user
        Ysc.Repo.get!(Ysc.Accounts.User, provided_user_id)
      else
        user = user_fixture()

        # Ensure user has active membership (required for tickets)
        # Use update_all to ensure the change is committed immediately
        Ysc.Repo.update_all(
          from(u in Ysc.Accounts.User, where: u.id == ^user.id),
          set: [
            lifetime_membership_awarded_at:
              DateTime.truncate(DateTime.utc_now(), :second)
          ]
        )

        # Reload to get the updated user
        Ysc.Repo.get!(Ysc.Accounts.User, user.id)
      end

    # Use provided ticket_tier_id or create a new tier
    tier =
      if provided_tier_id do
        Ysc.Repo.get!(Ysc.Events.TicketTier, provided_tier_id)
      else
        {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})
        tier
      end

    default_attrs = %{
      event_id: event.id,
      user_id: user.id,
      ticket_tier_id: tier.id,
      status: :confirmed,
      expires_at: DateTime.add(DateTime.utc_now(), 30, :day)
    }

    {:ok, ticket} =
      default_attrs
      |> Map.merge(attrs)
      |> Events.create_ticket()

    ticket
  end

  describe "schedule_event/2" do
    test "schedules event for future publication", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Scheduled Event",
          description: "Description",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      publish_at = DateTime.add(DateTime.utc_now(), 1, :day)

      assert {:ok, scheduled} = Events.schedule_event(event, publish_at)
      assert scheduled.publish_at != nil
    end

    test "schedules event with string datetime", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Scheduled Event String",
          description: "Description",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      publish_at =
        DateTime.add(DateTime.utc_now(), 1, :day) |> DateTime.to_iso8601()

      assert {:ok, scheduled} = Events.schedule_event(event, publish_at)
      assert scheduled.publish_at != nil
    end
  end

  describe "get_all_authors/0" do
    test "returns all unique event authors", %{user: user} do
      {:ok, _event} =
        Events.create_event(%{
          title: "Author Test Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      authors = Events.get_all_authors()
      # Function returns list of tuples {name, id}
      assert is_list(authors)
      assert Enum.any?(authors, fn {_name, id} -> id == user.id end)
    end
  end

  describe "get_upcoming_events_with_ticket_tier_counts/0" do
    test "returns upcoming events with ticket tier counts", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Upcoming Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>dashboard should not load this</p>",
        rendered_details: "<p>dashboard should not load this</p>"
      })
      |> Repo.update!()

      events = Events.get_upcoming_events_with_ticket_tier_counts()
      assert is_list(events)

      row =
        Enum.find(events, fn event_map -> event_map.event.id == event.id end)

      assert row
      assert row.event.title == "Upcoming Event"
      assert row.event.description == "Description"
      assert row.event.raw_details == nil
      assert row.event.rendered_details == nil
    end

    test "aggregates sold_tickets_count per tier for the dashboard query", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Sold count event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 10,
          event_id: event.id
        })

      %Ticket{
        id: Ecto.ULID.generate(),
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: user.id,
        status: :confirmed,
        expires_at:
          DateTime.add(DateTime.utc_now(), 1, :day)
          |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

      rows = Events.get_upcoming_events_with_ticket_tier_counts()
      row = Enum.find(rows, fn %{event: e} -> e.id == event.id end)
      assert row
      tier_row = Enum.find(row.ticket_tiers, fn t -> t.id == tier.id end)
      assert tier_row.sold_tickets_count == 1
      assert tier_row.name == "GA"
      assert tier_row.quantity == 10
      assert tier_row.price == Money.new(50, :USD)

      assert Map.keys(tier_row) |> Enum.sort() ==
               [
                 :event_id,
                 :id,
                 :name,
                 :price,
                 :quantity,
                 :sold_tickets_count
               ]
               |> Enum.sort()
    end

    test "dashboard ticket-tier query skips description and lock_version", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Slim tier event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, _tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 10,
          event_id: event.id
        })

      {_rows, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.get_upcoming_events_with_ticket_tier_counts() end,
          patterns: [
            description: ~r/t0\."description"[\s\S]*FROM "ticket_tiers"/i,
            lock_version: ~r/t0\."lock_version"[\s\S]*FROM "ticket_tiers"/i,
            sold: ~r/count\(t1\."id"\) FROM "ticket_tiers"/i
          ],
          caller_pids: [self()]
        )

      assert counts.description == 0
      assert counts.lock_version == 0
      assert counts.sold == 1
    end
  end

  describe "get_upcoming_events_with_ticket_tier_counts/0 event window" do
    defp dashboard_event(user, title, attrs) do
      {:ok, event} =
        Events.create_event(%{
          title: title,
          description: "Window test",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      event |> Ecto.Changeset.change(attrs) |> Repo.update!()
    end

    defp dashboard_event_ids do
      Events.get_upcoming_events_with_ticket_tier_counts()
      |> Enum.map(& &1.event.id)
    end

    defp day_start(%Date{} = date),
      do: DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

    test "keeps events until they are over and date-only events all day", %{
      user: user
    } do
      today = YscWeb.TimeZone.today()
      yesterday = Date.add(today, -1)

      date_only_today =
        dashboard_event(user, "Date only today", %{
          start_date: day_start(today),
          start_time: nil,
          end_date: nil,
          end_time: nil
        })

      underway =
        dashboard_event(user, "Underway", %{
          start_date: day_start(today),
          start_time: ~T[00:00:00],
          end_date: day_start(Date.add(today, 1)),
          end_time: ~T[00:00:00]
        })

      over =
        dashboard_event(user, "Over", %{
          start_date: day_start(yesterday),
          start_time: ~T[10:00:00],
          end_date: nil,
          end_time: ~T[11:00:00]
        })

      date_only_yesterday =
        dashboard_event(user, "Date only yesterday", %{
          start_date: day_start(yesterday),
          start_time: nil,
          end_date: nil,
          end_time: nil
        })

      ids = dashboard_event_ids()

      assert date_only_today.id in ids
      assert underway.id in ids
      refute over.id in ids
      refute date_only_yesterday.id in ids
    end
  end

  describe "list_tickets_for_export/1" do
    test "returns tickets for export", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Export Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      for _i <- 1..3 do
        %Ysc.Events.Ticket{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: user.id,
          status: :confirmed
        }
        |> Ysc.Repo.insert!()
      end

      tickets = Events.list_tickets_for_export(event.id)
      assert is_list(tickets)
      assert length(tickets) >= 3
    end

    test "slims purchaser, tier, and registration columns", %{user: user} do
      user
      |> Ecto.Changeset.change(%{
        board_bio: "bio the CSV export must not load"
      })
      |> Repo.update!()

      {:ok, event} =
        Events.create_event(%{
          title: "Export slim #{System.unique_integer()}",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id,
          description: "tier copy the CSV export must not load"
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      {:ok, detail} =
        Events.create_ticket_detail(%{
          ticket_id: ticket.id,
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com"
        })

      {_loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_tickets_for_export(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_loaded, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_tickets_for_export(event.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      {_loaded, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_tickets_for_export(event.id) end,
          pattern: ~r/ticket_tiers.*description|t0\.\"description\"/i,
          caller_pids: [self()]
        )

      assert [loaded] = Events.list_tickets_for_export(event.id)
      assert password_cols == 0
      assert bio_cols == 0
      assert description_cols == 0
      assert loaded.id == ticket.id
      assert loaded.reference_id == ticket.reference_id
      assert loaded.user.id == user.id
      assert loaded.user.email == user.email
      assert loaded.user.first_name == user.first_name
      assert loaded.user.phone_number == user.phone_number
      assert loaded.user.hashed_password == nil
      assert loaded.user.board_bio == nil
      assert loaded.ticket_tier.id == tier.id
      assert loaded.ticket_tier.name == "GA"
      assert loaded.ticket_tier.description == nil
      assert loaded.ticket_detail.id == detail.id
      assert loaded.ticket_detail.first_name == "Ada"
      assert loaded.ticket_detail.inserted_at == nil
    end

    test "loads guest buyer fields from the ticket order" do
      event = event_fixture()

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Public GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id,
          sale_audience: :public
        })

      now = DateTime.truncate(DateTime.utc_now(), :second)

      order =
        %Ysc.Tickets.TicketOrder{}
        |> Ysc.Tickets.TicketOrder.guest_create_changeset(%{
          guest_email: "Guest.Buyer@Example.com",
          guest_first_name: "Gus",
          guest_last_name: "Buyer",
          event_id: event.id,
          total_amount: Money.new(25, :USD),
          expires_at: DateTime.add(now, 300)
        })
        |> Repo.insert!()

      %Ticket{
        event_id: event.id,
        ticket_tier_id: tier.id,
        ticket_order_id: order.id,
        user_id: nil,
        status: :confirmed,
        expires_at: DateTime.add(now, 1, :day)
      }
      |> Repo.insert!()

      assert [loaded] = Events.list_tickets_for_export(event.id)
      assert loaded.user_id == nil
      assert loaded.ticket_order_id == order.id
      assert loaded.ticket_order.guest_email == "guest.buyer@example.com"
      assert loaded.ticket_order.guest_first_name == "Gus"
      assert loaded.ticket_order.guest_last_name == "Buyer"
      assert loaded.user == nil
    end
  end

  describe "get_ticket_purchase_summary/1" do
    test "returns ticket purchase summary", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Summary Event",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Tier",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      for _i <- 1..2 do
        insert_confirmed_ticket(%{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: user.id
        })
      end

      summary = Events.get_ticket_purchase_summary(event.id)
      # Function returns a list of purchase summaries, not a single map
      assert is_list(summary)
      assert length(summary) == 1
      purchase = Enum.at(summary, 0)
      assert Map.has_key?(purchase, :ticket_count)
      assert Map.has_key?(purchase, :total_amount)
      assert purchase.ticket_count == 2
      assert purchase.total_amount == Money.new(100, :USD)
    end

    test "attaches a preloaded %User{} so purchaser avatars can resolve", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Avatar summary #{System.unique_integer()}",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 100,
          event_id: event.id
        })

      {:ok, avatar} =
        Avatars.create_avatar(user, %{
          source: :upload,
          original_path: "https://example.com/original.webp"
        })

      {:ok, avatar} =
        Avatars.update_processed_avatar(avatar, %{
          processing_state: :completed,
          profile_path: "https://example.com/profile.webp",
          thumb_path: "https://example.com/thumb.webp"
        })

      {:ok, user} = Avatars.set_current_avatar(user, avatar.id)

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: user.id
      })

      [purchase] = Events.get_ticket_purchase_summary(event.id)

      assert %User{} = purchase.user
      assert purchase.user.id == user.id
      assert Ecto.assoc_loaded?(purchase.user.current_avatar)
      assert purchase.user.current_avatar_id == avatar.id

      assert Avatars.resolve_user_avatar_url(purchase.user, :profile) ==
               "https://example.com/profile.webp"
    end

    test "uses max(inserted_at) as purchased_at for the user+tier group", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Purchased at #{System.unique_integer()}",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 100,
          event_id: event.id
        })

      earlier = ~U[2026-08-01 10:00:00Z]
      later = ~U[2026-08-10 18:30:00Z]

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: user.id,
        inserted_at: earlier
      })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: user.id,
        inserted_at: later
      })

      [purchase] = Events.get_ticket_purchase_summary(event.id)
      assert purchase.ticket_count == 2
      assert DateTime.compare(purchase.purchased_at, later) == :eq
    end

    test "groups by user and tier and ignores non-confirmed tickets", %{
      user: user
    } do
      other = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Grouping summary #{System.unique_integer()}",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, ga} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: 100,
          event_id: event.id
        })

      {:ok, vip} =
        Events.create_ticket_tier(%{
          name: "VIP",
          type: :paid,
          price: Money.new(80, :USD),
          quantity: 50,
          event_id: event.id
        })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: ga.id,
        user_id: user.id
      })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: vip.id,
        user_id: user.id
      })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: ga.id,
        user_id: other.id
      })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: ga.id,
        user_id: other.id,
        status: :cancelled
      })

      summary = Events.get_ticket_purchase_summary(event.id)
      assert length(summary) == 3

      user_ga =
        Enum.find(
          summary,
          &(&1.user_id == user.id and &1.ticket_tier_id == ga.id)
        )

      user_vip =
        Enum.find(
          summary,
          &(&1.user_id == user.id and &1.ticket_tier_id == vip.id)
        )

      other_ga =
        Enum.find(
          summary,
          &(&1.user_id == other.id and &1.ticket_tier_id == ga.id)
        )

      assert user_ga.ticket_count == 1
      assert user_ga.ticket_tier_name == "GA"
      assert user_ga.total_amount == Money.new(40, :USD)
      assert user_vip.ticket_count == 1
      assert user_vip.ticket_tier_name == "VIP"
      assert other_ga.ticket_count == 1
    end

    test "sets user to nil when the purchaser row cannot be loaded", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Nil purchaser #{System.unique_integer()}",
          description: "Description",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(10, :USD),
          quantity: 100,
          event_id: event.id
        })

      insert_confirmed_ticket(%{
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: nil
      })

      [purchase] = Events.get_ticket_purchase_summary(event.id)
      assert is_nil(purchase.user_id)
      assert is_nil(purchase.user)
      assert purchase.ticket_count == 1
    end
  end

  describe "get_event_sales_stats/1" do
    test "sums revenue per tier net of discounts, and excludes donation tiers",
         %{user: user} do
      {:ok, event} = create_event_fixture()

      {:ok, paid_tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          name: "VIP",
          type: :paid,
          price: Money.new(100, :USD)
        })

      {:ok, donation_tier} =
        create_ticket_tier_fixture(%{event_id: event.id, type: :donation})

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      # Two full-price VIP tickets.
      for _i <- 1..2 do
        %Ticket{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: paid_tier.id,
          status: :confirmed,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end

      # One discounted VIP ticket.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: paid_tier.id,
        status: :confirmed,
        discount_amount: Money.new(20, :USD),
        expires_at: expires_at
      }
      |> Repo.insert!()

      # A pending (not confirmed) ticket should not count.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: paid_tier.id,
        status: :pending,
        expires_at: expires_at
      }
      |> Repo.insert!()

      # Donation tickets have no fixed price and must not crash/appear here.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: donation_tier.id,
        status: :confirmed,
        expires_at: expires_at
      }
      |> Repo.insert!()

      stats = Events.get_event_sales_stats(event.id)

      assert stats.total_tickets_sold == 3
      assert Money.equal?(stats.total_revenue, Money.new(280, :USD))
      assert [tier_row] = stats.by_tier
      assert tier_row.name == "VIP"
      assert tier_row.tickets_sold == 3
      assert Money.equal?(tier_row.revenue, Money.new(280, :USD))
    end

    test "returns zero totals and empty by_tier for an event with no confirmed tickets" do
      {:ok, event} = create_event_fixture()
      stats = Events.get_event_sales_stats(event.id)

      assert stats.by_tier == []
      assert stats.total_tickets_sold == 0
      assert Money.equal?(stats.total_revenue, Money.new(0, :USD))
    end
  end

  describe "get_event_sales_over_time/1" do
    test "buckets confirmed ticket revenue by day and excludes donation tiers",
         %{user: user} do
      {:ok, event} = create_event_fixture()

      {:ok, tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          type: :paid,
          price: Money.new(50, :USD)
        })

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      # Fixed midday-Pacific instants on distinct Pacific dates (independent of
      # when the suite runs, including DST transition days).
      day1 = ~U[2026-10-20 19:00:00Z]
      day2 = ~U[2026-10-21 19:00:00Z]

      for _i <- 1..2 do
        %Ticket{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed,
          inserted_at: day1,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end

      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed,
        inserted_at: day2,
        expires_at: expires_at
      }
      |> Repo.insert!()

      points = Events.get_event_sales_over_time(event.id)
      dates = Enum.map(points, & &1.date)

      assert Ysc.ReportingPeriods.local_date(day1) in dates
      assert Ysc.ReportingPeriods.local_date(day2) in dates

      day1_point =
        Enum.find(points, &(&1.date == Ysc.ReportingPeriods.local_date(day1)))

      assert day1_point.tickets_sold == 2
      assert Money.equal?(day1_point.revenue, Money.new(100, :USD))

      day2_point =
        Enum.find(points, &(&1.date == Ysc.ReportingPeriods.local_date(day2)))

      assert day2_point.tickets_sold == 1
      assert Money.equal?(day2_point.revenue, Money.new(50, :USD))
    end

    test "buckets sales by Pacific day, not UTC day", %{user: user} do
      {:ok, event} = create_event_fixture()

      {:ok, tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          type: :paid,
          price: Money.new(50, :USD)
        })

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      # 5:30pm PDT on Oct 31 is already Nov 1 in UTC.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed,
        inserted_at: ~U[2026-11-01 00:30:00Z],
        expires_at: expires_at
      }
      |> Repo.insert!()

      dates =
        event.id |> Events.get_event_sales_over_time() |> Enum.map(& &1.date)

      assert ~D[2026-10-31] in dates
      refute ~D[2026-11-01] in dates
    end

    test "zero-fills the chart from the Pacific date of the sale window, not UTC" do
      {:ok, event} = create_event_fixture()

      # 5:30pm PDT Oct 31 is already Nov 1 in UTC. The stored sale window is a
      # real UTC instant (`:pacific_anchored_datetime`); the chart axis must
      # still start on Oct 31.
      {:ok, _tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          type: :paid,
          start_date: ~U[2026-11-01 00:30:00Z],
          end_date: ~U[2026-11-05 19:00:00Z]
        })

      points = Events.get_event_sales_over_time(event.id)
      dates = Enum.map(points, & &1.date)

      assert hd(dates) == ~D[2026-10-31]
      refute hd(dates) == ~D[2026-11-01]
      assert List.last(dates) == ~D[2026-11-05]
      assert Enum.all?(points, &(&1.tickets_sold == 0))
    end

    test "returns an empty list for an event with no confirmed tickets and no sale window" do
      {:ok, event} = create_event_fixture()
      assert Events.get_event_sales_over_time(event.id) == []
    end

    test "reuses a passed sale window instead of querying ticket-tier dates twice" do
      {:ok, event} = create_event_fixture()

      start_date =
        DateTime.add(DateTime.utc_now(), -2, :day)
        |> DateTime.truncate(:second)

      end_date =
        DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)

      {:ok, _tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: start_date,
          end_date: end_date
        })

      window = Events.get_event_ticket_sale_window(event.id)

      {_, with_window} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.get_event_sales_over_time(event.id, window) end,
          pattern: ~r/["']?ticket_tiers["']?/i,
          caller_pids: [self()]
        )

      {_, without_window} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.get_event_sales_over_time(event.id) end,
          pattern: ~r/["']?ticket_tiers["']?/i,
          caller_pids: [self()]
        )

      assert with_window == 1
      assert without_window == 2
    end
  end

  describe "get_event_ticket_sale_window/1" do
    test "returns the earliest start_date and latest end_date across tiers" do
      {:ok, event} = create_event_fixture()

      start1 =
        DateTime.add(DateTime.utc_now(), -10, :day)
        |> DateTime.truncate(:second)

      end1 =
        DateTime.add(DateTime.utc_now(), 5, :day) |> DateTime.truncate(:second)

      start2 =
        DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)

      end2 =
        DateTime.add(DateTime.utc_now(), 20, :day) |> DateTime.truncate(:second)

      {:ok, _tier1} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: start1,
          end_date: end1
        })

      {:ok, _tier2} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: start2,
          end_date: end2
        })

      window = Events.get_event_ticket_sale_window(event.id)

      assert DateTime.compare(window.start_date, start1) == :eq
      assert DateTime.compare(window.end_date, end2) == :eq
    end

    test "returns nil start/end when no tiers set a sale window" do
      {:ok, event} = create_event_fixture()
      {:ok, _tier} = create_ticket_tier_fixture(%{event_id: event.id})

      assert Events.get_event_ticket_sale_window(event.id) == %{
               start_date: nil,
               end_date: nil
             }
    end

    test "is unbounded on a side when any tier is unbounded on that side, even if other tiers have a bound there" do
      # A "regular" tier that stops selling on the cutover date, and a "late"
      # tier that starts selling on that same date with no end. Together
      # they're on sale without a gap, so the combined window must not
      # collapse to a single-day "cutover - cutover" range.
      {:ok, event} = create_event_fixture()

      cutover =
        DateTime.add(DateTime.utc_now(), 5, :day) |> DateTime.truncate(:second)

      {:ok, _regular} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: nil,
          end_date: cutover
        })

      {:ok, _late} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: cutover,
          end_date: nil
        })

      assert Events.get_event_ticket_sale_window(event.id) == %{
               start_date: nil,
               end_date: nil
             }
    end

    test "ignores donation tiers when computing the window" do
      {:ok, event} = create_event_fixture()

      start_date =
        DateTime.add(DateTime.utc_now(), -3, :day) |> DateTime.truncate(:second)

      end_date =
        DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)

      {:ok, _tier} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          start_date: start_date,
          end_date: end_date
        })

      {:ok, _donation} =
        create_ticket_tier_fixture(%{
          event_id: event.id,
          type: :donation,
          start_date: nil,
          end_date: nil
        })

      window = Events.get_event_ticket_sale_window(event.id)

      assert DateTime.compare(window.start_date, start_date) == :eq
      assert DateTime.compare(window.end_date, end_date) == :eq
    end
  end

  describe "get_event_stripe_fees_total/1" do
    test "sums stripe fees only for confirmed tickets with a payment", %{
      user: user
    } do
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      Ledgers.ensure_basic_accounts()
      stripe_fees_account = Ledgers.get_account_by_name("stripe_fees")

      [payment] = Ysc.LedgersFixtures.payment_rows!(user.id, 1)

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: payment.id,
          amount: Money.new(320, :USD),
          debit_credit: :debit,
          description: "fee"
        })

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      # Confirmed ticket linked to the payment: counts.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed,
        payment_id: payment.id,
        expires_at: expires_at
      }
      |> Repo.insert!()

      # Confirmed ticket with no payment: ignored.
      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed,
        expires_at: expires_at
      }
      |> Repo.insert!()

      assert Money.equal?(
               Events.get_event_stripe_fees_total(event.id),
               Money.new(320, :USD)
             )
    end

    test "totals stripe fees in one query without loading payment ids", %{
      user: user
    } do
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      Ledgers.ensure_basic_accounts()
      stripe_fees_account = Ledgers.get_account_by_name("stripe_fees")

      payments = Ysc.LedgersFixtures.payment_rows!(user.id, 3)

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      Enum.each(payments, fn payment ->
        {:ok, _} =
          Ledgers.create_entry(%{
            account_id: stripe_fees_account.id,
            payment_id: payment.id,
            amount: Money.new(100, :USD),
            debit_credit: :debit,
            description: "fee"
          })

        %Ticket{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed,
          payment_id: payment.id,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end)

      {total, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.get_event_stripe_fees_total(event.id) end,
          pattern: ~r/SELECT/i,
          caller_pids: [self()]
        )

      assert Money.equal?(total, Money.new(300, :USD))
      assert query_count == 1
    end

    test "returns zero for an event with no confirmed ticket payments" do
      {:ok, event} = create_event_fixture()

      assert Money.equal?(
               Events.get_event_stripe_fees_total(event.id),
               Money.new(0, :USD)
             )
    end

    test "counts a shared payment's fee once across two confirmed tickets", %{
      user: user
    } do
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      Ledgers.ensure_basic_accounts()
      stripe_fees_account = Ledgers.get_account_by_name("stripe_fees")

      [payment] = Ysc.LedgersFixtures.payment_rows!(user.id, 1)

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: payment.id,
          amount: Money.new(320, :USD),
          debit_credit: :debit,
          description: "fee"
        })

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      for _i <- 1..2 do
        %Ticket{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id,
          status: :confirmed,
          payment_id: payment.id,
          expires_at: expires_at
        }
        |> Repo.insert!()
      end

      assert Money.equal?(
               Events.get_event_stripe_fees_total(event.id),
               Money.new(320, :USD)
             )
    end

    test "ignores pending and cancelled tickets even when they have fees", %{
      user: user
    } do
      {:ok, event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      Ledgers.ensure_basic_accounts()
      stripe_fees_account = Ledgers.get_account_by_name("stripe_fees")

      [pending_payment, cancelled_payment] =
        Ysc.LedgersFixtures.payment_rows!(user.id, 2)

      for payment <- [pending_payment, cancelled_payment] do
        {:ok, _} =
          Ledgers.create_entry(%{
            account_id: stripe_fees_account.id,
            payment_id: payment.id,
            amount: Money.new(250, :USD),
            debit_credit: :debit,
            description: "fee"
          })
      end

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :pending,
        payment_id: pending_payment.id,
        expires_at: expires_at
      }
      |> Repo.insert!()

      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :cancelled,
        payment_id: cancelled_payment.id,
        expires_at: expires_at
      }
      |> Repo.insert!()

      assert Money.equal?(
               Events.get_event_stripe_fees_total(event.id),
               Money.new(0, :USD)
             )
    end

    test "sums debit fee lines on one payment and ignores credits, other accounts, and other events",
         %{user: user} do
      {:ok, event} = create_event_fixture()
      {:ok, other_event} = create_event_fixture()
      {:ok, tier} = create_ticket_tier_fixture(%{event_id: event.id})

      {:ok, other_tier} =
        create_ticket_tier_fixture(%{event_id: other_event.id})

      Ledgers.ensure_basic_accounts()
      stripe_fees_account = Ledgers.get_account_by_name("stripe_fees")
      cash_account = Ledgers.get_account_by_name("cash")

      [payment, other_payment] = Ysc.LedgersFixtures.payment_rows!(user.id, 2)

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: payment.id,
          amount: Money.new(100, :USD),
          debit_credit: :debit,
          description: "fee"
        })

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: payment.id,
          amount: Money.new(40, :USD),
          debit_credit: :debit,
          description: "additional fee"
        })

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: payment.id,
          amount: Money.new(25, :USD),
          debit_credit: :credit,
          description: "fee reversal"
        })

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: cash_account.id,
          payment_id: payment.id,
          amount: Money.new(999, :USD),
          debit_credit: :debit,
          description: "cash"
        })

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: stripe_fees_account.id,
          payment_id: other_payment.id,
          amount: Money.new(500, :USD),
          debit_credit: :debit,
          description: "other event fee"
        })

      expires_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      %Ticket{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: :confirmed,
        payment_id: payment.id,
        expires_at: expires_at
      }
      |> Repo.insert!()

      %Ticket{
        event_id: other_event.id,
        user_id: user.id,
        ticket_tier_id: other_tier.id,
        status: :confirmed,
        payment_id: other_payment.id,
        expires_at: expires_at
      }
      |> Repo.insert!()

      assert Money.equal?(
               Events.get_event_stripe_fees_total(event.id),
               Money.new(140, :USD)
             )

      assert Money.equal?(
               Events.get_event_stripe_fees_total(other_event.id),
               Money.new(500, :USD)
             )
    end
  end

  describe "get_event_donations_total/1" do
    test "delegates to the donation_revenue ledger total for the event" do
      {:ok, event} = create_event_fixture()

      Ledgers.ensure_basic_accounts()
      donation_account = Ledgers.get_account_by_name("donation_revenue")

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: donation_account.id,
          amount: Money.new(75, :USD),
          debit_credit: :credit,
          related_entity_type: :donation,
          related_entity_id: event.id,
          description: "Donation"
        })

      assert Money.equal?(
               Events.get_event_donations_total(event.id),
               Money.new(75, :USD)
             )
    end

    test "returns zero for an event with no donations" do
      {:ok, event} = create_event_fixture()

      assert Money.equal?(
               Events.get_event_donations_total(event.id),
               Money.new(0, :USD)
             )
    end
  end

  describe "event partiful_link validation" do
    test "accepts valid partiful.com URL", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Partiful Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:ok, updated} =
        Events.update_event(event, %{
          "partiful_link" =>
            "https://partiful.com/e/g1hU5HXmUnfJwxpW8u8M?c=fLU6roGc"
        })

      assert updated.partiful_link ==
               "https://partiful.com/e/g1hU5HXmUnfJwxpW8u8M?c=fLU6roGc"
    end

    test "trims leading and trailing whitespace from partiful_link", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Partiful Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:ok, updated} =
        Events.update_event(event, %{
          "partiful_link" => "  https://partiful.com/e/abc123  "
        })

      assert updated.partiful_link == "https://partiful.com/e/abc123"
    end

    test "rejects non-partiful.com URL", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:error, changeset} =
        Events.update_event(event, %{
          "partiful_link" => "https://evil.com/phishing"
        })

      assert %{partiful_link: ["must be a partiful.com URL"]} =
               errors_on(changeset)
    end

    test "rejects lookalike hosts that only suffix-match partiful.com (Finding 78)",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:error, changeset} =
        Events.update_event(event, %{
          "partiful_link" => "https://evilpartiful.com/e/phish"
        })

      assert %{partiful_link: ["must be a partiful.com URL"]} =
               errors_on(changeset)
    end

    test "rejects invalid URL", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:error, changeset} =
        Events.update_event(event, %{"partiful_link" => "not-a-url"})

      assert %{partiful_link: ["must be a valid URL"]} = errors_on(changeset)
    end

    test "allows nil and empty partiful_link", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Event",
          description: "Test",
          state: :draft,
          organizer_id: user.id
        })

      {:ok, updated} = Events.update_event(event, %{"partiful_link" => ""})
      assert updated.partiful_link == nil
    end
  end

  describe "event description HTML stripping" do
    test "strips HTML tags from description on create", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "HTML Test Event",
          description: "<div>We had <strong>great</strong> weather</div>",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert event.description == "We had great weather"
    end

    test "strips HTML tags from description on update", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "HTML Test Event",
          description: "Plain description",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, updated} =
        Events.update_event(event, %{
          description:
            "<p>Updated <em>description</em> with <a href=\"#\">a link</a></p>"
        })

      assert updated.description == "Updated description with a link"
    end

    test "preserves plain text description unchanged", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Plain Text Event",
          description: "A simple plain text description",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert event.description == "A simple plain text description"
    end

    test "accepts nil description without error", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "No Description Event",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert event.description == nil
    end

    test "strips HTML entities and nested tags", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Nested HTML Event",
          description:
            "<div>We had stunning weather and a nice turnout for the 3rd annual Brewery Crawl. The Rake &amp; Admiral Maltings did a fine job.</div>",
          state: :published,
          organizer_id: user.id,
          start_date:
            DateTime.add(DateTime.utc_now(), 1, :day)
            |> DateTime.truncate(:second),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      refute event.description =~ "<"
      refute event.description =~ ">"
      assert event.description =~ "Brewery Crawl"
    end
  end

  describe "event notification subscriptions" do
    test "subscribe_to_event_notification/3 creates a subscription", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert {:ok, sub} =
               Events.subscribe_to_event_notification(
                 event,
                 user.id,
                 "save_the_date"
               )

      assert sub.event_id == event.id
      assert sub.user_id == user.id
      assert sub.notification_type == "save_the_date"
    end

    test "subscribe_to_event_notification/3 is idempotent (no error on duplicate)",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert {:ok, _} =
               Events.subscribe_to_event_notification(
                 event,
                 user.id,
                 "save_the_date"
               )

      assert {:ok, _} =
               Events.subscribe_to_event_notification(
                 event,
                 user.id,
                 "save_the_date"
               )
    end

    test "subscribed_to_event_notification?/3 returns true when subscribed", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      assert Events.subscribed_to_event_notification?(
               event,
               user.id,
               "save_the_date"
             ) == true
    end

    test "subscribed_to_event_notification?/3 returns false when not subscribed",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert Events.subscribed_to_event_notification?(
               event,
               user.id,
               "save_the_date"
             ) == false
    end

    test "subscribed_to_event_notification?/3 returns false for nil user_id", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert Events.subscribed_to_event_notification?(
               event,
               nil,
               "save_the_date"
             ) == false
    end

    test "subscribed_to_event_notification?/3 accepts enriched event maps", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      enriched_event =
        event
        |> Map.from_struct()
        |> Map.put(:pricing_info, %{display_text: "Tickets Coming Soon"})

      Events.subscribe_to_event_notification(
        enriched_event,
        user.id,
        "save_the_date"
      )

      assert Events.subscribed_to_event_notification?(
               enriched_event,
               user.id,
               "save_the_date"
             ) == true
    end

    @tag process_caches: true
    test "subscribe_to_event_notification/3 accepts EventPricingCache enriched events",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Cached Notification Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      _tier = ticket_tier_fixture(%{event_id: event.id})
      EventPricingCache.invalidate()

      enriched = EventPricingCache.enrich_event(event)

      assert {:ok, _sub} =
               Events.subscribe_to_event_notification(
                 enriched,
                 user.id,
                 "save_the_date"
               )

      assert Events.subscribed_to_event_notification?(
               enriched,
               user.id,
               "save_the_date"
             ) == true
    end

    test "unsubscribe_from_event_notification/3 removes the subscription", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      assert Events.subscribed_to_event_notification?(
               event,
               user.id,
               "save_the_date"
             ) == true

      Events.unsubscribe_from_event_notification(
        event,
        user.id,
        "save_the_date"
      )

      assert Events.subscribed_to_event_notification?(
               event,
               user.id,
               "save_the_date"
             ) == false
    end

    test "unsubscribe_from_event_notification/3 is safe when no subscription exists",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      assert :ok =
               Events.unsubscribe_from_event_notification(
                 event,
                 user.id,
                 "save_the_date"
               )
    end

    test "get_event_notification_subscribers/2 returns subscribed users", %{
      user: user
    } do
      other_user = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      Events.subscribe_to_event_notification(
        event,
        other_user.id,
        "save_the_date"
      )

      subscribers =
        Events.get_event_notification_subscribers(event.id, "save_the_date")

      subscriber_ids = Enum.map(subscribers, & &1.id)

      assert length(subscribers) == 2
      assert user.id in subscriber_ids
      assert other_user.id in subscriber_ids
    end

    test "get_event_notification_subscribers/2 returns only subscribers for the given type",
         %{
           user: user
         } do
      other_user = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      # other_user does NOT subscribe
      _ = other_user

      subscribers =
        Events.get_event_notification_subscribers(event.id, "save_the_date")

      assert length(subscribers) == 1
      assert hd(subscribers).id == user.id
    end

    test "delete_event_notification_subscriptions/2 removes all subscriptions for an event + type",
         %{user: user} do
      other_user = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      Events.subscribe_to_event_notification(
        event,
        other_user.id,
        "save_the_date"
      )

      Events.delete_event_notification_subscriptions(event.id, "save_the_date")

      assert Events.get_event_notification_subscribers(
               event.id,
               "save_the_date"
             ) == []
    end

    test "set_tickets_tbd/2 schedules save-the-date worker when clearing tbd flag",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now(),
          tickets_tbd: true
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      {:ok, updated} = Events.set_tickets_tbd(event, false)
      assert updated.tickets_tbd == false

      # With Oban :inline mode the worker runs immediately, which deletes subscriptions
      assert Events.get_event_notification_subscribers(
               event.id,
               "save_the_date"
             ) == []
    end

    test "set_tickets_tbd/2 does not schedule worker when setting tbd flag to true",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Save the Date Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")
      {:ok, _} = Events.set_tickets_tbd(event, true)

      # Subscriptions should be untouched — worker was not triggered
      assert length(
               Events.get_event_notification_subscribers(
                 event.id,
                 "save_the_date"
               )
             ) == 1
    end

    test "set_tickets_tbd/2 does not schedule worker when flag was already false",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "No-op Event",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      Events.subscribe_to_event_notification(event, user.id, "save_the_date")

      assert event.tickets_tbd == false
      {:ok, _} = Events.set_tickets_tbd(event, false)

      # Subscriptions untouched — no transition occurred
      assert length(
               Events.get_event_notification_subscribers(
                 event.id,
                 "save_the_date"
               )
             ) == 1
    end
  end

  describe "publish, unpublish, cancel, and API helpers" do
    setup %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Pub helpers",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 14, :day)
        })

      %{event: event}
    end

    test "publish_event promotes draft to published", %{event: event} do
      assert {:ok, published} = Events.publish_event(event)
      assert published.state == :published
      assert published.published_at
    end

    test "publish_event returns invalid_state when not draft or scheduled", %{
      user: user
    } do
      {:ok, live} =
        Events.create_event(%{
          title: "Already out",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 20, :day),
          published_at: DateTime.utc_now()
        })

      assert Events.publish_event(live) == {:error, :invalid_state}
    end

    test "publish_event returns missing_title when title is blank", %{
      user: user
    } do
      blank =
        Repo.insert!(%Ysc.Events.Event{
          title: "",
          reference_id: "EVT-BLANK-#{System.unique_integer([:positive])}",
          state: :draft,
          organizer_id: user.id,
          start_date:
            DateTime.utc_now()
            |> DateTime.add(10, :day)
            |> DateTime.truncate(:second)
        })

      assert Events.publish_event(blank) == {:error, :missing_title}
    end

    test "unpublish_event and cancel_event update state", %{event: event} do
      assert {:ok, published} = Events.publish_event(event)
      assert {:ok, draft} = Events.unpublish_event(published, actor: :system)
      assert draft.state == :draft

      assert {:ok, published2} = Events.publish_event(draft)
      assert {:ok, cancelled} = Events.cancel_event(published2, actor: :system)
      assert cancelled.state == :cancelled
    end

    test "cancel_event enqueues a cancellation notice with a snapshot of ticket holders",
         %{event: event} do
      {:ok, published} = Events.publish_event(event)
      tier = ticket_tier_fixture(%{event_id: published.id, type: :paid})

      holder = user_fixture(%{first_name: "Astrid"})
      insert_ticket!(published, tier, holder, :confirmed)
      insert_ticket!(published, tier, user_fixture(), :expired)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, cancelled} = Events.cancel_event(published, actor: :system)

        # The admin editor renders these straight from the returned event.
        assert %User{} = cancelled.organizer
        refute match?(%Ecto.Association.NotLoaded{}, cancelled.updated_by)

        assert [job] =
                 all_enqueued(
                   worker: YscWeb.Workers.EventCancellationNotificationWorker
                 )

        assert job.args["event_id"] == cancelled.id
        assert job.args["cancelled_at"]

        assert job.args["recipients"] == [
                 %{"email" => holder.email, "first_name" => "Astrid"}
               ]

        # Re-cancelling an already-cancelled event must not notify again.
        assert {:ok, _} = Events.cancel_event(cancelled, actor: :system)

        assert [_only_job] =
                 all_enqueued(
                   worker: YscWeb.Workers.EventCancellationNotificationWorker
                 )
      end)
    end

    test "unpublish_event and cancel_event refuse a call with no actor", %{
      event: event
    } do
      assert {:ok, published} = Events.publish_event(event)

      assert {:error, :unauthorized} = Events.unpublish_event(published)
      assert {:error, :unauthorized} = Events.cancel_event(published)
      assert Repo.get!(Event, published.id).state == :published
    end

    test "unpublish_event and cancel_event refuse a volunteer actor", %{
      event: event
    } do
      assert {:ok, published} = Events.publish_event(event)

      assert {:error, :unauthorized} =
               Events.unpublish_event(published,
                 actor: user_fixture(%{role: :volunteer})
               )

      assert Repo.get!(Event, published.id).state == :published

      assert {:error, :unauthorized} =
               Events.cancel_event(published,
                 actor: user_fixture(%{role: :volunteer})
               )

      assert Repo.get!(Event, published.id).state == :published
    end

    test "publish_event does not schedule the notification by default",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} = Events.publish_event(event)

        refute published.send_notification
        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        # Editing the live event must not enqueue the notification either.
        assert {:ok, _} = Events.update_event(published, %{title: "Renamed"})
        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)
      end)
    end

    test "unpublish cancels a pending notification; republish with false does not blast",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} =
                 Events.publish_event(event, send_notification: true)

        assert [_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert {:ok, draft} = Events.unpublish_event(published, actor: :system)
        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert {:ok, republished} =
                 Events.publish_event(draft, send_notification: false)

        refute republished.send_notification
        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert YscWeb.Workers.EventNotificationWorker.perform(%Oban.Job{
                 id: 1,
                 args: %{"event_id" => republished.id},
                 worker: "YscWeb.Workers.EventNotificationWorker",
                 queue: "bulk_mail",
                 state: "available",
                 attempt: 1
               }) == :ok

        reloaded = Repo.get!(Event, republished.id)
        assert is_nil(reloaded.notification_sent_at)
      end)
    end

    test "publish_event with send_notification false cancels a leftover job",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} =
                 Events.publish_event(event, send_notification: true)

        assert [_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        # Simulate a stale pending job surviving into a false publish (e.g. if
        # unpublish cancel were skipped): publishing with false must clear it.
        assert {:ok, draft} =
                 published
                 |> Event.changeset(%{state: "draft", published_at: nil})
                 |> Repo.update()

        assert [_stale] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert {:ok, republished} =
                 Events.publish_event(draft, send_notification: false)

        refute republished.send_notification
        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)
      end)
    end

    test "editing a published event after the notification has been sent does not re-queue",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} =
                 Events.publish_event(event, send_notification: true)

        assert [_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert {:ok, marked} =
                 Events.mark_event_notification_sent(published, 10)

        Repo.delete_all(
          from(j in Oban.Job,
            where: j.worker == "YscWeb.Workers.EventNotificationWorker"
          )
        )

        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert {:ok, _} =
                 Events.update_event(marked, %{title: "Renamed after send"})

        assert [] = all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)
      end)
    end

    test "publish_event uses the flag stored by schedule_event", %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        publish_at = DateTime.add(DateTime.utc_now(), 1, :day)

        assert {:ok, scheduled} =
                 Events.schedule_event(event, publish_at,
                   send_notification: true
                 )

        assert scheduled.send_notification
        assert {:ok, published} = Events.publish_event(scheduled)
        assert published.send_notification

        assert [_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)
      end)
    end

    test "schedule_event defaults send_notification to false", %{event: event} do
      publish_at = DateTime.add(DateTime.utc_now(), 1, :day)
      assert {:ok, scheduled} = Events.schedule_event(event, publish_at)
      refute scheduled.send_notification
    end

    test "publish_event schedules the notification and photo-reminder jobs independently",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} =
                 Events.publish_event(event, send_notification: true)

        assert [notification_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert [reminder_job] =
                 all_enqueued(worker: YscWeb.Workers.EventPhotoReminderWorker)

        assert notification_job.args["event_id"] == published.id
        assert reminder_job.args["event_id"] == published.id

        # Notification fires ~1 hour after publish; the photo reminder fires
        # the day after the event ends. A shared Oban uniqueness key across
        # the two workers previously let the later insert silently overwrite
        # the earlier job's scheduled_at instead of creating its own job.
        assert DateTime.diff(
                 notification_job.scheduled_at,
                 published.published_at
               ) in 3500..3700

        assert DateTime.compare(
                 reminder_job.scheduled_at,
                 notification_job.scheduled_at
               ) ==
                 :gt
      end)
    end

    test "updating a published event's dates keeps both jobs independently scheduled",
         %{event: event} do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, published} =
                 Events.publish_event(event, send_notification: true)

        assert [_notification_job] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert [reminder_before] =
                 all_enqueued(worker: YscWeb.Workers.EventPhotoReminderWorker)

        new_start =
          DateTime.utc_now()
          |> DateTime.add(45, :day)
          |> DateTime.truncate(:second)

        new_end =
          DateTime.utc_now()
          |> DateTime.add(46, :day)
          |> DateTime.truncate(:second)

        assert {:ok, updated} =
                 Events.update_event(published, %{
                   start_date: new_start,
                   end_date: new_end
                 })

        # Date edits reschedule the reminder first, then the notification.
        # Without :worker in each unique key those inserts collide and the
        # later job silently overwrites the earlier one (same production bug
        # as first-publish, but in the opposite insert order).
        assert [notification_after] =
                 all_enqueued(worker: YscWeb.Workers.EventNotificationWorker)

        assert [reminder_after] =
                 all_enqueued(worker: YscWeb.Workers.EventPhotoReminderWorker)

        assert notification_after.args["event_id"] == updated.id
        assert reminder_after.args["event_id"] == updated.id

        assert DateTime.diff(
                 notification_after.scheduled_at,
                 updated.published_at
               ) in 3500..3700

        assert DateTime.compare(
                 reminder_after.scheduled_at,
                 reminder_before.scheduled_at
               ) == :gt
      end)
    end

    test "list_upcoming_events_paginated returns meta and events", %{user: user} do
      {:ok, _} =
        Events.create_event(%{
          title: "Paginated upcoming",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      {rows, meta} =
        Events.list_upcoming_events_paginated(%{
          "page" => "1",
          "page_size" => "10"
        })

      assert is_list(rows)
      assert meta.page >= 1
      assert meta.total_count >= 1

      event = Enum.find(rows, &(&1.title == "Paginated upcoming"))
      assert event
      refute Map.has_key?(event, :raw_details)
      refute Map.has_key?(event, :rendered_details)
      assert Map.has_key?(event, :title)
      assert Map.has_key?(event, :image_id)
    end

    test "list_upcoming_events_with_preload loads events", %{user: user} do
      {:ok, _} =
        Events.create_event(%{
          title: "Preload list",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 25, :day),
          published_at: DateTime.utc_now()
        })

      events = Events.list_upcoming_events_with_preload(5, [])
      assert is_list(events)
    end

    test "list_upcoming_events_with_preload omits cover image upload_data" do
      image = fat_cover_image_fixture()
      {:ok, event} = create_event_fixture(%{image_id: image.id})

      {events, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_upcoming_events_with_preload(50) end,
          pattern: ~r/upload_data|content_hash/i,
          caller_pids: [self()]
        )

      loaded = Enum.find(events, &(&1.id == event.id))
      assert loaded
      assert loaded.cover_image.id == image.id
      assert loaded.cover_image.raw_image_path == image.raw_image_path
      assert is_nil(loaded.cover_image.upload_data)
      assert fat_cols == 0
    end

    test "list_upcoming_events_with_preload keeps in-progress events until they end",
         %{user: user} do
      now = DateTime.utc_now()

      create = fn title, start_date, end_date ->
        {:ok, event} =
          Events.create_event(%{
            title: title,
            description: "D",
            state: :published,
            organizer_id: user.id,
            start_date: start_date,
            end_date: end_date,
            published_at: now
          })

        event
      end

      in_progress =
        create.(
          "Picker in progress",
          DateTime.add(now, -2, :hour),
          DateTime.add(now, 2, :hour)
        )

      ended =
        create.(
          "Picker ended",
          DateTime.add(now, -3, :day),
          DateTime.add(now, -2, :day)
        )

      ids =
        Events.list_upcoming_events_with_preload(50, []) |> Enum.map(& &1.id)

      assert in_progress.id in ids
      refute ended.id in ids
    end

    test "event_pricing_display_string and event_earliest_tickets_sale_date", %{
      event: event
    } do
      sale_start =
        DateTime.utc_now()
        |> DateTime.add(2, :day)
        |> DateTime.truncate(:second)

      {:ok, _} =
        Events.create_ticket_tier(%{
          event_id: event.id,
          name: "GA",
          type: :paid,
          price: Money.new(1500, :USD),
          quantity: 100,
          start_date: sale_start
        })

      loaded = Events.get_event!(event.id) |> Repo.preload(:ticket_tiers)

      assert is_binary(Events.event_pricing_display_string(loaded))

      assert DateTime.compare(
               Events.event_earliest_tickets_sale_date(loaded),
               sale_start
             ) ==
               :eq
    end

    test "subscribe/0 subscribes to events PubSub topic" do
      assert :ok = Events.subscribe()
    end

    test "registration_required?/1 covers ticket and tier branches" do
      tier = %Ysc.Events.TicketTier{requires_registration: true}
      ticket = %Ysc.Events.Ticket{ticket_tier: tier}
      assert Events.registration_required?(ticket)

      tier2 = %Ysc.Events.TicketTier{requires_registration: false}

      assert Events.registration_required?(%Ysc.Events.Ticket{
               ticket_tier: tier2
             }) ==
               false

      refute Events.registration_required?(Ecto.ULID.generate())
      refute Events.registration_required?(:not_a_ticket)
    end

    test "registration_required?/1 loads an unpreloaded ticket_tier association",
         %{user: admin} do
      event = event_fixture(%{organizer_id: admin.id})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          requires_registration: true
        })

      member = user_fixture()

      {:ok, ticket} =
        %Ticket{}
        |> Ticket.admin_grant_changeset(%{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: member.id,
          status: :confirmed,
          expires_at:
            DateTime.utc_now()
            |> DateTime.truncate(:second)
            |> DateTime.add(1, :day)
        })
        |> Repo.insert()

      # Repo.get/2 does not preload associations, so ticket_tier comes back
      # as %Ecto.Association.NotLoaded{} here.
      unpreloaded_ticket = Repo.get!(Ysc.Events.Ticket, ticket.id)

      assert match?(
               %Ecto.Association.NotLoaded{},
               unpreloaded_ticket.ticket_tier
             )

      assert Events.registration_required?(unpreloaded_ticket)
    end

    test "registration_required?/1 returns false when ticket_tier is nil" do
      refute Events.registration_required?(%Ysc.Events.Ticket{ticket_tier: nil})
    end
  end

  describe "get_ticket_reservation/1" do
    test "returns nil when the reservation does not exist" do
      assert is_nil(Events.get_ticket_reservation(Ecto.ULID.generate()))
    end

    test "returns the reservation with associations preloaded", %{user: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      tier = ticket_tier_fixture(%{event_id: event.id})
      member = user_fixture()

      assert {:ok, reservation} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 1,
                 expires_at:
                   DateTime.utc_now()
                   |> DateTime.truncate(:second)
                   |> DateTime.add(1, :day)
               })

      found = Events.get_ticket_reservation(reservation.id)

      assert found.id == reservation.id
      assert found.ticket_tier.id == tier.id
      assert found.user.id == member.id
      assert found.created_by.id == admin.id
    end
  end

  describe "list_events_paginated tab and date filter edge cases" do
    test "unknown tab string normalizes to :all so draft events are included" do
      user = user_fixture()

      {:ok, draft} =
        Events.create_event(%{
          title: "Draft invalid tab #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params, tab: "invalid_tab")

      assert Enum.any?(rows, &(&1.id == draft.id))
    end

    test "invalid date_from and date_to strings are ignored without breaking the query" do
      user = user_fixture()

      {:ok, ev} =
        Events.create_event(%{
          title: "Bad date filter #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 25, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {rows, _meta}} =
               Events.list_events_paginated(params,
                 tab: :all,
                 date_from: "not-a-date",
                 date_to: "also-bad"
               )

      assert Enum.any?(rows, &(&1.id == ev.id))
    end
  end

  describe "list_events applies organizer_id filter" do
    test "returns only events for the given organizer", %{user: user} do
      other = user_fixture()

      {:ok, mine} =
        Events.create_event(%{
          title: "Mine #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 20, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, theirs} =
        Events.create_event(%{
          title: "Theirs #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: other.id,
          start_date: DateTime.add(DateTime.utc_now(), 21, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      rows = Events.list_events(%{organizer_id: user.id})

      ids = Enum.map(rows, & &1.id)
      assert mine.id in ids
      refute theirs.id in ids
    end
  end

  describe "list_upcoming_events_paginated parse_page_param" do
    test "coerces page 0 and negative numeric strings to at least 1" do
      _user = user_fixture()

      {_, meta0} =
        Events.list_upcoming_events_paginated(%{
          "page" => "0",
          "page_size" => "10"
        })

      assert meta0.page == 1

      {_, meta_neg} =
        Events.list_upcoming_events_paginated(%{
          "page" => "-3",
          "page_size" => "10"
        })

      assert meta_neg.page == 1
    end

    test "non-integer page values fall back to default page 1" do
      {_, meta} =
        Events.list_upcoming_events_paginated(%{
          "page" => "12abc",
          "page_size" => "10"
        })

      assert meta.page == 1
    end

    test "non-binary non-integer page values fall back to default" do
      {_, meta} =
        Events.list_upcoming_events_paginated(%{
          "page" => 1.5,
          "page_size" => "10"
        })

      assert meta.page == 1
    end
  end

  describe "list_upcoming_events_paginated/2 require_payable_tier: true" do
    setup do
      organizer = user_fixture()

      paid_event =
        event_fixture(%{organizer_id: organizer.id, state: :published})

      ticket_tier_fixture(%{
        event_id: paid_event.id,
        type: :paid,
        price: Money.new(50, :USD)
      })

      donation_event =
        event_fixture(%{organizer_id: organizer.id, state: :published})

      ticket_tier_fixture(%{
        event_id: donation_event.id,
        type: :donation,
        price: nil
      })

      free_event =
        event_fixture(%{organizer_id: organizer.id, state: :published})

      ticket_tier_fixture(%{
        event_id: free_event.id,
        type: :free,
        price: Money.new(0, :USD)
      })

      no_tier_event =
        event_fixture(%{organizer_id: organizer.id, state: :published})

      %{
        paid_event: paid_event,
        donation_event: donation_event,
        free_event: free_event,
        no_tier_event: no_tier_event
      }
    end

    test "only includes events with a paid or donation tier", %{
      paid_event: paid_event,
      donation_event: donation_event,
      free_event: free_event,
      no_tier_event: no_tier_event
    } do
      {events, meta} =
        Events.list_upcoming_events_paginated(%{"page_size" => "100"},
          require_payable_tier: true
        )

      ids = Enum.map(events, & &1.id)

      assert paid_event.id in ids
      assert donation_event.id in ids
      refute free_event.id in ids
      refute no_tier_event.id in ids
      assert meta.total_count == length(ids)
    end

    test "default (no opts) includes every event regardless of tier type", %{
      paid_event: paid_event,
      donation_event: donation_event,
      free_event: free_event,
      no_tier_event: no_tier_event
    } do
      {events, _meta} =
        Events.list_upcoming_events_paginated(%{"page_size" => "100"})

      ids = Enum.map(events, & &1.id)

      assert paid_event.id in ids
      assert donation_event.id in ids
      assert free_event.id in ids
      assert no_tier_event.id in ids
    end
  end

  describe "event_pricing_display_string free and donation tiers" do
    test "shows FREE when only free ticket tiers exist", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Free only #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 18, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Events.create_ticket_tier(%{
          name: "Freebie",
          type: :free,
          quantity: 100,
          event_id: event.id
        })

      loaded = Events.get_event!(event.id) |> Repo.preload(:ticket_tiers)
      assert Events.event_pricing_display_string(loaded) == "Free"
    end

    test "shows From $0.00 when both free and paid tiers exist", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Mixed tiers #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 19, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Events.create_ticket_tier(%{
          name: "Free",
          type: :free,
          quantity: 50,
          event_id: event.id
        })

      {:ok, _} =
        Events.create_ticket_tier(%{
          name: "Paid",
          type: :paid,
          price: Money.new(2500, :USD),
          quantity: 50,
          event_id: event.id
        })

      loaded = Events.get_event!(event.id) |> Repo.preload(:ticket_tiers)
      assert Events.event_pricing_display_string(loaded) == "From $0.00"
    end

    test "shows FREE when only donation tiers exist (no priced paid tiers)", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Donation only #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 22, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Events.create_ticket_tier(%{
          name: "Pay what you want",
          type: :donation,
          quantity: 100,
          event_id: event.id
        })

      loaded = Events.get_event!(event.id) |> Repo.preload(:ticket_tiers)
      assert Events.event_pricing_display_string(loaded) == "Free"
    end

    test "accepts enriched event maps from pricing cache", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Enriched map #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 20, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id,
          start_date: DateTime.add(DateTime.utc_now(), 1, :day)
        })

      enriched =
        event
        |> Map.from_struct()
        |> Map.put(:ticket_tiers, [tier])
        |> Map.put(:tickets_tbd, false)

      assert Events.event_pricing_display_string(enriched) == "$25.00"

      assert Events.event_earliest_tickets_sale_date(enriched) ==
               tier.start_date
    end
  end

  describe "schedule_event string formats and validation" do
    test "parses datetime-local string via America/Los_Angeles to UTC", %{
      user: user
    } do
      start_at =
        DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)

      {:ok, event} =
        Events.create_event(%{
          title: "Local schedule #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: start_at
        })

      publish_naive =
        DateTime.utc_now()
        |> DateTime.add(5, :day)
        |> DateTime.to_naive()
        |> NaiveDateTime.truncate(:second)

      publish_str =
        publish_naive
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      assert {:ok, scheduled} = Events.schedule_event(event, publish_str)
      assert scheduled.state == :scheduled
      assert scheduled.publish_at
    end

    test "raises ArgumentError for unparseable publish_at string", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Bad schedule #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert_raise ArgumentError, ~r/Invalid datetime format/, fn ->
        Events.schedule_event(event, "totally-not-a-datetime")
      end
    end

    test "returns error changeset when publish_at is after event start", %{
      user: user
    } do
      start_at =
        DateTime.add(DateTime.utc_now(), 10, :day) |> DateTime.truncate(:second)

      {:ok, event} =
        Events.create_event(%{
          title: "Late publish #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: start_at,
          start_time: ~T[12:00:00]
        })

      late_publish =
        DateTime.add(DateTime.utc_now(), 40, :day) |> DateTime.truncate(:second)

      assert {:error, changeset} = Events.schedule_event(event, late_publish)
      assert %{publish_at: _} = errors_on(changeset)
    end
  end

  describe "create_ticket_tier and copy_event error paths" do
    test "create_ticket_tier/1 returns error changeset when required fields are missing",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Tier errors #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 15, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_ticket_tier(%{
                 type: :paid,
                 price: Money.new(100, :USD),
                 quantity: 10,
                 event_id: event.id
               })

      assert cs.errors[:name]
    end

    test "copy_event/1 returns error when copied title exceeds max length", %{
      user: user
    } do
      long_title = String.duplicate("x", 100)

      {:ok, source} =
        Events.create_event(%{
          title: long_title,
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 12, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert {:error, %Ecto.Changeset{}} =
               Events.copy_event(source, user.id, actor: :system)
    end
  end

  describe "list_events/1 state and title filters" do
    test "filters by draft state", %{user: user} do
      {:ok, draft} =
        Events.create_event(%{
          title: "Draft filter #{System.unique_integer()}",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 40, :day)
        })

      {:ok, published} =
        Events.create_event(%{
          title: "Pub filter #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 41, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      rows = Events.list_events(%{state: :draft})

      ids = Enum.map(rows, & &1.id)
      assert draft.id in ids
      refute published.id in ids
    end

    test "filters by title substring", %{user: user} do
      marker = "TitleFilter#{System.unique_integer()}"

      {:ok, match_ev} =
        Events.create_event(%{
          title: "ZZZ #{marker} AAA",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 42, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, other} =
        Events.create_event(%{
          title: "Other #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 43, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      rows = Events.list_events(%{title: marker})

      ids = Enum.map(rows, & &1.id)
      assert match_ev.id in ids
      refute other.id in ids
    end
  end

  describe "error paths, pricing edge cases, and ticket detail CRUD" do
    test "update_event/2 returns error changeset when title exceeds max length",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Valid title",
          description: "D",
          state: :draft,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 20, :day)
        })

      assert {:error, %Ecto.Changeset{} = cs} =
               Events.update_event(event, %{title: String.duplicate("x", 101)})

      assert cs.errors[:title]
    end

    test "list_upcoming_events_paginated/1 uses max(page,1) for integer page param" do
      {_, meta} =
        Events.list_upcoming_events_paginated(%{
          "page" => 0,
          "page_size" => 10
        })

      assert meta.page == 1
    end

    test "list_events/1 ignores unknown filter keys (apply_filters fallback)",
         %{
           user: user
         } do
      {:ok, ev} =
        Events.create_event(%{
          title: "Unknown filter #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 44, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      rows =
        Events.list_events(%{organizer_id: user.id, not_a_real_filter: true})

      ids = Enum.map(rows, & &1.id)
      assert ev.id in ids
    end

    test "event_pricing_display_string/1 uses format_price fallback for non-Money tier price" do
      tier = %TicketTier{type: :paid, price: %{amount: Decimal.new(100)}}

      event = %Event{
        tickets_tbd: false,
        ticket_tiers: [tier]
      }

      assert Events.event_pricing_display_string(event) == "$0.00"
    end

    test "list_tickets_for_export/1 returns empty list when the event has no tickets",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "No export tickets #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 45, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert Events.list_tickets_for_export(event.id) == []
    end

    test "list_tickets_for_export/1 attaches ticket_detail for confirmed tickets",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Export details #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 46, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(10, :USD),
          quantity: 10,
          event_id: event.id
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert {:ok, detail} =
               Events.create_ticket_detail(%{
                 ticket_id: ticket.id,
                 first_name: "Ada",
                 last_name: "Lovelace",
                 email: "ada@example.com"
               })

      [row] = Events.list_tickets_for_export(event.id)
      assert row.ticket_detail.id == detail.id
      assert row.ticket_detail.first_name == "Ada"
    end

    test "get_ticket_purchase_summary/1 uses Money.new(0,:USD) for donation tier with nil price",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Donation summary #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 47, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Donate",
          type: :donation,
          quantity: 100,
          event_id: event.id
        })

      create_ticket_fixture(%{
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id
      })

      [row] = Events.get_ticket_purchase_summary(event.id)
      assert row.total_amount == Money.new(0, :USD)
    end

    test "create_ticket/1 returns error changeset when attrs are invalid", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Bad ticket #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 48, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_ticket(%{
                 event_id: event.id,
                 user_id: user.id,
                 status: :confirmed
               })

      assert cs.errors[:ticket_tier_id] || cs.errors[:expires_at]
    end

    test "update_ticket_tier/2 returns error changeset when validation fails",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Tier bad #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 49, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "T",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      assert {:error, %Ecto.Changeset{} = cs} =
               Events.update_ticket_tier(tier, %{quantity: -1})

      assert cs.errors[:quantity]
    end

    test "delete_ticket_tier/1 raises ConstraintError when tier is referenced by tickets",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Tier fk #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 50, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      _ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert_raise Ecto.ConstraintError, fn ->
        Events.delete_ticket_tier(tier)
      end
    end

    test "create_ticket_details/1 rolls back when one row is invalid", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Batch details #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 51, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert {:error, %Ecto.Changeset{}} =
               Events.create_ticket_details([
                 %{
                   ticket_id: ticket.id,
                   first_name: "A",
                   last_name: "B",
                   email: "bad-email"
                 }
               ])

      refute Events.get_ticket_detail_for_ticket(ticket.id)
    end

    test "create_ticket_details/1 does not insert valid rows when another is invalid",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Batch mixed #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 51, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      valid_ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      invalid_ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert {:error, %Ecto.Changeset{}} =
               Events.create_ticket_details([
                 %{
                   ticket_id: valid_ticket.id,
                   first_name: "Ada",
                   last_name: "Lovelace",
                   email: "ada@example.com"
                 },
                 %{
                   ticket_id: invalid_ticket.id,
                   first_name: "A",
                   last_name: "B",
                   email: "bad-email"
                 }
               ])

      refute Events.get_ticket_detail_for_ticket(valid_ticket.id)
      refute Events.get_ticket_detail_for_ticket(invalid_ticket.id)
    end

    test "create_ticket_details/1 upserts many tickets in one INSERT", %{
      user: user
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Batch insert #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 51, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 8,
          event_id: event.id
        })

      tickets =
        Enum.map(1..8, fn _ ->
          create_ticket_fixture(%{
            event_id: event.id,
            user_id: user.id,
            ticket_tier_id: tier.id
          })
        end)

      attrs =
        Enum.with_index(tickets, fn ticket, index ->
          %{
            ticket_id: ticket.id,
            first_name: "Guest#{index}",
            last_name: "Attendee",
            email: "guest#{index}@example.com"
          }
        end)

      {{:ok, details}, insert_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.create_ticket_details(attrs) end,
          pattern: ~r/INSERT/i,
          caller_pids: [self()]
        )

      assert length(details) == 8
      assert Enum.map(details, & &1.ticket_id) == Enum.map(tickets, & &1.id)
      assert Enum.map(details, & &1.first_name) == Enum.map(0..7, &"Guest#{&1}")
      assert insert_count == 1

      updated_attrs =
        Enum.map(attrs, fn row ->
          Map.put(row, :last_name, "Updated")
        end)

      {{:ok, upserted}, upsert_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.create_ticket_details(updated_attrs) end,
          pattern: ~r/INSERT/i,
          caller_pids: [self()]
        )

      assert upsert_count == 1
      assert Enum.map(upserted, & &1.id) == Enum.map(details, & &1.id)
      assert Enum.all?(upserted, &(&1.last_name == "Updated"))
    end

    test "create_ticket_details/1 last-wins when the same ticket_id appears twice",
         %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Batch dup #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 51, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      {{:ok, details}, insert_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.create_ticket_details([
              %{
                ticket_id: ticket.id,
                first_name: "Ada",
                last_name: "First",
                email: "first@example.com"
              },
              %{
                ticket_id: ticket.id,
                first_name: "Grace",
                last_name: "Hopper",
                email: "hopper@example.com"
              }
            ])
          end,
          pattern: ~r/INSERT/i,
          caller_pids: [self()]
        )

      assert insert_count == 1
      assert [%{ticket_id: ticket_id} = detail] = details
      assert ticket_id == ticket.id
      assert detail.first_name == "Grace"
      assert detail.last_name == "Hopper"
      assert detail.email == "hopper@example.com"

      stored = Events.get_ticket_detail_for_ticket(ticket.id)
      assert stored.id == detail.id
      assert stored.first_name == "Grace"
    end

    test "create_ticket_details/1 returns a changeset when ticket_id is missing" do
      missing_ticket_id = Ecto.ULID.generate()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Events.create_ticket_details([
                 %{
                   ticket_id: missing_ticket_id,
                   first_name: "Ada",
                   last_name: "Lovelace",
                   email: "ada@example.com"
                 }
               ])

      assert changeset.errors[:ticket_id]
      refute Events.get_ticket_detail_for_ticket(missing_ticket_id)
    end

    test "create_ticket_details/1 returns an empty list without querying" do
      {result, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.create_ticket_details([]) end,
          pattern: ~r/SELECT|INSERT/i,
          caller_pids: [self()]
        )

      assert result == {:ok, []}
      assert query_count == 0
    end

    test "create_ticket_detail/1 returns error for invalid email", %{user: user} do
      {:ok, event} =
        Events.create_event(%{
          title: "Detail email #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 52, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_ticket_detail(%{
                 ticket_id: ticket.id,
                 first_name: "A",
                 last_name: "B",
                 email: "not-an-email"
               })

      assert cs.errors[:email]
    end

    test "create_registration/1 and update_registration/2 and delete_registration/1",
         %{
           user: user
         } do
      {:ok, event} =
        Events.create_event(%{
          title: "Reg flow #{System.unique_integer()}",
          description: "D",
          state: :published,
          organizer_id: user.id,
          start_date: DateTime.add(DateTime.utc_now(), 53, :day),
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(5, :USD),
          quantity: 5,
          event_id: event.id
        })

      ticket =
        create_ticket_fixture(%{
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier.id
        })

      assert {:ok, reg} =
               Events.create_registration(%{
                 ticket_id: ticket.id,
                 first_name: "Grace",
                 last_name: "Hopper",
                 email: "grace@example.com"
               })

      assert Events.get_registration_for_ticket(ticket.id).id == reg.id

      assert %{} = Events.list_ticket_details_for_ticket_ids([])

      details_by_id = Events.list_ticket_details_for_ticket_ids([ticket.id])

      assert %Ysc.Events.TicketDetail{id: reg_id} =
               Map.fetch!(details_by_id, ticket.id)

      assert reg_id == reg.id

      assert {:ok, updated} =
               Events.update_registration(reg, %{first_name: "Grace M."})

      assert updated.first_name == "Grace M."

      assert {:ok, _} = Events.delete_registration(updated)
      assert Events.get_ticket_detail_for_ticket(ticket.id) == nil
    end
  end

  describe "list_*_reservations_for_tiers/1" do
    test "batch loads active and expired reservations grouped by tier", %{
      user: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      tier_a = ticket_tier_fixture(%{event_id: event.id, name: "Tier A"})
      tier_b = ticket_tier_fixture(%{event_id: event.id, name: "Tier B"})
      member = user_fixture()

      future_expiry =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      past_expiry =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(-1, :hour)

      assert {:ok, active_a} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier_a.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 1,
                 expires_at: future_expiry
               })

      assert {:ok, expired_b} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier_b.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 2,
                 expires_at: future_expiry
               })

      expired_b
      |> Ecto.Changeset.change(%{expires_at: past_expiry})
      |> Repo.update!()

      tier_ids = [tier_a.id, tier_b.id]

      active_by_tier = Events.list_active_reservations_for_tiers(tier_ids)

      expired_by_tier =
        Events.list_expired_active_reservations_for_tiers(tier_ids)

      assert [loaded_a] = Map.fetch!(active_by_tier, tier_a.id)
      assert loaded_a.id == active_a.id
      assert Map.fetch!(active_by_tier, tier_b.id) == []

      assert [loaded_b] = Map.fetch!(expired_by_tier, tier_b.id)
      assert loaded_b.quantity == 2
      assert Map.fetch!(expired_by_tier, tier_a.id) == []
    end

    test "slims member columns and omits created_by / ticket_tier / secrets", %{
      user: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, tier} =
        Events.update_ticket_tier(
          ticket_tier_fixture(%{event_id: event.id, name: "GA"}),
          %{description: "tier copy reservation lists must not load"}
        )

      member =
        user_fixture(%{
          first_name: "Astrid",
          last_name: "Hold",
          board_bio: "bio the admin reservation card must not load"
        })

      future_expiry =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      assert {:ok, reservation} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 2,
                 discount_percentage: Decimal.new("15"),
                 expires_at: future_expiry
               })

      {_loaded, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_active_reservations_for_tiers([tier.id]) end,
          pattern: ~r/hashed_password|board_bio|ticket_tiers.*description/i,
          caller_pids: [self()]
        )

      [loaded] =
        Events.list_active_reservations_for_tiers([tier.id])
        |> Map.fetch!(tier.id)

      assert fat_cols == 0
      assert loaded.id == reservation.id
      assert loaded.quantity == 2
      assert loaded.user.id == member.id
      assert loaded.user.first_name == "Astrid"
      assert loaded.user.email == member.email
      assert loaded.user.hashed_password == nil
      assert loaded.user.board_bio == nil
      refute Ecto.assoc_loaded?(loaded.created_by)
      refute Ecto.assoc_loaded?(loaded.ticket_tier)
      refute Ecto.assoc_loaded?(loaded.ticket_order)
    end

    test "returns empty map for empty tier id list" do
      assert Events.list_active_reservations_for_tiers([]) == %{}
      assert Events.list_expired_active_reservations_for_tiers([]) == %{}
    end
  end

  describe "list_ticket_reservations_for_user/2" do
    test "returns active holds for the event without user or tier preloads", %{
      user: admin
    } do
      event = event_fixture(%{organizer_id: admin.id})
      other_event = event_fixture(%{organizer_id: admin.id})
      tier = ticket_tier_fixture(%{event_id: event.id, name: "GA"})

      other_tier =
        ticket_tier_fixture(%{event_id: other_event.id, name: "Other"})

      member = user_fixture()

      future_expiry =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      assert {:ok, hold} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 3,
                 discount_percentage: Decimal.new("10"),
                 expires_at: future_expiry
               })

      assert {:ok, _other} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: other_tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 1,
                 expires_at: future_expiry
               })

      {_loaded, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Events.list_ticket_reservations_for_user(member.id, event.id)
          end,
          pattern: ~r/hashed_password|board_bio|raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      [loaded] = Events.list_ticket_reservations_for_user(member.id, event.id)

      assert fat_cols == 0
      assert loaded.id == hold.id
      assert loaded.ticket_tier_id == tier.id
      assert loaded.quantity == 3
      assert Decimal.eq?(loaded.discount_percentage, Decimal.new("10"))
      refute Ecto.assoc_loaded?(loaded.user)
      refute Ecto.assoc_loaded?(loaded.created_by)
      refute Ecto.assoc_loaded?(loaded.ticket_tier)
      refute Ecto.assoc_loaded?(loaded.ticket_order)
    end
  end

  describe "list_active_ticket_holds_for_user/1" do
    test "slims tier name and event title used on membership payments", %{
      user: admin
    } do
      {:ok, event} =
        Events.create_event(%{
          title: "Midsummer Dance",
          description: "Description",
          state: :published,
          organizer_id: admin.id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          published_at: DateTime.utc_now()
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>event body html holds must not load</p>",
        rendered_details: "<p>event body html holds must not load</p>"
      })
      |> Repo.update!()

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 20,
          event_id: event.id,
          description: "tier copy holds must not load"
        })

      member = user_fixture()

      future_expiry =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      assert {:ok, hold} =
               Events.create_ticket_reservation(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 2,
                 expires_at: future_expiry
               })

      {_loaded, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.list_active_ticket_holds_for_user(member.id) end,
          pattern: ~r/raw_details|rendered_details|ticket_tiers.*description/i,
          caller_pids: [self()]
        )

      [loaded] = Events.list_active_ticket_holds_for_user(member.id)

      assert fat_cols == 0
      assert loaded.id == hold.id
      assert loaded.quantity == 2
      assert loaded.ticket_tier.id == tier.id
      assert loaded.ticket_tier.name == "GA"
      assert loaded.ticket_tier.description == nil
      assert loaded.ticket_tier.event.id == event.id
      assert loaded.ticket_tier.event.title == "Midsummer Dance"
      assert loaded.ticket_tier.event.raw_details == nil
      assert loaded.ticket_tier.event.rendered_details == nil
    end
  end

  describe "create_ticket_reservation/1 notification email" do
    test "enqueues EmailNotifier job for the member", %{user: admin} do
      event = event_fixture(%{organizer_id: admin.id})
      tier = ticket_tier_fixture(%{event_id: event.id})
      member = user_fixture()

      expires_at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, reservation} =
                 Events.create_ticket_reservation(%{
                   ticket_tier_id: tier.id,
                   user_id: member.id,
                   created_by_id: admin.id,
                   quantity: 2,
                   expires_at: expires_at,
                   discount_percentage: Decimal.new("10")
                 })

        assert [job] = all_enqueued(worker: YscWeb.Workers.EmailNotifier)
        assert job.queue == "transactional_mail"
        assert job.args["template"] == "ticket_reservation_created"
        assert job.args["recipient"] == member.email
        assert job.args["user_id"] == member.id

        assert job.args["idempotency_key"] ==
                 "ticket_reservation_created_#{reservation.id}"
      end)
    end
  end

  describe "public event page access (#353)" do
    test "get_public_event/1 returns published and cancelled events only" do
      {:ok, published} = create_event_fixture(%{state: :published})
      {:ok, cancelled} = create_event_fixture(%{state: :cancelled})
      {:ok, draft} = create_event_fixture(%{state: :draft, published_at: nil})

      assert %Event{id: id} = Events.get_public_event(published.id)
      assert id == published.id

      assert %Event{id: id} = Events.get_public_event(cancelled.id)
      assert id == cancelled.id

      assert Events.get_public_event(draft.id) == nil
    end

    test "get_public_event/1 returns nil for invalid ULID values" do
      assert Events.get_public_event("images.php") == nil
      assert Events.get_public_event("invalid-id") == nil
    end

    test "get_event_for_page/2 returns nil for invalid ULID values" do
      admin = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      assert Events.get_event_for_page("images.php", nil) == nil
      assert Events.get_event_for_page("invalid-id", nil) == nil
      assert Events.get_event_for_page("images.php", admin) == nil
      assert Events.get_event_for_page("invalid-id", admin) == nil
      assert Events.get_event_for_page("images.php", volunteer) == nil
      assert Events.get_event_for_page("invalid-id", volunteer) == nil
    end

    test "get_event_for_page/2 hides draft events from members but allows staff preview" do
      {:ok, draft} =
        create_event_fixture(%{
          title: "Draft preview event",
          state: :draft,
          published_at: nil
        })

      member = user_fixture(%{state: :active})
      admin = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      assert Events.get_event_for_page(draft.id, member) == nil
      assert Events.get_event_for_page(draft.id, nil) == nil
      assert %Event{id: id} = Events.get_event_for_page(draft.id, admin)
      assert id == draft.id
      assert %Event{id: id} = Events.get_event_for_page(draft.id, volunteer)
      assert id == draft.id
    end

    test "get_event_for_page_by_reference/2 allows staff to preview scheduled events" do
      {:ok, scheduled} =
        create_event_fixture(%{
          title: "Scheduled preview",
          state: :scheduled,
          published_at: nil
        })

      member = user_fixture(%{state: :active})
      admin = user_fixture(%{role: :admin})

      assert Events.get_event_for_page_by_reference(
               scheduled.reference_id,
               member
             ) ==
               nil

      assert %Event{id: id} =
               Events.get_event_for_page_by_reference(
                 scheduled.reference_id,
                 admin
               )

      assert id == scheduled.id
    end
  end

  describe "create_event/1 updated_by_id" do
    test "sets updated_by_id to the organizer" do
      user = user_fixture()

      {:ok, event} =
        Events.create_event(%{
          title: "Organizer event",
          description: "Desc",
          state: :draft,
          organizer_id: user.id
        })

      assert event.updated_by_id == user.id
    end
  end

  describe "update_event_editor/3" do
    test "updates editorial fields" do
      {:ok, event} = create_event_fixture()

      assert {:ok, updated} =
               Events.update_event_editor(event, %{
                 "title" => "Edited title",
                 "lock_version" => event.lock_version
               })

      assert updated.title == "Edited title"
    end

    test "ignores mass-assigned publish controls" do
      {:ok, event} = create_event_fixture(%{state: :draft, published_at: nil})

      assert {:ok, updated} =
               Events.update_event_editor(event, %{
                 "title" => "Still draft",
                 "state" => "published",
                 "lock_version" => event.lock_version
               })

      assert updated.title == "Still draft"
      assert updated.state == :draft
    end

    test "ignores mass-assigned tickets_tbd" do
      {:ok, event} = create_event_fixture()
      refute event.tickets_tbd

      assert {:ok, updated} =
               Events.update_event_editor(event, %{
                 "title" => event.title,
                 "tickets_tbd" => "true",
                 "lock_version" => event.lock_version
               })

      refute updated.tickets_tbd
    end

    test "sets updated_by_id when the opt is given" do
      {:ok, event} = create_event_fixture()
      editor = user_fixture()

      assert {:ok, updated} =
               Events.update_event_editor(
                 event,
                 %{"title" => "Edited", "lock_version" => event.lock_version},
                 updated_by_id: editor.id
               )

      assert updated.updated_by_id == editor.id
    end

    test "leaves updated_by_id unchanged when the opt is omitted" do
      organizer = user_fixture()
      {:ok, event} = create_event_fixture(%{organizer_id: organizer.id})
      assert event.updated_by_id == organizer.id

      assert {:ok, updated} =
               Events.update_event_editor(event, %{
                 "title" => "Edited",
                 "lock_version" => event.lock_version
               })

      assert updated.title == "Edited"
      assert updated.updated_by_id == organizer.id
    end

    test "returns the updated event with organizer and updated_by preloaded" do
      organizer = user_fixture()
      editor = user_fixture()
      {:ok, event} = create_event_fixture(%{organizer_id: organizer.id})

      assert {:ok, updated} =
               Events.update_event_editor(
                 event,
                 %{"title" => "Edited", "lock_version" => event.lock_version},
                 updated_by_id: editor.id
               )

      assert %Ysc.Accounts.User{} = updated.organizer
      assert updated.organizer.id == organizer.id
      assert updated.organizer.first_name == organizer.first_name
      assert is_nil(updated.organizer.hashed_password)
      assert is_nil(updated.organizer.board_bio)
      assert %Ysc.Accounts.User{} = updated.updated_by
      assert updated.updated_by.id == editor.id
      assert updated.updated_by.first_name == editor.first_name
      assert is_nil(updated.updated_by.hashed_password)
    end
  end

  describe "ci_query_explain_* query builders" do
    test "ci_query_explain_upcoming_published_events_summary_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_upcoming_published_events_summary_query()
    end

    test "ci_query_explain_dashboard_ticket_tiers_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_dashboard_ticket_tiers_query()
    end

    test "ci_query_explain_ticket_tiers_with_sold_counts_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_ticket_tiers_with_sold_counts_query()
    end

    test "ci_query_explain_ticket_tiers_with_sold_counts_for_events_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_ticket_tiers_with_sold_counts_for_events_query()
    end

    test "ci_query_explain_ticket_tier_member_only_attrs_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_ticket_tier_member_only_attrs_query()
    end

    test "ci_query_explain_upcoming_events_list_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_upcoming_events_list_query()
    end

    test "ci_query_explain_past_events_list_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} = Events.ci_query_explain_past_events_list_query()
    end

    test "ci_query_explain_upcoming_events_feed_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_upcoming_events_feed_query()
    end

    test "ci_query_explain_recent_and_upcoming_events_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_recent_and_upcoming_events_query()
    end

    test "ci_query_explain_event_stripe_fees_total_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_event_stripe_fees_total_query()
    end

    test "ci_query_explain_event_with_organizer_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_event_with_organizer_query()
    end

    test "ci_query_explain_list_tickets_for_export_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Events.ci_query_explain_list_tickets_for_export_query()
    end

    test "ci_query_explain_cover_images_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} = Events.ci_query_explain_cover_images_query()
    end
  end

  defp fat_cover_image_fixture do
    Ysc.TestDataFactory.create_test_image(%{
      upload_data: %{"original" => "fat-json"},
      content_hash: "event-cover-#{System.unique_integer([:positive])}",
      alt_text: "Midsummer crowd",
      width: 1920,
      height: 1080
    })
  end

  defp insert_ticket!(event, tier, user, status) do
    %Ticket{
      id: Ecto.ULID.generate(),
      event_id: event.id,
      user_id: user.id,
      ticket_tier_id: tier.id,
      status: status,
      expires_at:
        DateTime.utc_now()
        |> DateTime.add(1, :day)
        |> DateTime.truncate(:second)
    }
    |> Repo.insert!()
  end

  describe "list_ticket_tiers_by_ids/2" do
    test "returns only the requested tiers of that event" do
      event = event_fixture()
      other_event = event_fixture()

      a = ticket_tier_fixture(%{event_id: event.id, name: "A"})
      b = ticket_tier_fixture(%{event_id: event.id, name: "B"})
      _unrequested = ticket_tier_fixture(%{event_id: event.id, name: "C"})
      foreign = ticket_tier_fixture(%{event_id: other_event.id, name: "Z"})

      ids =
        event.id
        |> Events.list_ticket_tiers_by_ids([a.id, b.id, foreign.id])
        |> Enum.map(& &1.id)
        |> Enum.sort()

      # The other event's tier is ignored even when its id is passed in.
      assert ids == Enum.sort([a.id, b.id])
    end

    test "is empty for no ids" do
      event = event_fixture()

      assert Events.list_ticket_tiers_by_ids(event.id, []) == []
    end

    test "selects guest-checkout fields without description or lock_version" do
      event = event_fixture()
      tier = ticket_tier_fixture(%{event_id: event.id, name: "GA"})

      loaded = Events.list_ticket_tiers_by_ids(event.id, [tier.id])
      assert [%TicketTier{id: id, name: "GA", event_id: event_id}] = loaded
      assert id == tier.id
      assert event_id == event.id
      assert is_nil(hd(loaded).description)

      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Events.ci_query_explain_ticket_tiers_by_ids_query()
        )

      refute sql =~ "description"
      refute sql =~ "lock_version"
      refute sql =~ "quantity"
      assert sql =~ "attendee_questions"
      assert sql =~ "sale_audience"
      assert sql =~ "event_id"
    end
  end

  describe "get_event_with_organizer!/1" do
    test "loads the organizer and last editor without User secrets" do
      organizer =
        user_fixture(%{first_name: "Edit", last_name: "Host", board_bio: "bio"})

      event = event_fixture(%{organizer_id: organizer.id})

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Events.get_event_with_organizer!(event.id) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert loaded.id == event.id
      assert Ecto.assoc_loaded?(loaded.organizer)
      assert Ecto.assoc_loaded?(loaded.updated_by)
      assert loaded.organizer.id == organizer.id
      assert loaded.organizer.first_name == "Edit"
      assert loaded.organizer.last_name == "Host"
      assert is_nil(loaded.organizer.hashed_password)
      assert is_nil(loaded.organizer.board_bio)
      assert is_nil(loaded.updated_by.hashed_password)
      assert password_cols == 0
    end

    test "raises for an unknown event" do
      assert_raise Ecto.NoResultsError, fn ->
        Events.get_event_with_organizer!(Ecto.ULID.generate())
      end
    end
  end

  describe "ci_query_explain_ticket_tiers_by_ids_query/0" do
    test "builds an Ecto.Query" do
      assert %Ecto.Query{} = Events.ci_query_explain_ticket_tiers_by_ids_query()
    end
  end
end
