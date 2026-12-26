defmodule Ysc.ScanningTest do
  @moduledoc """
  Tests for the Ysc.Scanning context.
  """
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.TicketsFixtures
  import Ysc.ScanningFixtures

  alias Ysc.Scanning
  alias Ysc.Scanning.QrToken

  # ──────────────────────────────────────────────────────────────────────────
  # Helpers
  # ──────────────────────────────────────────────────────────────────────────

  defp make_active_member do
    user = user_fixture()

    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Ysc.Repo.update!()

    Ysc.Repo.reload!(user)
  end

  defp confirm_tickets(ticket_order) do
    order = Ysc.Repo.get!(Ysc.Tickets.TicketOrder, ticket_order.id)
    order = Ysc.Repo.preload(order, [:tickets])

    Enum.each(order.tickets, fn ticket ->
      ticket
      |> Ecto.Changeset.change(status: :confirmed)
      |> Ysc.Repo.update!()
    end)

    fresh = Ysc.Repo.get!(Ysc.Tickets.TicketOrder, order.id)
    Ysc.Repo.preload(fresh, tickets: [:ticket_tier, :registration])
  end

  # Confirmed tickets can exist without a purchaser (`user_id: nil`) — legacy
  # walk-up / orphaned rows. Insert via the schema so we skip Ticket.changeset/2
  # which requires `:user_id`.
  defp insert_confirmed_checkin_ticket(attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    unique = System.unique_integer([:positive])

    %Ysc.Events.Ticket{
      id: Ecto.ULID.generate(),
      event_id: attrs.event_id,
      ticket_tier_id: attrs.ticket_tier_id,
      ticket_order_id: Map.get(attrs, :ticket_order_id),
      user_id: Map.get(attrs, :user_id),
      status: :confirmed,
      reference_id: Map.get(attrs, :reference_id, "TKT-CHKIN-#{unique}"),
      checked_in: Map.get(attrs, :checked_in, false),
      inserted_at: now,
      expires_at: DateTime.add(now, 1, :day)
    }
    |> Ysc.Repo.insert!()
  end

  defp add_registration!(ticket, attrs) do
    {:ok, registration} =
      Ysc.Events.create_registration(%{
        "ticket_id" => ticket.id,
        "first_name" => attrs.first_name,
        "last_name" => attrs.last_name,
        "email" => attrs.email
      })

    registration
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Session management
  # ──────────────────────────────────────────────────────────────────────────

  describe "create_session/1" do
    test "creates a membership scan session" do
      admin = user_fixture(%{role: "admin"})

      assert {:ok, session} =
               Scanning.create_session(%{
                 name: "Morning Scan",
                 type: :membership,
                 created_by_id: admin.id
               })

      assert session.type == :membership
      assert session.name == "Morning Scan"
      assert is_nil(session.closed_at)
    end

    test "creates an event scan session" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      assert {:ok, session} =
               Scanning.create_session(%{
                 name: "Door Check",
                 type: :event,
                 event_id: event.id,
                 created_by_id: admin.id
               })

      assert session.type == :event
      assert session.event_id == event.id
    end

    test "fails without required fields" do
      assert {:error, changeset} = Scanning.create_session(%{})
      assert %{name: _, type: _, created_by_id: _} = errors_on(changeset)
    end

    test "fails for event type without event_id" do
      admin = user_fixture(%{role: "admin"})

      assert {:error, changeset} =
               Scanning.create_session(%{
                 name: "Missing Event",
                 type: :event,
                 created_by_id: admin.id
               })

      assert %{event_id: [_ | _]} = errors_on(changeset)
    end
  end

  describe "authorize_session_owner!/2" do
    test "returns :ok when user created the session" do
      owner = user_fixture(%{role: "admin"})
      session = scan_session_fixture(created_by: owner)

      assert :ok = Scanning.authorize_session_owner!(session.id, owner.id)
    end

    test "returns {:error, :unauthorized} for another admin" do
      owner = user_fixture(%{role: "admin"})
      other = user_fixture(%{role: "admin"})
      session = scan_session_fixture(created_by: owner)

      assert {:error, :unauthorized} =
               Scanning.authorize_session_owner!(session.id, other.id)
    end

    test "returns {:error, :not_found} for unknown session id" do
      admin = user_fixture(%{role: "admin"})

      assert {:error, :not_found} =
               Scanning.authorize_session_owner!(Ecto.ULID.generate(), admin.id)
    end
  end

  describe "authorize_membership_checkin_access!/2" do
    test "allows the creator to access a closed event_membership session" do
      owner = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)
      {:ok, _} = Scanning.close_session(session.id)

      assert :ok =
               Scanning.authorize_membership_checkin_access!(
                 session.id,
                 owner.id
               )
    end

    test "denies another admin access to a closed event_membership session" do
      owner = user_fixture(%{role: "admin"})
      other = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)
      {:ok, _} = Scanning.close_session(session.id)

      assert {:error, :unauthorized} =
               Scanning.authorize_membership_checkin_access!(
                 session.id,
                 other.id
               )
    end

    test "allows another admin to access an open event_membership session" do
      owner = user_fixture(%{role: "admin"})
      other = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)

      assert :ok =
               Scanning.authorize_membership_checkin_access!(
                 session.id,
                 other.id
               )
    end

    test "returns not_found for a missing session" do
      admin = user_fixture(%{role: "admin"})

      assert {:error, :not_found} =
               Scanning.authorize_membership_checkin_access!(
                 Ecto.ULID.generate(),
                 admin.id
               )
    end

    test "returns unauthorized for non event_membership sessions" do
      owner = user_fixture(%{role: "admin"})
      session = scan_session_fixture(created_by: owner)

      assert {:error, :unauthorized} =
               Scanning.authorize_membership_checkin_access!(
                 session.id,
                 owner.id
               )
    end
  end

  describe "fetch_membership_checkin_session/2" do
    test "returns session with event when access is allowed" do
      owner = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)

      assert {:ok, loaded} =
               Scanning.fetch_membership_checkin_session(session.id, owner.id)

      assert loaded.id == session.id
      assert loaded.event.id == event.id
      assert loaded.created_by == nil
    end

    test "preload: false skips event and user lookups" do
      owner = user_fixture(%{role: "admin"})

      event =
        event_fixture(%{organizer_id: owner.id, title: "Desk Event Title"})

      session = event_membership_session_fixture(event, owner)

      events_pattern = ~r/FROM "events"/i
      users_pattern = ~r/FROM "users"/i

      {{:ok, loaded}, event_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.fetch_membership_checkin_session(session.id, owner.id,
              preload: false
            )
          end,
          pattern: events_pattern,
          caller_pids: [self()]
        )

      {_result, user_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.fetch_membership_checkin_session(session.id, owner.id,
              preload: false
            )
          end,
          pattern: users_pattern,
          caller_pids: [self()]
        )

      assert event_queries == 0
      assert user_queries == 0
      assert loaded.id == session.id
      assert loaded.name == session.name
      assert loaded.event == nil
      assert loaded.created_by == nil
    end

    test "default preload loads event in one extra query and skips created_by" do
      owner = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)

      events_pattern = ~r/FROM "events"/i
      users_pattern = ~r/FROM "users"/i

      {{:ok, loaded}, event_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.fetch_membership_checkin_session(session.id, owner.id)
          end,
          pattern: events_pattern,
          caller_pids: [self()]
        )

      {_result, user_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.fetch_membership_checkin_session(session.id, owner.id)
          end,
          pattern: users_pattern,
          caller_pids: [self()]
        )

      assert event_queries == 1
      assert user_queries == 0
      assert loaded.event.id == event.id
      assert loaded.created_by == nil
    end

    test "denies another admin access to a closed event_membership session" do
      owner = user_fixture(%{role: "admin"})
      other = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: owner.id})
      session = event_membership_session_fixture(event, owner)
      {:ok, _} = Scanning.close_session(session.id)

      assert {:error, :unauthorized} =
               Scanning.fetch_membership_checkin_session(session.id, other.id)
    end

    test "returns not_found for a missing session" do
      admin = user_fixture(%{role: "admin"})

      assert {:error, :not_found} =
               Scanning.fetch_membership_checkin_session(
                 Ecto.ULID.generate(),
                 admin.id
               )
    end
  end

  describe "close_session/1" do
    test "sets closed_at on the session" do
      session = scan_session_fixture()
      assert is_nil(session.closed_at)

      assert {:ok, closed} = Scanning.close_session(session.id)
      refute is_nil(closed.closed_at)
    end
  end

  describe "list_sessions/0" do
    test "returns sessions and includes created sessions" do
      admin = user_fixture(%{role: "admin"})

      {:ok, s1} =
        Scanning.create_session(%{
          name: "First",
          type: :membership,
          created_by_id: admin.id
        })

      {:ok, s2} =
        Scanning.create_session(%{
          name: "Second",
          type: :membership,
          created_by_id: admin.id
        })

      sessions = Scanning.list_sessions()
      ids = Enum.map(sessions, & &1.id)

      assert s1.id in ids
      assert s2.id in ids
    end

    test "filters sessions by type when :type option is given" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, membership_session} =
        Scanning.create_session(%{
          name: "Membership",
          type: :membership,
          created_by_id: admin.id
        })

      {:ok, event_session} =
        Scanning.create_session(%{
          name: "Event",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      ids =
        Scanning.list_sessions(type: :membership) |> Enum.map(& &1.id)

      assert membership_session.id in ids
      refute event_session.id in ids
    end

    test "does not SELECT password hashes, bios, or event body HTML" do
      admin =
        user_fixture(%{
          role: "admin",
          first_name: "ScanSlim",
          last_name: "Admin"
        })

      event =
        event_fixture(%{
          title: "Scan Slim Event XYZ",
          organizer_id: admin.id,
          raw_details: "<p>toast body that session list must not load</p>",
          rendered_details: "<p>toast body that session list must not load</p>"
        })

      {:ok, session} =
        Scanning.create_session(%{
          name: "Event desk",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      {sessions, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_sessions() end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      listed = Enum.find(sessions, &(&1.id == session.id))
      assert listed.event.title == event.title
      assert listed.created_by.first_name == "ScanSlim"
      assert is_nil(listed.event.raw_details)
      assert is_nil(listed.created_by.hashed_password)
      assert password_cols == 0

      {_sessions, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_sessions() end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      {_sessions, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_sessions() end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      loaded = Scanning.get_session!(session.id)
      assert loaded.event.title == event.title
      assert is_nil(loaded.event.raw_details)
      assert is_nil(loaded.created_by.hashed_password)

      assert html_cols == 0
      assert bio_cols == 0
    end
  end

  describe "get_open_membership_sessions/0" do
    test "returns open event_membership sessions across admins" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      open_session = event_membership_session_fixture(event, admin)

      other_event = event_fixture(%{organizer_id: admin.id})
      closed_session = event_membership_session_fixture(other_event, admin)
      {:ok, _} = Scanning.close_session(closed_session.id)

      other_admin = user_fixture(%{role: "admin"})
      other_admin_event = event_fixture(%{organizer_id: other_admin.id})

      other_admin_open_session =
        event_membership_session_fixture(other_admin_event, other_admin)

      ids = Scanning.get_open_membership_sessions() |> Enum.map(& &1.id)

      assert open_session.id in ids
      assert other_admin_open_session.id in ids
      refute closed_session.id in ids
    end

    test "preloads slim event title for joinable desks without event body HTML" do
      admin =
        user_fixture(%{
          role: "admin",
          first_name: "JoinSlim",
          last_name: "Admin"
        })

      event =
        event_fixture(%{
          title: "Joinable Membership Desk Event",
          organizer_id: admin.id,
          raw_details: "<p>joinable sessions must not load this body</p>",
          rendered_details: "<p>joinable sessions must not load this body</p>"
        })

      session = event_membership_session_fixture(event, admin)

      {sessions, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.get_open_membership_sessions() end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      listed = Enum.find(sessions, &(&1.id == session.id))
      assert listed
      assert listed.event.title == event.title
      assert listed.created_by.first_name == "JoinSlim"
      assert listed.created_by.email == admin.email
      assert is_nil(listed.event.raw_details)
      assert is_nil(listed.created_by.hashed_password)
      assert html_cols == 0
    end
  end

  describe "get_open_session_for_event/2" do
    test "prefers open event_membership session over event session" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, event_session} =
        Scanning.create_session(%{
          name: "Ticket desk",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      {:ok, membership_session} =
        Scanning.create_session(%{
          name: "Membership desk",
          type: :event_membership,
          event_id: event.id,
          created_by_id: admin.id
        })

      assert Scanning.get_open_session_for_event(event.id).id ==
               membership_session.id

      refute Scanning.get_open_session_for_event(event.id).id ==
               event_session.id
    end

    test "returns open event session when limited to event type" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, membership_session} =
        Scanning.create_session(%{
          name: "Membership desk",
          type: :event_membership,
          event_id: event.id,
          created_by_id: admin.id
        })

      {:ok, event_session} =
        Scanning.create_session(%{
          name: "Ticket desk",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      found =
        Scanning.get_open_session_for_event(event.id,
          types: [:event],
          prefer: :event
        )

      assert found.id == event_session.id
      refute found.id == membership_session.id
    end
  end

  describe "get_open_check_in_sessions_by_event_id/2" do
    test "returns preferred open session per event id" do
      admin = user_fixture(%{role: "admin"})
      event_a = event_fixture(%{organizer_id: admin.id})
      event_b = event_fixture(%{organizer_id: admin.id})

      {:ok, event_a_session} =
        Scanning.create_session(%{
          name: "Event A tickets",
          type: :event,
          event_id: event_a.id,
          created_by_id: admin.id
        })

      {:ok, event_b_membership} =
        Scanning.create_session(%{
          name: "Event B members",
          type: :event_membership,
          event_id: event_b.id,
          created_by_id: admin.id
        })

      by_id =
        Scanning.get_open_check_in_sessions_by_event_id([
          event_a.id,
          event_b.id
        ])

      assert by_id[event_a.id].id == event_a_session.id
      assert by_id[event_b.id].id == event_b_membership.id
    end

    test "returns empty map for empty event id list" do
      assert Scanning.get_open_check_in_sessions_by_event_id([]) == %{}
    end

    test "selects only path fields for check-in links" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, session} =
        Scanning.create_session(%{
          name: "Fat session columns must not load",
          type: :event_membership,
          event_id: event.id,
          created_by_id: admin.id
        })

      {by_id, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.get_open_check_in_sessions_by_event_id([event.id]) end,
          # ORDER BY still uses inserted_at; the SELECT list must not.
          pattern:
            ~r/FROM "scan_sessions".*s0\."name"|s0\."name".*FROM "scan_sessions"|created_by_id|s0\."updated_at"/is,
          caller_pids: [self()]
        )

      found = by_id[event.id]
      assert found.id == session.id
      assert found.type == :event_membership
      assert found.event_id == event.id
      assert is_nil(found.name)
      assert is_nil(found.created_by_id)
      assert fat_cols == 0
    end

    test "respects types and prefer options" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, membership_session} =
        Scanning.create_session(%{
          name: "Members",
          type: :event_membership,
          event_id: event.id,
          created_by_id: admin.id
        })

      {:ok, event_session} =
        Scanning.create_session(%{
          name: "Tickets",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      event_only =
        Scanning.get_open_check_in_sessions_by_event_id(
          [event.id],
          types: [:event],
          prefer: :event
        )

      assert event_only[event.id].id == event_session.id

      default =
        Scanning.get_open_check_in_sessions_by_event_id([event.id])

      assert default[event.id].id == membership_session.id
    end
  end

  describe "get_or_create_open_session_for_event/3" do
    test "returns existing open session without creating another" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      {:ok, existing} =
        Scanning.create_session(%{
          name: "Existing",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      assert {:ok, session} =
               Scanning.get_or_create_open_session_for_event(
                 event.id,
                 :event,
                 %{
                   name: "New",
                   type: :event,
                   event_id: event.id,
                   created_by_id: admin.id
                 }
               )

      assert session.id == existing.id
    end

    test "creates a session when none is open" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      assert {:ok, session} =
               Scanning.get_or_create_open_session_for_event(
                 event.id,
                 :event,
                 %{
                   name: "Created",
                   type: :event,
                   event_id: event.id,
                   created_by_id: admin.id
                 }
               )

      assert session.event_id == event.id
      assert session.type == :event
      assert is_nil(session.closed_at)
    end

    test "returns an error changeset when creation attrs are invalid" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})

      assert {:error, changeset} =
               Scanning.get_or_create_open_session_for_event(
                 event.id,
                 :event,
                 %{
                   type: :event,
                   event_id: event.id,
                   created_by_id: admin.id
                 }
               )

      assert %{name: [_ | _]} = errors_on(changeset)
    end
  end

  describe "get_open_sessions/1" do
    test "returns only open sessions for the given user" do
      admin = user_fixture(%{role: "admin"})
      other_admin = user_fixture(%{role: "admin"})

      {:ok, open_session} =
        Scanning.create_session(%{
          name: "Open",
          type: :membership,
          created_by_id: admin.id
        })

      {:ok, closed_session} =
        Scanning.create_session(%{
          name: "Closed",
          type: :membership,
          created_by_id: admin.id
        })

      Scanning.close_session(closed_session.id)

      {:ok, _other_session} =
        Scanning.create_session(%{
          name: "Other Admin",
          type: :membership,
          created_by_id: other_admin.id
        })

      sessions = Scanning.get_open_sessions(admin.id)
      ids = Enum.map(sessions, & &1.id)

      assert open_session.id in ids
      refute closed_session.id in ids
    end

    test "preloads slim event title and creator without password hashes" do
      admin =
        user_fixture(%{
          role: "admin",
          first_name: "OpenSlim",
          last_name: "Admin"
        })

      event =
        event_fixture(%{
          title: "Open Session Slim Event",
          organizer_id: admin.id,
          raw_details: "<p>open sessions must not load this body</p>",
          rendered_details: "<p>open sessions must not load this body</p>"
        })

      {:ok, session} =
        Scanning.create_session(%{
          name: "Open event desk",
          type: :event,
          event_id: event.id,
          created_by_id: admin.id
        })

      {sessions, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.get_open_sessions(admin.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      listed = Enum.find(sessions, &(&1.id == session.id))
      assert listed
      assert listed.event.title == event.title
      assert listed.created_by.first_name == "OpenSlim"
      assert listed.created_by.email == admin.email
      assert is_nil(listed.event.raw_details)
      assert is_nil(listed.created_by.hashed_password)
      assert password_cols == 0

      {_sessions, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.get_open_sessions(admin.id) end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      assert html_cols == 0
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # process_scan — membership mode
  # ──────────────────────────────────────────────────────────────────────────

  describe "process_scan/2 membership mode" do
    test "returns :active for a user with lifetime membership" do
      session = scan_session_fixture()
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.status == :active
      assert result.user.id == user.id
      assert result.membership_type == :lifetime
    end

    test "returns :inactive for a user without membership" do
      session = scan_session_fixture()
      user = user_fixture()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.status == :inactive
    end

    test "records a scan record for membership scan" do
      session = scan_session_fixture()
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.scan_record.scan_session_id == session.id
      assert result.scan_record.user_id == user.id
      assert result.scan_record.result == :success
      assert result.scan_record.membership_status == "active"
    end

    test "returns cross_mode error when scanning membership token in event session" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      assert {:error, :cross_mode, _message} =
               Scanning.process_scan(session, token)
    end

    test "returns error for unknown user id in token" do
      session = scan_session_fixture()
      token = QrToken.sign_membership("00000000000000000000000000")

      assert {:error, :invalid, _message} =
               Scanning.process_scan(session, token)
    end

    test "returns error for invalid token data" do
      session = scan_session_fixture()

      assert {:error, :invalid, _message} =
               Scanning.process_scan(session, "garbage-data")
    end

    test "returns error when QR payload is not binary" do
      session = scan_session_fixture()

      assert {:error, :invalid, "Invalid scan data."} =
               Scanning.process_scan(session, %{})
    end

    test "includes primary_user when sub-account has primary_user_id set" do
      primary = make_active_member()
      sub = user_fixture()

      {:ok, sub} =
        sub
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Ysc.Repo.update()

      session = scan_session_fixture()
      token = QrToken.sign_membership(sub.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.is_sub_account == true
      assert result.primary_user.id == primary.id
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # process_scan — event mode
  # ──────────────────────────────────────────────────────────────────────────

  describe "process_scan/2 event mode" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event})
      order = confirm_tickets(order)

      %{
        session: session,
        event: event,
        admin: admin,
        member: member,
        order: order
      }
    end

    test "checks in a single confirmed ticket successfully", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      result = Scanning.process_scan(session, token)

      assert {:ok, {updated_ticket, _record}} = result
      assert updated_ticket.checked_in == true
      assert updated_ticket.checked_in_at != nil
    end

    test "does not SELECT user password hashes on check-in", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      {_result, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.process_scan(session, token) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
    end

    test "does not SELECT event body HTML on check-in", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      {_result, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.process_scan(session, token) end,
          pattern: ~r/raw_details/i,
          caller_pids: [self()]
        )

      assert html_cols == 0
    end

    test "records a scan_record with :success on check-in", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      {:ok, {_ticket, record}} = Scanning.process_scan(session, token)

      assert record.result == :success
      assert record.ticket_id == ticket.id
      assert record.scan_session_id == session.id
    end

    test "returns :already_scanned when ticket has already been checked in", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)

      ticket
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :already_scanned, info} =
               Scanning.process_scan(session, token)

      assert info.ticket_id == ticket.id
    end

    test "returns group_prompt when scanned ticket is checked in but order has other unchecked tickets" do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()
      tier = ticket_tier_fixture(%{event_id: event.id})

      order =
        ticket_order_fixture(%{
          user: member,
          event: event,
          ticket_selections: %{tier.id => 2}
        })
        |> confirm_tickets()

      [checked, _unchecked] = order.tickets

      checked
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(checked.id)

      assert {:ok, :group_prompt, info} = Scanning.process_scan(session, token)
      assert info.partially_scanned == true
      assert info.unchecked_tickets != []
    end

    test "returns cross_mode error when scanning ticket token in membership session" do
      session = scan_session_fixture()
      order = ticket_order_fixture()
      order = confirm_tickets(order)
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :cross_mode, _message} =
               Scanning.process_scan(session, token)
    end

    test "returns error when ticket belongs to a different event", %{
      session: session,
      member: member
    } do
      other_event = event_fixture()
      other_order = ticket_order_fixture(%{user: member, event: other_event})
      other_order = confirm_tickets(other_order)
      ticket = hd(other_order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :invalid, msg} = Scanning.process_scan(session, token)
      assert msg =~ "different event"
    end

    test "returns error when ticket is not confirmed", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)

      ticket
      |> Ecto.Changeset.change(status: :pending)
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :invalid, _msg} = Scanning.process_scan(session, token)
    end

    test "returns error for unknown ticket id" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      token = QrToken.sign_ticket("00000000000000000000000000")

      assert {:error, :invalid, _msg} = Scanning.process_scan(session, token)
    end

    test "checks in a confirmed ticket that has no associated order (legacy data)",
         %{session: session, order: order} do
      ticket = hd(order.tickets)

      ticket
      |> Ecto.Changeset.change(ticket_order_id: nil)
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(ticket.id)

      assert {:ok, {updated_ticket, _record}} =
               Scanning.process_scan(session, token)

      assert updated_ticket.checked_in == true
    end

    test "returns already_scanned without group data for an already checked-in ticket with no order",
         %{session: session, order: order} do
      ticket = hd(order.tickets)

      ticket
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()
      |> Ecto.Changeset.change(ticket_order_id: nil)
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :already_scanned, info} =
               Scanning.process_scan(session, token)

      assert info.ticket_id == ticket.id
      refute Map.has_key?(info, :unchecked_tickets)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Group check-in
  # ──────────────────────────────────────────────────────────────────────────

  describe "process_scan/2 group check-in prompt" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()

      tier = ticket_tier_fixture(%{event_id: event.id})

      order =
        ticket_order_fixture(%{
          user: member,
          event: event,
          ticket_selections: %{tier.id => 3}
        })

      order = confirm_tickets(order)

      %{
        session: session,
        event: event,
        admin: admin,
        member: member,
        order: order
      }
    end

    test "shows group prompt when order has multiple unchecked tickets", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      assert {:ok, :group_prompt, info} = Scanning.process_scan(session, token)
      assert length(info.unchecked_tickets) == 3
      assert info.partially_scanned == false
    end

    test "loads attendee answers on the group prompt without fat user columns",
         %{session: session, order: order} do
      ticket = hd(order.tickets)

      {:ok, _registration} =
        Ysc.Events.create_registration(%{
          "ticket_id" => ticket.id,
          "first_name" => "ScanGuest",
          "last_name" => "One",
          "email" =>
            "scan-guest-#{System.unique_integer([:positive])}@example.com",
          "answers" => %{
            "q1" => %{
              "label" => "Meal",
              "type" => "text",
              "position" => 0,
              "value" => "Vegan"
            }
          }
        })

      token = QrToken.sign_ticket(ticket.id)

      {result, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.process_scan(session, token) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert {:ok, :group_prompt, info} = result

      prompted = Enum.find(info.unchecked_tickets, &(&1.id == ticket.id))

      assert prompted.registration.first_name == "ScanGuest"
      assert prompted.registration.answers["q1"]["value"] == "Vegan"
      assert is_nil(info.ticket.user.hashed_password)
    end

    test "shows group prompt with partially_scanned=true when some tickets already checked in",
         %{session: session, order: order} do
      [first | rest] = order.tickets

      first
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()

      token = QrToken.sign_ticket(hd(rest).id)

      assert {:ok, :group_prompt, info} = Scanning.process_scan(session, token)
      assert info.partially_scanned == true
      assert length(info.unchecked_tickets) == 2
      assert length(info.checked_tickets) == 1
    end
  end

  describe "check_in_single/2" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event})
      order = confirm_tickets(order)

      %{session: session, order: order}
    end

    test "marks ticket as checked in and returns the record", %{
      session: session,
      order: order
    } do
      ticket = hd(order.tickets)

      assert {:ok, {updated, record}} =
               Scanning.check_in_single(session, ticket.id)

      assert updated.checked_in
      assert record.result == :success
      assert record.checkin_type == :individual
    end

    test "returns error for unknown ticket id", %{session: session} do
      nonexistent_id = Ecto.ULID.generate()

      assert {:error, :invalid, _} =
               Scanning.check_in_single(session, nonexistent_id)
    end

    test "rejects non-confirmed tickets", %{session: session, order: order} do
      ticket = hd(order.tickets)

      ticket
      |> Ecto.Changeset.change(status: :pending)
      |> Ysc.Repo.update!()

      assert {:error, :invalid, msg} =
               Scanning.check_in_single(session, ticket.id)

      assert msg =~ "not confirmed"
      refute Ysc.Repo.get!(Ysc.Events.Ticket, ticket.id).checked_in
    end

    test "rejects already checked-in tickets", %{session: session, order: order} do
      ticket = hd(order.tickets)

      ticket
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()

      assert {:error, :already_scanned, info} =
               Scanning.check_in_single(session, ticket.id)

      assert info.ticket_id == ticket.id
      assert info.order_id == ticket.ticket_order_id
    end
  end

  describe "check_in_order/2" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()

      tier = ticket_tier_fixture(%{event_id: event.id})

      order =
        ticket_order_fixture(%{
          user: member,
          event: event,
          ticket_selections: %{tier.id => 2}
        })

      order = confirm_tickets(order)

      %{session: session, order: order}
    end

    test "checks in all tickets in an order and returns the count", %{
      session: session,
      order: order
    } do
      assert {:ok, :group_checked_in, count} =
               Scanning.check_in_order(session, order.id)

      assert count == 2
    end

    test "records a successful scan for each ticket checked in as a group", %{
      session: session,
      order: order
    } do
      assert Scanning.count_scan_records(session.id) == 0

      assert {:ok, :group_checked_in, 2} =
               Scanning.check_in_order(session, order.id)

      assert Scanning.count_scan_records(session.id) == 2

      records = Scanning.list_scan_records(session.id)

      assert Enum.all?(records, &(&1.result == :success))

      assert Enum.sort(Enum.map(records, & &1.ticket_id)) ==
               Enum.sort(Enum.map(order.tickets, & &1.id))
    end

    test "skips already checked-in tickets", %{session: session, order: order} do
      [first | _] = order.tickets

      first
      |> Ysc.Events.Ticket.check_in_changeset()
      |> Ysc.Repo.update!()

      assert {:ok, :group_checked_in, count} =
               Scanning.check_in_order(session, order.id)

      assert count == 1
    end

    test "batches ticket preloads after checking in an entire order", %{
      session: session,
      order: order
    } do
      tier_preload_pattern = ~r/FROM "ticket_tiers"/i

      {_result, tier_preload_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_order(session, order.id) end,
          pattern: tier_preload_pattern
        )

      assert tier_preload_count == 1
    end

    test "checks in an order with one ticket UPDATE", %{
      session: session,
      order: order
    } do
      assert length(order.tickets) == 2

      {_result, update_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_order(session, order.id) end,
          pattern: ~r/UPDATE "tickets"/i,
          caller_pids: [self()]
        )

      assert update_count == 1
    end

    test "records group check-in scan rows in one INSERT", %{
      session: session,
      order: order
    } do
      assert length(order.tickets) == 2

      {_result, insert_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_order(session, order.id) end,
          pattern: ~r/INSERT INTO "scan_records"/i,
          caller_pids: [self()]
        )

      assert insert_count == 1
    end

    test "returns zero when every ticket in the order is already checked in", %{
      session: session,
      order: order
    } do
      Enum.each(order.tickets, fn ticket ->
        ticket
        |> Ysc.Events.Ticket.check_in_changeset()
        |> Ysc.Repo.update!()
      end)

      assert {:ok, :group_checked_in, 0} =
               Scanning.check_in_order(session, order.id)
    end

    test "returns error for unknown order id", %{session: session} do
      nonexistent_id = Ecto.ULID.generate()

      assert {:error, :invalid, _} =
               Scanning.check_in_order(session, nonexistent_id)
    end

    test "rejects orders for a different event", %{session: session} do
      other_event = event_fixture(%{organizer_id: session.created_by_id})
      member = make_active_member()
      other_order = ticket_order_fixture(%{user: member, event: other_event})
      other_order = confirm_tickets(other_order)

      assert {:error, :invalid, "This order is for a different event."} =
               Scanning.check_in_order(session, other_order.id)
    end

    test "returns error when scan session no longer exists during batch check-in",
         %{
           session: session,
           order: order
         } do
      Repo.delete!(session)

      assert {:error, :check_in_failed, message} =
               Scanning.check_in_order(session, order.id)

      assert message =~ "Failed to check in"

      refute Enum.any?(order.tickets, fn ticket ->
               Repo.get!(Ysc.Events.Ticket, ticket.id).checked_in
             end)
    end
  end

  describe "check_in_single/2 cross-event guard" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event_a = event_fixture(%{organizer_id: admin.id})
      event_b = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event_a, admin)
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event_b})
      order = confirm_tickets(order)

      %{session: session, ticket: hd(order.tickets)}
    end

    test "rejects tickets for a different event", %{
      session: session,
      ticket: ticket
    } do
      assert {:error, :invalid, "This ticket is for a different event."} =
               Scanning.check_in_single(session, ticket.id)

      refute Ysc.Repo.get!(Ysc.Events.Ticket, ticket.id).checked_in
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Manual lookup
  # ──────────────────────────────────────────────────────────────────────────

  describe "manual_membership_lookup/1" do
    test "returns the user for a known email" do
      user = user_fixture()
      assert {:ok, found} = Scanning.manual_membership_lookup(user.email)
      assert found.id == user.id
    end

    test "returns error for unknown email" do
      assert {:error, :not_found, _} =
               Scanning.manual_membership_lookup("nobody@example.com")
    end
  end

  describe "manual_ticket_lookup/2" do
    setup do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event})

      %{event: event, order: order}
    end

    test "returns the order when reference and event match", %{
      event: event,
      order: order
    } do
      assert {:ok, found} =
               Scanning.manual_ticket_lookup(order.reference_id, event.id)

      assert found.id == order.id
    end

    test "preloads only ticket ids so the scanner can sign a QR token", %{
      event: event,
      order: order
    } do
      order = Repo.preload(order, :tickets)

      assert {:ok, found} =
               Scanning.manual_ticket_lookup(order.reference_id, event.id)

      [ticket] = found.tickets
      expected_ids = Enum.map(order.tickets, & &1.id)

      assert ticket.id in expected_ids
      assert is_nil(ticket.user_id)
      assert is_nil(ticket.status)
      assert is_nil(ticket.event_id)
    end

    test "returns an empty ticket list when the order has no tickets", %{
      event: event,
      order: order
    } do
      Repo.delete_all(
        from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
      )

      assert {:ok, found} =
               Scanning.manual_ticket_lookup(order.reference_id, event.id)

      assert found.id == order.id
      assert found.tickets == []
    end

    test "returns error for wrong event" do
      Ysc.Ledgers.ensure_basic_accounts()
      another_event = event_fixture()
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: another_event})

      wrong_event = event_fixture()

      assert {:error, :not_found, _} =
               Scanning.manual_ticket_lookup(order.reference_id, wrong_event.id)
    end

    test "returns error for unknown reference" do
      event = event_fixture()

      assert {:error, :not_found, _} =
               Scanning.manual_ticket_lookup("ORD-DOESNOTEXIST", event.id)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Scan counts
  # ──────────────────────────────────────────────────────────────────────────

  describe "get_session_scan_count/1 and count_scan_records/1" do
    test "counts only successful records" do
      session = scan_session_fixture()
      user = make_active_member()

      token_active = QrToken.sign_membership(user.id)
      inactive_user = user_fixture()
      token_inactive = QrToken.sign_membership(inactive_user.id)

      Scanning.process_scan(session, token_active)
      Scanning.process_scan(session, token_inactive)
      Scanning.process_scan(session, "bad-token")

      assert Scanning.get_session_scan_count(session.id) == 2
      assert Scanning.count_scan_records(session.id) == 2
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # CSV export
  # ──────────────────────────────────────────────────────────────────────────

  describe "export_session_csv/1" do
    test "returns a valid CSV string for a membership session" do
      session = scan_session_fixture()
      user = make_active_member()
      token = QrToken.sign_membership(user.id)
      Scanning.process_scan(session, token)

      csv = Scanning.export_session_csv(session.id)

      assert is_binary(csv)
      assert csv =~ "Name"
      assert csv =~ "Email"
      assert csv =~ "Membership Status"
      assert csv =~ user.email
    end

    test "includes correct headers for an event session" do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)

      csv = Scanning.export_session_csv(session.id)

      assert csv =~ "Ticket Reference"
      assert csv =~ "Check-in Type"
      refute csv =~ "Membership Status"
    end

    test "event session CSV includes ticket reference after check-in scan" do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event})
      order = confirm_tickets(order)
      ticket = hd(order.tickets)

      assert {:ok, _} =
               Scanning.process_scan(session, QrToken.sign_ticket(ticket.id))

      csv = Scanning.export_session_csv(session.id)
      assert csv =~ (ticket.reference_id || "")
      assert csv =~ member.email
    end

    test "event session CSV names the guest buyer for tickets with no account" do
      import Ecto.Query

      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      order = ticket_order_fixture(%{user: make_active_member(), event: event})
      order = confirm_tickets(order)
      ticket = hd(order.tickets)
      unique = System.unique_integer([:positive])
      guest_email = "guest#{unique}@example.com"

      Ysc.Repo.update_all(
        from(o in Ysc.Tickets.TicketOrder, where: o.id == ^order.id),
        set: [
          user_id: nil,
          guest_email: guest_email,
          guest_first_name: "Gus#{unique}",
          guest_last_name: "Buyer#{unique}"
        ]
      )

      Ysc.Repo.update_all(
        from(t in Ysc.Events.Ticket, where: t.id == ^ticket.id),
        set: [user_id: nil]
      )

      assert {:ok, _} =
               Scanning.process_scan(session, QrToken.sign_ticket(ticket.id))

      csv = Scanning.export_session_csv(session.id)

      assert csv =~ "Gus#{unique} Buyer#{unique}"
      assert csv =~ guest_email
      assert csv =~ ticket.reference_id
      refute csv =~ "Unknown"
    end

    test "event session CSV names the registered attendee, not the buyer" do
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_scan_session_fixture(event, admin)
      buyer = make_active_member()
      order = ticket_order_fixture(%{user: buyer, event: event})
      order = confirm_tickets(order)
      ticket = hd(order.tickets)
      unique = System.unique_integer([:positive])
      attendee_email = "attendee#{unique}@example.com"

      Ysc.Repo.insert!(%Ysc.Events.TicketDetail{
        ticket_id: ticket.id,
        first_name: "Ann#{unique}",
        last_name: "Attendee#{unique}",
        email: attendee_email
      })

      assert {:ok, _} =
               Scanning.process_scan(session, QrToken.sign_ticket(ticket.id))

      csv = Scanning.export_session_csv(session.id)

      assert csv =~ "Ann#{unique} Attendee#{unique}"
      assert csv =~ attendee_email
      refute csv =~ buyer.email
    end

    test "does not SELECT user password hashes or unused ticket columns" do
      session = scan_session_fixture()

      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          first_name: "CsvSlim",
          last_name: "Member",
          board_bio: "bio CSV export must not load"
        })
        |> Ysc.Repo.update!()

      {:ok, _} =
        Scanning.process_scan(session, QrToken.sign_membership(user.id))

      {csv, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.export_session_csv(session.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert csv =~ user.email
      assert csv =~ "CsvSlim"
      assert password_cols == 0

      {_csv, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.export_session_csv(session.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0
    end

    test "exports empty session as headers only" do
      session = scan_session_fixture()
      csv = Scanning.export_session_csv(session.id)

      lines = String.split(String.trim(csv), "\n")
      assert length(lines) == 1
    end

    test "neutralizes spreadsheet formulas in member names" do
      session = scan_session_fixture()

      user =
        user_fixture(%{first_name: "=HYPERLINK(1)", last_name: "Doe"})
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      token = QrToken.sign_membership(user.id)
      Scanning.process_scan(session, token)

      csv = Scanning.export_session_csv(session.id)
      refute csv =~ ~r/(^|,)=HYPERLINK/
      assert csv =~ "'=HYPERLINK(1) Doe"
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # list_scan_records/1
  # ──────────────────────────────────────────────────────────────────────────

  describe "list_scan_records/1" do
    test "returns records for the session ordered newest first" do
      session = scan_session_fixture()
      user = make_active_member()
      user2 = make_active_member()

      {:ok, _} =
        Scanning.process_scan(session, QrToken.sign_membership(user.id))

      Ysc.Repo.update_all(
        Ecto.Query.from(r in Ysc.Scanning.ScanRecord,
          where: r.scan_session_id == ^session.id
        ),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -10, :second)]
      )

      {:ok, _} =
        Scanning.process_scan(session, QrToken.sign_membership(user2.id))

      [first, second] = Scanning.list_scan_records(session.id)

      assert MapSet.equal?(
               MapSet.new([first.user_id, second.user_id]),
               MapSet.new([user.id, user2.id])
             )

      assert first.user_id == user2.id,
             "user2 (second scan) should appear first"
    end

    test "does not include records from other sessions" do
      session1 = scan_session_fixture()
      session2 = scan_session_fixture()
      user = make_active_member()

      Scanning.process_scan(session1, QrToken.sign_membership(user.id))

      assert Scanning.list_scan_records(session2.id) == []
    end

    test "preloads slim member name/email without password hashes or tickets" do
      session = scan_session_fixture()

      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          first_name: "ScanHist",
          last_name: "Member",
          board_bio: "bio the session history must not load"
        })
        |> Ysc.Repo.update!()

      {:ok, _} =
        Scanning.process_scan(session, QrToken.sign_membership(user.id))

      {records, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_scan_records(session.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      [record] = records
      assert record.user.first_name == "ScanHist"
      assert record.user.email == user.email
      assert is_nil(record.user.hashed_password)
      assert is_nil(record.user.board_bio)
      assert %Ecto.Association.NotLoaded{} = record.ticket
      assert password_cols == 0

      {_records, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_scan_records(session.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Manual check-in view helpers (new)
  # ──────────────────────────────────────────────────────────────────────────

  describe "list_event_checkin_tickets/2" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
      buyer = make_active_member()
      order = ticket_order_fixture(%{user: buyer, event: event, tier: tier})
      order = confirm_tickets(order)
      %{event: event, buyer: buyer, order: order}
    end

    test "returns confirmed tickets for the event", %{
      event: event,
      buyer: buyer
    } do
      tickets = Scanning.list_event_checkin_tickets(event.id)

      assert length(tickets) == 1
      ticket = List.first(tickets)
      assert ticket.user_id == buyer.id
    end

    test "does not return unconfirmed tickets", %{event: event} do
      pending_order =
        ticket_order_fixture(%{
          user: make_active_member(),
          event: event,
          tier: Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
        })

      all_tickets = Scanning.list_event_checkin_tickets(event.id)

      confirmed_ids =
        Enum.map(Ysc.Repo.preload(pending_order, :tickets).tickets, & &1.id)

      Enum.each(all_tickets, fn t ->
        refute t.id in confirmed_ids
      end)
    end

    test "filters by buyer name", %{event: event, buyer: buyer} do
      results = Scanning.list_event_checkin_tickets(event.id, buyer.first_name)
      assert length(results) == 1

      results_no_match =
        Scanning.list_event_checkin_tickets(event.id, "ZZZNOMATCH")

      assert results_no_match == []
    end

    test "filters by buyer email", %{event: event, buyer: buyer} do
      results = Scanning.list_event_checkin_tickets(event.id, buyer.email)
      assert length(results) == 1
    end

    test "filters by order reference ID", %{event: event, order: order} do
      results =
        Scanning.list_event_checkin_tickets(event.id, order.reference_id)

      assert length(results) == 1
    end

    test "filters by ticket reference ID", %{event: event, order: order} do
      ticket = List.first(order.tickets)

      results =
        Scanning.list_event_checkin_tickets(event.id, ticket.reference_id)

      assert length(results) == 1
    end

    test "returns empty list when no search match", %{event: event} do
      results = Scanning.list_event_checkin_tickets(event.id, "ZZZNOMATCH")
      assert results == []
    end

    test "treats LIKE wildcards in the query literally", %{
      event: event,
      buyer: buyer
    } do
      # Without escape_like/1, "%" dumps every confirmed attendee at the door.
      assert Scanning.list_event_checkin_tickets(event.id, "%") == []
      assert Scanning.list_event_checkin_tickets(event.id, "_") == []
      assert Scanning.list_event_checkin_tickets(event.id, "%%") == []

      assert length(
               Scanning.list_event_checkin_tickets(event.id, buyer.first_name)
             ) ==
               1
    end

    test "sorts pending tickets before checked-in tickets", %{
      event: event,
      order: order
    } do
      ticket = List.first(order.tickets)

      ticket
      |> Ecto.Changeset.change(
        checked_in: true,
        checked_in_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Ysc.Repo.update!()

      buyer2 = make_active_member()
      tier2 = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
      order2 = ticket_order_fixture(%{user: buyer2, event: event, tier: tier2})
      order2 = confirm_tickets(order2)
      pending_ticket = List.first(order2.tickets)

      results = Scanning.list_event_checkin_tickets(event.id)
      assert length(results) == 2
      first = List.first(results)
      assert first.id == pending_ticket.id
      assert first.checked_in == false
    end

    test "does not SELECT user password hashes or unused order/tier columns", %{
      event: event,
      buyer: buyer,
      order: order
    } do
      {tickets, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_event_checkin_tickets(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      ticket = List.first(tickets)
      assert password_cols == 0
      assert ticket.user.first_name == buyer.first_name
      assert ticket.user.email == buyer.email
      assert ticket.ticket_order.reference_id == order.reference_id
      assert is_binary(ticket.ticket_tier.name)

      {_tickets, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_event_checkin_tickets(event.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0

      {_tickets, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_event_checkin_tickets(event.id) end,
          pattern: ~r/admin_grant_notes/i,
          caller_pids: [self()]
        )

      assert notes_cols == 0
    end

    test "includes confirmed tickets with no purchaser in the unfiltered list",
         %{event: event, order: order} do
      walkup =
        insert_confirmed_checkin_ticket(%{
          event_id: event.id,
          ticket_tier_id: List.first(order.tickets).ticket_tier_id,
          user_id: nil
        })

      ids =
        event.id
        |> Scanning.list_event_checkin_tickets()
        |> Enum.map(& &1.id)
        |> MapSet.new()

      assert MapSet.member?(ids, walkup.id)

      listed =
        Enum.find(
          Scanning.list_event_checkin_tickets(event.id),
          &(&1.id == walkup.id)
        )

      assert listed.user_id == nil
      assert listed.user == nil
    end

    test "search EXISTS matches attendee registration name, not only the buyer",
         %{event: event, buyer: buyer, order: order} do
      unique = System.unique_integer([:positive])
      ticket = List.first(order.tickets)
      guest_first = "GiftGuest#{unique}"

      add_registration!(ticket, %{
        first_name: guest_first,
        last_name: "Attendee",
        email: "gift-guest-#{unique}@example.com"
      })

      by_guest = Scanning.list_event_checkin_tickets(event.id, guest_first)
      assert Enum.map(by_guest, & &1.id) == [ticket.id]
      assert hd(by_guest).registration.first_name == guest_first

      by_buyer = Scanning.list_event_checkin_tickets(event.id, buyer.first_name)
      assert Enum.map(by_buyer, & &1.id) == [ticket.id]

      assert Scanning.list_event_checkin_tickets(
               event.id,
               "NoSuchGuest#{unique}"
             ) ==
               []
    end

    test "search still finds a nil-purchaser ticket by registration or ticket ref",
         %{event: event, order: order} do
      unique = System.unique_integer([:positive])
      guest_first = "WalkupGuest#{unique}"
      reference_id = "TKT-WALK-#{unique}"

      walkup =
        insert_confirmed_checkin_ticket(%{
          event_id: event.id,
          ticket_tier_id: List.first(order.tickets).ticket_tier_id,
          user_id: nil,
          reference_id: reference_id
        })

      add_registration!(walkup, %{
        first_name: guest_first,
        last_name: "Door",
        email: "walkup-#{unique}@example.com"
      })

      by_name = Scanning.list_event_checkin_tickets(event.id, guest_first)
      assert Enum.map(by_name, & &1.id) == [walkup.id]
      assert hd(by_name).user == nil
      assert hd(by_name).registration.email == "walkup-#{unique}@example.com"

      by_ref = Scanning.list_event_checkin_tickets(event.id, reference_id)
      assert Enum.map(by_ref, & &1.id) == [walkup.id]

      refute Enum.any?(
               Scanning.list_event_checkin_tickets(
                 event.id,
                 "ZZZNOMATCHWALKUP"
               ),
               &(&1.id == walkup.id)
             )
    end
  end

  describe "get_checkin_ticket/1" do
    test "returns the same slim preloads as the check-in list, including nil user" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
      unique = System.unique_integer([:positive])

      ticket =
        insert_confirmed_checkin_ticket(%{
          event_id: event.id,
          ticket_tier_id: tier.id,
          user_id: nil,
          reference_id: "TKT-GET-#{unique}"
        })

      add_registration!(ticket, %{
        first_name: "DeskGuest#{unique}",
        last_name: "Walkup",
        email: "desk-#{unique}@example.com"
      })

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.get_checkin_ticket(ticket.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert loaded.id == ticket.id
      assert loaded.user_id == nil
      assert loaded.user == nil
      assert loaded.registration.first_name == "DeskGuest#{unique}"
      assert loaded.registration.email == "desk-#{unique}@example.com"
      assert loaded.ticket_tier.name == tier.name
      assert loaded.reference_id == "TKT-GET-#{unique}"
      assert loaded.ticket_order == nil
    end

    test "returns nil for an unknown ticket id" do
      assert Scanning.get_checkin_ticket(Ecto.ULID.generate()) == nil
    end
  end

  describe "event_checkin_counts/1" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
      buyer = make_active_member()
      order = ticket_order_fixture(%{user: buyer, event: event, tier: tier})
      order = confirm_tickets(order)
      %{event: event, order: order}
    end

    test "returns {0, total} when no tickets are checked in", %{event: event} do
      assert {0, 1} = Scanning.event_checkin_counts(event.id)
    end

    test "returns correct count after check-in", %{event: event, order: order} do
      ticket = List.first(order.tickets)

      ticket
      |> Ecto.Changeset.change(
        checked_in: true,
        checked_in_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Ysc.Repo.update!()

      assert {1, 1} = Scanning.event_checkin_counts(event.id)
    end

    test "returns {0, 0} for event with no confirmed tickets" do
      admin = user_fixture(%{role: "admin"})
      new_event = event_fixture(%{organizer_id: admin.id})
      assert {0, 0} = Scanning.event_checkin_counts(new_event.id)
    end
  end

  describe "undo_check_in/1" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      tier = Ysc.EventsFixtures.ticket_tier_fixture(%{event_id: event.id})
      buyer = make_active_member()
      order = ticket_order_fixture(%{user: buyer, event: event, tier: tier})
      order = confirm_tickets(order)
      ticket = List.first(order.tickets)

      ticket =
        ticket
        |> Ecto.Changeset.change(
          checked_in: true,
          checked_in_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )
        |> Ysc.Repo.update!()

      %{ticket: ticket}
    end

    test "sets checked_in to false", %{ticket: ticket} do
      assert {:ok, updated} = Scanning.undo_check_in(ticket.id)
      assert updated.checked_in == false
    end

    test "clears checked_in_at", %{ticket: ticket} do
      assert {:ok, updated} = Scanning.undo_check_in(ticket.id)
      assert is_nil(updated.checked_in_at)
    end

    test "persists the change to the database", %{ticket: ticket} do
      Scanning.undo_check_in(ticket.id)
      db_ticket = Ysc.Repo.get!(Ysc.Events.Ticket, ticket.id)
      assert db_ticket.checked_in == false
      assert is_nil(db_ticket.checked_in_at)
    end

    test "returns error for non-existent ticket" do
      assert {:error, :not_found, _msg} =
               Scanning.undo_check_in(Ecto.ULID.generate())
    end

    test "rejects undo when expected_event_id does not match", %{ticket: ticket} do
      other_event_id = Ecto.ULID.generate()

      assert {:error, :invalid, "This ticket is for a different event."} =
               Scanning.undo_check_in(ticket.id, other_event_id)

      assert Ysc.Repo.get!(Ysc.Events.Ticket, ticket.id).checked_in
    end
  end

  describe "subscribe_checkin/1 and broadcast_checkin/2" do
    test "subscribers receive check-in events" do
      event_id = Ecto.ULID.generate()
      Scanning.subscribe_checkin(event_id)

      Scanning.broadcast_checkin(
        event_id,
        %Ysc.MessagePassingEvents.TicketCheckedIn{
          ticket: nil,
          event_id: event_id
        }
      )

      assert_receive {Scanning,
                      %Ysc.MessagePassingEvents.TicketCheckedIn{
                        event_id: ^event_id
                      }}
    end

    test "subscribers receive undo check-in events" do
      event_id = Ecto.ULID.generate()
      Scanning.subscribe_checkin(event_id)

      Scanning.broadcast_checkin(
        event_id,
        %Ysc.MessagePassingEvents.TicketCheckInUndone{
          ticket: nil,
          event_id: event_id
        }
      )

      assert_receive {Scanning,
                      %Ysc.MessagePassingEvents.TicketCheckInUndone{
                        event_id: ^event_id
                      }}
    end

    test "non-subscribers do not receive events" do
      event_id = Ecto.ULID.generate()
      other_event_id = Ecto.ULID.generate()
      Scanning.subscribe_checkin(other_event_id)

      Scanning.broadcast_checkin(
        event_id,
        %Ysc.MessagePassingEvents.TicketCheckedIn{
          ticket: nil,
          event_id: event_id
        }
      )

      refute_receive {Scanning, %Ysc.MessagePassingEvents.TicketCheckedIn{}}
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # process_scan — event_membership mode (auto check-in)
  # ──────────────────────────────────────────────────────────────────────────

  describe "process_scan/2 event_membership mode" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      %{admin: admin, event: event, session: session}
    end

    test "active member is scanned successfully and automatically checked in",
         %{
           session: session
         } do
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.status == :active
      assert Scanning.member_checked_in?(session.id, user.id) == true
    end

    test "auto check-in does not reload the operator or scan session", %{
      session: session
    } do
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      {_result, user_selects} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.process_scan(session, token) end,
          pattern: ~r/FROM "users"/i,
          caller_pids: [self()]
        )

      # One SELECT for the scanned member. Operator FK comes from the session.
      assert user_selects == 1

      {_result, session_selects} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            other = make_active_member()
            Scanning.process_scan(session, QrToken.sign_membership(other.id))
          end,
          pattern: ~r/FROM "scan_sessions"/i,
          caller_pids: [self()]
        )

      assert session_selects == 0
    end

    test "inactive member is scanned but not automatically checked in", %{
      session: session
    } do
      user = user_fixture()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert result.status == :inactive
      assert Scanning.member_checked_in?(session.id, user.id) == false
    end

    test "returns cross_mode error when scanning a ticket QR in an event_membership session",
         %{session: session, event: event} do
      member = make_active_member()
      order = ticket_order_fixture(%{user: member, event: event})
      order = confirm_tickets(order)
      ticket = hd(order.tickets)
      token = QrToken.sign_ticket(ticket.id)

      assert {:error, :cross_mode, _message} =
               Scanning.process_scan(session, token)

      refute Scanning.member_checked_in?(session.id, member.id)
    end

    test "returns invalid error without check-in when the scanned user does not exist",
         %{session: session} do
      missing_user_id = Ecto.ULID.generate()
      token = QrToken.sign_membership(missing_user_id)

      assert {:error, :invalid, _message} =
               Scanning.process_scan(session, token)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # check_in_member/3
  # ──────────────────────────────────────────────────────────────────────────

  describe "check_in_member/3" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      %{admin: admin, session: session}
    end

    test "checks in an active member and records membership status/type", %{
      session: session,
      admin: admin
    } do
      user = make_active_member()

      assert {:ok, check_in} = Scanning.check_in_member(session, user, admin)
      assert check_in.membership_status == "active"
      assert check_in.membership_type == "lifetime"
      assert check_in.user_id == user.id
      assert check_in.checked_in_by_id == admin.id
      assert check_in.scan_session_id == session.id
    end

    test "checks in a user with no active membership as inactive", %{
      session: session,
      admin: admin
    } do
      user = user_fixture()

      assert {:ok, check_in} = Scanning.check_in_member(session, user, admin)
      assert check_in.membership_status == "inactive"
      assert check_in.membership_type == nil
    end

    test "returns session_closed error when the session has been closed", %{
      session: session,
      admin: admin
    } do
      {:ok, closed} = Scanning.close_session(session.id)
      user = make_active_member()

      assert {:error, :session_closed, message} =
               Scanning.check_in_member(closed, user, admin)

      assert message =~ "no longer accepting check-ins"
    end

    test "returns already_checked_in on duplicate check-in", %{
      session: session,
      admin: admin
    } do
      user = make_active_member()

      assert {:ok, _} = Scanning.check_in_member(session, user, admin)

      assert {:error, :already_checked_in, message} =
               Scanning.check_in_member(session, user, admin)

      assert message =~ "already been checked in"
    end

    test "broadcasts a MemberCheckedIn event", %{session: session, admin: admin} do
      user = make_active_member()
      Scanning.subscribe_membership_checkin(session.id)

      assert {:ok, _check_in} = Scanning.check_in_member(session, user, admin)

      assert_receive {Scanning,
                      %Ysc.MessagePassingEvents.MemberCheckedIn{
                        session_id: session_id
                      }}

      assert session_id == session.id
    end

    test "does not reload member, operator, or session after insert", %{
      session: session,
      admin: admin
    } do
      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          board_bio: "bio check_in_member must not load"
        })
        |> Ysc.Repo.update!()

      {{:ok, check_in}, user_selects} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_member(session, user, admin) end,
          pattern: ~r/FROM "users"/i,
          caller_pids: [self()]
        )

      refute Ecto.assoc_loaded?(check_in.user)
      refute Ecto.assoc_loaded?(check_in.checked_in_by)
      refute Ecto.assoc_loaded?(check_in.scan_session)
      assert user_selects == 0
    end

    test "does not SELECT password hashes, bios, or scan sessions on check-in",
         %{
           session: session,
           admin: admin
         } do
      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          board_bio: "bio check_in_member must not load"
        })
        |> Ysc.Repo.update!()

      {_result, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_member(session, user, admin) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert password_cols == 0

      other =
        make_active_member()
        |> Ecto.Changeset.change(%{
          board_bio: "bio check_in_member must not load"
        })
        |> Ysc.Repo.update!()

      {_result, extra_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.check_in_member(session, other, admin) end,
          pattern: ~r/board_bio|FROM "scan_sessions"/i,
          caller_pids: [self()]
        )

      assert extra_cols == 0
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # undo_member_check_in/2
  # ──────────────────────────────────────────────────────────────────────────

  describe "undo_member_check_in/2" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      %{admin: admin, session: session}
    end

    test "removes an existing check-in and broadcasts MemberCheckInUndone", %{
      session: session,
      admin: admin
    } do
      user = make_active_member()
      {:ok, _} = Scanning.check_in_member(session, user, admin)
      assert Scanning.member_checked_in?(session.id, user.id)

      Scanning.subscribe_membership_checkin(session.id)

      assert {:ok, :removed} =
               Scanning.undo_member_check_in(session.id, user.id)

      refute Scanning.member_checked_in?(session.id, user.id)

      assert_receive {Scanning,
                      %Ysc.MessagePassingEvents.MemberCheckInUndone{
                        user_id: user_id,
                        session_id: session_id
                      }}

      assert user_id == user.id
      assert session_id == session.id
    end

    test "returns not_found when there is no check-in for the user", %{
      session: session
    } do
      user = user_fixture()

      assert {:error, :not_found, message} =
               Scanning.undo_member_check_in(session.id, user.id)

      assert message =~ "Check-in not found"
    end

    test "returns session_closed error when the session has been closed", %{
      session: session,
      admin: admin
    } do
      user = make_active_member()
      {:ok, _} = Scanning.check_in_member(session, user, admin)

      {:ok, closed} = Scanning.close_session(session.id)

      assert {:error, :session_closed, message} =
               Scanning.undo_member_check_in(closed.id, user.id)

      assert message =~ "no longer accepting changes"
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # list_membership_check_ins/2, membership_check_in_count/1, member_checked_in?/2
  # ──────────────────────────────────────────────────────────────────────────

  describe "list_membership_check_ins/2" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      %{admin: admin, session: session}
    end

    test "lists checked-in users, most recent first", %{
      session: session,
      admin: admin
    } do
      user1 = make_active_member()
      user2 = make_active_member()

      {:ok, check_in1} = Scanning.check_in_member(session, user1, admin)

      old_ts =
        DateTime.utc_now()
        |> DateTime.add(-3600, :second)
        |> DateTime.truncate(:second)

      {:ok, _} =
        check_in1
        |> Ecto.Changeset.change(%{inserted_at: old_ts})
        |> Ysc.Repo.update()

      {:ok, _} = Scanning.check_in_member(session, user2, admin)

      results = Scanning.list_membership_check_ins(session.id)
      ids = Enum.map(results, & &1.user_id)

      assert ids == [user2.id, user1.id]
    end

    test "returns empty list when search matches nothing", %{
      session: session,
      admin: admin
    } do
      user = make_active_member()
      {:ok, _} = Scanning.check_in_member(session, user, admin)

      assert Scanning.list_membership_check_ins(session.id, "nonexistent-zzz") ==
               []
    end

    test "search filters by name", %{session: session, admin: admin} do
      user =
        user_fixture(%{first_name: "Zelda", last_name: "Checkinsearch"})

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      results = Scanning.list_membership_check_ins(session.id, "Zelda")
      assert Enum.any?(results, &(&1.user_id == user.id))

      assert Scanning.list_membership_check_ins(session.id, "   ") != []
    end

    test "preloads slim member and operator names without password hashes", %{
      session: session,
      admin: admin
    } do
      admin =
        admin
        |> Ecto.Changeset.change(
          first_name: "DeskSlim",
          last_name: "Op",
          board_bio: "operator bio the desk list must not load"
        )
        |> Ysc.Repo.update!()

      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          first_name: "DeskHist",
          last_name: "Member",
          board_bio: "member bio the desk list must not load"
        })
        |> Ysc.Repo.update!()

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      {check_ins, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_membership_check_ins(session.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      [check_in] = check_ins
      assert check_in.user.first_name == "DeskHist"
      assert check_in.user.email == user.email
      assert check_in.checked_in_by.first_name == "DeskSlim"
      assert is_nil(check_in.user.hashed_password)
      assert is_nil(check_in.checked_in_by.hashed_password)
      assert is_nil(check_in.user.board_bio)
      assert password_cols == 0

      {_check_ins, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.list_membership_check_ins(session.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0
    end
  end

  describe "membership_check_in_count/1 and member_checked_in?/2" do
    test "counts checked-in members and reports membership", %{} do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)

      user1 = make_active_member()
      user2 = make_active_member()

      assert Scanning.membership_check_in_count(session.id) == 0
      refute Scanning.member_checked_in?(session.id, user1.id)

      {:ok, _} = Scanning.check_in_member(session, user1, admin)
      assert Scanning.membership_check_in_count(session.id) == 1
      assert Scanning.member_checked_in?(session.id, user1.id)
      refute Scanning.member_checked_in?(session.id, user2.id)

      {:ok, _} = Scanning.check_in_member(session, user2, admin)
      assert Scanning.membership_check_in_count(session.id) == 2
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # search_users_for_checkin/2
  # ──────────────────────────────────────────────────────────────────────────

  describe "search_users_for_checkin/2" do
    setup do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      %{admin: admin, session: session}
    end

    test "returns [] for an empty query string", %{session: session} do
      assert Scanning.search_users_for_checkin(session.id, "") == []
    end

    test "returns [] for a whitespace-only query", %{session: session} do
      assert Scanning.search_users_for_checkin(session.id, "   ") == []
    end

    test "returns enriched results with membership status and checked_in? flag",
         %{session: session, admin: admin} do
      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{
          first_name: "Searchtarget#{unique}",
          last_name: "Member"
        })

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      results =
        Scanning.search_users_for_checkin(session.id, "Searchtarget#{unique}")

      assert [%{user: found, membership_status: :active, checked_in?: false}] =
               results

      assert found.id == user.id

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      [after_checkin] =
        Scanning.search_users_for_checkin(session.id, "Searchtarget#{unique}")

      assert after_checkin.checked_in? == true
    end

    test "returns [] when the search matches no users", %{session: session} do
      unique = System.unique_integer([:positive])

      assert Scanning.search_users_for_checkin(
               session.id,
               "NoSuchPersonXYZ#{unique}"
             ) == []
    end

    test "treats LIKE wildcards in the query literally", %{session: session} do
      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{
          first_name: "Wildtarget#{unique}",
          last_name: "Member"
        })

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      assert Scanning.search_users_for_checkin(session.id, "%") == []
      assert Scanning.search_users_for_checkin(session.id, "_") == []
      assert Scanning.search_users_for_checkin(session.id, "%%") == []

      assert [%{user: found}] =
               Scanning.search_users_for_checkin(
                 session.id,
                 "Wildtarget#{unique}"
               )

      assert found.id == user.id
    end

    test "does not SELECT password hashes, bios, or avatars", %{
      session: session
    } do
      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{
          first_name: "DeskSearch#{unique}",
          last_name: "Member",
          board_bio: "bio the desk typeahead must not load"
        })

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      {results, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.search_users_for_checkin(
              session.id,
              "DeskSearch#{unique}"
            )
          end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert [%{user: found, membership_status: :active}] = results
      assert found.id == user.id
      assert found.first_name == user.first_name
      assert is_nil(found.hashed_password)
      assert is_nil(found.board_bio)
      assert password_cols == 0

      {_results, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.search_users_for_checkin(
              session.id,
              "DeskSearch#{unique}"
            )
          end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0

      {_results, avatar_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Scanning.search_users_for_checkin(
              session.id,
              "DeskSearch#{unique}"
            )
          end,
          pattern: ~r/FROM "avatars"/i,
          caller_pids: [self()]
        )

      assert avatar_cols == 0
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # export_membership_checkins_csv/1
  # ──────────────────────────────────────────────────────────────────────────

  describe "export_membership_checkins_csv/1" do
    test "exports headers and a row per checked-in member" do
      admin =
        user_fixture(%{role: "admin", first_name: "Desk", last_name: "Admin"})

      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)
      user = make_active_member()

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      csv = Scanning.export_membership_checkins_csv(session.id)

      assert csv =~ "Name,Email,Membership Status,Membership Type"
      assert csv =~ user.email
      assert csv =~ "active"
      assert csv =~ "Desk Admin"
    end

    test "does not SELECT user password hashes or bios" do
      admin =
        user_fixture(%{
          role: "admin",
          first_name: "CsvDesk",
          last_name: "Admin",
          board_bio: "operator bio CSV must not load"
        })

      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)

      user =
        make_active_member()
        |> Ecto.Changeset.change(%{
          first_name: "CsvMember",
          last_name: "Guest",
          board_bio: "member bio CSV must not load"
        })
        |> Ysc.Repo.update!()

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      {csv, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.export_membership_checkins_csv(session.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert csv =~ user.email
      assert csv =~ "CsvDesk Admin"
      assert password_cols == 0

      {_csv, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Scanning.export_membership_checkins_csv(session.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      assert bio_cols == 0
    end

    test "returns just the header row when there are no check-ins" do
      admin = user_fixture(%{role: "admin"})
      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)

      csv = Scanning.export_membership_checkins_csv(session.id)
      assert csv =~ "Name,Email,Membership Status,Membership Type"
      refute csv =~ "@"
    end

    test "neutralizes spreadsheet formulas in member names" do
      admin =
        user_fixture(%{role: "admin", first_name: "Desk", last_name: "Admin"})

      event = event_fixture(%{organizer_id: admin.id})
      session = event_membership_session_fixture(event, admin)

      user =
        user_fixture(%{first_name: "=cmd|'/C calc'!A0", last_name: "Doe"})
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      {:ok, _} = Scanning.check_in_member(session, user, admin)

      csv = Scanning.export_membership_checkins_csv(session.id)
      refute csv =~ ~r/(^|,)=cmd/
      assert csv =~ "'=cmd|'/C calc'!A0 Doe"
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # subscribe_membership_checkin/1 and broadcast_membership_checkin/2
  # ──────────────────────────────────────────────────────────────────────────

  describe "subscribe_membership_checkin/1 and broadcast_membership_checkin/2" do
    test "subscribers receive membership check-in events" do
      session_id = Ecto.ULID.generate()
      Scanning.subscribe_membership_checkin(session_id)

      Scanning.broadcast_membership_checkin(
        session_id,
        %Ysc.MessagePassingEvents.MembershipSessionCompleted{
          session_id: session_id
        }
      )

      assert_receive {Scanning,
                      %Ysc.MessagePassingEvents.MembershipSessionCompleted{
                        session_id: ^session_id
                      }}
    end

    test "non-subscribers do not receive membership check-in events" do
      session_id = Ecto.ULID.generate()
      other_session_id = Ecto.ULID.generate()
      Scanning.subscribe_membership_checkin(other_session_id)

      Scanning.broadcast_membership_checkin(
        session_id,
        %Ysc.MessagePassingEvents.MembershipSessionCompleted{
          session_id: session_id
        }
      )

      refute_receive {Scanning,
                      %Ysc.MessagePassingEvents.MembershipSessionCompleted{}}
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # get_member_since/2 (via process_scan membership mode)
  # ──────────────────────────────────────────────────────────────────────────

  describe "get_member_since/2 via process_scan" do
    test "uses lifetime_membership_awarded_at for a lifetime member" do
      session = scan_session_fixture()
      user = make_active_member()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)

      assert DateTime.compare(
               result.member_since,
               user.lifetime_membership_awarded_at
             ) == :eq
    end

    test "falls back to user.inserted_at when there is no membership info" do
      session = scan_session_fixture()
      user = user_fixture()
      token = QrToken.sign_membership(user.id)

      assert {:ok, result} = Scanning.process_scan(session, token)
      assert DateTime.compare(result.member_since, user.inserted_at) == :eq
    end
  end

  describe "ci_query_explain_query/0" do
    test "returns a valid Ecto query" do
      assert %Ecto.Query{} = Scanning.ci_query_explain_query()
    end

    test "ci_query_explain_list_sessions_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} = Scanning.ci_query_explain_list_sessions_query()
    end

    test "ci_query_explain_open_check_in_sessions_by_event_id_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Scanning.ci_query_explain_open_check_in_sessions_by_event_id_query()
    end
  end
end
