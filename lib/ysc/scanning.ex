defmodule Ysc.Scanning do
  @moduledoc """
  Context for QR code scanning sessions and records.

  Handles two scanning modes:
  - **Membership**: Validates a user's active membership status
  - **Event**: Validates ticket ownership and performs check-in
  - **Event Membership**: Verifies membership status and tracks attendance for an event without pre-sold tickets
  """

  import Ecto.Query

  alias Ysc.Repo
  alias Ysc.Csv
  alias Ysc.Accounts
  alias Ysc.Accounts.MembershipCache
  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Events.TicketTier
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Scanning.{QrToken, ScanSession, ScanRecord, SessionCheckIn}
  alias Ysc.MessagePassingEvents
  alias Ysc.Waitlist.Listings

  # Display fields for the admin event check-in list, QR scan path,
  # session-history lists, and CSV exports. Omits hashed_password,
  # board_bio, event HTML, order notes, tier descriptions, and other
  # columns those screens never render.
  @checkin_ticket_fields [
    :id,
    :event_id,
    :user_id,
    :ticket_order_id,
    :ticket_tier_id,
    :reference_id,
    :status,
    :checked_in,
    :checked_in_at
  ]
  @checkin_user_fields [:id, :email, :first_name, :last_name]
  # Desk typeahead: name/email plus the columns MembershipCache needs to
  # decide lifetime vs inherited family membership. Omits hashed_password,
  # bios, Stripe ids, and the current_avatar preload `search_users/2` uses
  # for pickers that render photos.
  @membership_search_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :lifetime_membership_awarded_at,
    :primary_user_id
  ]
  @checkin_registration_fields [
    :id,
    :ticket_id,
    :first_name,
    :last_name,
    :email,
    :answers
  ]
  @checkin_ticket_tier_fields [:id, :name]
  # Guest (public-sale) orders have no account, so the buyer's name and email
  # live on the order; the desk falls back to them via `TicketOrder.display_user/1`.
  @checkin_ticket_order_fields [
    :id,
    :reference_id,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name
  ]
  # Event-session CSV needs the printed ticket reference, plus the order id to
  # name guest buyers.
  @scan_record_ticket_fields [:id, :reference_id, :ticket_order_id]
  # Scanner session lists only render event title and creator name.
  @session_event_fields [:id, :title]
  # Membership desk chrome + auth. Omits timestamps; `created_by` is never
  # rendered on that LiveView, and `event` is loaded only after connect.
  @membership_desk_session_fields [
    :id,
    :name,
    :type,
    :event_id,
    :created_by_id,
    :closed_at
  ]
  # Admin dashboard + events list check-in links only need the session id,
  # type, and event id to pick membership desk vs ticket desk.
  @open_check_in_path_fields [:id, :type, :event_id]

  # --- Session Management ---

  def create_session(attrs) do
    created_by_id = attrs[:created_by_id] || attrs["created_by_id"]

    %ScanSession{}
    |> ScanSession.changeset(attrs)
    |> Ecto.Changeset.put_change(:created_by_id, created_by_id)
    |> Ecto.Changeset.validate_required([:created_by_id])
    |> Repo.insert()
  end

  def close_session(session_id) do
    session = get_session!(session_id)

    case session |> ScanSession.close_changeset() |> Repo.update() do
      {:ok, _updated} = result ->
        broadcast_membership_checkin(
          session_id,
          %MessagePassingEvents.MembershipSessionCompleted{
            session_id: session_id
          }
        )

        result

      error ->
        error
    end
  end

  def get_session!(id) do
    ScanSession
    |> Repo.get!(id)
    |> preload_session_assocs()
  end

  @doc """
  Returns `:ok` when `user_id` created the scan session, else `{:error, :unauthorized}`.
  """
  def authorize_session_owner!(session_id, user_id) do
    case Repo.get(ScanSession, session_id) do
      %{created_by_id: ^user_id} -> :ok
      %ScanSession{} -> {:error, :unauthorized}
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Authorizes access to an `event_membership` check-in desk.

  Open sessions are collaborative: any admin or volunteer may join the desk.
  Closed sessions are restricted to the operator who created them so other
  volunteers cannot browse or export historical member PII.
  """
  def authorize_membership_checkin_access!(session_id, user_id) do
    case Repo.get(ScanSession, session_id) do
      %ScanSession{} = session ->
        authorize_membership_checkin_session(session, user_id)

      nil ->
        {:error, :not_found}
    end
  end

  @doc """
  Loads an `event_membership` check-in session when access is allowed.

  Selects only the desk columns (`id`, `name`, `type`, event/creator ids,
  `closed_at`). Pass `preload: false` to skip the event title lookup — the
  disconnected LiveView mount uses this so first paint does not wait on
  `events` / `users`. The connected mount passes `preload: true` (the default)
  to load `event`. `created_by` is never preloaded; the desk never renders it.
  """
  def fetch_membership_checkin_session(session_id, user_id, opts \\ []) do
    preload? = Keyword.get(opts, :preload, true)

    case Repo.one(membership_checkin_session_query(session_id)) do
      %ScanSession{} = session ->
        case authorize_membership_checkin_session(session, user_id) do
          :ok -> {:ok, put_membership_desk_assocs(session, preload?)}
          error -> error
        end

      nil ->
        {:error, :not_found}
    end
  end

  defp membership_checkin_session_query(session_id) do
    from(s in ScanSession,
      where: s.id == ^session_id,
      select: struct(s, ^@membership_desk_session_fields)
    )
  end

  defp put_membership_desk_assocs(session, preload?) do
    session = %{session | created_by: nil}

    if preload? do
      Repo.preload(session, event: session_event_query())
    else
      %{session | event: nil}
    end
  end

  defp authorize_membership_checkin_session(
         %{type: :event_membership, created_by_id: creator_id} = session,
         user_id
       ) do
    cond do
      creator_id == user_id -> :ok
      is_nil(session.closed_at) -> :ok
      true -> {:error, :unauthorized}
    end
  end

  defp authorize_membership_checkin_session(_session, _user_id),
    do: {:error, :unauthorized}

  def list_sessions(opts \\ []) do
    opts
    |> list_sessions_query()
    |> Repo.all()
  end

  @doc """
  Returns all open (not yet closed) sessions created by a given user.
  """
  def get_open_sessions(user_id) do
    ScanSession
    |> where([s], s.created_by_id == ^user_id and is_nil(s.closed_at))
    |> order_by([s], desc: s.inserted_at)
    |> preload(^session_assoc_preloads())
    |> Repo.all()
  end

  @doc """
  Returns all open event_membership sessions across all admins.
  Used for the "join session" feature so any admin can participate in an
  active membership check-in desk.
  """
  def get_open_membership_sessions do
    ScanSession
    |> where([s], s.type == :event_membership and is_nil(s.closed_at))
    |> order_by([s], desc: s.inserted_at)
    |> preload(^session_assoc_preloads())
    |> Repo.all()
  end

  defp list_sessions_query(opts) do
    type_filter = Keyword.get(opts, :type)

    ScanSession
    |> maybe_filter_session_type(type_filter)
    |> order_by([s], desc: s.inserted_at)
    |> preload(^session_assoc_preloads())
  end

  defp preload_session_assocs(nil), do: nil

  defp preload_session_assocs(session) do
    Repo.preload(session, session_assoc_preloads())
  end

  defp session_assoc_preloads do
    [event: session_event_query(), created_by: session_user_query()]
  end

  defp session_event_query do
    from(e in Event, select: struct(e, ^@session_event_fields))
  end

  defp session_user_query do
    from(u in User, select: struct(u, ^@checkin_user_fields))
  end

  @event_check_in_session_types [:event, :event_membership]

  @doc """
  Returns the most relevant open scan session for an event, if any.

  By default prefers `:event_membership` over `:event` when both are open.
  Pass `types:` to limit which session types are considered, and `prefer:` to
  change which type wins when multiple are open.
  """
  def get_open_session_for_event(event_id, opts \\ []) do
    types = Keyword.get(opts, :types, @event_check_in_session_types)
    prefer = Keyword.get(opts, :prefer, :event_membership)

    ScanSession
    |> where(
      [s],
      s.event_id == ^event_id and is_nil(s.closed_at) and s.type in ^types
    )
    |> order_by([s], desc: s.inserted_at)
    |> Repo.all()
    |> pick_open_session(prefer)
  end

  @doc """
  Returns a map of `event_id => open session` for the given event ids.

  Uses the same preference rules as `get_open_session_for_event/2`.
  Rows are `id` / `type` / `event_id` only — enough for
  `YscWeb.AdminCheckInPaths.path_for_event/2`. Do not pass these structs
  into session close, scan, or membership-desk loaders.
  """
  def get_open_check_in_sessions_by_event_id(event_ids, opts \\ []) do
    types = Keyword.get(opts, :types, @event_check_in_session_types)
    prefer = Keyword.get(opts, :prefer, :event_membership)

    if event_ids == [] do
      %{}
    else
      event_ids
      |> open_check_in_sessions_by_event_id_query(types)
      |> Repo.all()
      |> Enum.group_by(& &1.event_id, & &1)
      |> Map.new(fn {event_id, sessions} ->
        {event_id, pick_open_session(sessions, prefer)}
      end)
      |> Map.reject(fn {_id, session} -> is_nil(session) end)
    end
  end

  defp open_check_in_sessions_by_event_id_query(event_ids, types) do
    from(s in ScanSession,
      where:
        s.event_id in ^event_ids and is_nil(s.closed_at) and s.type in ^types,
      order_by: [desc: s.inserted_at],
      select: struct(s, ^@open_check_in_path_fields)
    )
  end

  defp pick_open_session([], _prefer), do: nil

  defp pick_open_session(sessions, prefer) do
    Enum.find(sessions, &(&1.type == prefer)) || List.first(sessions)
  end

  @doc """
  Returns an open session for the event and type, creating one if none exists.

  Uses a per-event advisory lock so concurrent callers do not create duplicates.
  """
  def get_or_create_open_session_for_event(event_id, type, attrs)
      when type in [:event, :event_membership] do
    lock_key = advisory_lock_key(event_id, type)

    result =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [lock_key])

        case get_open_session_for_event(event_id, types: [type], prefer: type) do
          %ScanSession{} = session ->
            session

          nil ->
            case create_session(attrs) do
              {:ok, session} ->
                session

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
        end
      end)

    case result do
      {:ok, session} -> {:ok, session}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
    end
  end

  defp advisory_lock_key(event_id, type) do
    :erlang.phash2({event_id, type})
  end

  @doc """
  Returns the number of successful scan records for a session.
  """
  def get_session_scan_count(session_id) do
    ScanRecord
    |> where([r], r.scan_session_id == ^session_id and r.result == :success)
    |> Repo.aggregate(:count)
  end

  defp maybe_filter_session_type(query, nil), do: query

  defp maybe_filter_session_type(query, type) do
    where(query, [s], s.type == ^type)
  end

  # --- Scan Processing ---

  @doc """
  Process a QR scan. Verifies the token and applies business rules
  based on the session type (membership or event).
  """
  def process_scan(session, qr_data, opts \\ [])

  def process_scan(%ScanSession{} = session, qr_data, opts)
      when is_binary(qr_data) do
    scan_id = Keyword.get(opts, :scan_id)

    case find_client_scan(session, scan_id) do
      nil -> do_process_scan(session, qr_data, scan_id)
      record -> replay_client_scan(session, record)
    end
  end

  def process_scan(_session, _qr_data, _opts),
    do: {:error, :invalid, "Invalid scan data."}

  defp do_process_scan(session, qr_data, scan_id) do
    case QrToken.verify(qr_data) do
      {:ok, {:membership, user_id}} ->
        process_membership_scan(session, user_id, scan_id)

      {:ok, {:ticket, ticket_id}} ->
        process_ticket_scan(session, ticket_id, scan_id)

      {:error, :invalid} ->
        {:error, :invalid,
         "Invalid QR code. This does not appear to be a valid membership or ticket QR."}
    end
  end

  # --- Idempotent replay ---
  #
  # The scanner keeps scans in an on-device outbox and re-sends them until the
  # server acknowledges. When a scan was processed but its reply was lost, the
  # re-send carries the same `scan_id`. We find the record that scan wrote and
  # return the original outcome instead of re-running the check-in, which would
  # report "already scanned" for a guest who was checked in correctly (or write
  # a duplicate membership record).

  defp find_client_scan(_session, scan_id) when not is_binary(scan_id), do: nil

  defp find_client_scan(%ScanSession{id: session_id}, scan_id) do
    Repo.one(client_scan_query(session_id, scan_id))
  end

  defp client_scan_query(session_id, scan_id) do
    from(r in ScanRecord,
      where:
        r.scan_session_id == ^session_id and
          fragment("?->>'client_scan_id' = ?", r.metadata, ^scan_id),
      order_by: [asc: r.inserted_at],
      limit: 1
    )
  end

  defp replay_client_scan(_session, %ScanRecord{ticket_id: ticket_id} = record)
       when not is_nil(ticket_id) do
    {:ok, {%{id: ticket_id}, record}}
  end

  defp replay_client_scan(%ScanSession{} = session, %ScanRecord{} = record) do
    process_membership_scan_for_user(session, record.user_id, nil,
      record?: false
    )
  end

  defp client_scan_metadata(nil), do: %{}
  defp client_scan_metadata(scan_id), do: %{client_scan_id: scan_id}

  defp process_membership_scan(
         %ScanSession{type: :event} = _session,
         _user_id,
         _scan_id
       ) do
    {:error, :cross_mode,
     "Invalid Ticket: This is a Membership QR. Please scan an Event Ticket."}
  end

  defp process_membership_scan(
         %ScanSession{type: :event_membership} = session,
         user_id,
         scan_id
       ) do
    case process_membership_scan_for_user(session, user_id, scan_id) do
      {:ok, result} ->
        if result.status == :active do
          # Only the operator FK is stored. Loading the full User (password
          # hash, bios) was unused: check_in_member persists `.id`, and the
          # desk LiveView reloads the slim checked-in list from PubSub.
          check_in_member(session, result.user, %User{id: session.created_by_id})
        end

        {:ok, result}

      error ->
        error
    end
  end

  defp process_membership_scan(%ScanSession{} = session, user_id, scan_id) do
    process_membership_scan_for_user(session, user_id, scan_id)
  end

  defp process_membership_scan_for_user(
         %ScanSession{} = session,
         user_id,
         scan_id,
         opts \\ []
       ) do
    case Accounts.get_user(user_id) do
      nil ->
        record_scan(session, %{
          result: :invalid,
          metadata: %{reason: "user_not_found"}
        })

        {:error, :invalid, "User not found."}

      user ->
        membership = MembershipCache.get_active_membership(user)
        active? = Ysc.Accounts.Membership.active?(membership)
        plan_type = Ysc.Accounts.Membership.plan_type(membership)
        renewal_date = Ysc.Accounts.Membership.renewal_date(membership)
        member_since = get_member_since(user, membership)

        is_sub_account = Accounts.sub_account?(user)

        primary_user =
          if is_sub_account, do: Accounts.get_primary_user(user), else: nil

        status = if active?, do: "active", else: "inactive"
        type_str = if plan_type, do: Atom.to_string(plan_type), else: nil

        {:ok, record} =
          if Keyword.get(opts, :record?, true) do
            record_scan(session, %{
              user_id: user.id,
              result: :success,
              membership_status: status,
              membership_type: type_str,
              metadata: client_scan_metadata(scan_id)
            })
          else
            {:ok, nil}
          end

        {:ok,
         %{
           scan_record: record,
           status: if(active?, do: :active, else: :inactive),
           user: user,
           membership_type: plan_type,
           member_since: member_since,
           renewal_date: renewal_date,
           is_sub_account: is_sub_account,
           primary_user: primary_user
         }}
    end
  end

  defp process_ticket_scan(
         %ScanSession{type: :membership} = _session,
         _ticket_id,
         _scan_id
       ) do
    {:error, :cross_mode,
     "Invalid QR: This is a Ticket QR. Please scan a Membership QR code."}
  end

  defp process_ticket_scan(
         %ScanSession{type: :event_membership} = _session,
         _ticket_id,
         _scan_id
       ) do
    {:error, :cross_mode,
     "Invalid QR: This session checks membership, not tickets. Please scan a Membership QR code."}
  end

  defp process_ticket_scan(%ScanSession{} = session, ticket_id, scan_id) do
    case get_ticket_for_scan(ticket_id) do
      nil ->
        record_scan(session, %{
          result: :invalid,
          metadata: %{reason: "ticket_not_found"}
        })

        {:error, :invalid, "Ticket not found."}

      ticket ->
        validate_ticket_scan(session, ticket, scan_id)
    end
  end

  defp validate_ticket_scan(session, ticket, scan_id) do
    cond do
      ticket.event_id != session.event_id ->
        record_scan(session, %{
          ticket_id: ticket.id,
          user_id: ticket.user_id,
          result: :invalid,
          metadata: %{reason: "wrong_event"}
        })

        {:error, :invalid, "This ticket is for a different event."}

      ticket.status != :confirmed ->
        record_scan(session, %{
          ticket_id: ticket.id,
          user_id: ticket.user_id,
          result: :invalid,
          metadata: %{reason: "not_confirmed", status: ticket.status}
        })

        {:error, :invalid, "This ticket is #{ticket.status}, not confirmed."}

      ticket.checked_in ->
        check_partially_checked_in_order(session, ticket)

      true ->
        check_group_tickets(session, ticket, scan_id)
    end
  end

  # When the scanned ticket is already checked in, look at the rest of the order.
  # If unchecked confirmed tickets remain, surface the group-prompt modal so the
  # admin can check them in without needing to hunt for another ticket to scan.
  # If every ticket in the order is already checked in, show the regular
  # "ALREADY SCANNED" result.
  defp check_partially_checked_in_order(session, ticket) do
    record_scan(session, %{
      ticket_id: ticket.id,
      user_id: ticket.user_id,
      result: :already_scanned,
      metadata: %{original_checkin_at: ticket.checked_in_at}
    })

    order_tickets = scan_order_tickets(ticket)

    unchecked =
      Enum.filter(order_tickets, fn t ->
        t.status == :confirmed && !t.checked_in
      end)

    checked = Enum.filter(order_tickets, & &1.checked_in)

    if unchecked != [] do
      {:ok, :group_prompt,
       %{
         ticket: ticket,
         order: ticket.ticket_order,
         unchecked_tickets: unchecked,
         checked_tickets: checked,
         partially_scanned: true
       }}
    else
      {:error, :already_scanned, already_scanned_info(ticket)}
    end
  end

  defp check_group_tickets(session, ticket, scan_id) do
    order_tickets = scan_order_tickets(ticket)

    unchecked =
      Enum.filter(order_tickets, fn t ->
        t.status == :confirmed && !t.checked_in
      end)

    checked = Enum.filter(order_tickets, & &1.checked_in)

    case unchecked do
      [_, _ | _] ->
        {:ok, :group_prompt,
         %{
           ticket: ticket,
           order: ticket.ticket_order,
           unchecked_tickets: unchecked,
           checked_tickets: checked,
           partially_scanned: checked != []
         }}

      _ ->
        do_check_in_ticket(session, ticket, :individual, scan_id)
    end
  end

  defp already_scanned_info(ticket) do
    %{
      checked_in_at: ticket.checked_in_at,
      ticket_id: ticket.id,
      order_id: ticket.ticket_order_id,
      user_id: ticket.user_id
    }
  end

  # Sibling tickets (and their attendee answers) are nested on the slim
  # ticket_order preload from `get_ticket_for_scan/1`.
  defp scan_order_tickets(%{ticket_order: %{tickets: tickets}})
       when is_list(tickets),
       do: tickets

  defp scan_order_tickets(_ticket), do: []

  @doc """
  Check in a single ticket by ID.
  """
  def check_in_single(%ScanSession{} = session, ticket_id) do
    case get_ticket_for_scan(ticket_id) do
      nil ->
        {:error, :invalid, "Ticket not found."}

      ticket ->
        validate_manual_check_in(session, ticket)
    end
  end

  @doc """
  Check in all unchecked tickets in an order.
  """
  def check_in_order(%ScanSession{} = session, order_id) do
    case Repo.get(TicketOrder, order_id) do
      nil ->
        {:error, :invalid, "Order not found."}

      %{event_id: event_id} when event_id != session.event_id ->
        {:error, :invalid, "This order is for a different event."}

      order ->
        case unchecked_order_tickets(order.id) do
          [] ->
            {:ok, :group_checked_in, 0}

          tickets ->
            check_in_order_tickets(session, tickets)
        end
    end
  end

  defp unchecked_order_tickets(order_id) do
    from(t in Ticket,
      where:
        t.ticket_order_id == ^order_id and t.status == :confirmed and
          t.checked_in == false,
      select: struct(t, [:id, :user_id, :ticket_order_id])
    )
    |> Repo.all()
  end

  defp check_in_order_tickets(session, tickets) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    ids = Enum.map(tickets, & &1.id)

    result =
      Repo.transaction(fn ->
        ensure_not_being_sold!(ids)

        {_count, updated_tickets} =
          Repo.update_all(
            from(t in Ticket,
              where:
                t.id in ^ids and t.checked_in == false and
                  t.status == :confirmed,
              select: t
            ),
            set: [checked_in: true, checked_in_at: now, updated_at: now]
          )

        case updated_tickets do
          [] ->
            []

          updated_tickets ->
            rows =
              Enum.map(updated_tickets, fn ticket ->
                scan_record_insert_attrs(session, ticket, now)
              end)

            try do
              Repo.insert_all(ScanRecord, rows)
            rescue
              error in [Ecto.ConstraintError, Postgrex.Error] ->
                Repo.rollback(error)
            end

            updated_tickets
        end
      end)

    case result do
      {:ok, updated_tickets} ->
        event_id = session.event_id

        updated_tickets
        |> Repo.preload(checkin_ticket_preloads())
        |> Enum.each(fn loaded_ticket ->
          broadcast_checkin(
            event_id,
            %MessagePassingEvents.TicketCheckedIn{
              ticket: loaded_ticket,
              event_id: event_id
            }
          )
        end)

        Listings.withdraw_for_tickets(ids)

        {:ok, :group_checked_in, length(updated_tickets)}

      {:error, :being_sold} ->
        {:error, :invalid,
         "Someone on the waitlist is paying for a ticket in this order. Check in the other tickets one by one, or try again in a few minutes."}

      {:error, _reason} ->
        {:error, :check_in_failed,
         "Failed to check in tickets. Please try again."}
    end
  end

  # Locks the tickets so a waitlist checkout for one of them can't start while
  # it is being checked in, and refuses when one is already under way.
  defp ensure_not_being_sold!(ticket_ids) do
    statuses =
      from(t in Ticket,
        where: t.id in ^ticket_ids,
        order_by: [asc: t.id],
        lock: "FOR UPDATE",
        select: t.status
      )
      |> Repo.all()

    if Listings.any_in_checkout?(ticket_ids), do: Repo.rollback(:being_sold)
    statuses
  end

  defp scan_record_insert_attrs(session, ticket, now) do
    %{
      id: Ecto.ULID.generate(),
      scan_session_id: session.id,
      user_id: ticket.user_id,
      ticket_id: ticket.id,
      ticket_order_id: ticket.ticket_order_id,
      checkin_type: :individual,
      result: :success,
      metadata: %{},
      inserted_at: now,
      updated_at: now
    }
  end

  defp validate_manual_check_in(session, ticket) do
    cond do
      ticket.event_id != session.event_id ->
        record_scan(session, %{
          ticket_id: ticket.id,
          user_id: ticket.user_id,
          result: :invalid,
          metadata: %{reason: "wrong_event"}
        })

        {:error, :invalid, "This ticket is for a different event."}

      ticket.status != :confirmed ->
        record_scan(session, %{
          ticket_id: ticket.id,
          user_id: ticket.user_id,
          result: :invalid,
          metadata: %{reason: "not_confirmed", status: ticket.status}
        })

        {:error, :invalid, "This ticket is #{ticket.status}, not confirmed."}

      ticket.checked_in ->
        {:error, :already_scanned, already_scanned_info(ticket)}

      true ->
        do_check_in_ticket(session, ticket, :individual)
    end
  end

  defp do_check_in_ticket(session, ticket, checkin_type, scan_id \\ nil) do
    result =
      Repo.transaction(fn ->
        # The ticket was read before the lock, and may have been sold since.
        if ensure_not_being_sold!([ticket.id]) != [:confirmed],
          do: Repo.rollback(:no_longer_valid)

        changeset = Ticket.check_in_changeset(ticket)

        case Repo.update(changeset) do
          {:ok, updated_ticket} ->
            case record_scan(session, %{
                   user_id: ticket.user_id,
                   ticket_id: ticket.id,
                   ticket_order_id: ticket.ticket_order_id,
                   checkin_type: checkin_type,
                   result: :success,
                   metadata: client_scan_metadata(scan_id)
                 }) do
              {:ok, record} -> {updated_ticket, record}
              {:error, reason} -> Repo.rollback(reason)
            end

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, {updated_ticket, _record}} ->
        loaded_ticket =
          Repo.preload(updated_ticket, checkin_ticket_preloads())

        broadcast_checkin(
          ticket.event_id,
          %MessagePassingEvents.TicketCheckedIn{
            ticket: loaded_ticket,
            event_id: ticket.event_id
          }
        )

        Listings.withdraw_for_tickets([ticket.id])
        result

      {:error, :being_sold} ->
        {:error, :invalid,
         "Someone on the waitlist is paying for this ticket right now. Try again in a few minutes."}

      {:error, :no_longer_valid} ->
        {:error, :invalid, "This ticket is no longer valid."}

      _ ->
        result
    end
  end

  # --- Manual Lookup ---

  @doc """
  Look up a user by email for manual membership verification.
  """
  def manual_membership_lookup(email) when is_binary(email) do
    case Accounts.get_user_by_email(email) do
      nil -> {:error, :not_found, "No user found with that email."}
      user -> {:ok, user}
    end
  end

  @doc """
  Look up a ticket order by reference ID for manual event check-in.
  """
  def manual_ticket_lookup(reference_id, event_id)
      when is_binary(reference_id) do
    ticket_id_query = from(t in Ticket, select: struct(t, [:id]))

    order =
      TicketOrder
      |> where([o], o.reference_id == ^reference_id and o.event_id == ^event_id)
      |> select([o], struct(o, [:id, :reference_id, :event_id]))
      |> preload(tickets: ^ticket_id_query)
      |> Repo.one()

    case order do
      nil ->
        {:error, :not_found,
         "No order found with that reference ID for this event."}

      order ->
        {:ok, order}
    end
  end

  # --- Record Keeping ---

  defp record_scan(session, attrs) do
    programmatic_fields =
      Map.take(attrs, [
        :user_id,
        :ticket_id,
        :ticket_order_id,
        :membership_status,
        :membership_type
      ])

    cast_attrs =
      attrs
      |> Map.drop([
        :user_id,
        :ticket_id,
        :ticket_order_id,
        :membership_status,
        :membership_type
      ])
      |> Map.put(:scan_session_id, session.id)

    %ScanRecord{}
    |> ScanRecord.changeset(cast_attrs)
    |> Ecto.Changeset.change(programmatic_fields)
    |> Repo.insert()
  end

  @doc """
  Lists scan records for a session, newest first.

  Struct-selects member name/email for the session-history table. Skips
  ticket preload — that page never renders a ticket reference. CSV export
  loads a slim ticket `reference_id` separately.
  """
  def list_scan_records(session_id) do
    session_id
    |> list_scan_records_query()
    |> Repo.all()
  end

  defp list_scan_records_query(session_id) do
    from(r in ScanRecord,
      where: r.scan_session_id == ^session_id,
      order_by: [desc: r.inserted_at, desc: r.id],
      preload: [user: ^checkin_user_query()]
    )
  end

  def count_scan_records(session_id) do
    ScanRecord
    |> where([r], r.scan_session_id == ^session_id)
    |> where([r], r.result == :success)
    |> Repo.aggregate(:count)
  end

  # --- CSV Export ---

  def export_session_csv(session_id) do
    records =
      session_id
      |> scan_records_for_csv_query()
      |> Repo.all()

    session = get_session!(session_id)

    headers =
      case session.type do
        t when t in [:membership, :event_membership] ->
          [
            "Name",
            "Email",
            "Timestamp",
            "Membership Status",
            "Membership Type",
            "Result"
          ]

        :event ->
          [
            "Name",
            "Email",
            "Timestamp",
            "Ticket Reference",
            "Check-in Type",
            "Result"
          ]
      end

    rows =
      Enum.map(records, fn record ->
        {name, email} = csv_person(session.type, record)

        timestamp =
          Calendar.strftime(record.inserted_at, "%Y-%m-%d %H:%M:%S UTC")

        case session.type do
          t when t in [:membership, :event_membership] ->
            [
              name,
              email,
              timestamp,
              record.membership_status || "",
              record.membership_type || "",
              to_string(record.result)
            ]

          :event ->
            ticket_ref =
              if record.ticket,
                do: record.ticket.reference_id || "",
                else: ""

            [
              name,
              email,
              timestamp,
              ticket_ref,
              to_string(record.checkin_type || ""),
              to_string(record.result)
            ]
        end
      end)

    [headers | Enum.map(rows, &Csv.sanitize_row/1)]
    |> CSV.encode()
    |> Enum.to_list()
    |> IO.iodata_to_binary()
  end

  # Oldest-first for a stable CSV. Slim user name/email + ticket reference
  # — skip hashed_password and unused ticket check-in columns.
  defp scan_records_for_csv_query(session_id) do
    from(r in ScanRecord,
      where: r.scan_session_id == ^session_id,
      order_by: [asc: r.inserted_at],
      preload: [
        user: ^checkin_user_query(),
        ticket: ^scan_record_ticket_query()
      ]
    )
  end

  # Reference plus just enough to name who was scanned: the attendee on the
  # registration, else the buyer on the order (guest tickets have no account).
  defp scan_record_ticket_query do
    registration_query =
      from(td in TicketDetail,
        select: struct(td, [:id, :ticket_id, :first_name, :last_name, :email])
      )

    from(t in Ticket,
      select: struct(t, ^@scan_record_ticket_fields),
      preload: [
        registration: ^registration_query,
        ticket_order: ^checkin_ticket_order_query()
      ]
    )
  end

  # Name and email for a CSV row. Membership sessions name the member scanned.
  # Event sessions name the ticket's attendee, like the check-in desk: the
  # registration, else the ticket holder's account, else the guest buyer.
  defp csv_person(:event, record) do
    ticket = record.ticket

    candidates = [
      ticket && ticket.registration,
      record.user,
      ticket && ticket.ticket_order &&
        TicketOrder.display_user(ticket.ticket_order)
    ]

    # One person for both columns, so a name is never paired with someone
    # else's email: the first candidate with a name, else with an email.
    person =
      Enum.find(candidates, &csv_person_name/1) ||
        Enum.find(candidates, &csv_person_email/1)

    {csv_person_name(person) || "Unknown", csv_person_email(person) || ""}
  end

  defp csv_person(_membership_type, %{user: %{} = user}),
    do: {join_name(user.first_name, user.last_name), user.email || ""}

  defp csv_person(_membership_type, _record), do: {"Unknown", ""}

  defp csv_person_name(%{first_name: first, last_name: last}),
    do: blank_to_nil(join_name(first, last))

  defp csv_person_name(_), do: nil

  defp csv_person_email(%{email: email}), do: blank_to_nil(email)
  defp csv_person_email(_), do: nil

  defp join_name(first, last),
    do: [first, last] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  @doc """
  Exports a membership check-in session's SessionCheckIn records as a CSV string.
  Each row contains the checked-in member's name, email, membership status,
  membership type, check-in time, and the name of the admin who checked them in.
  """
  def export_membership_checkins_csv(session_id) do
    check_ins =
      session_id
      |> membership_checkins_for_csv_query()
      |> Repo.all()

    headers = [
      "Name",
      "Email",
      "Membership Status",
      "Membership Type",
      "Checked-in At",
      "Checked-in By"
    ]

    rows =
      Enum.map(check_ins, fn sc ->
        user = sc.user
        checked_in_by = sc.checked_in_by

        name =
          if user, do: "#{user.first_name} #{user.last_name}", else: "Unknown"

        email = if user, do: user.email, else: ""

        by_name =
          if checked_in_by,
            do: "#{checked_in_by.first_name} #{checked_in_by.last_name}",
            else: ""

        timestamp = Calendar.strftime(sc.inserted_at, "%Y-%m-%d %H:%M:%S UTC")

        [
          name,
          email,
          sc.membership_status || "",
          sc.membership_type || "",
          timestamp,
          by_name
        ]
      end)

    [headers | Enum.map(rows, &Csv.sanitize_row/1)]
    |> CSV.encode()
    |> Enum.to_list()
    |> IO.iodata_to_binary()
  end

  defp membership_checkins_for_csv_query(session_id) do
    from(sc in SessionCheckIn,
      where: sc.scan_session_id == ^session_id,
      order_by: [asc: sc.inserted_at],
      preload: ^membership_check_in_preloads()
    )
  end

  # --- Manual Check-in View ---

  @doc """
  Lists all confirmed tickets for an event for the check-in management view.
  Optionally filters by a search query matching attendee name, purchaser name,
  purchaser email, order reference (ORD-xxx), or ticket reference (TKT-xxx).
  Returns tickets preloaded with registration, user, ticket_tier, and ticket_order.
  Sorted: pending (not checked in) alphabetically by attendee/purchaser name, then checked-in.
  """
  def list_event_checkin_tickets(event_id, search \\ nil) do
    event_id
    |> list_event_checkin_tickets_query(search)
    |> Repo.all()
    |> Enum.sort_by(&checkin_sort_key/1)
  end

  defp checkin_sort_key(ticket) do
    {ticket.checked_in, String.downcase(checkin_sort_name(ticket))}
  end

  defp checkin_sort_name(%{
         registration: %{first_name: first, last_name: last}
       })
       when is_binary(first) or is_binary(last) do
    String.trim("#{first} #{last}")
  end

  defp checkin_sort_name(%{user: %{first_name: first, last_name: last}})
       when is_binary(first) or is_binary(last) do
    String.trim("#{first} #{last}")
  end

  defp checkin_sort_name(_), do: ""

  defp list_event_checkin_tickets_query(event_id, search) do
    preloads = checkin_ticket_preloads()

    from(t in Ticket,
      as: :ticket,
      where: t.event_id == ^event_id and t.status == :confirmed,
      select: struct(t, ^@checkin_ticket_fields)
    )
    |> filter_checkin_search(search)
    |> order_by([ticket: t], asc: t.checked_in)
    |> preload(^preloads)
  end

  defp filter_checkin_search(query, search) when search in [nil, ""], do: query

  defp filter_checkin_search(query, search) do
    search_term = "%" <> Ysc.Text.escape_like(search) <> "%"

    where(
      query,
      [ticket: t],
      ilike(t.reference_id, ^search_term) or
        exists(
          from(td in TicketDetail,
            where: td.ticket_id == parent_as(:ticket).id,
            where:
              ilike(
                fragment("concat(?, ' ', ?)", td.first_name, td.last_name),
                ^search_term
              )
          )
        ) or
        exists(
          from(u in User,
            where: u.id == parent_as(:ticket).user_id,
            where:
              ilike(
                fragment("concat(?, ' ', ?)", u.first_name, u.last_name),
                ^search_term
              ) or ilike(u.email, ^search_term)
          )
        ) or
        exists(
          from(o in TicketOrder,
            where: o.id == parent_as(:ticket).ticket_order_id,
            where: ilike(o.reference_id, ^search_term)
          )
        )
    )
  end

  defp checkin_ticket_preloads do
    [
      registration: checkin_registration_query(),
      user: checkin_user_query(),
      ticket_tier: checkin_ticket_tier_query(),
      ticket_order: checkin_ticket_order_query()
    ]
  end

  defp checkin_user_query do
    from(u in User, select: struct(u, ^@checkin_user_fields))
  end

  defp checkin_registration_query do
    from(td in TicketDetail, select: struct(td, ^@checkin_registration_fields))
  end

  defp checkin_ticket_tier_query do
    from(tt in TicketTier, select: struct(tt, ^@checkin_ticket_tier_fields))
  end

  defp checkin_ticket_order_query do
    from(o in TicketOrder, select: struct(o, ^@checkin_ticket_order_fields))
  end

  @doc """
  Loads a ticket by ID with the same slim associations as the check-in list.
  """
  def get_checkin_ticket(ticket_id) do
    preloads = checkin_ticket_preloads()

    Ticket
    |> where([t], t.id == ^ticket_id)
    |> select([t], struct(t, ^@checkin_ticket_fields))
    |> preload(^preloads)
    |> Repo.one()
  end

  @doc """
  Returns the check-in counts for an event: {checked_in_count, total_confirmed_count}.
  """
  def event_checkin_counts(event_id) do
    %{checked_in: checked_in, total: total} =
      Ticket
      |> where([t], t.event_id == ^event_id and t.status == :confirmed)
      |> select([t], %{
        total: count(t.id),
        checked_in: count(t.id) |> filter(t.checked_in == true)
      })
      |> Repo.one!()

    {checked_in, total}
  end

  @doc """
  Undoes a check-in for a single ticket by ID, setting checked_in to false and
  clearing checked_in_at. Broadcasts TicketCheckInUndone via PubSub.

  When `expected_event_id` is provided, tickets for other events are rejected.
  """
  def undo_check_in(ticket_id, expected_event_id \\ nil)

  def undo_check_in(ticket_id, expected_event_id) do
    case Repo.get(Ticket, ticket_id) do
      nil ->
        {:error, :not_found, "Ticket not found."}

      %{event_id: event_id}
      when not is_nil(expected_event_id) and event_id != expected_event_id ->
        {:error, :invalid, "This ticket is for a different event."}

      ticket ->
        changeset = Ticket.undo_check_in_changeset(ticket)

        case Repo.update(changeset) do
          {:ok, updated_ticket} ->
            updated_ticket =
              Repo.preload(updated_ticket, [
                :registration,
                :user,
                :ticket_tier,
                :ticket_order
              ])

            broadcast_checkin(
              ticket.event_id,
              %MessagePassingEvents.TicketCheckInUndone{
                ticket: updated_ticket,
                event_id: ticket.event_id
              }
            )

            {:ok, updated_ticket}

          {:error, changeset} ->
            {:error, changeset}
        end
    end
  end

  @doc """
  Subscribe to check-in events for a specific event.
  """
  def subscribe_checkin(event_id) do
    Phoenix.PubSub.subscribe(Ysc.PubSub, checkin_topic(event_id))
  end

  @doc """
  Broadcast a check-in event to all subscribers for the given event.
  """
  def broadcast_checkin(event_id, event) do
    Phoenix.PubSub.broadcast(
      Ysc.PubSub,
      checkin_topic(event_id),
      {__MODULE__, event}
    )
  end

  defp checkin_topic(event_id), do: "checkin:event:#{event_id}"

  # --- Membership Check-in (event_membership sessions) ---

  @doc """
  Checks in a user to a membership scan session.

  Verifies membership status, creates a SessionCheckIn record, and broadcasts
  via PubSub. Returns `{:ok, check_in}` on success.

  Returns `{:error, :already_checked_in, message}` if the user was already
  checked in. Unlike ticket check-in, there is NO restriction on inactive
  membership — the user is always checked in; the status is merely recorded.
  """
  def check_in_member(%ScanSession{closed_at: closed_at}, _user, _checked_in_by)
      when not is_nil(closed_at) do
    {:error, :session_closed,
     "This session has been completed and is no longer accepting check-ins."}
  end

  def check_in_member(%ScanSession{} = session, user, checked_in_by) do
    membership = MembershipCache.get_active_membership(user)
    active? = Ysc.Accounts.Membership.active?(membership)

    plan_type = Ysc.Accounts.Membership.plan_type(membership)

    membership_status = if(active?, do: "active", else: "inactive")

    membership_type =
      case plan_type do
        nil -> nil
        atom when is_atom(atom) -> Atom.to_string(atom)
        other -> to_string(other)
      end

    attrs = %{
      membership_status: membership_status,
      membership_type: membership_type
    }

    changeset =
      %SessionCheckIn{}
      |> Ecto.Changeset.change(%{
        scan_session_id: session.id,
        user_id: user.id,
        checked_in_by_id: checked_in_by.id
      })
      |> SessionCheckIn.changeset(attrs)
      |> SessionCheckIn.validate_required_keys()

    case Repo.insert(changeset) do
      {:ok, check_in} ->
        # Do not preload `:user`, `:checked_in_by`, or `:scan_session`.
        # AdminMembershipCheckInLive matches only `session_id` and reloads
        # the slim desk list (`checkin_user_query/0`). Ticket check-in
        # still slim-preloads because EventCheckInLive applies the ticket
        # from the PubSub payload.
        broadcast_membership_checkin(
          session.id,
          %MessagePassingEvents.MemberCheckedIn{
            session_check_in: check_in,
            session_id: session.id
          }
        )

        {:ok, check_in}

      {:error, %Ecto.Changeset{} = cs} when cs.errors != [] ->
        if Enum.any?(cs.errors, fn {_field, {_msg, opts}} ->
             Keyword.get(opts, :constraint_name) ==
               "session_check_ins_scan_session_id_user_id_index"
           end) do
          {:error, :already_checked_in,
           "This member has already been checked in."}
        else
          {:error, :db_error, inspect(cs.errors)}
        end

      {:error, changeset} ->
        {:error, :db_error, inspect(changeset.errors)}
    end
  end

  @doc """
  Undoes (removes) a membership check-in for a user in a session.
  Broadcasts MemberCheckInUndone via PubSub.
  """
  def undo_member_check_in(session_id, user_id) do
    session = get_session!(session_id)

    if session.closed_at do
      {:error, :session_closed,
       "This session has been completed and is no longer accepting changes."}
    else
      do_undo_member_check_in(session_id, user_id)
    end
  end

  defp do_undo_member_check_in(session_id, user_id) do
    case Repo.get_by(SessionCheckIn,
           scan_session_id: session_id,
           user_id: user_id
         ) do
      nil ->
        {:error, :not_found, "Check-in not found."}

      check_in ->
        case Repo.delete(check_in) do
          {:ok, _deleted} ->
            broadcast_membership_checkin(
              session_id,
              %MessagePassingEvents.MemberCheckInUndone{
                user_id: user_id,
                session_id: session_id
              }
            )

            {:ok, :removed}

          {:error, changeset} ->
            {:error, :db_error, inspect(changeset.errors)}
        end
    end
  end

  @doc """
  Lists all users checked in to a membership session, with optional search.
  Results are ordered by check-in time (most recent first).
  """
  def list_membership_check_ins(session_id, search \\ nil) do
    session_id
    |> list_membership_check_ins_query(search)
    |> Repo.all()
  end

  # Desk list + CSV: member and operator name/email only. Search uses
  # EXISTS so a JOIN cannot pull hashed_password / bios into the parent
  # SELECT the way `join + preload([:user, :checked_in_by])` did.
  defp list_membership_check_ins_query(session_id, search) do
    from(sc in SessionCheckIn,
      as: :check_in,
      where: sc.scan_session_id == ^session_id,
      preload: ^membership_check_in_preloads(),
      order_by: [desc: sc.inserted_at]
    )
    |> filter_membership_check_in_search(search)
  end

  defp membership_check_in_preloads do
    [
      user: checkin_user_query(),
      checked_in_by: checkin_user_query()
    ]
  end

  defp filter_membership_check_in_search(query, search)
       when search in [nil, ""],
       do: query

  defp filter_membership_check_in_search(query, search)
       when is_binary(search) do
    trimmed = String.trim(search)

    if trimmed == "" do
      query
    else
      term = "%" <> Ysc.Text.escape_like(trimmed) <> "%"

      where(
        query,
        exists(
          from(u in User,
            where: u.id == parent_as(:check_in).user_id,
            where:
              ilike(u.first_name, ^term) or
                ilike(u.last_name, ^term) or
                ilike(u.email, ^term) or
                ilike(
                  fragment("? || ' ' || ?", u.first_name, u.last_name),
                  ^term
                )
          )
        )
      )
    end
  end

  @doc """
  Returns the count of members checked in to a session.
  """
  def membership_check_in_count(session_id) do
    SessionCheckIn
    |> where([sc], sc.scan_session_id == ^session_id)
    |> Repo.aggregate(:count)
  end

  @doc """
  Returns true if the given user is already checked in to the session.
  """
  def member_checked_in?(session_id, user_id) do
    SessionCheckIn
    |> where([sc], sc.scan_session_id == ^session_id and sc.user_id == ^user_id)
    |> Repo.exists?()
  end

  @doc """
  Searches active users and enriches each result with:
  - `membership_status`: :active | :inactive
  - `membership_type`: plan atom or nil
  - `checked_in?`: whether the user is already checked in to this session
  """
  def search_users_for_checkin(_session_id, query)
      when is_binary(query) and byte_size(query) == 0,
      do: []

  def search_users_for_checkin(session_id, query) when is_binary(query) do
    trimmed = String.trim(query)

    if trimmed == "" do
      []
    else
      users =
        Accounts.search_users(trimmed,
          limit: 20,
          select: @membership_search_user_fields
        )

      user_ids = Enum.map(users, & &1.id)
      checked_in_ids = checked_in_user_ids(session_id, user_ids)
      membership_data = MembershipCache.batch_membership_data_for_users(users)

      Enum.map(users, fn user ->
        {membership, plan_type} = Map.get(membership_data, user.id, {nil, nil})
        active? = Ysc.Accounts.Membership.active?(membership)

        %{
          user: user,
          membership_status: if(active?, do: :active, else: :inactive),
          membership_type: plan_type,
          checked_in?: user.id in checked_in_ids
        }
      end)
    end
  end

  defp checked_in_user_ids(_session_id, []), do: []

  defp checked_in_user_ids(session_id, user_ids) do
    SessionCheckIn
    |> where(
      [sc],
      sc.scan_session_id == ^session_id and sc.user_id in ^user_ids
    )
    |> select([sc], sc.user_id)
    |> Repo.all()
  end

  @doc """
  Subscribe to membership check-in events for a specific session.
  """
  def subscribe_membership_checkin(session_id) do
    Phoenix.PubSub.subscribe(Ysc.PubSub, membership_checkin_topic(session_id))
  end

  @doc """
  Broadcast a membership check-in event to all subscribers for the session.
  """
  def broadcast_membership_checkin(session_id, event) do
    Phoenix.PubSub.broadcast(
      Ysc.PubSub,
      membership_checkin_topic(session_id),
      {__MODULE__, event}
    )
  end

  defp membership_checkin_topic(session_id),
    do: "membership_checkin:session:#{session_id}"

  # --- Helpers ---

  defp get_ticket_for_scan(ticket_id) do
    ticket_id
    |> ticket_for_scan_query()
    |> Repo.one()
  end

  # Same slim ticket/user/registration/tier columns as the desk list, plus
  # sibling tickets and attendee answers so group check-in does not re-SELECT *.
  defp ticket_for_scan_query(ticket_id) do
    Ticket
    |> where([t], t.id == ^ticket_id)
    |> select([t], struct(t, ^@checkin_ticket_fields))
    |> preload(^scan_ticket_preloads())
  end

  defp scan_ticket_preloads do
    sibling_query =
      from(t in Ticket,
        select: struct(t, ^@checkin_ticket_fields),
        preload: [registration: ^checkin_registration_query()]
      )

    order_query =
      from(o in TicketOrder,
        select: struct(o, ^@checkin_ticket_order_fields),
        preload: [tickets: ^sibling_query]
      )

    [
      registration: checkin_registration_query(),
      user: checkin_user_query(),
      ticket_tier: checkin_ticket_tier_query(),
      ticket_order: order_query
    ]
  end

  defp get_member_since(user, membership) do
    cond do
      membership != nil && is_map(membership) &&
          Map.get(membership, :type) == :lifetime ->
        membership.awarded_at

      membership != nil && is_map(membership) &&
          Map.get(membership, :start_date) != nil ->
        membership.start_date

      user.lifetime_membership_awarded_at != nil ->
        user.lifetime_membership_awarded_at

      true ->
        user.inserted_at
    end
  end

  @doc false
  def ci_query_explain_query do
    list_membership_check_ins_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      nil
    )
  end

  @doc false
  def ci_query_explain_membership_checkin_session_query do
    membership_checkin_session_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_membership_check_ins_search_query do
    list_membership_check_ins_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      "Ada"
    )
  end

  @doc false
  def ci_query_explain_client_scan_query do
    client_scan_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.uuid()
    )
  end

  @doc false
  def ci_query_explain_list_scan_records_query do
    list_scan_records_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_scan_records_for_csv_query do
    scan_records_for_csv_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_event_checkin_tickets_query do
    list_event_checkin_tickets_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      nil
    )
  end

  @doc false
  def ci_query_explain_list_event_checkin_tickets_search_query do
    list_event_checkin_tickets_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      "Ada"
    )
  end

  @doc false
  def ci_query_explain_list_sessions_query do
    list_sessions_query([])
  end

  @doc false
  def ci_query_explain_open_check_in_sessions_by_event_id_query do
    open_check_in_sessions_by_event_id_query(
      [Ysc.Ci.QueryExplain.Fixtures.ulid()],
      @event_check_in_session_types
    )
  end

  @doc false
  def ci_query_explain_ticket_for_scan_query do
    ticket_for_scan_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_search_users_for_checkin_query do
    Accounts.search_users_query("ci",
      limit: 20,
      select: @membership_search_user_fields
    )
  end
end
