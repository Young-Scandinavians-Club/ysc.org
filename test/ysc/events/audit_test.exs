defmodule Ysc.Events.AuditTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias Ysc.Events
  alias Ysc.Events.Audit
  alias Ysc.Events.AuditLog
  alias Ysc.Repo

  defp event_with_cap(user, max_attendees \\ 80) do
    {:ok, event} =
      Events.create_event(%{
        title: "Audit Dinner",
        description: "Desc",
        state: :draft,
        organizer_id: user.id,
        max_attendees: max_attendees,
        start_date: DateTime.add(DateTime.utc_now(), 30, :day)
      })

    event
  end

  defp logs_for(event_id), do: Audit.list_for_event(event_id)

  describe "event edits" do
    setup do
      %{user: user_fixture()}
    end

    test "creating an event logs a created entry for the organizer", %{
      user: user
    } do
      event = event_with_cap(user)

      assert [log] = logs_for(event.id)
      assert log.action == :created
      assert log.subject_type == :event
      assert log.subject_id == event.id
      assert log.subject_label == "Audit Dinner"
      assert log.actor_id == user.id
      assert log.changes["max_attendees"] == [nil, 80]
      assert log.changes["title"] == [nil, "Audit Dinner"]
    end

    test "update_event_editor logs old and new values with the editor", %{
      user: user
    } do
      event = event_with_cap(user)
      editor = user_fixture()

      assert {:ok, _} =
               Events.update_event_editor(event, %{max_attendees: 82},
                 updated_by_id: editor.id
               )

      assert [update, _created] = logs_for(event.id)
      assert update.action == :updated
      assert update.actor_id == editor.id
      assert update.actor.id == editor.id
      assert update.changes == %{"max_attendees" => [80, 82]}
    end

    test "bookkeeping columns are not logged", %{user: user} do
      event = event_with_cap(user)

      {:ok, _} =
        Events.update_event_editor(event, %{max_attendees: 90},
          updated_by_id: user.id
        )

      [update, _created] = logs_for(event.id)
      refute Map.has_key?(update.changes, "updated_by_id")
      refute Map.has_key?(update.changes, "lock_version")
      refute Map.has_key?(update.changes, "updated_at")
    end

    test "an edit that changes nothing writes no entry", %{user: user} do
      event = event_with_cap(user)

      assert {:ok, _} =
               Events.update_event_editor(event, %{max_attendees: 80},
                 updated_by_id: user.id
               )

      assert [%{action: :created}] = logs_for(event.id)
    end

    test "long text is truncated in the log", %{user: user} do
      event = event_with_cap(user)
      long = String.duplicate("a", 2_000)

      {:ok, _} = Events.update_event(event, %{raw_details: long})

      [update, _created] = logs_for(event.id)
      [_old, new] = update.changes["raw_details"]
      assert String.length(new) < 600
      assert new =~ "2000 characters"
    end

    test "long texts that differ only after the cut-off still log a change", %{
      user: user
    } do
      event = event_with_cap(user)
      prefix = String.duplicate("a", 500)

      {:ok, event} = Events.update_event(event, %{raw_details: prefix <> "x"})
      {:ok, _} = Events.update_event(event, %{raw_details: prefix <> "y"})

      assert [update, _edit, _created] = logs_for(event.id)
      assert Map.has_key?(update.changes, "raw_details")
    end

    test "an explicit :actor wins over :updated_by_id", %{user: user} do
      event = event_with_cap(user)
      member = user_fixture()
      admin = user_fixture(%{role: :admin})

      {:ok, _} =
        Events.update_event_editor(event, %{max_attendees: 85},
          updated_by_id: member.id,
          actor: admin
        )

      [update | _] = logs_for(event.id)
      assert update.actor_id == admin.id
    end

    test "publishing and unpublishing log the state change", %{user: user} do
      event = event_with_cap(user)
      admin = user_fixture(%{role: :admin})

      {:ok, published} = Events.publish_event(event, actor: admin)
      {:ok, _} = Events.unpublish_event(published, actor: admin)

      assert [unpublish, publish, _created] = logs_for(event.id)
      assert publish.changes["state"] == ["draft", "published"]
      assert publish.actor_id == admin.id
      assert unpublish.changes["state"] == ["published", "draft"]
    end

    test "changes made by the system have no actor", %{user: user} do
      event = event_with_cap(user)

      {:ok, _} = Events.publish_event(event)

      [publish | _] = logs_for(event.id)
      assert publish.actor_id == nil
    end

    test "cancelling logs the state change", %{user: user} do
      event = event_with_cap(user)
      admin = user_fixture(%{role: :admin})
      {:ok, published} = Events.publish_event(event, actor: admin)

      {:ok, _} = Events.cancel_event(published, actor: admin)

      [cancel | _] = logs_for(event.id)
      assert cancel.changes["state"] == ["published", "cancelled"]
      assert cancel.actor_id == admin.id
    end
  end

  describe "ticket tier edits" do
    setup do
      user = user_fixture()
      %{user: user, event: event_with_cap(user)}
    end

    test "create, update and delete are all logged against the event", %{
      user: user,
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(
          %{
            name: "Member",
            type: :paid,
            price: Money.new(110, :USD),
            quantity: 40,
            event_id: event.id
          },
          actor: user
        )

      {:ok, tier} =
        Events.update_ticket_tier(tier, %{price: Money.new(130, :USD)},
          actor: user
        )

      {:ok, _} = Events.delete_ticket_tier(tier, actor: user)

      assert [deleted, updated, created, _event_created] = logs_for(event.id)

      assert created.action == :created
      assert created.subject_type == :ticket_tier
      assert created.subject_id == tier.id
      assert created.subject_label == "Member"
      assert created.changes["price"] == [nil, "USD 110.00"]
      assert created.changes["quantity"] == [nil, 40]
      assert created.actor_id == user.id

      assert updated.action == :updated
      assert updated.changes == %{"price" => ["USD 110.00", "USD 130.00"]}

      # The row for a deleted tier stays, with the values it had.
      assert deleted.action == :deleted
      assert deleted.subject_id == tier.id
      assert deleted.changes["name"] == ["Member", nil]
      assert deleted.changes["price"] == ["USD 130.00", nil]
    end

    test "deleting logs what the database held, not a stale copy", %{
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Guest",
          type: :paid,
          price: Money.new(130, :USD),
          quantity: 20,
          event_id: event.id
        })

      # Another admin raises the quantity after this copy was loaded.
      {:ok, _} = Events.update_ticket_tier(tier, %{quantity: 25})

      assert {:ok, _} = Events.delete_ticket_tier(tier)

      [deleted | _] = logs_for(event.id)
      assert deleted.action == :deleted
      assert deleted.changes["quantity"] == [25, nil]
    end

    test "deleting a tier that is already gone returns an error", %{
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Guest",
          type: :paid,
          price: Money.new(130, :USD),
          quantity: 20,
          event_id: event.id
        })

      {:ok, _} = Events.delete_ticket_tier(tier)
      assert {:error, :not_found} = Events.delete_ticket_tier(tier)
    end

    test "changing a tier quantity is recorded", %{user: user, event: event} do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Guest",
          type: :paid,
          price: Money.new(130, :USD),
          quantity: 20,
          event_id: event.id
        })

      {:ok, _} =
        Events.update_ticket_tier(tier, %{quantity: 25}, actor_id: user.id)

      [update | _] = logs_for(event.id)
      assert update.changes == %{"quantity" => [20, 25]}
      assert update.subject_label == "Guest"
    end

    test "tiers created from a template are logged", %{
      user: user,
      event: event
    } do
      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 %{
                   "pricing" => "paid",
                   "member_price" => "30.00",
                   "guest_price" => "45.00"
                 },
                 actor: user
               )

      created =
        Enum.filter(logs_for(event.id), &(&1.subject_type == :ticket_tier))

      assert length(created) == length(tiers)
      assert Enum.all?(created, &(&1.action == :created))
      assert Enum.all?(created, &(&1.actor_id == user.id))
    end
  end

  describe "list_for_event/2" do
    test "only returns entries for the given event and respects :limit" do
      user = user_fixture()
      event = event_with_cap(user)
      other = event_with_cap(user)

      Enum.reduce(81..84, event, fn n, current ->
        {:ok, updated} =
          Events.update_event_editor(current, %{max_attendees: n},
            updated_by_id: user.id
          )

        updated
      end)

      assert Repo.aggregate(AuditLog, :count) >= 6
      assert length(Audit.list_for_event(event.id, limit: 3)) == 3
      assert Enum.all?(logs_for(other.id), &(&1.event_id == other.id))
    end
  end
end
