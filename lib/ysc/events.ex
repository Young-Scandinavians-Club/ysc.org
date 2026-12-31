defmodule Ysc.Events do
  @moduledoc """
  Context module for managing events and tickets.

  Provides functions for creating, updating, and querying events, ticket tiers,
  tickets, and related data.
  """
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Events.Agenda
  alias Ysc.Events.Audit
  alias Ysc.Events.AgendaItem
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.FaqQuestion
  alias Ysc.Events.TicketTier
  alias Ysc.Events.TicketTierTemplates
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Events.TicketReservation
  alias Ysc.Events.EventNotificationSubscription
  alias Ysc.Events.EventUpdate
  alias Ysc.Events.PricingDisplay
  alias Ysc.Accounts.User
  alias Ysc.Avatars.Avatar
  alias Ysc.Media.Image
  alias YscWeb.Authorization
  alias Ysc.Tickets.TicketOrder

  @max_sales_chart_days 120

  # Timezone used to evaluate when an event should leave "upcoming" lists
  # (public events page, kiosk API and admin Upcoming/Past tabs). Events with
  # an explicit end date and time use that moment. Anything else (date-only,
  # end date only, or only a start time) has no known end, so it stays listed
  # through the end of its last calendar day.
  @event_timezone "America/Los_Angeles"

  # Instant the event leaves "upcoming" lists: stated end datetime in Pacific,
  # otherwise midnight after its last calendar day. Compared to `now` as UTC.
  # The CASE is duplicated across Event-first (`[e]`) and named `:event`
  # variants because Ecto forbids interpolating fragment SQL.

  # Whether an event should still be treated as "upcoming": true until it is
  # actually over. A start time alone does not end an event, since we don't
  # know how long it runs, so we only drop it once its last day is over.
  #
  # Binds the first query source (`[e]`). Event-first callers keep using this.
  # Ticket-order joins use `event_upcoming_on_event_dynamic/1` so the CASE
  # runs on the named `:event` source instead of `ticket_orders`.
  @doc false
  def event_upcoming_dynamic(now \\ DateTime.utc_now()) do
    dynamic(
      [e],
      fragment(
        """
        CASE
          WHEN ? IS NOT NULL AND ? IS NOT NULL THEN
            ((?)::date + ?) AT TIME ZONE ?
          ELSE
            (COALESCE(?, ?)::date + INTERVAL '1 day') AT TIME ZONE ?
        END > ?
        """,
        e.end_date,
        e.end_time,
        e.end_date,
        e.end_time,
        ^@event_timezone,
        e.end_date,
        e.start_date,
        ^@event_timezone,
        ^now
      )
    )
  end

  # Inverse of `event_upcoming_dynamic/0`, for the "past events" list.
  @doc false
  def event_past_dynamic(now \\ DateTime.utc_now()) do
    dynamic(
      [e],
      fragment(
        """
        CASE
          WHEN ? IS NOT NULL AND ? IS NOT NULL THEN
            ((?)::date + ?) AT TIME ZONE ?
          ELSE
            (COALESCE(?, ?)::date + INTERVAL '1 day') AT TIME ZONE ?
        END <= ?
        """,
        e.end_date,
        e.end_time,
        e.end_date,
        e.end_time,
        ^@event_timezone,
        e.end_date,
        e.start_date,
        ^@event_timezone,
        ^now
      )
    )
  end

  # Same cutoff as `event_upcoming_dynamic/1`, bound to `as: :event`.
  @doc false
  def event_upcoming_on_event_dynamic(now \\ DateTime.utc_now()) do
    dynamic(
      [event: e],
      fragment(
        """
        CASE
          WHEN ? IS NOT NULL AND ? IS NOT NULL THEN
            ((?)::date + ?) AT TIME ZONE ?
          ELSE
            (COALESCE(?, ?)::date + INTERVAL '1 day') AT TIME ZONE ?
        END > ?
        """,
        e.end_date,
        e.end_time,
        e.end_date,
        e.end_time,
        ^@event_timezone,
        e.end_date,
        e.start_date,
        ^@event_timezone,
        ^now
      )
    )
  end

  # Same cutoff as `event_past_dynamic/1`, bound to `as: :event`.
  @doc false
  def event_past_on_event_dynamic(now \\ DateTime.utc_now()) do
    dynamic(
      [event: e],
      fragment(
        """
        CASE
          WHEN ? IS NOT NULL AND ? IS NOT NULL THEN
            ((?)::date + ?) AT TIME ZONE ?
          ELSE
            (COALESCE(?, ?)::date + INTERVAL '1 day') AT TIME ZONE ?
        END <= ?
        """,
        e.end_date,
        e.end_time,
        e.end_date,
        e.end_time,
        ^@event_timezone,
        e.end_date,
        e.start_date,
        ^@event_timezone,
        ^now
      )
    )
  end

  def subscribe() do
    Phoenix.PubSub.subscribe(Ysc.PubSub, topic())
  end

  @doc """
  Fetch an event by its ID.
  """
  def get_event!(id) do
    Repo.get!(Event, id)
  end

  @doc """
  Fetch an event with its organizer and last editor, as the admin edit page
  shows them.

  Organizer and last editor are name-only (`<.last_edited_by>`). The editor
  form uses `organizer_id` / `updated_by_id`, not the full User row.
  """
  def get_event_with_organizer!(id) do
    id
    |> event_with_organizer_query()
    |> Repo.one!()
  end

  defp event_with_organizer_query(id) do
    from(e in Event,
      where: e.id == ^id,
      preload: [
        organizer: ^admin_editor_user_preload_query(),
        updated_by: ^admin_editor_user_preload_query()
      ]
    )
  end

  # Admin event editor / auto-save broadcast: last-edited line only.
  defp admin_editor_user_preload_query do
    Ysc.Avatars.name_user_preload_query()
  end

  defp admin_editor_user_preloads do
    query = admin_editor_user_preload_query()
    [organizer: query, updated_by: query]
  end

  @check_in_event_fields [:id, :title]

  @doc """
  Fetch an event by ID with only the fields the admin check-in header needs.

  Omits `raw_details` / `rendered_details` (event body HTML) and every other
  column the check-in page never renders.
  """
  def get_event_for_check_in!(id) do
    id
    |> event_for_check_in_query()
    |> Repo.one!()
  end

  defp event_for_check_in_query(id) do
    from(e in Event,
      where: e.id == ^id,
      select: struct(e, ^@check_in_event_fields)
    )
  end

  @doc """
  Fetch an event by its ID, returns nil if not found.
  """
  def get_event(id) do
    Repo.get(Event, id)
  end

  @doc """
  Fetch an event by its reference ID.
  """
  def get_event_by_reference!(reference_id) do
    Repo.get_by!(Event, reference_id: reference_id)
  end

  @doc """
  Fetch an event by its reference ID, returns nil if not found.
  """
  def get_event_by_reference(reference_id) do
    Repo.get_by(Event, reference_id: reference_id)
  end

  @public_event_states [:published, :cancelled]
  @staff_preview_event_states [:draft, :scheduled]

  @doc """
  Returns an event visible on public pages (published or cancelled), or nil.

  Returns `nil` for invalid ULID values (e.g. crawler junk like `"images.php"`)
  instead of raising `Ecto.Query.CastError`.

  Selects `Event.public_page_fields/0` so the event page never TOASTs
  `raw_details` (Trix source) and never loads admin-only columns. The page
  renders `rendered_details`.
  """
  def get_public_event(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} ->
        id
        |> public_event_query()
        |> Repo.one()

      :error ->
        nil
    end
  end

  @doc """
  Returns an event visible on public pages by reference id, or nil.

  See `get_public_event/1` for the column set.
  """
  def get_public_event_by_reference(reference_id) do
    reference_id
    |> public_event_by_reference_query()
    |> Repo.one()
  end

  @doc """
  Returns an event for the public event page.

  Published and cancelled events are visible to everyone. Admins and volunteers may
  also preview draft and scheduled events on the public page layout.
  """
  def get_event_for_page(id, viewer) do
    case get_public_event(id) do
      %Event{} = event ->
        event

      nil ->
        get_staff_preview_event(id, viewer)
    end
  end

  @doc """
  Returns an event by reference id for the public event page.

  See `get_event_for_page/2`.
  """
  def get_event_for_page_by_reference(reference_id, viewer) do
    case get_public_event_by_reference(reference_id) do
      %Event{} = event ->
        event

      nil ->
        get_staff_preview_event_by_reference(reference_id, viewer)
    end
  end

  defp get_staff_preview_event(id, viewer) do
    if Authorization.can?(viewer, :event_read_unpublished) do
      case Ecto.ULID.cast(id) do
        {:ok, id} ->
          id
          |> staff_preview_event_query()
          |> Repo.one()

        :error ->
          nil
      end
    end
  end

  defp get_staff_preview_event_by_reference(reference_id, viewer) do
    if Authorization.can?(viewer, :event_read_unpublished) do
      reference_id
      |> staff_preview_event_by_reference_query()
      |> Repo.one()
    end
  end

  defp public_event_query(id) do
    from(e in Event,
      where: e.id == ^id and e.state in ^@public_event_states,
      select: struct(e, ^Event.public_page_fields())
    )
  end

  # Guest checkout masthead: title only. Omits `raw_details` / `rendered_details`
  # so Postgres does not detoast the event body on a page that never renders it.
  @guest_checkout_event_fields [:id, :title]

  # Guest checkout details + estimate: identity, price, and public-sale
  # eligibility. Skip description (text TOAST), quantity, sale window, and
  # lock_version — BookingLocker re-reads full rows under FOR UPDATE on
  # create, and `selected_tiers_complete?/3` only needs `id` + `event_id`.
  @guest_checkout_tier_fields [
    :id,
    :event_id,
    :name,
    :type,
    :price,
    :sale_audience,
    :member_only,
    :requires_registration,
    :attendee_questions,
    :max_per_buyer
  ]

  @doc """
  Returns a published or cancelled event for guest checkout, or nil.

  Same visibility as `get_public_event/1` (invalid ULIDs return `nil` instead
  of raising). Selects only `id` / `title` — the checkout page never renders
  the event body, location, or admin columns.
  """
  def get_event_for_guest_checkout(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} ->
        id
        |> guest_checkout_event_query()
        |> Repo.one()

      :error ->
        nil
    end
  end

  defp guest_checkout_event_query(id) do
    from(e in Event,
      where: e.id == ^id and e.state in ^@public_event_states,
      select: struct(e, ^@guest_checkout_event_fields)
    )
  end

  defp public_event_by_reference_query(reference_id) do
    from(e in Event,
      where:
        e.reference_id == ^reference_id and e.state in ^@public_event_states,
      select: struct(e, ^Event.public_page_fields())
    )
  end

  defp staff_preview_event_query(id) do
    from(e in Event,
      where: e.id == ^id and e.state in ^@staff_preview_event_states,
      select: struct(e, ^Event.public_page_fields())
    )
  end

  defp staff_preview_event_by_reference_query(reference_id) do
    from(e in Event,
      where:
        e.reference_id == ^reference_id and
          e.state in ^@staff_preview_event_states,
      select: struct(e, ^Event.public_page_fields())
    )
  end

  @doc """
  Loads an event with pricing, ticket tiers, and cover image for TV/Roku poster rendering.

  Selects `Event.summary_fields/0` so poster capture never TOASTs
  `raw_details` / `rendered_details`.
  """
  def get_event_for_tv_poster(id) do
    case id |> event_for_tv_poster_query() |> Repo.one() do
      nil ->
        nil

      %Event{} = event ->
        [event] = put_tv_poster_selling_fast([event])

        [event] =
          [event]
          |> Ysc.Events.EventPricingCache.enrich_events()
          |> put_tv_poster_ticket_count()

        event
    end
  end

  @doc """
  Published events that have not ended yet, enriched for TV poster rendering.

  "Ended" follows the same rule as the public Upcoming list, so a poster leaves
  the cabin TV albums exactly when the event leaves that list.

  Pricing, tiers, counts, and cover images are batch-enriched in one pass
  (not per-event), and the event SELECT omits body HTML.
  """
  def list_tv_poster_events do
    tv_poster_events_query()
    |> Repo.all()
    |> put_tv_poster_selling_fast()
    |> Ysc.Events.EventPricingCache.enrich_events()
    |> put_tv_poster_ticket_count()
  end

  # The pricing cache is shared with the public list, which seeds entries that
  # carry `selling_fast` while other paths seed entries without it. The poster
  # shows a "Selling fast" badge (and hashes it to decide whether to re-upload),
  # so reading it from the cache made the poster flip between the two states.
  # Compute it from the database here and set it on the source events:
  # `EventPricingCache` always prefers the caller's value over a cached one.
  defp put_tv_poster_selling_fast([]), do: []

  defp put_tv_poster_selling_fast(events) do
    selling_fast_ids = selling_fast_event_ids(Enum.map(events, & &1.id))

    Enum.map(events, fn event ->
      Map.put(event, :selling_fast, MapSet.member?(selling_fast_ids, event.id))
    end)
  end

  # The poster's "Almost Full" badge (and so its fingerprint) depends on how
  # many tickets are sold. The enriched `ticket_count` comes from the pricing
  # cache, which is node-local and can lag sales, so two sync runs could
  # fingerprint the same event differently and re-upload an identical poster.
  # Overwrite it with a fresh count after enrichment, like `selling_fast`.
  defp put_tv_poster_ticket_count([]), do: []

  defp put_tv_poster_ticket_count(events) do
    counts =
      batch_count_tickets_sold_excluding_donations(Enum.map(events, & &1.id))

    Enum.map(events, fn event ->
      Map.put(event, :ticket_count, Map.get(counts, event.id, 0))
    end)
  end

  # Same rule as `event_selling_fast?/1` and the public list badge: at least 5
  # confirmed, non-donation tickets sold in the last 3 days.
  defp selling_fast_event_ids_query(event_ids) do
    three_days_ago = DateTime.add(DateTime.utc_now(), -3, :day)

    from(t in Ticket,
      join: tt in TicketTier,
      on: t.ticket_tier_id == tt.id and tt.type != :donation,
      where: t.event_id in ^event_ids,
      where: t.status == :confirmed,
      where: t.inserted_at >= ^three_days_ago,
      group_by: t.event_id,
      having: count(t.id) >= 5,
      select: t.event_id
    )
  end

  defp event_for_tv_poster_query(id) do
    from(e in Event,
      where: e.id == ^id,
      select: struct(e, ^Event.summary_fields())
    )
  end

  defp tv_poster_events_query do
    from(e in Event,
      where: e.state == :published,
      where: ^event_upcoming_dynamic(),
      order_by: [asc: e.start_date, asc: e.start_time],
      select: struct(e, ^Event.summary_fields())
    )
  end

  @doc """
  List all events, optionally with filters.
  """
  def list_events(filters \\ %{}) do
    Event
    |> apply_filters(filters)
    |> Repo.all()
    |> Repo.preload(:organizer)
  end

  def list_events_paginated(params, opts \\ []) do
    case list_events_paginated_base_query(opts)
         |> Flop.validate_and_run(params, for: Event) do
      {:ok, {events, meta}} ->
        events = enrich_events_with_capacity(events)
        {:ok, {events, meta}}

      error ->
        error
    end
  end

  defp list_events_paginated_base_query(opts) do
    opts = normalize_list_events_opts(opts)
    date_from = Keyword.get(opts, :date_from, "")
    date_to = Keyword.get(opts, :date_to, "")
    search_term = Keyword.get(opts, :search_term)
    tab = opts |> Keyword.get(:tab, :all) |> normalize_tab()

    if search_term in [nil, ""] do
      Event
      |> where([e], e.state not in ["deleted"])
      |> maybe_filter_tab(tab)
      |> maybe_filter_start_date_from(date_from)
      |> maybe_filter_start_date_to(date_to)
      |> join(:left, [e], u in assoc(e, :organizer), as: :organizer)
      |> select_event_summary()
      |> preload_admin_event_organizer()
    else
      fuzzy_search_event(search_term)
      |> maybe_filter_tab(tab)
      |> maybe_filter_start_date_from(date_from)
      |> maybe_filter_start_date_to(date_to)
    end
  end

  defp maybe_filter_tab(query, :upcoming) do
    query
    |> where([e], e.state not in ["draft"])
    |> where(^event_upcoming_dynamic())
  end

  defp maybe_filter_tab(query, :drafts) do
    where(query, [e], e.state == "draft")
  end

  defp maybe_filter_tab(query, :past) do
    query
    |> where([e], e.state not in ["draft"])
    |> where(^event_past_dynamic())
  end

  defp maybe_filter_tab(query, _), do: query

  @known_tabs ~w(upcoming drafts past all)
  defp normalize_tab(tab) when is_atom(tab), do: tab

  defp normalize_tab(tab) when is_binary(tab) and tab in @known_tabs,
    do: String.to_existing_atom(tab)

  defp normalize_tab(_), do: :all

  defp enrich_events_with_capacity([]), do: []

  defp enrich_events_with_capacity(events) do
    event_ids = Enum.map(events, & &1.id)
    ticket_tiers_by_event = batch_load_ticket_tiers(event_ids)

    registrations_by_event =
      batch_count_tickets_sold_excluding_donations(event_ids)

    Enum.map(events, fn event ->
      enrich_single_event_capacity(
        event,
        ticket_tiers_by_event,
        registrations_by_event
      )
    end)
  end

  defp enrich_single_event_capacity(
         %Event{} = event,
         ticket_tiers_by_event,
         registrations_by_event
       ) do
    tiers = Map.get(ticket_tiers_by_event, event.id, [])
    registrations = Map.get(registrations_by_event, event.id, 0)

    event_for_capacity = %Event{event | ticket_tiers: tiers}
    capacity = calculate_event_capacity(event_for_capacity)

    %Event{
      event
      | capacity_info: %{registrations: registrations, capacity: capacity}
    }
  end

  defp calculate_event_capacity(event) do
    event_capacity = event.max_attendees

    # Get non-donation ticket tiers
    non_donation_tiers =
      Enum.reject(event.ticket_tiers || [], fn tier ->
        tier.type == :donation or tier.type == "donation"
      end)

    # Calculate sum of tier capacities
    tier_capacity = calculate_tier_capacity_sum(non_donation_tiers)

    # Determine actual capacity
    case {event_capacity, tier_capacity} do
      {nil, :unlimited} -> :unlimited
      {nil, tier_cap} -> tier_cap
      {event_cap, :unlimited} -> event_cap
      {event_cap, tier_cap} -> min(event_cap, tier_cap)
    end
  end

  defp calculate_tier_capacity_sum([]), do: :unlimited

  defp calculate_tier_capacity_sum(tiers) do
    # If any tier is unlimited (nil or 0 quantity), the event has unlimited capacity
    # Otherwise, sum up all tier quantities
    has_unlimited =
      Enum.any?(tiers, fn tier ->
        tier.quantity == nil or tier.quantity == 0
      end)

    if has_unlimited do
      :unlimited
    else
      Enum.reduce(tiers, 0, fn tier, acc ->
        acc + (tier.quantity || 0)
      end)
    end
  end

  defp normalize_list_events_opts(search_term)
       when is_binary(search_term) or is_nil(search_term),
       do: [search_term: search_term]

  defp normalize_list_events_opts(opts) when is_list(opts), do: opts

  defp maybe_filter_start_date_from(query, ""), do: query

  defp maybe_filter_start_date_from(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
        where(query, [e], e.start_date >= ^datetime)

      _ ->
        query
    end
  end

  defp maybe_filter_start_date_to(query, ""), do: query

  defp maybe_filter_start_date_to(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[23:59:59], "Etc/UTC")
        where(query, [e], e.start_date <= ^datetime)

      _ ->
        query
    end
  end

  defp fuzzy_search_event(search_term) do
    search_like = "%" <> Ysc.Text.escape_like(search_term) <> "%"

    from(e in Event,
      left_join: u in assoc(e, :organizer),
      as: :organizer,
      where:
        e.state not in ["deleted"] and
          (fragment("SIMILARITY(?, ?) > 0.2", e.title, ^search_term) or
             ilike(e.title, ^search_like) or
             ilike(coalesce(e.description, ""), ^search_like) or
             ilike(coalesce(e.reference_id, ""), ^search_like) or
             (not is_nil(u.id) and
                (fragment("SIMILARITY(?, ?) > 0.2", u.first_name, ^search_term) or
                   fragment("SIMILARITY(?, ?) > 0.2", u.last_name, ^search_term) or
                   ilike(u.first_name, ^search_like) or
                   ilike(u.last_name, ^search_like)))),
      select: struct(e, ^Event.summary_fields()),
      preload: [organizer: ^admin_event_organizer_preload_query()]
    )
  end

  defp preload_admin_event_organizer(query) do
    preload(query, organizer: ^admin_event_organizer_preload_query())
  end

  # Admin events table renders the organizer as `<.admin_user_chip>`; the slim
  # chip query omits hashed_password, board_bio, and other unused columns.
  defp admin_event_organizer_preload_query do
    Ysc.Avatars.chip_user_preload_query()
  end

  defp select_event_summary(query) do
    select(query, [e], struct(e, ^Event.summary_fields()))
  end

  @doc """
  Insert a new event into the database.
  """
  def create_event(attrs \\ %{}) do
    organizer_id =
      Map.get(attrs, :organizer_id) || Map.get(attrs, "organizer_id")

    event_changeset =
      %Event{}
      |> Event.changeset(attrs)
      |> maybe_put_updated_by(organizer_id)

    # Retry the whole Multi after a unique-constraint rollback. Retrying
    # inside the open transaction (insert_with_reference_retry in Multi.run)
    # hits PostgreSQL 25P02: the failed insert aborts the savepoint.
    insert_event_retrying_reference_id(event_changeset, organizer_id, 5)
  end

  defp insert_event_retrying_reference_id(event_changeset, organizer_id, 0) do
    case Repo.transaction(event_insert_multi(event_changeset, organizer_id)) do
      {:ok, %{event: event}} ->
        finalize_created_event(event)

      {:error, :event, changeset, _} ->
        {:error, changeset}

      {:error, step, error, _} when step in [:add_host, :audit] ->
        {:error, error}
    end
  end

  defp insert_event_retrying_reference_id(
         event_changeset,
         organizer_id,
         attempts
       )
       when attempts > 0 do
    case Repo.transaction(event_insert_multi(event_changeset, organizer_id)) do
      {:ok, %{event: event}} ->
        finalize_created_event(event)

      {:error, :event, changeset, _} ->
        if reference_id_unique_constraint?(changeset) do
          new_changeset =
            changeset
            |> clear_reference_id_error()
            |> Event.put_new_reference_id()

          insert_event_retrying_reference_id(
            new_changeset,
            organizer_id,
            attempts - 1
          )
        else
          {:error, changeset}
        end

      {:error, step, error, _} when step in [:add_host, :audit] ->
        {:error, error}
    end
  end

  # Ecto.Multi opacity vs MapSet triggers Dialyzer call_without_opaque (same
  # pattern as other Multi helpers). create_event used to carry this
  # suppression when Multi.insert lived there; the retry helper moved it.
  @dialyzer {:nowarn_function, event_insert_multi: 2}
  defp event_insert_multi(event_changeset, organizer_id) do
    multi =
      Ecto.Multi.new()
      |> Ecto.Multi.insert(:event, event_changeset)
      |> Ecto.Multi.run(:audit, fn repo, %{event: event} ->
        Audit.record(repo, :created, event, actor_id: organizer_id)
      end)

    if organizer_id do
      Ecto.Multi.run(multi, :add_host, fn repo, %{event: event} ->
        case repo.get(User, organizer_id) do
          nil ->
            {:ok, nil}

          organizer ->
            event
            |> repo.preload(:hosts)
            |> Ecto.Changeset.change()
            |> Ecto.Changeset.put_assoc(:hosts, [organizer])
            |> repo.update()
        end
      end)
    else
      multi
    end
  end

  defp finalize_created_event(event) do
    maybe_invalidate_event_caches(event)
    broadcast(%Ysc.MessagePassingEvents.EventAdded{event: event})
    {:ok, event}
  end

  defp reference_id_unique_constraint?(changeset) do
    Enum.any?(changeset.errors, fn
      {:reference_id, {_, opts}} when is_list(opts) ->
        Keyword.get(opts, :constraint) == :unique

      _ ->
        false
    end)
  end

  defp clear_reference_id_error(changeset) do
    new_errors = Keyword.delete(changeset.errors, :reference_id)
    %{changeset | errors: new_errors, valid?: new_errors == []}
  end

  # Event page "Who's going" chips and host pills: name, country for default
  # avatars, and current avatar thumbs. Omits password hashes, bios, Stripe
  # ids, and email the cards never render.
  @event_card_user_fields [
    :id,
    :first_name,
    :last_name,
    :most_connected_country,
    :current_avatar_id
  ]
  @event_card_avatar_fields [
    :id,
    :user_id,
    :processing_state,
    :thumb_path,
    :profile_path,
    :large_path
  ]

  @doc """
  List hosts for an event, preloaded from the join table.
  """
  def list_event_hosts(%Event{} = event) do
    event
    |> Repo.preload(hosts: event_card_user_preload_query())
    |> then(& &1.hosts)
  end

  @doc """
  List hosts for an event by event_id, without needing a full Event struct.
  """
  def list_event_hosts_by_event_id(event_id) do
    event_id
    |> list_event_hosts_by_event_id_query()
    |> Repo.all()
  end

  @doc """
  Add a user as a host of an event. Silently succeeds if already a host.
  Uses force-reload and optimistic locking to prevent lost concurrent updates.
  """
  def add_event_host(%Event{} = event, %User{} = user) do
    event = Repo.get!(Event, event.id) |> Repo.preload(:hosts, force: true)
    hosts = Enum.uniq_by([user | event.hosts], & &1.id)

    result =
      event
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.optimistic_lock(:lock_version)
      |> Ecto.Changeset.put_assoc(:hosts, hosts)
      |> Repo.update()

    case result do
      {:ok, updated_event} ->
        broadcast(%Ysc.MessagePassingEvents.EventHostsUpdated{
          event_id: updated_event.id
        })

        {:ok, updated_event}

      error ->
        error
    end
  end

  @doc """
  Remove a user from the hosts of an event.
  Uses force-reload and optimistic locking to prevent lost concurrent updates.
  """
  def remove_event_host(%Event{} = event, user_id) do
    event = Repo.get!(Event, event.id) |> Repo.preload(:hosts, force: true)
    hosts = Enum.reject(event.hosts, &(&1.id == user_id))

    result =
      event
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.optimistic_lock(:lock_version)
      |> Ecto.Changeset.put_assoc(:hosts, hosts)
      |> Repo.update()

    case result do
      {:ok, updated_event} ->
        broadcast(%Ysc.MessagePassingEvents.EventHostsUpdated{
          event_id: updated_event.id
        })

        {:ok, updated_event}

      error ->
        error
    end
  end

  @doc """
  Deep-copy an event as a new draft, including agendas (with items), ticket tiers, and FAQ questions.
  The new event is unpublished (state: :draft), owned by `organizer_id` (the user performing the
  copy). No tickets are copied.

  ## Options

    * `:actor` - who is copying: a `%User{}` or `:system`. Ticket tiers are only
      copied when the actor may create ticket tiers (`:ticket_tier_create`), so
      volunteers never receive copied tiers (Finding 55): Copy Event would
      otherwise mint Free / $0 / donation inventory and bypass the ticket-tier
      create gates. With no actor, tiers are not copied.
    * `:copy_ticket_tiers` - when `false`, skip ticket tiers even when the actor
      may copy them. Defaults to `true`.

  Returns `{:ok, new_event}` or `{:error, reason}`.
  """
  def copy_event(%Event{} = event, organizer_id, opts \\ []) do
    event =
      Repo.preload(event, [
        :ticket_tiers,
        :faq_questions,
        agendas: :agenda_items
      ])

    event_attrs = %{
      state: :draft,
      published_at: nil,
      publish_at: nil,
      organizer_id: organizer_id,
      title: "Copy of #{event.title}",
      description: event.description,
      max_attendees: event.max_attendees,
      unlimited_capacity:
        event.max_attendees == nil or event.max_attendees == 0,
      age_restriction: event.age_restriction,
      raw_details: event.raw_details,
      rendered_details: event.rendered_details,
      image_id: event.image_id,
      location_name: event.location_name,
      address: event.address,
      latitude: event.latitude,
      longitude: event.longitude,
      place_id: event.place_id,
      partiful_link: event.partiful_link,
      external_ticket_url: event.external_ticket_url,
      external_organizer: event.external_organizer,
      tickets_tbd: event.tickets_tbd,
      start_date: event.start_date,
      start_time: event.start_time,
      end_date: event.end_date,
      end_time: event.end_time
    }

    result =
      Repo.transaction(fn ->
        case %Event{}
             |> Event.changeset(event_attrs)
             |> Audit.audited_insert(actor_id: organizer_id) do
          {:ok, new_event} ->
            Enum.each(event.agendas || [], fn agenda ->
              agenda_cs =
                %Agenda{event_id: new_event.id}
                |> Agenda.changeset(%{title: agenda.title})
                |> Ecto.Changeset.put_change(:position, agenda.position || 0)

              {:ok, new_agenda} = Repo.insert(agenda_cs)

              Enum.each(agenda.agenda_items || [], fn item ->
                item_cs =
                  %AgendaItem{agenda_id: new_agenda.id}
                  |> AgendaItem.changeset(%{
                    title: item.title,
                    description: item.description,
                    start_time: item.start_time,
                    end_time: item.end_time
                  })
                  |> Ecto.Changeset.put_change(:position, item.position || 0)

                Repo.insert!(item_cs)
              end)
            end)

            if copy_ticket_tiers?(opts) do
              Enum.each(event.ticket_tiers || [], fn tier ->
                tier_attrs = %{
                  event_id: new_event.id,
                  name: tier.name,
                  description: tier.description,
                  type: tier.type,
                  price: tier.price,
                  quantity: tier.quantity,
                  unlimited_quantity:
                    tier.quantity == nil or tier.quantity == 0,
                  requires_registration: tier.requires_registration,
                  sale_audience: tier.sale_audience,
                  attendee_questions: duplicate_attendee_questions(tier),
                  start_date: tier.start_date,
                  end_date: tier.end_date
                }

                {:ok, _tier} =
                  %TicketTier{}
                  |> TicketTier.changeset(tier_attrs)
                  |> Audit.audited_insert(actor_id: organizer_id)
              end)
            end

            Enum.each(event.faq_questions || [], fn faq ->
              %FaqQuestion{}
              |> Ecto.Changeset.change(%{
                event_id: new_event.id,
                question: faq.question,
                answer: faq.answer
              })
              |> Repo.insert!()
            end)

            new_event

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, new_event} ->
        maybe_invalidate_event_caches(new_event)
        broadcast(%Ysc.MessagePassingEvents.EventAdded{event: new_event})
        {:ok, new_event}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Finding 55: volunteers must not mint ticket inventory via Copy Event.
  # Question ids only need to be unique within a tier, so the copies keep them.
  defp duplicate_attendee_questions(tier) do
    Enum.map(tier.attendee_questions || [], fn q ->
      %{
        "id" => q.id,
        "label" => q.label,
        "help_text" => q.help_text,
        "type" => to_string(q.type),
        "required" => q.required,
        "options_text" => Enum.join(q.options || [], "\n"),
        "min" => q.min,
        "max" => q.max,
        "prefill" => q.prefill && to_string(q.prefill)
      }
    end)
  end

  defp copy_ticket_tiers?(opts) when is_list(opts) do
    Authorization.authorize(Keyword.get(opts, :actor), :ticket_tier_create) ==
      :ok and Keyword.get(opts, :copy_ticket_tiers, true)
  end

  @doc """
  Update an existing event with new attributes.

  Options: `:actor_id` / `:actor` - who is making the change, for the audit log.
  """
  def update_event(%Event{} = event, attrs, opts \\ []) do
    event
    |> Event.changeset(attrs)
    |> Audit.audited_update(opts)
    |> finalize_event_update(event)
  end

  @doc """
  Updates editorial event fields from the admin editor (auto-save / validate).

  Ignores mass-assigned publish controls (`state`, `published_at`, `publish_at`,
  `organizer_id`). Use `publish_event/1`, `unpublish_event/1`, and similar for
  lifecycle transitions.

  Options:
  - `:updated_by_id` — user id to record as the last editor.
  - `:actor` — the staff user to record in the audit log. Pass it when an admin
    is impersonating a member, so the log names the admin and not the member.
    Defaults to `:updated_by_id`.
  """
  def update_event_editor(%Event{} = event, attrs, opts \\ []) do
    event
    |> Event.editor_changeset(attrs)
    |> maybe_put_updated_by(Keyword.get(opts, :updated_by_id))
    |> Audit.audited_update(
      actor_id: Audit.actor_id(opts) || Keyword.get(opts, :updated_by_id),
      stale_error_field: :lock_version
    )
    |> finalize_event_update(event)
  end

  defp maybe_put_updated_by(changeset, nil), do: changeset

  defp maybe_put_updated_by(changeset, user_id),
    do: Ecto.Changeset.put_change(changeset, :updated_by_id, user_id)

  defp finalize_event_update(result, previous) do
    case result do
      {:ok, event} ->
        update_waitlist(event, previous)
        event = Repo.preload(event, admin_editor_user_preloads())
        invalidate_event_caches()
        broadcast(%Ysc.MessagePassingEvents.EventUpdated{event: event})
        maybe_reschedule_event_photo_reminder(event)
        maybe_reschedule_event_notification(event)
        {:ok, event}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # Only fields the waitlist depends on; the editor saves on every keystroke.
  @waitlist_event_fields [
    :waitlist_enabled,
    :state,
    :start_date,
    :start_time,
    :max_attendees
  ]

  defp update_waitlist(event, previous) do
    if Map.take(event, @waitlist_event_fields) !=
         Map.take(previous, @waitlist_event_fields) do
      if event.max_attendees != previous.max_attendees,
        do: Ysc.Waitlist.seats_freed(event.id)

      Ysc.Waitlist.event_changed(event.id)
    end
  end

  @doc """
  Soft-deletes a draft or scheduled event.

  Published and cancelled events must be cancelled / left cancelled rather than
  deleted, so ticket holders keep a public status page. Matches the admin help
  copy and the events-list delete affordance.

  Pass `actor:` (a `%User{}`, or `:system` for internal callers). Drafts need
  `:event_delete_draft` (admin and volunteer); scheduled events need
  `:event_delete` (admin). With no actor the call is refused.

  Finding 59: refuse published/cancelled deletes so volunteers cannot wipe
  another organizer's live event (and sold tickets).

  Finding 74: refuse scheduled deletes for non-admins. Scheduled events are
  already queued to go live (`EventPublishWorker`); wiping them is the same
  class of sabotage as deleting a published event, just before the publish
  job runs.
  """
  def delete_event(%Event{} = event, opts \\ []) do
    cond do
      event.state == :draft ->
        with :ok <- authorize_event(:event_delete_draft, event, opts) do
          do_soft_delete_event(event, opts)
        end

      event.state == :scheduled ->
        with :ok <- authorize_event(:event_delete, event, opts) do
          do_soft_delete_event(event, opts)
        end

      true ->
        {:error, :invalid_state}
    end
  end

  defp do_soft_delete_event(%Event{} = event, opts) do
    event
    |> Event.changeset(%{state: :deleted, published_at: nil})
    |> Audit.audited_update(opts)
    |> case do
      {:ok, event} ->
        invalidate_event_caches()
        broadcast(%Ysc.MessagePassingEvents.EventDeleted{event: event})
        {:ok, event}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Count the number of published events.
  """
  def count_published_events do
    Event
    |> where(state: "published")
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Count the number of upcoming events without loading all event data.
  """
  def count_upcoming_events do
    Ysc.Events.EventListCache.count_upcoming_events()
  end

  def count_upcoming_events_from_db do
    from(e in Event,
      where: ^event_upcoming_dynamic(),
      where: e.state in [:published, :cancelled]
    )
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Check if there are more past events beyond a given limit without loading full event data.
  Uses a simple count query to avoid loading associations.
  """
  def has_more_past_events?(limit) do
    # Count events and check if there are more than the limit
    from(e in Event,
      where: ^event_past_dynamic(),
      where: e.state in [:published, :cancelled],
      select: count(e.id)
    )
    |> Repo.one() > limit
  end

  @doc """
  Fetch events with upcoming start dates, optionally limited.
  Optimized to batch load ticket tiers and ticket counts to avoid N+1 queries.
  """
  def list_upcoming_events(limit \\ 50) do
    Ysc.Events.EventListCache.list_upcoming_events(limit)
  end

  def list_upcoming_events_from_db(limit \\ 50) do
    limit
    |> events_list_query(:upcoming)
    |> Repo.all()
    |> add_pricing_info_batch()
  end

  @doc """
  Upcoming published/cancelled events for the Atom feed.

  Selects only feed fields, including `rendered_details` for entry HTML.
  Does not join tickets or load pricing/images — those are unused by the feed
  and would otherwise share the public list cache's TOAST-heavy payload.
  """
  def list_upcoming_events_for_feed(limit \\ 50) do
    limit
    |> upcoming_events_feed_query()
    |> Repo.all()
  end

  @doc """
  Paginated list of upcoming published/cancelled events for the mobile API.

  Accepts a map with optional keys:
    - "page"      – 1-based page number (default 1)
    - "page_size" – records per page (default 20, max 100)

  `opts`:
    - `:require_payable_tier` – when `true`, only includes events that have
      at least one `:paid` or `:donation` ticket tier (excludes events with
      no ticket tiers yet, or only `:free` ones). Used by the admin/volunteer
      mobile app's event list, which only cares about events it might need to
      take a payment for; the kiosk API leaves this off to show everything.
    - `:through_event_day` – when `true`, an event stays in the list through
      the last calendar day it runs (Pacific), instead of dropping off at
      midnight on its start date. Used by the mobile app so volunteers can
      still check people in and sell tickets on the day of the event.

  Returns `{events, meta}` where meta contains pagination details and each
  event is enriched with pricing_info, ticket_tiers, ticket_count, and image
  (same shape as `list_upcoming_events/1`).
  """
  def list_upcoming_events_paginated(params \\ %{}, opts \\ []) do
    page = parse_page_param(params, "page", 1)
    page_size = parse_page_param(params, "page_size", 20) |> min(100)
    offset = (page - 1) * page_size
    require_payable_tier? = Keyword.get(opts, :require_payable_tier, false)
    through_event_day? = Keyword.get(opts, :through_event_day, false)

    total_count =
      upcoming_events_paginated_count_query(
        require_payable_tier?,
        through_event_day?
      )
      |> Repo.one()

    events =
      upcoming_events_paginated_query(
        page_size,
        offset,
        require_payable_tier?,
        through_event_day?
      )
      |> Repo.all()
      |> add_pricing_info_batch()

    total_pages = ceil(total_count / page_size)

    meta = %{
      page: page,
      page_size: page_size,
      total_count: total_count,
      total_pages: total_pages,
      has_next_page: page < total_pages,
      has_prev_page: page > 1
    }

    {events, meta}
  end

  # `start_date`/`end_date` are Pacific calendar days stored as midnight UTC,
  # so a plain `start_date > now` stops matching at 00:00 on the event day.
  # With `through_event_day?` (mobile app) we keep the event until its last
  # calendar day (end date, falling back to start date) is over in Pacific,
  # even if its stated end time has passed, since volunteers still sell and
  # check in late arrivals. Otherwise we use the shared "actually over" rule.
  defp paginated_still_listed_dynamic(true) do
    today = DateTime.now!(@event_timezone) |> DateTime.to_date()

    dynamic(
      [event: e],
      fragment(
        "COALESCE(?, ?)::date >= ?",
        e.end_date,
        e.start_date,
        type(^today, :date)
      )
    )
  end

  # Default (kiosk/website): listed until the event is actually over.
  # The paginated query binds `as: :event`, so use the named dynamic.
  defp paginated_still_listed_dynamic(false),
    do: event_upcoming_on_event_dynamic()

  defp upcoming_events_paginated_count_query(
         require_payable_tier?,
         through_event_day?
       ) do
    from(e in Event, as: :event)
    |> where(^paginated_still_listed_dynamic(through_event_day?))
    |> where([e], e.state in [:published, :cancelled])
    |> maybe_require_payable_tier(require_payable_tier?)
    |> select([e], count(e.id))
  end

  # List payload for the kiosk/app APIs — omit unused columns such as
  # raw_details/rendered_details (event body HTML). The Atom feed uses
  # `list_upcoming_events_for_feed/1` instead of the public list cache.
  defp upcoming_events_paginated_query(
         page_size,
         offset,
         require_payable_tier?,
         through_event_day?
       ) do
    now = DateTime.utc_now()
    three_days_ago = DateTime.add(now, -3, :day)

    from(e in Event,
      as: :event,
      where: ^paginated_still_listed_dynamic(through_event_day?),
      where: e.state in [:published, :cancelled],
      left_join: t in Ticket,
      on:
        t.event_id == e.id and t.status == :confirmed and
          t.inserted_at >= ^three_days_ago,
      left_join: tt in TicketTier,
      on: t.ticket_tier_id == tt.id and tt.type != :donation,
      group_by: e.id,
      select: %{
        id: e.id,
        reference_id: e.reference_id,
        state: e.state,
        title: e.title,
        description: e.description,
        max_attendees: e.max_attendees,
        age_restriction: e.age_restriction,
        image_id: e.image_id,
        start_date: e.start_date,
        start_time: e.start_time,
        end_date: e.end_date,
        end_time: e.end_time,
        location_name: e.location_name,
        address: e.address,
        latitude: e.latitude,
        longitude: e.longitude,
        partiful_link: e.partiful_link,
        external_ticket_url: e.external_ticket_url,
        external_organizer: e.external_organizer,
        tickets_tbd: e.tickets_tbd,
        recent_tickets_count: count(t.id),
        selling_fast: fragment("count(?) >= 5", t.id)
      },
      order_by: [
        asc: fragment("CASE WHEN ? = 'cancelled' THEN 1 ELSE 0 END", e.state),
        asc: e.start_date,
        asc: e.start_time
      ],
      limit: ^page_size,
      offset: ^offset
    )
    |> maybe_require_payable_tier(require_payable_tier?)
  end

  defp maybe_require_payable_tier(query, false), do: query

  defp maybe_require_payable_tier(query, true) do
    where(
      query,
      [event: e],
      exists(
        from(tt in TicketTier,
          where:
            tt.event_id == parent_as(:event).id and
              tt.type in [:paid, :donation]
        )
      )
    )
  end

  defp parse_page_param(params, key, default) do
    case Map.get(params, key) do
      nil ->
        default

      val when is_integer(val) ->
        max(val, 1)

      val when is_binary(val) ->
        case Integer.parse(val) do
          {n, ""} -> max(n, 1)
          _ -> default
        end

      _ ->
        default
    end
  end

  @doc false
  def upcoming_events_with_preload_query(limit \\ 36) do
    from(e in Event,
      where: ^event_upcoming_dynamic(),
      where: e.state in [:published, :cancelled],
      order_by: [
        asc: fragment("CASE WHEN ? = 'cancelled' THEN 1 ELSE 0 END", e.state),
        asc: e.start_date,
        asc: e.start_time
      ],
      limit: ^limit
    )
  end

  @doc """
  Fetch upcoming events as full Event structs with given preloads.

  Use for admin pickers (e.g. newsletter) where full structs and cover_image are needed.
  Events stay listed until they are actually over (end date/time, or the day
  after the start date when no end is set), not just until they start.
  Single query + preload, no N+1.
  """
  def list_upcoming_events_with_preload(limit \\ 36, preloads \\ [:cover_image]) do
    limit
    |> upcoming_events_with_preload_query()
    |> Repo.all()
    |> Repo.preload(slim_event_preloads(preloads))
  end

  @doc """
  Fetch past events (events that have already occurred), optionally limited.
  Optimized to batch load ticket tiers and ticket counts to avoid N+1 queries.
  """
  def list_past_events(limit \\ 20) do
    Ysc.Events.EventListCache.list_past_events(limit)
  end

  def list_past_events_from_db(limit \\ 20) do
    limit
    |> events_list_query(:past)
    |> Repo.all()
    |> add_pricing_info_batch()
  end

  @doc """
  List events that are upcoming or occurred in the last 3 months.
  This is useful for expense reports to help users associate expenses with events.
  Events are ordered with upcoming events first (ascending by start_date),
  followed by past events (descending by start_date, most recent first).
  """
  def list_recent_and_upcoming_events do
    now = DateTime.utc_now()

    events = Repo.all(recent_and_upcoming_events_query())

    # Sort: upcoming events first (ascending), then past events (descending)
    {upcoming, past} =
      Enum.split_with(events, &(DateTime.compare(&1.start_date, now) == :gt))

    upcoming_sorted = Enum.sort_by(upcoming, & &1.start_date, {:asc, DateTime})
    past_sorted = Enum.sort_by(past, & &1.start_date, {:desc, DateTime})

    upcoming_sorted ++ past_sorted
  end

  # Public event cards (home, /events, EventListCache). Omits `raw_details` /
  # `rendered_details` so list/cache payloads do not pull event-body HTML.
  # Also omits admin-only columns (`publish_at`, `organizer_id`, `place_id`,
  # `lock_version`, `age_restriction`, `show_participants`, `updated_at`) that
  # cards never read. Keep `published_at` / `inserted_at` for "Just Added"
  # badges, lat/lng + `partiful_link` because EventPricingCache overlays this
  # payload onto the public event page on a cache hit.
  defp events_list_query(limit, timeframe) do
    three_days_ago = DateTime.add(DateTime.utc_now(), -3, :day)

    query =
      Event
      |> events_list_timeframe_where(timeframe)
      |> where([e], e.state in [:published, :cancelled])
      |> join(:left, [e], t in Ticket,
        on:
          t.event_id == e.id and t.status == :confirmed and
            t.inserted_at >= ^three_days_ago
      )
      |> join(:left, [e, t], tt in TicketTier,
        on: t.ticket_tier_id == tt.id and tt.type != :donation
      )
      |> group_by([e], e.id)
      |> select([e, t], %{
        id: e.id,
        reference_id: e.reference_id,
        state: e.state,
        published_at: e.published_at,
        title: e.title,
        description: e.description,
        max_attendees: e.max_attendees,
        image_id: e.image_id,
        start_date: e.start_date,
        start_time: e.start_time,
        end_date: e.end_date,
        end_time: e.end_time,
        location_name: e.location_name,
        address: e.address,
        latitude: e.latitude,
        longitude: e.longitude,
        partiful_link: e.partiful_link,
        external_ticket_url: e.external_ticket_url,
        external_organizer: e.external_organizer,
        tickets_tbd: e.tickets_tbd,
        inserted_at: e.inserted_at,
        recent_tickets_count: count(t.id),
        selling_fast: fragment("count(?) >= 5", t.id)
      })
      |> limit(^limit)

    events_list_timeframe_order(query, timeframe)
  end

  defp events_list_timeframe_where(query, :upcoming) do
    where(query, ^event_upcoming_dynamic())
  end

  defp events_list_timeframe_where(query, :past) do
    where(query, ^event_past_dynamic())
  end

  defp events_list_timeframe_order(query, :upcoming) do
    order_by(query, [e],
      asc: fragment("CASE WHEN ? = 'cancelled' THEN 1 ELSE 0 END", e.state),
      asc: e.start_date,
      asc: e.start_time
    )
  end

  defp events_list_timeframe_order(query, :past) do
    order_by(query, [e], desc: e.start_date, desc: e.start_time)
  end

  defp upcoming_events_feed_query(limit) do
    from(e in Event,
      where: ^event_upcoming_dynamic(),
      where: e.state in [:published, :cancelled],
      select: %{
        id: e.id,
        title: e.title,
        description: e.description,
        rendered_details: e.rendered_details,
        updated_at: e.updated_at,
        published_at: e.published_at,
        start_date: e.start_date
      },
      order_by: [
        asc: fragment("CASE WHEN ? = 'cancelled' THEN 1 ELSE 0 END", e.state),
        asc: e.start_date,
        asc: e.start_time
      ],
      limit: ^limit
    )
  end

  defp recent_and_upcoming_events_query do
    now = DateTime.utc_now()
    three_months_ago = DateTime.add(now, -90, :day)

    from(e in Event,
      where: e.state in [:published, :cancelled],
      where:
        (e.start_date >= ^three_months_ago and e.start_date <= ^now) or
          e.start_date > ^now,
      select: struct(e, ^Event.summary_fields()),
      limit: 100
    )
  end

  # Batch load pricing info for all events to avoid N+1 queries
  defp add_pricing_info_batch(events) when is_list(events) do
    Ysc.Events.EventPricingCache.enrich_events(events)
  end

  @doc false
  def enrich_single_event_with_pricing_from_db(event) do
    [enriched] = enrich_events_with_pricing_info([event])
    enriched
  end

  @doc false
  def enrich_events_with_pricing_from_db(events) when is_list(events) do
    enrich_events_with_pricing_info(events)
  end

  defp enrich_events_with_pricing_info(events) do
    # Externally ticketed events never sell on ysc.org (`PricingDisplay`
    # returns "External Tickets" without reading tiers), so skip the
    # grouped ticket-tier / sold-count queries. Cover images still load.
    internally_ticketed_ids = internally_ticketed_event_ids(events)

    ticket_tiers_by_event = batch_load_ticket_tiers(internally_ticketed_ids)
    ticket_counts_by_event = batch_load_ticket_counts(internally_ticketed_ids)

    # Batch load images for all events (extract unique image_ids)
    image_ids =
      events
      |> Enum.map(& &1.image_id)
      |> Enum.filter(&(&1 != nil))
      |> Enum.uniq()

    images_by_id = batch_load_images(image_ids)

    # Add pricing info, ticket counts, and images to each event
    Enum.map(events, fn event ->
      enrich_event_with_data(
        event,
        ticket_tiers_by_event,
        ticket_counts_by_event,
        images_by_id
      )
    end)
  end

  defp enrich_event_with_data(
         event,
         ticket_tiers_by_event,
         ticket_counts_by_event,
         images_by_id
       ) do
    ticket_tiers = Map.get(ticket_tiers_by_event, event.id, [])
    ticket_count = Map.get(ticket_counts_by_event, event.id, 0)

    pricing_info = PricingDisplay.pricing_info(event, ticket_tiers)

    image = get_event_image(event, images_by_id)

    event
    |> Map.put(:pricing_info, pricing_info)
    |> Map.put(:ticket_tiers, ticket_tiers)
    |> Map.put(:ticket_count, ticket_count)
    |> Map.put(:image, image)
    |> Map.put(:cover_image, image)
  end

  defp get_event_image(event, images_by_id) do
    if event.image_id do
      Map.get(images_by_id, event.image_id)
    else
      nil
    end
  end

  defp internally_ticketed_event_ids(events) do
    Enum.flat_map(events, fn event ->
      if Event.external_ticketing?(event), do: [], else: [event.id]
    end)
  end

  # Home /events / event-page enrich, signed-in ticket cards, and admin
  # pickers only need display paths. Skipping `upload_data` (uploader JSON)
  # and `content_hash` keeps those off EventPricingCache entries.
  @cover_image_fields [
    :id,
    :title,
    :alt_text,
    :optimized_image_path,
    :raw_image_path,
    :thumbnail_path,
    :blur_hash,
    :width,
    :height
  ]

  defp cover_image_query do
    from(i in Image, select: struct(i, ^@cover_image_fields))
  end

  defp cover_images_query(image_ids) do
    from(i in Image,
      where: i.id in ^image_ids,
      select: struct(i, ^@cover_image_fields)
    )
  end

  defp slim_event_preloads(preloads) when is_list(preloads) do
    Enum.map(preloads, fn
      :cover_image -> {:cover_image, cover_image_query()}
      other -> other
    end)
  end

  # Batch load images for multiple image IDs
  defp batch_load_images(image_ids) when is_list(image_ids) do
    if image_ids == [] do
      %{}
    else
      image_ids
      |> cover_images_query()
      |> Repo.all()
      |> Map.new(&{&1.id, &1})
    end
  end

  # Batch load ticket tiers for multiple events (home /events listings,
  # EventPricingCache, admin capacity). Group by primary key so Postgres can
  # fill the rest via functional dependency instead of hashing description /
  # lock_version / timestamps. Keep description in the SELECT: the event-page
  # dead render and public API read these maps.
  defp batch_load_ticket_tiers(event_ids) when is_list(event_ids) do
    if event_ids == [] do
      %{}
    else
      event_ids
      |> ticket_tiers_with_sold_counts_for_events_query()
      |> Repo.all()
      |> Enum.group_by(& &1.event_id)
    end
  end

  defp ticket_tiers_with_sold_counts_for_events_query(event_ids) do
    from(tt in TicketTier,
      where: tt.event_id in ^event_ids,
      left_join: t in Ticket,
      on: t.ticket_tier_id == tt.id and t.status == :confirmed,
      group_by: tt.id,
      order_by: [asc: tt.inserted_at],
      select: %{
        id: tt.id,
        name: tt.name,
        description: tt.description,
        type: tt.type,
        price: tt.price,
        quantity: tt.quantity,
        requires_registration: tt.requires_registration,
        member_only: tt.member_only,
        sale_audience: tt.sale_audience,
        max_per_buyer: tt.max_per_buyer,
        start_date: tt.start_date,
        end_date: tt.end_date,
        event_id: tt.event_id,
        lock_version: tt.lock_version,
        inserted_at: tt.inserted_at,
        updated_at: tt.updated_at,
        sold_tickets_count: count(t.id)
      }
    )
  end

  # Batch load attendee ticket counts for multiple events (donations excluded).
  defp batch_load_ticket_counts(event_ids) when is_list(event_ids) do
    batch_count_tickets_sold_excluding_donations(event_ids)
  end

  # Batch count confirmed tickets excluding donation tiers (same rules as count_tickets_sold_excluding_donations/1).
  defp batch_count_tickets_sold_excluding_donations([]), do: %{}

  defp batch_count_tickets_sold_excluding_donations(event_ids)
       when is_list(event_ids) do
    from(t in Ticket,
      join: tt in TicketTier,
      on: t.ticket_tier_id == tt.id,
      where: t.event_id in ^event_ids,
      where: t.status == :confirmed,
      where: tt.type != :donation,
      group_by: t.event_id,
      select: {t.event_id, count(t.id)}
    )
    |> Repo.all()
    |> Enum.into(%{}, fn {event_id, count} -> {event_id, count} end)
  end

  @doc """
  Returns a short display string for event pricing (e.g. "Free", "From $10", "Tickets coming soon", "External Tickets").
  Use for newsletters and other places that need a single line. Event can have ticket_tiers preloaded
  or they will be loaded.
  """
  def event_pricing_display_string(%{id: _} = event) do
    event = ensure_ticket_tiers_loaded(event)

    if Event.tickets_tbd?(event) do
      "Tickets coming soon"
    else
      tiers = Map.get(event, :ticket_tiers) || []
      PricingDisplay.pricing_info(event, tiers).display_text
    end
  end

  @doc """
  Returns the earliest datetime when any ticket tier goes on sale, or nil.
  Use for newsletters (e.g. "Tickets on sale Jan 15"). Event can have ticket_tiers preloaded.
  """
  def event_earliest_tickets_sale_date(%{id: _} = event) do
    event = ensure_ticket_tiers_loaded(event)

    dates =
      (Map.get(event, :ticket_tiers) || [])
      |> Enum.map(& &1.start_date)
      |> Enum.reject(&is_nil/1)

    case dates do
      [] -> nil
      list -> Enum.min(list)
    end
  end

  defp ensure_ticket_tiers_loaded(%{ticket_tiers: tiers} = event)
       when is_list(tiers),
       do: event

  defp ensure_ticket_tiers_loaded(%Event{} = event) do
    if Ecto.assoc_loaded?(event.ticket_tiers) do
      event
    else
      Repo.preload(event, :ticket_tiers)
    end
  end

  defp ensure_ticket_tiers_loaded(%{id: event_id}) do
    case Repo.get(Event, event_id) do
      nil -> %{id: event_id, ticket_tiers: []}
      event -> Repo.preload(event, :ticket_tiers)
    end
  end

  @doc """
  Publish an event by updating its state and setting `published_at`.

  The member event-notification email is only scheduled when notifications are
  enabled. Pass `send_notification: true` to opt in; without the option the
  event's stored `send_notification` flag (set when it was scheduled) is used,
  which defaults to `false`.
  """
  def publish_event(%Event{} = event, opts \\ []) do
    cond do
      event.state not in [:draft, :scheduled] ->
        {:error, :invalid_state}

      event.title in [nil, ""] ->
        {:error, :missing_title}

      event.start_date in [nil, ""] ->
        {:error, :missing_start_date}

      true ->
        now = DateTime.utc_now()

        send_notification? =
          Keyword.get(opts, :send_notification, event.send_notification)

        event
        |> Event.changeset(%{
          state: "published",
          published_at: now,
          send_notification: send_notification?
        })
        |> Audit.audited_update(opts)
        |> case do
          {:ok, updated_event} ->
            invalidate_event_caches()

            broadcast(%Ysc.MessagePassingEvents.EventUpdated{
              event: updated_event
            })

            if send_notification? do
              schedule_event_notifications(updated_event, now)
            else
              # Drop any job left from an earlier publish+notify → unpublish
              # cycle so a leftover cannot fire against the stored false.
              cancel_event_notifications(updated_event.id)
            end

            schedule_event_photo_reminders(updated_event)

            {:ok, updated_event}

          {:error, changeset} ->
            {:error, changeset}
        end
    end
  end

  defp schedule_event_notifications(event, published_at) do
    require Ysc.Logging

    try do
      YscWeb.Workers.EventNotificationWorker.schedule_notifications(
        event.id,
        published_at
      )

      Ysc.Logging.info("Scheduled event notification emails",
        event_id: event.id,
        published_at: published_at
      )
    rescue
      error ->
        Ysc.Logging.error("Failed to schedule event notification emails",
          event_id: event.id,
          error: Exception.message(error)
        )
    end
  end

  defp cancel_event_notifications(event_id) do
    require Ysc.Logging

    try do
      YscWeb.Workers.EventNotificationWorker.cancel_notifications(event_id)
    rescue
      error ->
        Ysc.Logging.error("Failed to cancel event notification emails",
          event_id: event_id,
          error: Exception.message(error)
        )
    end
  end

  defp schedule_event_photo_reminders(%Event{} = event) do
    require Ysc.Logging

    try do
      case Ysc.EventPhotos.ensure_collection_for_event(event) do
        {:ok, _collection} ->
          YscWeb.Workers.EventPhotoReminderWorker.schedule_reminder(event)

        {:error, reason} ->
          Ysc.Logging.error("Failed to ensure event photo collection",
            event_id: event.id,
            error: inspect(reason)
          )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to schedule event photo reminders",
          event_id: event.id,
          error: Exception.message(error)
        )
    end
  end

  defp maybe_reschedule_event_photo_reminder(%Event{state: state} = event)
       when state in [:published, "published"] do
    collection = Ysc.EventPhotos.get_by_event_id(event.id)

    if collection && is_nil(collection.reminder_sent_at) do
      YscWeb.Workers.EventPhotoReminderWorker.schedule_reminder(event)
    end

    :ok
  end

  defp maybe_reschedule_event_photo_reminder(_event), do: :ok

  defp maybe_reschedule_event_notification(
         %Event{
           state: state,
           published_at: published_at,
           send_notification: true
         } =
           event
       )
       when state in [:published, "published"] and not is_nil(published_at) do
    if is_nil(event.notification_sent_at) do
      schedule_event_notifications(event, published_at)
    end

    :ok
  end

  defp maybe_reschedule_event_notification(_event), do: :ok

  # Finding 67: volunteers must not unpublish or cancel live events (sibling of
  # Finding 59's published-event delete gate). Pass `actor:` (a `%User{}` or
  # `:system`); with no actor the call is refused.
  def unpublish_event(%Event{} = event, opts \\ []) do
    with :ok <- authorize_event(:event_unpublish, event, opts) do
      event
      |> Event.changeset(%{state: "draft", published_at: nil})
      |> Audit.audited_update(opts)
      |> case do
        {:ok, unpublished} = ok ->
          # Pending +1h member blasts must not survive unpublish; otherwise a
          # later republish with send_notification false still emails everyone.
          cancel_event_notifications(unpublished.id)
          finalize_lifecycle_broadcast(ok)

        error ->
          finalize_lifecycle_broadcast(error)
      end
    end
  end

  @doc """
  Cancels an event and, on the transition into `:cancelled`, emails every
  current ticket holder.

  The recipient list is snapshotted and the notification job inserted in the
  same transaction as the state change: refunds issued right after
  cancelling mark tickets `:cancelled`, which would otherwise drop those
  attendees from a later query. Re-cancelling an already-cancelled event
  does not notify again.
  """
  @dialyzer {:nowarn_function, cancel_event: 2}
  def cancel_event(%Event{} = event, opts \\ []) do
    with :ok <- authorize_event(:event_cancel, event, opts) do
      Ecto.Multi.new()
      |> Ecto.Multi.run(:current, fn repo, _changes ->
        # Lock so a double-submitted cancel only notifies once.
        case repo.get(from(e in Event, lock: "FOR UPDATE"), event.id) do
          nil -> {:error, :not_found}
          current -> {:ok, current}
        end
      end)
      |> Ecto.Multi.update(:event, fn %{current: current} ->
        Event.changeset(current, %{state: "cancelled"})
      end)
      |> Ecto.Multi.run(:audit, fn repo,
                                   %{current: current, event: cancelled} ->
        Audit.record(repo, :updated, cancelled,
          actor_id: Audit.actor_id(opts),
          changes: Audit.changes_between(current, cancelled)
        )
      end)
      |> Ecto.Multi.run(:notify_ticket_holders, fn _repo,
                                                   %{
                                                     current: current,
                                                     event: cancelled
                                                   } ->
        if current.state == :cancelled do
          {:ok, nil}
        else
          cancelled
          |> YscWeb.Workers.EventCancellationNotificationWorker.new_for_event(
            list_event_update_recipients(cancelled.id),
            cancelled.updated_at
          )
          |> Oban.insert()
        end
      end)
      |> Repo.transaction()
      |> case do
        # The locked row has no associations loaded; restore the ones the
        # admin editor renders (it assigns this event and the broadcast).
        {:ok, %{event: cancelled}} ->
          Ysc.Waitlist.event_changed(cancelled.id)
          {:ok, Repo.preload(cancelled, admin_editor_user_preloads())}

        {:error, _step, reason, _changes} ->
          {:error, reason}
      end
      |> finalize_lifecycle_broadcast()
    end
  end

  defp authorize_event(action, %Event{} = event, opts) when is_list(opts) do
    Authorization.authorize(Keyword.get(opts, :actor), action, event)
  end

  defp finalize_lifecycle_broadcast({:ok, event}) do
    invalidate_event_caches()
    broadcast(%Ysc.MessagePassingEvents.EventUpdated{event: event})
    {:ok, event}
  end

  defp finalize_lifecycle_broadcast({:error, changeset}),
    do: {:error, changeset}

  @doc """
  Schedules an event to be published at `publish_at`.

  Pass `send_notification: true` to send the member event-notification email
  once the event goes live; it defaults to `false`.
  """
  def schedule_event(event, publish_at, opts \\ [])

  def schedule_event(%Event{} = event, publish_at, opts)
      when is_binary(publish_at) do
    # Try to parse as full ISO8601 first, then fall back to datetime-local format
    parsed_datetime =
      case DateTime.from_iso8601(publish_at) do
        {:ok, dt, _offset} ->
          # Already a DateTime, use it directly
          dt

        {:error, _} ->
          case Ysc.TimeZone.parse_datetime_local(publish_at) do
            {:ok, dt} ->
              dt

            {:error, _} ->
              raise ArgumentError, "Invalid datetime format: #{publish_at}"
          end
      end

    schedule_event(event, parsed_datetime, opts)
  end

  def schedule_event(%Event{} = event, publish_at, opts)
      when is_struct(publish_at, DateTime) do
    changeset =
      Event.changeset(event, %{
        state: "scheduled",
        publish_at: publish_at,
        send_notification: Keyword.get(opts, :send_notification, false)
      })

    case Audit.audited_update(changeset, opts) do
      {:ok, event} ->
        invalidate_event_caches()
        broadcast(%Ysc.MessagePassingEvents.EventUpdated{event: event})
        {:ok, event}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  def get_all_authors() do
    from(
      event in Event,
      left_join: user in assoc(event, :organizer),
      distinct: event.organizer_id,
      select: %{
        "organizer_id" => event.organizer_id,
        "organizer_first" => user.first_name,
        "organizer_last" => user.last_name
      },
      order_by: [{:desc, user.first_name}]
    )
    |> Repo.all()
    |> format_authors()
  end

  defp format_authors(result) do
    result
    |> Enum.reduce([], fn entry, acc ->
      [{name_format(entry), entry["organizer_id"]} | acc]
    end)
  end

  defp name_format(%{"organizer_first" => first, "organizer_last" => last}) do
    "#{String.capitalize(first)} #{String.downcase(last)}"
  end

  # Helper function for applying filters dynamically.
  defp apply_filters(query, filters) do
    Enum.reduce(filters, query, fn
      {:organizer_id, organizer_id}, query ->
        where(query, [e], e.organizer_id == ^organizer_id)

      {:state, state}, query ->
        where(query, [e], e.state == ^state)

      {:title, title}, query ->
        where(
          query,
          [e],
          ilike(e.title, ^("%" <> Ysc.Text.escape_like(title) <> "%"))
        )

      _other, query ->
        query
    end)
  end

  defp topic() do
    "events"
  end

  # Ticket Tier Management Functions

  @doc """
  Fields needed to apply purchase rules (member-only plan rules and per-buyer
  ticket limits): id, member_only, sale_audience, max_per_buyer, type.

  Does not join tickets or compute sold counts — checkout availability is
  enforced separately by `Ysc.Tickets.BookingLocker`.
  """
  def list_ticket_tier_member_only_attrs(tier_ids) when is_list(tier_ids) do
    tier_ids = tier_ids |> Enum.uniq() |> Enum.reject(&is_nil/1)

    if tier_ids == [] do
      []
    else
      tier_ids
      |> ticket_tier_member_only_attrs_query()
      |> Repo.all()
    end
  end

  defp ticket_tier_member_only_attrs_query(tier_ids) do
    from(tt in TicketTier,
      where: tt.id in ^tier_ids,
      select: %{
        id: tt.id,
        member_only: tt.member_only,
        sale_audience: tt.sale_audience,
        max_per_buyer: tt.max_per_buyer,
        type: tt.type
      }
    )
  end

  @doc """
  List all ticket tiers for an event with ticket counts.
  """
  def list_ticket_tiers_for_event(event_id) do
    event_id
    |> ticket_tiers_with_sold_counts_query()
    |> Repo.all()
  end

  # Public event page, admin ticket management, and booking validation.
  # Group by primary key so Postgres can fill the rest via functional
  # dependency, instead of hashing description / attendee_questions jsonb /
  # lock_version / timestamps. Description stays in the SELECT because the
  # ticket picker renders it.
  defp ticket_tiers_with_sold_counts_query(event_id) do
    from(tt in TicketTier,
      where: tt.event_id == ^event_id,
      left_join: t in Ticket,
      on: t.ticket_tier_id == tt.id and t.status == :confirmed,
      group_by: tt.id,
      order_by: [asc: tt.inserted_at],
      select: %{
        id: tt.id,
        name: tt.name,
        description: tt.description,
        type: tt.type,
        price: tt.price,
        quantity: tt.quantity,
        requires_registration: tt.requires_registration,
        attendee_questions: tt.attendee_questions,
        member_only: tt.member_only,
        sale_audience: tt.sale_audience,
        max_per_buyer: tt.max_per_buyer,
        start_date: tt.start_date,
        end_date: tt.end_date,
        event_id: tt.event_id,
        lock_version: tt.lock_version,
        inserted_at: tt.inserted_at,
        updated_at: tt.updated_at,
        sold_tickets_count: count(t.id)
      }
    )
  end

  @doc """
  The ticket tiers with the given ids that belong to `event_id`.

  Ids of tiers from another event are ignored.
  """
  def list_ticket_tiers_by_ids(event_id, tier_ids) when is_list(tier_ids) do
    event_id
    |> ticket_tiers_by_ids_query(tier_ids)
    |> Repo.all()
  end

  defp ticket_tiers_by_ids_query(event_id, tier_ids) do
    from(tt in TicketTier,
      where: tt.id in ^tier_ids and tt.event_id == ^event_id,
      select: struct(tt, ^@guest_checkout_tier_fields)
    )
  end

  @doc false
  def ci_query_explain_ticket_tiers_by_ids_query do
    ticket_tiers_by_ids_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      [Ysc.Ci.QueryExplain.Fixtures.ulid()]
    )
  end

  @doc """
  Get upcoming events with ticket tier counts for admin dashboard.
  Optimized to batch load ticket tiers in a single query.

  An event stays listed until it is over (see
  `Ysc.Events.EventDateTime.ends_at/1`): events already underway remain, and
  date-only events remain for the whole day of the event.
  """
  def get_upcoming_events_with_ticket_tier_counts() do
    now = DateTime.utc_now()

    # One day of slack: an event without `end_date` that runs past midnight
    # ends on the day after its stored `start_date`.
    since_day = Date.add(Ysc.TimeZone.today(), -1)

    events =
      since_day
      |> upcoming_published_events_summary_query()
      |> Repo.all()
      |> Enum.reject(&EventDateTime.ended?(&1, now))

    # Batch load dashboard tier identity + sold counts in a single query.
    # Group by primary key so Postgres can fill the rest via functional
    # dependency, instead of hashing description/lock_version/timestamps.
    event_ids = Enum.map(events, & &1.id)

    tiers_by_event_id =
      if Enum.empty?(event_ids) do
        %{}
      else
        event_ids
        |> dashboard_ticket_tiers_query()
        |> Repo.all()
        |> Enum.group_by(& &1.event_id)
      end

    Enum.map(events, fn event ->
      tiers = Map.get(tiers_by_event_id, event.id, [])
      %{event: event, ticket_tiers: tiers}
    end)
  end

  # Dashboard tiles only need name, price, quantity, and sold count.
  # `group_by: tt.id` is enough in Postgres because `ticket_tiers.id` is PK.
  defp dashboard_ticket_tiers_query(event_ids) do
    from(tt in TicketTier,
      where: tt.event_id in ^event_ids,
      left_join: t in Ticket,
      on: t.ticket_tier_id == tt.id and t.status == :confirmed,
      group_by: tt.id,
      order_by: [asc: tt.inserted_at],
      select: %{
        id: tt.id,
        name: tt.name,
        price: tt.price,
        quantity: tt.quantity,
        event_id: tt.event_id,
        sold_tickets_count: count(t.id)
      }
    )
  end

  @doc """
  Get a ticket tier by ID.
  """
  def get_ticket_tier!(id) do
    Repo.get!(TicketTier, id)
  end

  @doc """
  Tiers of an event that ask attendee questions (id, name and questions only),
  so the tier form can offer to copy them to another tier.
  """
  def list_tiers_with_attendee_questions(event_id) do
    from(tt in TicketTier,
      where:
        tt.event_id == ^event_id and
          fragment("jsonb_array_length(?) > 0", tt.attendee_questions),
      order_by: [asc: tt.name],
      select: struct(tt, [:id, :name, :attendee_questions])
    )
    |> Repo.all()
  end

  @doc """
  Get a ticket tier by ID, returns nil if not found.
  """
  def get_ticket_tier(id) do
    Repo.get(TicketTier, id)
  end

  @doc """
  Set or clear the tickets_tbd flag on an event.
  When true, the event shows "Tickets Coming Soon" until the first tier is added.
  When cleared (false), schedules save-the-date notifications for all subscribers.

  Finding 70: enabling TBD is refused once any ticket tier exists. The Tickets tab
  only shows the toggle when the event has zero tiers; this context gate closes the
  LiveView / editor-param bypass that hid checkout on live ticketed events.
  """
  def set_tickets_tbd(event, tbd \\ true, opts \\ [])

  def set_tickets_tbd(%Event{} = event, true, opts) do
    if count_ticket_tiers_for_event(event.id) > 0 do
      {:error, :ticket_tiers_exist}
    else
      persist_tickets_tbd(event, true, opts)
    end
  end

  def set_tickets_tbd(%Event{} = event, false, opts) do
    persist_tickets_tbd(event, false, opts)
  end

  defp persist_tickets_tbd(%Event{} = event, tbd, opts) do
    was_tbd = event.tickets_tbd

    event
    |> Event.changeset(%{tickets_tbd: tbd})
    |> Audit.audited_update(opts)
    |> case do
      {:ok, updated_event} ->
        invalidate_event_caches()
        broadcast(%Ysc.MessagePassingEvents.EventUpdated{event: updated_event})

        if was_tbd and not tbd do
          schedule_save_the_date_notifications(updated_event)
        end

        {:ok, updated_event}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Create a new ticket tier.
  Automatically clears tickets_tbd on the event when the first tier is added.

  Options: `:actor_id` / `:actor` - who is making the change, for the audit log.
  """
  def create_ticket_tier(attrs \\ %{}, opts \\ []) do
    result =
      %TicketTier{}
      |> TicketTier.changeset(attrs)
      |> Audit.audited_insert(opts)

    case result do
      {:ok, ticket_tier} ->
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketTierAdded{
          ticket_tier: ticket_tier
        })

        Ysc.Waitlist.seats_freed(ticket_tier.event_id)

        # Auto-clear tickets_tbd when first tier is added
        if event = get_event(ticket_tier.event_id),
          do: clear_tickets_tbd_if_set(event, opts)

        {:ok, ticket_tier}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Creates every ticket tier in a template for an event.

  `template_key` is one of `Ysc.Events.TicketTierTemplates.list/0`. `attrs`
  are the quick-setup options (prices, early-bird end date, guest limit,
  attendee questions). All tiers are inserted in one transaction. On success,
  event caches are cleared, each new tier is broadcast, and `tickets_tbd` is
  turned off when it was set. Takes the same audit options as
  `create_ticket_tier/2`.
  """
  def create_ticket_tiers_from_template(
        event_id,
        template_key,
        attrs,
        opts \\ []
      )
      when is_map(attrs) do
    attrs = TicketTierTemplates.put_template_key(attrs, template_key)

    case get_event(event_id) do
      nil ->
        {:error, :event_not_found}

      event ->
        changeset =
          TicketTierTemplates.changeset(%TicketTierTemplates{}, attrs,
            event: event
          )

        if changeset.valid? do
          insert_template_tiers(event, changeset, opts)
        else
          {:error, Map.put(changeset, :action, :insert)}
        end
    end
  end

  defp insert_template_tiers(event, changeset, opts) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    result =
      Repo.transaction(fn ->
        changeset
        |> TicketTierTemplates.tier_attrs(event.id)
        |> Enum.with_index()
        |> Enum.reduce([], fn {attrs, index}, acc ->
          timestamp = DateTime.add(now, index, :second)

          insert_changeset =
            %TicketTier{}
            |> TicketTier.changeset(attrs)
            |> Ecto.Changeset.put_change(:inserted_at, timestamp)
            |> Ecto.Changeset.put_change(:updated_at, timestamp)

          case Audit.audited_insert(insert_changeset, opts) do
            {:ok, tier} ->
              [tier | acc]

            {:error, failed} ->
              Repo.rollback(failed)
          end
        end)
        |> Enum.reverse()
      end)

    case result do
      {:ok, tiers} ->
        invalidate_event_caches()

        Enum.each(tiers, fn tier ->
          broadcast(%Ysc.MessagePassingEvents.TicketTierAdded{
            ticket_tier: tier
          })
        end)

        case get_event(event.id) do
          nil -> :ok
          fresh -> clear_tickets_tbd_if_set(fresh, opts)
        end

        {:ok, tiers}

      {:error, failed} ->
        {:error, template_insert_error(changeset, failed)}
    end
  end

  defp template_insert_error(template_changeset, %Ecto.Changeset{} = failed) do
    detail =
      Enum.map_join(failed.errors, ", ", fn {field, {message, _opts}} ->
        "#{field} #{message}"
      end)

    message =
      if detail == "" do
        "could not create the ticket tiers"
      else
        "could not create the ticket tiers: #{detail}"
      end

    template_changeset
    |> Map.put(:action, :insert)
    |> Ecto.Changeset.add_error(:template_key, message)
  end

  defp clear_tickets_tbd_if_set(%Event{tickets_tbd: true} = event, opts) do
    set_tickets_tbd(event, false, opts)
  end

  defp clear_tickets_tbd_if_set(_event, _opts), do: :ok

  @doc """
  Update an existing ticket tier.

  Options: `:actor_id` / `:actor` - who is making the change, for the audit log.
  """
  def update_ticket_tier(%TicketTier{} = previous, attrs, opts \\ []) do
    previous
    |> TicketTier.changeset(attrs)
    |> Audit.audited_update(opts)
    |> case do
      {:ok, ticket_tier} ->
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketTierUpdated{
          ticket_tier: ticket_tier
        })

        if ticket_tier.quantity != previous.quantity do
          Ysc.Waitlist.seats_freed(ticket_tier.event_id)
          Ysc.Waitlist.event_changed(ticket_tier.event_id)
        end

        {:ok, ticket_tier}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Delete a ticket tier.

  Options: `:actor_id` / `:actor` - who is making the change, for the audit log.
  """
  def delete_ticket_tier(%TicketTier{} = ticket_tier, opts \\ []) do
    Audit.audited_delete(ticket_tier, opts)
    |> case do
      {:ok, ticket_tier} ->
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketTierDeleted{
          ticket_tier: ticket_tier
        })

        {:ok, ticket_tier}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Count the number of tickets sold for a specific ticket tier.
  """
  def count_tickets_for_tier(ticket_tier_id) do
    Ticket
    |> where(
      [t],
      t.ticket_tier_id == ^ticket_tier_id and t.status == :confirmed
    )
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Count the total number of tickets sold for an event across all ticket tiers.
  """
  def count_total_tickets_sold_for_event(event_id) do
    Ticket
    |> where([t], t.event_id == ^event_id and t.status == :confirmed)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Count the number of tickets sold for an event excluding donation tiers.
  """
  def count_tickets_sold_excluding_donations(event_id) do
    Ticket
    |> join(:inner, [t], tt in TicketTier, on: t.ticket_tier_id == tt.id)
    |> where([t, tt], t.event_id == ^event_id and t.status == :confirmed)
    |> where([t, tt], tt.type != :donation)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Get a list of unique users who purchased tickets for an event (excluding donation tiers).
  Returns users ordered by first ticket purchase date.
  """
  def list_unique_attendees_for_event(event_id) do
    event_id
    |> attendee_ticket_data_for_event()
    |> Map.fetch!(:ticket_buyers)
  end

  @doc """
  Get a map of user_id => ticket_count for an event (excluding donation tiers).
  Returns a map where keys are user IDs and values are the number of tickets purchased.
  """
  def get_ticket_counts_per_user(event_id) do
    event_id
    |> non_donation_ticket_stats_by_user()
    |> Enum.map(fn %{user_id: user_id, ticket_count: count} ->
      {user_id, count}
    end)
    |> Map.new()
  end

  @doc """
  Sums confirmed ticket sales across non-donation tiers.

  Accepts the maps returned by `list_ticket_tiers_for_event/1`.
  """
  def non_donation_sold_count_from_tiers(ticket_tiers_with_counts)
      when is_list(ticket_tiers_with_counts) do
    ticket_tiers_with_counts
    |> Enum.reject(fn tier ->
      tier_type = Map.get(tier, :type) || Map.get(tier, "type")
      tier_type == :donation or tier_type == "donation"
    end)
    |> Enum.reduce(0, fn tier, acc ->
      sold =
        Map.get(tier, :sold_tickets_count) ||
          Map.get(tier, "sold_tickets_count") ||
          0

      acc + sold
    end)
  end

  @doc """
  Loads attendee ticket data for an event in two queries instead of three.

  Returns sold ticket count, per-user ticket counts, and ticket buyers ordered
  by first purchase (excluding donation tiers).
  """
  def attendee_ticket_data_for_event(event_id) do
    stats = non_donation_ticket_stats_by_user(event_id)

    sold_count =
      Enum.reduce(stats, 0, fn %{ticket_count: count}, acc -> acc + count end)

    ticket_counts =
      Map.new(stats, fn %{user_id: id, ticket_count: count} ->
        {id, count}
      end)

    user_ids = Enum.map(stats, & &1.user_id)

    ticket_buyers =
      if Enum.empty?(user_ids) do
        []
      else
        order_map = user_ids |> Enum.with_index() |> Map.new()

        user_ids
        |> attendee_users_query()
        |> Repo.all()
        |> Enum.sort_by(fn user -> Map.get(order_map, user.id, 999_999) end)
      end

    %{
      sold_count: sold_count,
      ticket_counts: ticket_counts,
      ticket_buyers: ticket_buyers
    }
  end

  defp non_donation_ticket_stats_by_user(event_id) do
    Ticket
    |> join(:inner, [t], tt in TicketTier, on: t.ticket_tier_id == tt.id)
    |> where([t, tt], t.event_id == ^event_id and t.status == :confirmed)
    |> where([t, tt], tt.type != :donation)
    |> group_by([t], t.user_id)
    |> select([t], %{
      user_id: t.user_id,
      ticket_count: count(t.id),
      first_purchase: min(t.inserted_at)
    })
    # `inserted_at` is second-precision (see Ticket's @timestamps_opts), so
    # tickets purchased within the same second tie and sort arbitrarily.
    # `id` is an Ecto.ULID (stored as uuid, which has no MIN/MAX aggregate in
    # Postgres), and its hex-text form preserves the same byte ordering as
    # the raw value -- so casting to text lets us order by it, which is
    # lexicographically/chronologically sortable at millisecond precision
    # and orders "first purchase" far more reliably.
    |> order_by([t], asc: min(fragment("?::text", t.id)))
    |> Repo.all()
  end

  @doc """
  Event IDs that currently qualify as "selling fast": 5+ confirmed,
  non-donation tickets in the last 3 days.

  One grouped query for the whole list. Prefer this over calling
  `event_selling_fast?/1` per event (newsletters, posters, cards).
  """
  def selling_fast_event_ids(event_ids) when is_list(event_ids) do
    event_ids = event_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    case event_ids do
      [] ->
        MapSet.new()

      ids ->
        ids
        |> selling_fast_event_ids_query()
        |> Repo.all()
        |> MapSet.new()
    end
  end

  @doc """
  Check if an event is selling fast based on recent ticket sales.

  An event is considered "selling fast" if it has sold 5 or more tickets
  in the last 3 days.

  ## Parameters:
  - `event_id`: The ID of the event to check

  ## Returns:
  - `true` if the event is selling fast
  - `false` otherwise
  """
  def event_selling_fast?(event_id) do
    three_days_ago = DateTime.add(DateTime.utc_now(), -3, :day)

    recent_ticket_count =
      Ticket
      |> join(:inner, [t], tt in TicketTier, on: t.ticket_tier_id == tt.id)
      |> where([t, tt], t.event_id == ^event_id and t.status == :confirmed)
      |> where([t, tt], t.inserted_at >= ^three_days_ago)
      |> where([t, tt], tt.type != :donation)
      |> Repo.aggregate(:count, :id)

    recent_ticket_count >= 5
  end

  @doc """
  Get the count of tickets sold in the last 3 days for an event.

  ## Parameters:
  - `event_id`: The ID of the event to check

  ## Returns:
  - Integer count of tickets sold in the last 3 days
  """
  def count_recent_tickets_sold(event_id) do
    three_days_ago = DateTime.add(DateTime.utc_now(), -3, :day)

    Ticket
    |> join(:inner, [t], tt in TicketTier, on: t.ticket_tier_id == tt.id)
    |> where([t, tt], t.event_id == ^event_id and t.status == :confirmed)
    |> where([t, tt], t.inserted_at >= ^three_days_ago)
    |> where([t, tt], tt.type != :donation)
    |> Repo.aggregate(:count, :id)
  end

  # Ticket Management Functions

  @doc """
  List all tickets for an event with user and ticket tier information.
  """
  def list_tickets_for_event(event_id) do
    Ticket
    |> where([t], t.event_id == ^event_id)
    |> join(:left, [t], tt in assoc(t, :ticket_tier), as: :ticket_tier)
    |> join(:left, [t], u in assoc(t, :user), as: :user)
    |> preload([ticket_tier: tt, user: u], ticket_tier: tt, user: u)
    |> order_by([t], desc: t.inserted_at)
    |> Repo.all()
  end

  @doc """
  Get all tickets for an event for CSV export.

  Loads purchaser identity, the tier name and attendee questions, and
  registration answers. Omits password hashes, bios, Stripe ids, and
  unused ticket/tier columns the spreadsheet never includes.
  """
  def list_tickets_for_export(event_id) do
    event_id
    |> list_tickets_for_export_query()
    |> Repo.all()
    |> Enum.map(fn ticket ->
      Map.put(ticket, :ticket_detail, ticket.registration)
    end)
  end

  # CSV columns: purchaser name/email/phone, attendee name/email, tier name,
  # purchase time, and one column per attendee question.
  @export_ticket_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :phone_number
  ]
  @export_ticket_tier_fields [:id, :name, :attendee_questions]
  @export_ticket_detail_fields [
    :id,
    :ticket_id,
    :first_name,
    :last_name,
    :email,
    :answers
  ]
  # `ticket_order_id` is required so Ecto can preload the order. Guest
  # tickets have no `user_id`; the purchaser columns come from that order.
  @export_ticket_fields [
    :id,
    :reference_id,
    :inserted_at,
    :user_id,
    :ticket_order_id,
    :ticket_tier_id,
    :status,
    :event_id
  ]

  defp list_tickets_for_export_query(event_id) do
    user_query =
      from(u in User, select: struct(u, ^@export_ticket_user_fields))

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@export_ticket_tier_fields))

    detail_query =
      from(td in TicketDetail,
        select: struct(td, ^@export_ticket_detail_fields)
      )

    # Guest orders have no user; the purchaser columns come from the order.
    order_query =
      from(o in Ysc.Tickets.TicketOrder,
        select:
          struct(o, [
            :id,
            :user_id,
            :guest_email,
            :guest_first_name,
            :guest_last_name
          ])
      )

    from(t in Ticket,
      where: t.event_id == ^event_id and t.status == :confirmed,
      order_by: [asc: t.inserted_at],
      select: struct(t, ^@export_ticket_fields),
      preload: [
        ticket_tier: ^tier_query,
        user: ^user_query,
        registration: ^detail_query,
        ticket_order: ^order_query
      ]
    )
  end

  @doc """
  Get ticket purchase summary for an event.
  """
  def get_ticket_purchase_summary(event_id) do
    purchases =
      from(t in Ticket,
        where: t.event_id == ^event_id and t.status == :confirmed,
        join: tt in assoc(t, :ticket_tier),
        group_by: [tt.id, tt.name, t.user_id, tt.price],
        select: %{
          ticket_tier_id: tt.id,
          ticket_tier_name: tt.name,
          user_id: t.user_id,
          ticket_count: count(t.id),
          ticket_tier_price: tt.price,
          purchased_at: max(t.inserted_at)
        }
      )
      |> Repo.all()

    user_ids = purchases |> Enum.map(& &1.user_id) |> Enum.uniq()

    # Preload :current_avatar so `.user_card` can show the user's actual
    # profile picture instead of falling back to the default flag avatar.
    users_by_id =
      from(u in User, where: u.id in ^user_ids, preload: :current_avatar)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    Enum.map(purchases, fn purchase ->
      # Calculate total amount by multiplying price by count
      total_amount =
        try do
          case purchase.ticket_tier_price do
            %Money{amount: amount} ->
              Money.new(
                Decimal.mult(amount, Decimal.new(purchase.ticket_count)),
                :USD
              )

            _ ->
              Money.new(0, :USD)
          end
        rescue
          _ ->
            Money.new(0, :USD)
        end

      purchase
      |> Map.put(:total_amount, total_amount)
      |> Map.put(:user, Map.get(users_by_id, purchase.user_id))
      |> Map.delete(:ticket_tier_price)
    end)
  end

  @doc """
  Completed ticket orders for an event: the last step of the ticket funnel.
  """
  def count_event_buyers(event_id),
    do: Repo.one(event_buyers_query(event_id))

  defp event_buyers_query(event_id) do
    from o in TicketOrder,
      where: o.event_id == ^event_id and o.status == :completed,
      select: count(o.id)
  end

  @doc """
  Get ticket sales revenue for an event, broken down by ticket tier.

  Only counts confirmed tickets on non-donation tiers, net of any per-ticket
  discount. Donation tiers are excluded: their amount is user-entered at
  checkout rather than `ticket_tier.price` (which is typically `nil` for
  donations), so they can't be priced this way — see
  `get_event_donations_total/1` for the correct way to total donations.
  Returns a map with `:by_tier` (one entry per tier with tickets sold and
  revenue), plus `:total_revenue` and `:total_tickets_sold` across all tiers.
  """
  def get_event_sales_stats(event_id) do
    rows =
      from(t in Ticket,
        join: tt in assoc(t, :ticket_tier),
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        group_by: [tt.id, tt.name, tt.price],
        select: %{
          ticket_tier_id: tt.id,
          ticket_tier_name: tt.name,
          ticket_tier_price: tt.price,
          tickets_sold: count(t.id),
          discount_total: sum(fragment("(?.discount_amount).amount", t))
        },
        order_by: [asc: tt.name]
      )
      |> Repo.all()

    by_tier =
      Enum.map(rows, fn row ->
        {:ok, gross} = Money.mult(row.ticket_tier_price, row.tickets_sold)
        discount = Ysc.MoneyHelper.usd_from_db_sum(row.discount_total)
        revenue = money_sub_floor_zero(gross, discount)

        %{
          ticket_tier_id: row.ticket_tier_id,
          name: row.ticket_tier_name,
          tickets_sold: row.tickets_sold,
          revenue: revenue
        }
      end)

    %{
      by_tier: by_tier,
      total_revenue:
        Enum.reduce(by_tier, Money.new(0, :USD), &money_add(&1.revenue, &2)),
      total_tickets_sold: Enum.reduce(by_tier, 0, &(&1.tickets_sold + &2))
    }
  end

  @doc """
  Get daily ticket sales (net revenue and ticket count) for an event, ordered
  oldest to newest. Only counts confirmed tickets on non-donation tiers (see
  `get_event_sales_stats/1` for why donation tiers are excluded).

  When the event's ticket tiers have a sale window (see
  `get_event_ticket_sale_window/1`) and that window spans no more than
  #{@max_sales_chart_days} days, the result is zero-filled across the whole
  window so gaps in sales are visible rather than skipped. Otherwise only days
  with actual sales are returned.

  Pass `sale_window` when the caller already loaded it (the admin statistics
  tab) so this does not SELECT ticket-tier dates a second time.
  """
  def get_event_sales_over_time(event_id, sale_window \\ nil) do
    points =
      from(t in Ticket,
        join: tt in assoc(t, :ticket_tier),
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        group_by: [
          fragment(
            "date_trunc('day', (? AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')",
            t.inserted_at
          ),
          tt.id,
          tt.name
        ],
        select: %{
          date:
            fragment(
              "date_trunc('day', (? AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')",
              t.inserted_at
            ),
          ticket_tier_id: tt.id,
          ticket_tier_name: tt.name,
          tickets_sold: count(t.id),
          gross: sum(fragment("(?.price).amount", tt)),
          discount_total: sum(fragment("(?.discount_amount).amount", t))
        },
        order_by:
          fragment(
            "date_trunc('day', (? AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')",
            t.inserted_at
          )
      )
      |> Repo.all()
      |> Enum.group_by(&NaiveDateTime.to_date(&1.date))
      |> Enum.map(fn {date, tier_rows} ->
        by_tier =
          Enum.map(tier_rows, fn row ->
            gross = Ysc.MoneyHelper.usd_from_db_sum(row.gross)
            discount = Ysc.MoneyHelper.usd_from_db_sum(row.discount_total)

            %{
              ticket_tier_id: row.ticket_tier_id,
              name: row.ticket_tier_name,
              tickets_sold: row.tickets_sold,
              revenue: money_sub_floor_zero(gross, discount)
            }
          end)

        %{
          date: date,
          tickets_sold: Enum.reduce(by_tier, 0, &(&1.tickets_sold + &2)),
          revenue:
            Enum.reduce(by_tier, Money.new(0, :USD), &money_add(&1.revenue, &2)),
          by_tier: by_tier
        }
      end)
      |> Enum.sort_by(& &1.date, Date)

    fill_sales_timeline(
      points,
      sale_window || get_event_ticket_sale_window(event_id)
    )
  end

  @doc """
  The overall ticket sale window for an event: the union of every (non-donation)
  ticket tier's own `start_date`..`end_date` sale window.

  A tier with no `start_date`/`end_date` is on sale without that bound (e.g. a
  "late" tier with no end date is on sale indefinitely). Because the window is a
  union, not an intersection, a single unbounded tier makes the whole window
  unbounded on that side too — taking `min`/`max` of only the bounded tiers
  would otherwise produce a nonsensical window (e.g. a "regular" tier ending
  8/14 and a "late" tier starting 8/14, with no gap between them, must not
  collapse to a single-day "on sale 8/14 - 8/14" window).

  Either value is `nil` when unbounded on that side, including when no tier
  sets a sale window at all.
  """
  def get_event_ticket_sale_window(event_id) do
    tiers =
      from(tt in TicketTier,
        where: tt.event_id == ^event_id and tt.type != :donation,
        select: %{start_date: tt.start_date, end_date: tt.end_date}
      )
      |> Repo.all()

    %{
      start_date: sale_window_bound(Enum.map(tiers, & &1.start_date), :min),
      end_date: sale_window_bound(Enum.map(tiers, & &1.end_date), :max)
    }
  end

  defp sale_window_bound([], _direction), do: nil

  defp sale_window_bound(dates, direction) do
    if Enum.any?(dates, &is_nil/1) do
      nil
    else
      case direction do
        :min -> Enum.min(dates, DateTime)
        :max -> Enum.max(dates, DateTime)
      end
    end
  end

  defp fill_sales_timeline(rows, window) do
    window_dates =
      [window.start_date, window.end_date]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Ysc.ReportingPeriods.local_date/1)

    case window_dates ++ Enum.map(rows, & &1.date) do
      [] ->
        []

      dates ->
        first_date = Enum.min(dates, Date)
        last_date = Enum.max(dates, Date)
        span_days = Date.diff(last_date, first_date)

        if span_days > 0 and span_days <= @max_sales_chart_days do
          revenue_by_date = Map.new(rows, &{&1.date, &1})

          Date.range(first_date, last_date)
          |> Enum.map(fn date ->
            Map.get(revenue_by_date, date, %{
              date: date,
              tickets_sold: 0,
              revenue: Money.new(0, :USD),
              by_tier: []
            })
          end)
        else
          rows
        end
    end
  end

  @doc """
  Total Stripe processing fees booked against this event's confirmed ticket
  payments.
  """
  def get_event_stripe_fees_total(event_id) do
    event_id
    |> event_stripe_fees_total_query()
    |> Repo.one()
    |> Ysc.MoneyHelper.usd_from_db_sum()
  end

  defp event_stripe_fees_total_query(event_id) do
    payment_ids =
      from(t in Ticket,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            not is_nil(t.payment_id),
        distinct: true,
        select: t.payment_id
      )

    from(e in Ysc.Ledgers.LedgerEntry,
      join: a in assoc(e, :account),
      where: e.payment_id in subquery(payment_ids),
      where: a.name == "stripe_fees",
      where: e.debit_credit == "debit",
      select: sum(fragment("(?.amount).amount", e))
    )
  end

  @doc """
  Total collected via this event's donation ticket tiers.

  Donations are treated as a bonus to the club as a whole, not event revenue,
  so this is reported separately from `get_event_sales_stats/1` and is not
  included in ticket sales totals.
  """
  def get_event_donations_total(event_id) do
    Ysc.Ledgers.sum_donation_revenue_for_event(event_id)
  end

  defp money_add(%Money{} = a, %Money{} = b) do
    case Money.add(a, b) do
      {:ok, sum} -> sum
      _ -> a
    end
  end

  defp money_sub_floor_zero(%Money{} = a, %Money{} = b) do
    case Money.sub(a, b) do
      {:ok, diff} ->
        if Money.negative?(diff), do: Money.new(0, :USD), else: diff

      _ ->
        a
    end
  end

  @doc """
  Create a new ticket with validation.
  """
  def create_ticket(attrs \\ %{}) do
    %Ticket{}
    |> Ticket.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, ticket} ->
        invalidate_event_caches()
        broadcast(%Ysc.MessagePassingEvents.TicketCreated{ticket: ticket})
        {:ok, ticket}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  List all tickets for a specific user with event and ticket tier information.
  """
  def list_tickets_for_user(user_id) do
    Ticket
    |> where([t], t.user_id == ^user_id)
    |> join(:left, [t], e in assoc(t, :event), as: :event)
    |> join(:left, [t], tt in assoc(t, :ticket_tier), as: :ticket_tier)
    |> join(:left, [t], to in assoc(t, :ticket_order), as: :ticket_order)
    |> preload([event: e, ticket_tier: tt, ticket_order: to],
      event: e,
      ticket_tier: tt,
      ticket_order: to
    )
    |> order_by([t], desc: t.inserted_at)
    |> Repo.all()
  end

  # Member home "Event Tickets" cards: event summary, tier name badges, and
  # order id for the receipt link. Omits Stripe payment-intent ids, grant notes,
  # cancellation copy, tier description, and ticket check-in columns.
  @home_ticket_fields [
    :id,
    :status,
    :event_id,
    :ticket_tier_id,
    :ticket_order_id
  ]
  @home_ticket_tier_fields [:id, :name]
  @home_ticket_order_fields [:id]

  @doc """
  Returns confirmed tickets for `user_id` with event, tier, and order preloaded.

  By default uses start of today in `America/Los_Angeles` as a coarse
  `start_date` filter so callers avoid loading the user's full ticket history.

  Event, tier, and order preloads are column-slimmed for the home dashboard:
  event summary fields, tier `id`/`name`, and order `id` only.

  ## Options

    * `:row_limit` - max rows from the database (default `100`; ignored when `:event_limit` is set)
    * `:event_limit` - limit to tickets for the N soonest distinct events
    * `:exclude_ended` - when `true`, keep tickets for an event until the event
      is over (see `Ysc.Events.EventDateTime.ends_at/1`): events already
      underway stay visible, and date-only events stay visible for the whole
      day. Default `false`.
  """
  def list_upcoming_confirmed_tickets_for_user(user_id, opts \\ []) do
    row_limit = Keyword.get(opts, :row_limit, 100)
    event_limit = Keyword.get(opts, :event_limit)

    if Keyword.get(opts, :exclude_ended, false) do
      list_not_ended_confirmed_tickets_for_user(user_id, event_limit, row_limit)
    else
      list_confirmed_tickets_starting_today_for_user(
        user_id,
        event_limit,
        row_limit
      )
    end
  end

  defp list_confirmed_tickets_starting_today_for_user(
         user_id,
         event_limit,
         row_limit
       ) do
    start_boundary = {:starts_on_or_after, start_of_today_in_pst_as_utc()}

    event_ids =
      if event_limit do
        user_id
        |> upcoming_confirmed_tickets_for_user_base_query(start_boundary)
        |> group_by([t, e], [e.id])
        |> order_by([t, e], asc: min(e.start_date), asc: min(e.start_time))
        |> limit(^event_limit)
        |> select([t, e], e.id)
        |> Repo.all()
      end

    user_id
    |> list_upcoming_confirmed_tickets_for_user_query(
      start_boundary,
      ticket_query_opts(event_ids, row_limit)
    )
    |> Repo.all()
  end

  # An event can run past its start (multi-day, or underway right now), so the
  # SQL side only narrows to events whose last calendar day is not behind us;
  # the precise "is it over yet" check happens in Elixir via `EventDateTime`.
  defp list_not_ended_confirmed_tickets_for_user(
         user_id,
         event_limit,
         row_limit
       ) do
    # One day of slack: an event without `end_date` that runs past midnight
    # ends on the day after its stored `start_date`.
    boundary = {:ends_on_or_after, Date.add(Ysc.TimeZone.today(), -1)}
    now = DateTime.utc_now()

    candidates =
      user_id
      |> upcoming_confirmed_tickets_for_user_base_query(boundary)
      |> group_by([t, e], [e.id])
      |> order_by([t, e], asc: min(e.start_date), asc: min(e.start_time))
      |> select([t, e], %{
        id: e.id,
        start_date: min(e.start_date),
        start_time: min(e.start_time),
        end_date: min(e.end_date),
        end_time: min(e.end_time)
      })
      |> Repo.all()
      |> Enum.reject(&EventDateTime.ended?(&1, now))

    event_ids =
      candidates
      |> maybe_take(event_limit)
      |> Enum.map(& &1.id)

    user_id
    |> list_upcoming_confirmed_tickets_for_user_query(
      boundary,
      ticket_query_opts(event_ids, row_limit)
    )
    |> Repo.all()
  end

  defp maybe_take(list, nil), do: list
  defp maybe_take(list, limit), do: Enum.take(list, limit)

  defp ticket_query_opts(nil, row_limit), do: [row_limit: row_limit]
  defp ticket_query_opts(event_ids, _row_limit), do: [event_ids: event_ids]

  defp maybe_where_event_ids(query, nil), do: query

  defp maybe_where_event_ids(query, []), do: where(query, false)

  defp maybe_where_event_ids(query, event_ids) do
    where(query, [t], t.event_id in ^event_ids)
  end

  defp maybe_limit_tickets(query, nil), do: query

  defp maybe_limit_tickets(query, row_limit), do: limit(query, ^row_limit)

  # Join `events` by id (not `assoc`) so `preload: event` is a separate
  # SELECT of summary columns — joining `assoc` would force Ecto to use the
  # join row and load `raw_details` / `rendered_details`.
  defp upcoming_confirmed_tickets_for_user_base_query(user_id, boundary) do
    Ticket
    |> where([t], t.user_id == ^user_id and t.status == :confirmed)
    |> join(:inner, [t], e in Event, on: e.id == t.event_id)
    |> where([t, e], not is_nil(e.start_date))
    |> where_event_not_before(boundary)
  end

  defp where_event_not_before(query, {:starts_on_or_after, %DateTime{} = at}) do
    where(query, [t, e], e.start_date >= ^at)
  end

  # `end_date`/`start_date` are Pacific calendar days stored as datetimes, so
  # compare by calendar day.
  defp where_event_not_before(query, {:ends_on_or_after, %Date{} = day}) do
    where(
      query,
      [t, e],
      fragment("coalesce(?, ?)::date", e.end_date, e.start_date) >=
        type(^day, :date)
    )
  end

  defp list_upcoming_confirmed_tickets_for_user_query(
         user_id,
         start_boundary,
         opts
       ) do
    event_ids = Keyword.get(opts, :event_ids)
    row_limit = Keyword.get(opts, :row_limit)
    event_card_query = event_summary_preload_query()
    tier_query = home_ticket_tier_preload_query()
    order_query = home_ticket_order_preload_query()

    user_id
    |> upcoming_confirmed_tickets_for_user_base_query(start_boundary)
    |> maybe_where_event_ids(event_ids)
    |> maybe_limit_tickets(row_limit)
    |> order_by([t, e], asc: e.start_date, asc: e.start_time)
    |> select([t], struct(t, ^@home_ticket_fields))
    |> preload(
      event: ^event_card_query,
      ticket_tier: ^tier_query,
      ticket_order: ^order_query
    )
  end

  defp home_ticket_tier_preload_query do
    from(tt in TicketTier, select: struct(tt, ^@home_ticket_tier_fields))
  end

  defp home_ticket_order_preload_query do
    from(to in TicketOrder, select: struct(to, ^@home_ticket_order_fields))
  end

  defp event_card_user_preload_query do
    avatar_query = event_card_avatar_preload_query()

    from(u in User,
      select: struct(u, ^@event_card_user_fields),
      preload: [current_avatar: ^avatar_query]
    )
  end

  defp event_card_avatar_preload_query do
    from(a in Avatar, select: struct(a, ^@event_card_avatar_fields))
  end

  defp list_event_hosts_by_event_id_query(event_id) do
    avatar_query = event_card_avatar_preload_query()

    from(u in User,
      join: eh in "event_hosts",
      on: eh.user_id == u.id,
      where: eh.event_id == type(^event_id, Ecto.ULID),
      order_by: [asc: eh.user_id],
      select: struct(u, ^@event_card_user_fields),
      preload: [current_avatar: ^avatar_query]
    )
  end

  defp attendee_users_query(user_ids) do
    avatar_query = event_card_avatar_preload_query()

    from(u in User,
      where: u.id in ^user_ids,
      select: struct(u, ^@event_card_user_fields),
      preload: [current_avatar: ^avatar_query]
    )
  end

  defp event_summary_preload_query do
    from(e in Event, select: struct(e, ^Event.summary_fields()))
  end

  # `start_date`/`end_date` are Pacific calendar days stored as datetimes, so
  # narrow by calendar day here; the exact "is it over" check is done by the
  # caller via `EventDateTime.ended?/2`.
  defp upcoming_published_events_summary_query(%Date{} = since_day) do
    from e in Event,
      where: not is_nil(e.start_date),
      where:
        fragment("coalesce(?, ?)::date", e.end_date, e.start_date) >=
          type(^since_day, :date),
      where: e.state == :published,
      order_by: [asc: e.start_date],
      select: struct(e, ^Event.summary_fields())
  end

  defp start_of_today_in_pst_as_utc do
    "America/Los_Angeles"
    |> DateTime.now!()
    |> DateTime.to_date()
    |> DateTime.new!(~T[00:00:00], "America/Los_Angeles")
    |> DateTime.shift_zone!("Etc/UTC")
  end

  defp order_records_by_ids(records, ids) do
    by_id = Map.new(records, &{&1.id, &1})

    Enum.flat_map(ids, fn id ->
      case Map.fetch(by_id, id) do
        {:ok, record} -> [record]
        :error -> []
      end
    end)
  end

  @doc """
  Loads events by id in one query. Returns records in the same order as `ids`
  (skipping missing ids).

  Used by newsletter send/preview. Selects `Event.summary_fields/0` so the
  blast never detoasts `raw_details` / `rendered_details`.

  ## Options

    * `:preloads` - association preloads (default `[]`)
  """
  def list_events_by_ids(ids, opts \\ []) when is_list(ids) do
    preloads = Keyword.get(opts, :preloads, [])
    ids = Enum.uniq(Enum.reject(ids, &is_nil/1))

    if ids == [] do
      []
    else
      ids
      |> events_by_ids_query(preloads)
      |> Repo.all()
      |> order_records_by_ids(ids)
    end
  end

  defp events_by_ids_query(ids, preloads) do
    from(e in Event,
      where: e.id in ^ids,
      select: struct(e, ^Event.summary_fields()),
      preload: ^slim_event_preloads(preloads)
    )
  end

  @doc """
  List upcoming events that a user has tickets for.
  """
  def list_upcoming_events_for_user(user_id) do
    event_query =
      from(e in Event,
        select: struct(e, ^Event.summary_fields()),
        preload: [cover_image: ^cover_image_query()]
      )

    Ticket
    |> where([t], t.user_id == ^user_id)
    |> join(:left, [t], e in Event, on: e.id == t.event_id)
    |> join(:left, [t], tt in assoc(t, :ticket_tier), as: :ticket_tier)
    |> where([t, e], e.start_date > ^DateTime.utc_now())
    |> where([t, e], e.state in [:published, :cancelled])
    |> preload([ticket_tier: tt],
      event: ^event_query,
      ticket_tier: tt
    )
    |> order_by([t, e], asc: e.start_date)
    |> Repo.all()
  end

  @doc """
  Create a ticket detail for a ticket.
  """
  def create_ticket_detail(attrs \\ %{}) do
    %TicketDetail{}
    |> TicketDetail.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Create or update ticket details for a list of tickets.

  Upserts on `ticket_id` so saving attendee info before a redirect payment
  and again on `payment-success` does not insert duplicate rows.

  Validates every row first, then writes them in a single `INSERT ... ON
  CONFLICT` so checkout and payment-success do not pay N round-trips.

  Returns {:ok, list} on success, {:error, reason} on failure.
  """
  def create_ticket_details(ticket_details_list)
      when is_list(ticket_details_list) do
    changesets = Enum.map(ticket_details_list, &ticket_detail_changeset/1)

    case Enum.find(changesets, &(not &1.valid?)) do
      %Ecto.Changeset{} = invalid ->
        {:error, invalid}

      nil ->
        insert_ticket_details(changesets)
    end
  end

  # `identity: false` marks tickets whose tier asks questions but not who is
  # attending, so name and email aren't required. See `AttendeeInfo.build_detail/2`.
  defp ticket_detail_changeset(attrs) do
    {identity?, attrs} = Map.pop(attrs, :identity, true)
    {email?, attrs} = Map.pop(attrs, :require_email, true)

    TicketDetail.changeset(%TicketDetail{}, attrs,
      identity: identity?,
      require_email: email?
    )
  end

  defp insert_ticket_details([]) do
    {:ok, []}
  end

  defp insert_ticket_details(changesets) do
    # Last-wins for duplicate ticket_ids in one call, matching sequential upserts
    # without PostgreSQL rejecting a second ON CONFLICT for the same row.
    changesets =
      changesets
      |> Enum.reverse()
      |> Enum.uniq_by(&Ecto.Changeset.get_field(&1, :ticket_id))
      |> Enum.reverse()

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    ticket_ids = Enum.map(changesets, &Ecto.Changeset.get_field(&1, :ticket_id))
    rows = Enum.map(changesets, &ticket_detail_insert_row(&1, now))

    try do
      {_count, inserted} =
        Repo.insert_all(TicketDetail, rows,
          on_conflict:
            {:replace, [:first_name, :last_name, :email, :answers, :updated_at]},
          conflict_target: :ticket_id,
          returning: true
        )

      by_ticket_id = Map.new(inserted, &{&1.ticket_id, &1})
      {:ok, Enum.map(ticket_ids, &Map.fetch!(by_ticket_id, &1))}
    rescue
      error in [Ecto.ConstraintError, Postgrex.Error] ->
        {:error, ticket_detail_constraint_changeset(changesets, error)}
    end
  end

  defp ticket_detail_insert_row(changeset, now) do
    %{
      id: Ecto.ULID.generate(),
      ticket_id: Ecto.Changeset.get_field(changeset, :ticket_id),
      first_name: Ecto.Changeset.get_field(changeset, :first_name),
      last_name: Ecto.Changeset.get_field(changeset, :last_name),
      email: Ecto.Changeset.get_field(changeset, :email),
      answers: Ecto.Changeset.get_field(changeset, :answers) || %{},
      inserted_at: now,
      updated_at: now
    }
  end

  defp ticket_detail_constraint_changeset([changeset | _], _error) do
    changeset
    |> Map.put(:action, :insert)
    |> Ecto.Changeset.add_error(:ticket_id, "does not exist",
      constraint: :foreign,
      constraint_name: "ticket_details_ticket_id_fkey"
    )
  end

  @doc """
  Get ticket detail for a ticket.
  """
  def get_ticket_detail_for_ticket(ticket_id) do
    Repo.get_by(TicketDetail, ticket_id: ticket_id)
  end

  @doc """
  Batch-load ticket registration details for many tickets in one query.

  Returns a map of `ticket_id => %TicketDetail{}`.
  """
  def list_ticket_details_for_ticket_ids(ticket_ids) when is_list(ticket_ids) do
    ticket_ids = ticket_ids |> Enum.uniq() |> Enum.reject(&is_nil/1)

    if ticket_ids == [] do
      %{}
    else
      TicketDetail
      |> where([td], td.ticket_id in ^ticket_ids)
      |> Repo.all()
      |> Map.new(&{&1.ticket_id, &1})
    end
  end

  # Registration Management Functions

  @doc """
  Create a registration (ticket detail) for a ticket.

  ## Parameters
  - `attrs`: Map containing `ticket_id`, `first_name`, `last_name`, `email`
    and optionally `answers`
  - `opts`: pass `identity: false` when the name and email are optional
    (see `Ysc.Events.TicketDetail.changeset/3`)

  ## Returns
  - `{:ok, registration}` on success
  - `{:error, changeset}` on failure
  """
  def create_registration(attrs \\ %{}, opts \\ []) do
    %TicketDetail{}
    |> TicketDetail.changeset(attrs, opts)
    |> Repo.insert()
  end

  @doc """
  Update an existing registration.

  ## Parameters
  - `registration`: The TicketDetail struct to update
  - `attrs`: Map containing fields to update (`first_name`, `last_name`, `email`, `answers`)
  - `opts`: same as `create_registration/2`

  ## Returns
  - `{:ok, registration}` on success
  - `{:error, changeset}` on failure
  """
  def update_registration(%TicketDetail{} = registration, attrs, opts \\ []) do
    registration
    |> TicketDetail.changeset(attrs, opts)
    |> Repo.update()
  end

  @doc """
  Get registration for a ticket.

  This is an alias for `get_ticket_detail_for_ticket/1` for clarity.

  ## Parameters
  - `ticket_id`: The ID of the ticket

  ## Returns
  - `%TicketDetail{}` if found
  - `nil` if not found
  """
  def get_registration_for_ticket(ticket_id) do
    get_ticket_detail_for_ticket(ticket_id)
  end

  @doc """
  Delete a registration.

  ## Parameters
  - `registration`: The TicketDetail struct to delete

  ## Returns
  - `{:ok, registration}` on success
  - `{:error, changeset}` on failure
  """
  def delete_registration(%TicketDetail{} = registration) do
    Repo.delete(registration)
  end

  @doc """
  Check if registration is required for a ticket based on its ticket tier.

  ## Parameters
  - `ticket`: The Ticket struct or ticket_id

  ## Returns
  - `true` if registration is required
  - `false` otherwise

  ## Examples

      iex> registration_required?(ticket)
      true

      iex> registration_required?(ticket_id)
      false
  """
  def registration_required?(%Ticket{} = ticket) do
    # Handle case where ticket_tier is not preloaded
    ticket_tier =
      case ticket.ticket_tier do
        %Ecto.Association.NotLoaded{} ->
          if ticket.ticket_tier_id do
            get_ticket_tier(ticket.ticket_tier_id)
          else
            nil
          end

        tier ->
          tier
      end

    case ticket_tier do
      %TicketTier{requires_registration: true} -> true
      %TicketTier{requires_registration: false} -> false
      _ -> false
    end
  end

  def registration_required?(ticket_id) when is_binary(ticket_id) do
    case Repo.get(Ticket, ticket_id) do
      nil -> false
      ticket -> registration_required?(ticket)
    end
  end

  def registration_required?(_), do: false

  # Ticket Reservation Management Functions

  @doc """
  Create a new ticket reservation.
  """
  def create_ticket_reservation(attrs \\ %{}) do
    %TicketReservation{}
    |> TicketReservation.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, reservation} ->
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketReservationCreated{
          ticket_reservation: reservation,
          event_id: reservation_event_id(reservation.ticket_tier_id)
        })

        schedule_ticket_reservation_created_notification(reservation)

        {:ok, reservation}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Schedules the member-facing email for a newly created ticket reservation (admin hold).

  Best-effort: failures are logged and do not affect the reservation insert.
  """
  def schedule_ticket_reservation_created_notification(
        %TicketReservation{} = reservation
      ) do
    require Ysc.Logging

    reservation =
      Repo.preload(reservation, [:user, :created_by, ticket_tier: :event])

    cond do
      is_nil(reservation.user) ->
        Ysc.Logging.debug("Skipping ticket reservation email: missing user",
          ticket_reservation_id: reservation.id
        )

        :skipped

      reservation.user.email in [nil, ""] ->
        Ysc.Logging.debug(
          "Skipping ticket reservation email: user has no email",
          ticket_reservation_id: reservation.id,
          user_id: reservation.user_id
        )

        :skipped

      true ->
        try do
          email_mod = YscWeb.Emails.TicketReservationCreated
          email_data = email_mod.prepare_email_data(reservation)
          subject = email_mod.get_subject(email_data)
          idempotency_key = "ticket_reservation_created_#{reservation.id}"

          case YscWeb.Emails.Notifier.schedule_email(
                 reservation.user.email,
                 idempotency_key,
                 subject,
                 email_mod.get_template_name(),
                 email_data,
                 "",
                 reservation.user_id
               ) do
            %Oban.Job{} = job ->
              Ysc.Logging.info(
                "Ticket reservation notification email scheduled",
                ticket_reservation_id: reservation.id,
                user_id: reservation.user_id,
                oban_job_id: job.id
              )

              {:ok, job}

            {:error, reason} = error ->
              Ysc.Logging.error(
                "Failed to schedule ticket reservation notification email",
                error: inspect(reason),
                extra: %{
                  ticket_reservation_id: reservation.id,
                  user_id: reservation.user_id
                },
                tags: %{
                  "operation" =>
                    "schedule_ticket_reservation_created_notification"
                }
              )

              error
          end
        rescue
          error ->
            Ysc.Logging.error(
              "Failed to prepare ticket reservation notification email",
              error: error,
              stacktrace: __STACKTRACE__,
              extra: %{
                ticket_reservation_id: reservation.id,
                user_id: reservation.user_id
              },
              tags: %{
                "operation" =>
                  "schedule_ticket_reservation_created_notification"
              }
            )

            {:error, :email_prepare_failed}
        end
    end
  end

  @doc """
  Get a ticket reservation by ID.
  """
  def get_ticket_reservation!(id) do
    Repo.get!(TicketReservation, id)
    |> Repo.preload([:ticket_tier, :user, :created_by, :ticket_order])
  end

  @doc """
  Get a ticket reservation by ID, returns nil if not found.
  """
  def get_ticket_reservation(id) do
    case Repo.get(TicketReservation, id) do
      nil ->
        nil

      reservation ->
        Repo.preload(reservation, [
          :ticket_tier,
          :user,
          :created_by,
          :ticket_order
        ])
    end
  end

  # Event page, member settings, and admin reservation cards: hold window +
  # discount. Omits notes, ticket_order, and created_by (those lists never
  # render grant copy or the admin who created the hold).
  @ticket_reservation_hold_fields [
    :id,
    :ticket_tier_id,
    :user_id,
    :quantity,
    :discount_percentage,
    :expires_at,
    :status
  ]

  # Admin reservation cards: member name/email only — skip hashed_password,
  # bios, Stripe ids that `preload([:user, :created_by])` would SELECT.
  @ticket_reservation_user_fields [:id, :first_name, :last_name, :email]

  # Member settings "tickets reserved for you": tier name + event title/id
  # for the finish-buying link. Skip tier description, attendee_questions,
  # and event body HTML.
  @ticket_reservation_hold_tier_fields [:id, :name, :event_id]
  @ticket_reservation_hold_event_fields [
    :id,
    :title,
    :start_date,
    :end_date,
    :state
  ]

  @doc """
  List all ticket reservations for a ticket tier.
  """
  def list_ticket_reservations_for_tier(tier_id) do
    ticket_reservation_user_query = ticket_reservation_user_preload_query()

    TicketReservation
    |> where([tr], tr.ticket_tier_id == ^tier_id)
    |> order_by([tr], desc: tr.inserted_at)
    |> select([tr], struct(tr, ^@ticket_reservation_hold_fields))
    |> preload(user: ^ticket_reservation_user_query)
    |> Repo.all()
  end

  @doc """
  Scopes a `TicketReservation` query to rows that still count as an active hold.

  `status` must be `"active"` and, when `expires_at` is set, it must be strictly
  after `DateTime.utc_now/0` (same rule as checkout, capacity, and fulfillment).
  """
  def where_ticket_reservation_hold_active(query) do
    now = DateTime.utc_now()

    where(
      query,
      [tr],
      tr.status == "active" and (is_nil(tr.expires_at) or tr.expires_at > ^now)
    )
  end

  @doc """
  List ticket reservations for a user for a specific event.

  Only returns holds that are still valid for pricing (`expires_at` unset or in the future).

  Struct-selects hold columns used on the public event page (quantity and
  discount). Does not preload the member, grant author, order, or tier —
  checkout already has the tier list, and the viewer is `current_user`.
  """
  def list_ticket_reservations_for_user(user_id, event_id) do
    user_id
    |> ticket_reservations_for_user_query(event_id)
    |> Repo.all()
  end

  defp ticket_reservations_for_user_query(user_id, event_id) do
    TicketReservation
    |> join(:inner, [tr], tt in TicketTier, on: tr.ticket_tier_id == tt.id)
    |> where([tr, tt], tr.user_id == ^user_id and tt.event_id == ^event_id)
    |> where_ticket_reservation_hold_active()
    |> order_by([tr], desc: tr.inserted_at)
    |> select([tr], struct(tr, ^@ticket_reservation_hold_fields))
  end

  @doc """
  Active ticket holds for a member: `status` is `\"active\"` and the hold window
  is still open (`expires_at` unset or in the future). These apply at checkout.

  Fulfilled, cancelled, or lapsed holds are excluded.

  Struct-selects the reservation, tier name, and event title/id used on
  Membership → My Bookings & Payments. Omits event body HTML and unused
  tier columns.
  """
  def list_active_ticket_holds_for_user(user_id) do
    user_id
    |> ticket_reservations_for_user_with_tier_query()
    |> where_ticket_reservation_hold_active()
    |> Repo.all()
  end

  @doc """
  Lists every ticket reservation for the member (`user_id`), in any status,
  newest first.

  Same slim `ticket_tier` / `event` columns as
  `list_active_ticket_holds_for_user/1`.
  """
  def list_all_ticket_reservations_for_user(user_id) do
    user_id
    |> ticket_reservations_for_user_with_tier_query()
    |> Repo.all()
  end

  defp ticket_reservations_for_user_with_tier_query(user_id) do
    event_query =
      from(e in Event,
        select: struct(e, ^@ticket_reservation_hold_event_fields)
      )

    tier_query =
      from(tt in TicketTier,
        select: struct(tt, ^@ticket_reservation_hold_tier_fields),
        preload: [event: ^event_query]
      )

    from(tr in TicketReservation,
      where: tr.user_id == ^user_id,
      order_by: [desc: tr.inserted_at],
      select: struct(tr, ^@ticket_reservation_hold_fields),
      preload: [ticket_tier: ^tier_query]
    )
  end

  @doc """
  List reservations for a tier that still count toward holds and discounts.

  Excludes `status: "active"` rows whose `expires_at` is in the past (those remain
  in the database until fulfilled or cancelled; see `list_expired_active_reservations_for_tier/1`).
  """
  def list_active_reservations_for_tier(tier_id) do
    tier_id
    |> List.wrap()
    |> list_active_reservations_for_tiers()
    |> Map.get(tier_id, [])
  end

  @doc """
  Batch version of `list_active_reservations_for_tier/1`.

  Returns a map of `tier_id => [reservations]` so the admin tickets tab can load
  holds for every tier in two queries instead of 2×N per-tier round trips.
  """
  def list_active_reservations_for_tiers(tier_ids) when is_list(tier_ids) do
    tier_ids = Enum.uniq(tier_ids)

    if tier_ids == [] do
      %{}
    else
      tier_ids
      |> ticket_reservations_for_tiers_query()
      |> where_ticket_reservation_hold_active()
      |> load_reservations_grouped_by_tier(tier_ids)
    end
  end

  @doc """
  Active `status` reservations whose `expires_at` is set and not after now.

  Used so admins can see lapsed holds that still occupy a row until cancelled or fulfilled.
  """
  def list_expired_active_reservations_for_tier(tier_id) do
    tier_id
    |> List.wrap()
    |> list_expired_active_reservations_for_tiers()
    |> Map.get(tier_id, [])
  end

  @doc """
  Batch version of `list_expired_active_reservations_for_tier/1`.

  See `list_active_reservations_for_tiers/1`.
  """
  def list_expired_active_reservations_for_tiers(tier_ids)
      when is_list(tier_ids) do
    tier_ids = Enum.uniq(tier_ids)
    now = DateTime.utc_now()

    if tier_ids == [] do
      %{}
    else
      tier_ids
      |> ticket_reservations_for_tiers_query()
      |> where([tr], tr.status == "active")
      |> where([tr], not is_nil(tr.expires_at) and tr.expires_at <= ^now)
      |> load_reservations_grouped_by_tier(tier_ids)
    end
  end

  defp ticket_reservations_for_tiers_query(tier_ids) do
    ticket_reservation_user_query = ticket_reservation_user_preload_query()

    from(tr in TicketReservation,
      where: tr.ticket_tier_id in ^tier_ids,
      order_by: [desc: tr.inserted_at],
      select: struct(tr, ^@ticket_reservation_hold_fields),
      preload: [user: ^ticket_reservation_user_query]
    )
  end

  defp ticket_reservation_user_preload_query do
    from(u in User, select: struct(u, ^@ticket_reservation_user_fields))
  end

  defp load_reservations_grouped_by_tier(query, tier_ids) do
    query
    |> Repo.all()
    |> Enum.group_by(& &1.ticket_tier_id)
    |> reservations_by_tier(tier_ids)
  end

  defp reservations_by_tier(grouped, tier_ids) do
    Map.new(tier_ids, fn tier_id -> {tier_id, Map.get(grouped, tier_id, [])} end)
  end

  @doc """
  Fulfill a ticket reservation by linking it to a completed ticket order.

  Use `claim_ticket_reservation/2` for a checkout that has not been paid yet.
  """
  def fulfill_ticket_reservation(
        %TicketReservation{} = reservation,
        ticket_order_id
      ) do
    transition_active_reservation(reservation, ticket_order_id, "fulfilled")
  end

  @doc """
  Claims a ticket reservation for a pending (unpaid) ticket order.

  The hold moves `active` → `pending` and is linked to the order, so the order
  is priced with the hold's discount and the hold stops counting against
  availability (the order's own tickets do). It is only consumed
  (`fulfilled`) when the order completes — see
  `consume_reservations_for_order/1` — and goes back to `active` if the
  checkout is abandoned — see `restore_claimed_reservations_for_orders/1`.
  """
  def claim_ticket_reservation(
        %TicketReservation{} = reservation,
        ticket_order_id
      ) do
    transition_active_reservation(reservation, ticket_order_id, "pending")
  end

  defp transition_active_reservation(reservation, ticket_order_id, status) do
    now = DateTime.utc_now()

    case Repo.update_all(
           from(tr in TicketReservation,
             where: tr.id == ^reservation.id,
             where: tr.status == "active",
             where: is_nil(tr.expires_at) or tr.expires_at > ^now
           ),
           set: [
             status: status,
             fulfilled_at: if(status == "fulfilled", do: now),
             ticket_order_id: ticket_order_id
           ]
         ) do
      {1, _} ->
        reservation = Repo.get!(TicketReservation, reservation.id)
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketReservationFulfilled{
          ticket_reservation: reservation,
          event_id: reservation_event_id(reservation.ticket_tier_id)
        })

        {:ok, reservation}

      {0, _} ->
        {:error, :reservation_not_active}
    end
  end

  @doc """
  Returns holds claimed by abandoned ticket orders to `active`.

  Checkout claims a hold (`active` → `pending`) when the order is created. If
  the buyer then cancels, or the payment window lapses, the tickets are
  released and the hold must come back, otherwise the next checkout would be
  priced at full fare. Call this after cancelling or expiring pending orders.

  `ticket_order_id` is deliberately kept on the restored row: repricing an
  order counts holds linked to it, so a late-succeeding payment on an expired
  order still matches its discounted total. A later checkout claims the hold
  again and overwrites the link.

  `fulfilled` rows are restored too: before holds were only consumed on
  completion, checkout fulfilled them up front. An order that never completed
  cannot legitimately have consumed a hold.

  A hold whose `expires_at` has passed is restored as an `active` row that is
  no longer in effect, and is later cancelled by
  `expire_passed_ticket_reservations/1`.

  Returns the number of holds restored.
  """
  def restore_claimed_reservations_for_orders(ticket_order_ids)
      when is_list(ticket_order_ids) do
    Ysc.Waitlist.Discounts.restore_for_orders(ticket_order_ids)

    case ticket_order_ids do
      [] ->
        0

      ids ->
        {count, restored} =
          from(tr in TicketReservation,
            where:
              tr.ticket_order_id in ^ids and
                tr.status in ["pending", "fulfilled"],
            select: tr
          )
          |> Repo.update_all(set: [status: "active", fulfilled_at: nil])

        if count > 0 do
          invalidate_event_caches()

          Enum.each(restored, fn reservation ->
            # Same UI refresh as a newly created hold: availability and the
            # buyer's reserved/discounted tiers change.
            broadcast(%Ysc.MessagePassingEvents.TicketReservationCreated{
              ticket_reservation: reservation,
              event_id: reservation_event_id(reservation.ticket_tier_id)
            })
          end)
        end

        count
    end
  end

  @doc """
  Consumes the holds linked to a ticket order once it has completed.

  Moves `pending` holds to `fulfilled`. `active` holds still linked to the
  order are consumed too: that is an order that expired (holds handed back by
  `restore_claimed_reservations_for_orders/1`) and was then completed by a
  late-succeeding payment that was priced with them.

  Returns the number of holds consumed.
  """
  def consume_reservations_for_order(ticket_order_id) do
    now = DateTime.utc_now()
    Ysc.Waitlist.Discounts.consume_for_order(ticket_order_id)

    {count, _} =
      from(tr in TicketReservation,
        where:
          tr.ticket_order_id == ^ticket_order_id and
            tr.status in ["pending", "active"]
      )
      |> Repo.update_all(set: [status: "fulfilled", fulfilled_at: now])

    if count > 0, do: invalidate_event_caches()

    count
  end

  @doc """
  Cancel a ticket reservation.

  Only rows still `active` are cancelled. A conditional update prevents a race
  where checkout fulfills the hold concurrently — a plain changeset update could
  overwrite `fulfilled` with `cancelled` while leaving `ticket_order_id` set.
  """
  def cancel_ticket_reservation(%TicketReservation{} = reservation) do
    now = DateTime.utc_now()

    case Repo.update_all(
           from(tr in TicketReservation,
             where: tr.id == ^reservation.id,
             where: tr.status == "active"
           ),
           set: [status: "cancelled", cancelled_at: now]
         ) do
      {1, _} ->
        reservation = Repo.get!(TicketReservation, reservation.id)
        event_id = reservation_event_id(reservation.ticket_tier_id)
        Ysc.Waitlist.seats_freed(event_id)
        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketReservationCancelled{
          ticket_reservation: reservation,
          event_id: event_id
        })

        {:ok, reservation}

      {0, _} ->
        {:error, :reservation_not_active}
    end
  end

  @doc """
  Cancels active ticket reservations whose `expires_at` has passed.

  Only rows with `status: \"active\"`, a non-nil `expires_at`, and
  `expires_at <= DateTime.utc_now/0` are processed (same rows as
  `list_expired_active_reservations_for_tier/1`). Indefinite holds are skipped.

  Atomically cancels each candidate row only if it is still `active` and past
  `expires_at`. That avoids a race where checkout fulfills the hold after the
  expiry job selected the id but before cancellation — `Repo.get/1` plus
  `cancel_ticket_reservation/1` could otherwise overwrite `fulfilled` with
  `cancelled`.

  Successful cancellations broadcast `TicketReservationCancelled` like
  `cancel_ticket_reservation/1`.

  ## Options

  - `:limit` — max reservations to process in one run (default `500`).

  Returns `{:ok, %{cancelled: integer, failed: integer, total_pending: integer,
  backlog_remaining: integer}}` where `total_pending` is the count of rows
  matching the expiry criteria before this batch, and `backlog_remaining` is
  `max(0, total_pending - cancelled)` (rows still to clear on later runs,
  including failed attempts and any not yet processed due to `:limit`).
  """
  def expire_passed_ticket_reservations(opts \\ []) do
    limit = Keyword.get(opts, :limit, 500)
    now = DateTime.utc_now()

    pending_query =
      from(tr in TicketReservation,
        where: tr.status == "active",
        where: not is_nil(tr.expires_at) and tr.expires_at <= ^now
      )

    total_pending =
      pending_query
      |> select([tr], count(tr.id))
      |> Repo.one()

    ids =
      pending_query
      |> order_by([tr], asc: tr.expires_at)
      |> limit(^limit)
      |> select([tr], tr.id)
      |> Repo.all()

    {cancelled, failed} =
      Enum.reduce(ids, {0, 0}, fn id, {c_acc, f_acc} ->
        case cancel_expired_ticket_reservation_atomically(id, now) do
          {:ok, _} -> {c_acc + 1, f_acc}
          :skipped -> {c_acc, f_acc}
        end
      end)

    backlog_remaining = max(0, total_pending - cancelled)

    {:ok,
     %{
       cancelled: cancelled,
       failed: failed,
       total_pending: total_pending,
       backlog_remaining: backlog_remaining
     }}
  end

  defp cancel_expired_ticket_reservation_atomically(reservation_id, now) do
    case Repo.update_all(
           from(tr in TicketReservation,
             where: tr.id == ^reservation_id,
             where: tr.status == "active",
             where: not is_nil(tr.expires_at) and tr.expires_at <= ^now
           ),
           set: [status: "cancelled", cancelled_at: now]
         ) do
      {1, _} ->
        reservation = Repo.get!(TicketReservation, reservation_id)

        invalidate_event_caches()

        broadcast(%Ysc.MessagePassingEvents.TicketReservationCancelled{
          ticket_reservation: reservation,
          event_id: reservation_event_id(reservation.ticket_tier_id)
        })

        {:ok, reservation}

      {0, _} ->
        :skipped
    end
  end

  @doc """
  Batch count of reserved tickets per tier (active, non-expired holds only).

  Returns `%{tier_id => reserved_quantity}`.
  """
  def batch_count_reserved_tickets_for_tiers(tier_ids) when is_list(tier_ids) do
    tier_ids = Enum.uniq(tier_ids)

    if tier_ids == [] do
      %{}
    else
      TicketReservation
      |> where([tr], tr.ticket_tier_id in ^tier_ids)
      |> where_ticket_reservation_hold_active()
      |> group_by([tr], tr.ticket_tier_id)
      |> select([tr], {tr.ticket_tier_id, sum(tr.quantity)})
      |> Repo.all()
      |> Map.new(fn {tier_id, count} -> {tier_id, count || 0} end)
    end
  end

  @doc """
  Sums active reservation holds across non-donation tiers.

  `reserved_counts` is typically from `batch_count_reserved_tickets_for_tiers/1`.
  """
  def non_donation_reserved_count_from_tiers(ticket_tiers, reserved_counts)
      when is_list(ticket_tiers) and is_map(reserved_counts) do
    ticket_tiers
    |> Enum.reject(fn tier ->
      tier_type = Map.get(tier, :type) || Map.get(tier, "type")
      tier_type == :donation or tier_type == "donation"
    end)
    |> Enum.reduce(0, fn tier, acc ->
      tier_id = Map.get(tier, :id) || Map.get(tier, "id")
      acc + Map.get(reserved_counts, tier_id, 0)
    end)
  end

  @doc """
  Batch count of seats per tier that are held but not yet sold: active
  reservations plus pending (checkout in progress) tickets, and seats kept for
  the waitlist.

  Returns `%{tier_id => held_quantity}`. Checkout counts pending tickets toward
  capacity, so public availability must subtract these too.
  """
  def batch_count_held_tickets_for_tiers([]), do: %{}

  def batch_count_held_tickets_for_tiers(tier_ids) when is_list(tier_ids) do
    tier_ids
    |> Enum.uniq()
    |> held_ticket_counts_for_tiers_query()
    |> Repo.all()
    |> Map.new()
    |> add_waitlist_holds(Ysc.Waitlist.Holds.for_tiers(tier_ids))
  end

  defp add_waitlist_holds(counts, %{tiers: held}),
    do: Map.merge(counts, held, fn _tier_id, a, b -> a + b end)

  @doc """
  Same totals as `batch_count_held_tickets_for_tiers/1`, keyed by every tier
  on the event. Used on the public event page so holds can load in parallel
  with the tier list instead of waiting for it.
  """
  def batch_count_held_tickets_for_event(event_id) when is_binary(event_id) do
    event_id
    |> held_ticket_counts_for_event_query()
    |> Repo.all()
    |> Map.new()
    |> add_waitlist_holds(Ysc.Waitlist.Holds.for_event(event_id))
  end

  defp held_ticket_counts_for_tiers_query(tier_ids) do
    reserved =
      TicketReservation
      |> where([tr], tr.ticket_tier_id in ^tier_ids)
      |> where_ticket_reservation_hold_active()
      |> group_by([tr], tr.ticket_tier_id)
      |> select([tr], %{
        ticket_tier_id: tr.ticket_tier_id,
        quantity: type(coalesce(sum(tr.quantity), 0), :integer)
      })

    pending =
      from(t in Ticket,
        where: t.ticket_tier_id in ^tier_ids and t.status == :pending,
        group_by: t.ticket_tier_id,
        select: %{
          ticket_tier_id: t.ticket_tier_id,
          quantity: type(count(t.id), :integer)
        }
      )
      |> Ysc.Waitlist.Holds.where_takes_seat()

    sum_held_ticket_counts(reserved, pending)
  end

  defp held_ticket_counts_for_event_query(event_id) do
    reserved =
      TicketReservation
      |> join(:inner, [tr], tt in TicketTier, on: tr.ticket_tier_id == tt.id)
      |> where([_tr, tt], tt.event_id == ^event_id)
      |> where_ticket_reservation_hold_active()
      |> group_by([tr], tr.ticket_tier_id)
      |> select([tr], %{
        ticket_tier_id: tr.ticket_tier_id,
        quantity: type(coalesce(sum(tr.quantity), 0), :integer)
      })

    pending =
      from(t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        where: tt.event_id == ^event_id and t.status == :pending,
        group_by: t.ticket_tier_id,
        select: %{
          ticket_tier_id: t.ticket_tier_id,
          quantity: type(count(t.id), :integer)
        }
      )
      |> Ysc.Waitlist.Holds.where_takes_seat()

    sum_held_ticket_counts(reserved, pending)
  end

  defp sum_held_ticket_counts(reserved, pending) do
    from(h in subquery(union_all(reserved, ^pending)),
      group_by: h.ticket_tier_id,
      select: {h.ticket_tier_id, type(sum(h.quantity), :integer)}
    )
  end

  defp pending_ticket_counts_for_tiers_query(tier_ids) do
    from(t in Ticket,
      where: t.ticket_tier_id in ^tier_ids and t.status == :pending,
      group_by: t.ticket_tier_id,
      select: {t.ticket_tier_id, count(t.id)}
    )
    |> Ysc.Waitlist.Holds.where_takes_seat()
  end

  @doc """
  Count total reserved tickets for a tier (active, non-expired reservations only).
  """
  def count_reserved_tickets_for_tier(tier_id) do
    TicketReservation
    |> where([tr], tr.ticket_tier_id == ^tier_id)
    |> where_ticket_reservation_hold_active()
    |> select([tr], sum(tr.quantity))
    |> Repo.one()
    |> case do
      nil -> 0
      count -> count
    end
  end

  @doc """
  Get the quantity of tickets reserved for a specific user and tier (hold still valid).
  """
  def get_user_reserved_quantity(tier_id, user_id) do
    TicketReservation
    |> where([tr], tr.ticket_tier_id == ^tier_id and tr.user_id == ^user_id)
    |> where_ticket_reservation_hold_active()
    |> select([tr], sum(tr.quantity))
    |> Repo.one()
    |> case do
      nil -> 0
      count -> count
    end
  end

  @doc """
  Subscribe a user to a notification type for an event.
  Safe to call multiple times — duplicate subscriptions are silently ignored.
  """
  def subscribe_to_event_notification(
        %{id: event_id},
        user_id,
        notification_type
      ) do
    %EventNotificationSubscription{}
    |> EventNotificationSubscription.changeset(%{
      event_id: event_id,
      user_id: user_id,
      notification_type: notification_type
    })
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: [:event_id, :user_id, :notification_type]
    )
  end

  @doc """
  Unsubscribe a user from a notification type for an event.
  """
  def unsubscribe_from_event_notification(
        %{id: event_id},
        user_id,
        notification_type
      ) do
    from(s in EventNotificationSubscription,
      where: s.event_id == ^event_id,
      where: s.user_id == ^user_id,
      where: s.notification_type == ^notification_type
    )
    |> Repo.delete_all()

    :ok
  end

  @doc """
  Check if a user is subscribed to a notification type for an event.
  Returns false if user_id is nil.
  """
  def subscribed_to_event_notification?(_event, nil, _notification_type),
    do: false

  def subscribed_to_event_notification?(
        %{id: event_id},
        user_id,
        notification_type
      ) do
    from(s in EventNotificationSubscription,
      where: s.event_id == ^event_id,
      where: s.user_id == ^user_id,
      where: s.notification_type == ^notification_type
    )
    |> Repo.exists?()
  end

  @doc """
  Get all users subscribed to a notification type for an event.
  """
  def get_event_notification_subscribers(event_id, notification_type) do
    event_id
    |> event_notification_subscribers_query(notification_type)
    |> Repo.all()
  end

  @doc false
  def event_notification_subscribers_query(event_id, notification_type) do
    from(s in EventNotificationSubscription,
      join: u in assoc(s, :user),
      where: s.event_id == ^event_id,
      where: s.notification_type == ^notification_type,
      select: struct(u, [:id, :email, :first_name])
    )
  end

  @doc false
  def ci_query_explain_event_notification_subscribers_query do
    event_notification_subscribers_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      "save_the_date"
    )
  end

  @doc """
  Delete all subscriptions for an event and notification type.
  Called after notifications have been sent.
  """
  def delete_event_notification_subscriptions(event_id, notification_type) do
    from(s in EventNotificationSubscription,
      where: s.event_id == ^event_id,
      where: s.notification_type == ^notification_type
    )
    |> Repo.delete_all()

    :ok
  end

  defp schedule_save_the_date_notifications(%Event{} = event) do
    require Ysc.Logging
    scheduled_at = DateTime.add(DateTime.utc_now(), 3600, :second)

    case %{"event_id" => event.id}
         |> YscWeb.Workers.SaveTheDateNotificationWorker.new(
           scheduled_at: scheduled_at
         )
         |> Oban.insert() do
      {:ok, job} ->
        Ysc.Logging.info("Scheduled save-the-date notifications",
          event_id: event.id,
          scheduled_at: job.scheduled_at
        )

      {:error, reason} ->
        Ysc.Logging.error("Failed to schedule save-the-date notifications",
          event_id: event.id,
          error: inspect(reason)
        )
    end
  end

  # --- Event Updates ---

  @doc """
  Creates an event update and enqueues the notification worker.
  """
  def create_event_update(event, attrs) do
    sms_body = Map.get(attrs, :sms_body) || Map.get(attrs, "sms_body")

    changeset =
      %EventUpdate{}
      |> EventUpdate.changeset(attrs)
      |> maybe_put_sms_body(sms_body)
      |> Ecto.Changeset.put_assoc(:event, event)
      |> Ecto.Changeset.put_change(
        :sent_by_id,
        attrs[:sent_by_id] || attrs["sent_by_id"]
      )

    case Repo.insert(changeset) do
      {:ok, event_update} ->
        broadcast(%Ysc.MessagePassingEvents.EventUpdateCreated{
          event_update: event_update,
          event_id: event.id
        })

        {:ok, event_update}

      error ->
        error
    end
  end

  defp maybe_put_sms_body(changeset, sms_body) when is_binary(sms_body) do
    Ecto.Changeset.put_change(changeset, :sms_body, sms_body)
  end

  defp maybe_put_sms_body(changeset, _), do: changeset

  # Public event page: rendered HTML + poster name. Omits Trix source
  # (`raw_body`), SMS copy, and recipient counts the page never shows.
  @public_event_update_fields [
    :id,
    :title,
    :rendered_body,
    :inserted_at,
    :sent_by_id
  ]

  # Admin timeline + sales-chart markers. Omits Trix source (`raw_body`)
  # and SMS body; keeps recipient/SMS flags the timeline prints.
  @admin_event_update_fields [
    :id,
    :event_id,
    :title,
    :rendered_body,
    :show_on_event_page,
    :send_sms,
    :sent_at,
    :recipient_count,
    :sms_recipient_count,
    :inserted_at,
    :sent_by_id
  ]

  @event_update_author_fields [:id, :first_name, :last_name]

  @doc """
  Returns all updates for an event, newest first (admin view).

  Selects timeline columns only — not `raw_body` (Trix source) or `sms_body`.
  `sent_by` is name-only so the preload skips `hashed_password`.
  """
  def list_event_updates(event_id) do
    event_id
    |> event_updates_query()
    |> Repo.all()
  end

  @doc """
  Returns updates visible on the public event page, newest first.

  Selects `rendered_body` (the HTML the page renders) and omits `raw_body`
  so Postgres does not detoast a second copy of the same body. Sender is
  first/last name only.
  """
  def list_visible_event_updates(event_id) do
    event_id
    |> visible_event_updates_query()
    |> Repo.all()
  end

  defp event_updates_query(event_id) do
    from(eu in EventUpdate,
      where: eu.event_id == ^event_id,
      order_by: [desc: eu.inserted_at],
      select: struct(eu, ^@admin_event_update_fields),
      preload: [sent_by: ^event_update_author_query()]
    )
  end

  defp visible_event_updates_query(event_id) do
    from(eu in EventUpdate,
      where: eu.event_id == ^event_id and eu.show_on_event_page == true,
      order_by: [desc: eu.inserted_at],
      select: struct(eu, ^@public_event_update_fields),
      preload: [sent_by: ^event_update_author_query()]
    )
  end

  defp event_update_author_query do
    from(u in User, select: struct(u, ^@event_update_author_fields))
  end

  @doc """
  Collects deduplicated recipient email addresses for an event.

  Returns emails from both ticket purchasers (User.email) and
  registrants (TicketDetail.email) for all confirmed tickets.
  """
  def list_event_update_recipients(event_id) do
    purchaser_recipients =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: u in User,
        on: t.user_id == u.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: not is_nil(u.email) and u.email != "",
        select: %{
          email: u.email,
          first_name: u.first_name,
          normalized: fragment("lower(?)", u.email),
          priority: 1
        }

    detail_recipients =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: td in TicketDetail,
        on: td.ticket_id == t.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: not is_nil(td.email) and td.email != "",
        select: %{
          email: td.email,
          first_name: td.first_name,
          normalized: fragment("lower(?)", td.email),
          priority: 2
        }

    union_query = union(purchaser_recipients, ^detail_recipients)

    from(r in subquery(union_query),
      distinct: r.normalized,
      order_by: [asc: r.normalized, asc: r.priority],
      select: %{email: r.email, first_name: r.first_name}
    )
    |> Repo.all()
  end

  @doc """
  Returns the count of unique recipients for an event update.

  Uses a single SQL query with `UNION` and `COUNT(DISTINCT …)` so the admin
  Updates tab does not load every ticket, user, and ticket detail just to show
  a recipient count.
  """
  def count_event_update_recipients(event_id) do
    purchaser_emails =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: u in User,
        on: t.user_id == u.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: not is_nil(u.email) and u.email != "",
        select: %{email: fragment("lower(?)", u.email)}

    detail_emails =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: td in TicketDetail,
        on: td.ticket_id == t.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: not is_nil(td.email) and td.email != "",
        select: %{email: fragment("lower(?)", td.email)}

    union_query = union(purchaser_emails, ^detail_emails)

    from(e in subquery(union_query), select: count(e.email, :distinct))
    |> Repo.one()
  end

  @doc """
  Returns true when `email` belongs to a confirmed, non-donation event attendee.

  Checks purchaser (`User.email`) and registrant (`TicketDetail.email`) addresses
  with a single indexed `EXISTS` query instead of loading every recipient.
  """
  def event_update_recipient_email?(event_id, email)
      when is_binary(event_id) and is_binary(email) and email != "" do
    normalized = String.downcase(email)

    purchaser_match =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: u in User,
        on: t.user_id == u.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: fragment("lower(?)", u.email) == ^normalized

    detail_match =
      from t in Ticket,
        join: tt in TicketTier,
        on: t.ticket_tier_id == tt.id,
        join: td in TicketDetail,
        on: td.ticket_id == t.id,
        where:
          t.event_id == ^event_id and t.status == :confirmed and
            tt.type != :donation,
        where: fragment("lower(?)", td.email) == ^normalized

    Repo.exists?(purchaser_match) or Repo.exists?(detail_match)
  end

  def event_update_recipient_email?(_event_id, _email), do: false

  @doc """
  Returns the number of ticket tiers configured for an event.
  """
  def count_ticket_tiers_for_event(event_id) do
    TicketTier
    |> where([tt], tt.event_id == ^event_id)
    |> Repo.aggregate(:count)
  end

  @doc """
  Marks an event update as sent with the given recipient count.
  """
  def mark_event_update_sent(event_update, recipient_count) do
    result =
      event_update
      |> Ecto.Changeset.change(%{
        sent_at: DateTime.truncate(DateTime.utc_now(), :second),
        recipient_count: recipient_count
      })
      |> Repo.update()

    case result do
      {:ok, updated} ->
        broadcast(%Ysc.MessagePassingEvents.EventUpdateSent{
          event_update: updated,
          event_id: updated.event_id
        })

        {:ok, updated}

      error ->
        error
    end
  end

  @doc """
  Records SMS delivery stats on an event update after SMS fan-out completes.
  """
  def mark_event_update_sms_sent(event_update, sms_recipient_count, sms_body)
      when is_integer(sms_recipient_count) and is_binary(sms_body) do
    event_update
    |> Ecto.Changeset.change(%{
      sms_recipient_count: sms_recipient_count,
      sms_body: sms_body
    })
    |> Repo.update()
  end

  @doc """
  Collects deduplicated SMS recipients for an event update blast.

  Returns confirmed, non-donation ticket purchasers who have a phone number
  and `event_notifications_sms` enabled, deduplicated by phone number.
  """
  def list_event_update_sms_recipients(event_id) do
    event_id
    |> event_update_sms_recipients_query()
    |> Repo.all()
  end

  @doc """
  Returns the count of unique SMS recipients for an event update blast.
  """
  def count_event_update_sms_recipients(event_id) do
    from(r in subquery(event_update_sms_recipients_query(event_id)),
      select: count(r.phone_number)
    )
    |> Repo.one()
  end

  defp event_update_sms_recipients_query(event_id) do
    from t in Ticket,
      join: tt in TicketTier,
      on: t.ticket_tier_id == tt.id,
      join: u in User,
      on: t.user_id == u.id,
      where:
        t.event_id == ^event_id and t.status == :confirmed and
          tt.type != :donation,
      where: u.event_notifications_sms == true,
      where: not is_nil(u.phone_number) and u.phone_number != "",
      distinct: u.phone_number,
      order_by: [asc: u.phone_number],
      select: %{
        user_id: u.id,
        phone_number: u.phone_number,
        first_name: u.first_name
      }
  end

  @doc false
  def ci_query_explain_event_update_sms_recipients_query do
    event_update_sms_recipients_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_event_updates_query do
    event_updates_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_visible_event_updates_query do
    visible_event_updates_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc """
  Marks an event's publication notification as sent with the given recipient count.
  """
  def mark_event_notification_sent(%Event{} = event, recipient_count) do
    event
    |> Ecto.Changeset.change(%{
      notification_sent_at: DateTime.truncate(DateTime.utc_now(), :second),
      notification_recipient_count: recipient_count
    })
    |> Repo.update()
  end

  defp broadcast(message) do
    result =
      Phoenix.PubSub.broadcast(Ysc.PubSub, topic(), {__MODULE__, message})

    maybe_sync_tv_poster_albums(message)
    result
  end

  # Event create/update/publish/cancel/delete all land here, so this is the one
  # place that keeps the Google Photos poster albums in step with events. It is
  # best-effort: `enqueue_for_event/1` never raises or exits, so it can't
  # affect saving an event.
  defp maybe_sync_tv_poster_albums(%msg{event: %Event{} = event})
       when msg in [
              Ysc.MessagePassingEvents.EventAdded,
              Ysc.MessagePassingEvents.EventUpdated,
              Ysc.MessagePassingEvents.EventDeleted
            ] do
    Ysc.GooglePhotos.PosterSyncWorker.enqueue_for_event(event)
  end

  defp maybe_sync_tv_poster_albums(_message), do: :ok

  defp reservation_event_id(ticket_tier_id) do
    TicketTier
    |> where([tt], tt.id == ^ticket_tier_id)
    |> select([tt], tt.event_id)
    |> Repo.one()
  end

  @doc """
  Invalidates event list, pricing, and public upcoming-event caches.

  Call after ticket inventory or public event list data changes (sales, holds, tiers).
  """
  def invalidate_event_caches do
    Ysc.Events.EventPricingCache.invalidate()
    :ok
  end

  # Public lists and pricing caches only include published/cancelled events.
  # Draft and scheduled creates (admin "New Event", copy-as-draft) must not
  # bump the distributed cache version or every /events visitor refetches.
  defp maybe_invalidate_event_caches(%Event{state: state})
       when state in [:published, :cancelled, "published", "cancelled"] do
    invalidate_event_caches()
  end

  defp maybe_invalidate_event_caches(_event), do: :ok

  @doc false
  def ci_query_explain_query, do: upcoming_events_with_preload_query()

  @doc false
  def ci_query_explain_upcoming_events_paginated_query do
    upcoming_events_paginated_query(20, 0, false, false)
  end

  @doc false
  def ci_query_explain_upcoming_events_paginated_payable_query do
    upcoming_events_paginated_query(20, 0, true, true)
  end

  @doc false
  def ci_query_explain_upcoming_published_events_summary_query do
    upcoming_published_events_summary_query(
      DateTime.to_date(Ysc.Ci.QueryExplain.Fixtures.now())
    )
  end

  @doc false
  def ci_query_explain_dashboard_ticket_tiers_query do
    dashboard_ticket_tiers_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_ticket_tiers_with_sold_counts_query do
    ticket_tiers_with_sold_counts_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_ticket_tiers_with_sold_counts_for_events_query do
    ticket_tiers_with_sold_counts_for_events_query([
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    ])
  end

  @doc false
  def ci_query_explain_event_buyers_query do
    event_buyers_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_pending_ticket_counts_query do
    pending_ticket_counts_for_tiers_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_held_ticket_counts_query do
    held_ticket_counts_for_tiers_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_held_ticket_counts_for_event_query do
    held_ticket_counts_for_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_ticket_tier_member_only_attrs_query do
    ticket_tier_member_only_attrs_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_upcoming_events_list_query do
    events_list_query(50, :upcoming)
  end

  @doc false
  def ci_query_explain_past_events_list_query do
    events_list_query(20, :past)
  end

  @doc false
  def ci_query_explain_upcoming_events_feed_query do
    upcoming_events_feed_query(50)
  end

  @doc false
  def ci_query_explain_recent_and_upcoming_events_query do
    recent_and_upcoming_events_query()
  end

  @doc false
  def ci_query_explain_event_stripe_fees_total_query do
    event_stripe_fees_total_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_event_for_check_in_query do
    event_for_check_in_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_event_with_organizer_query do
    event_with_organizer_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_public_event_query do
    public_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_guest_checkout_event_query do
    guest_checkout_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_public_event_by_reference_query do
    public_event_by_reference_query("EVT-CI")
  end

  @doc false
  def ci_query_explain_staff_preview_event_query do
    staff_preview_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_event_for_tv_poster_query do
    event_for_tv_poster_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_tv_poster_events_query, do: tv_poster_events_query()

  @doc false
  def ci_query_explain_tv_poster_selling_fast_query do
    selling_fast_event_ids_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_events_by_ids_query do
    events_by_ids_query([Ysc.Ci.QueryExplain.Fixtures.ulid()], [])
  end

  @doc false
  def ci_query_explain_cover_images_query do
    cover_images_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_list_events_paginated_query do
    list_events_paginated_base_query(tab: :upcoming)
  end

  @doc false
  def ci_query_explain_list_events_paginated_search_query do
    list_events_paginated_base_query(tab: :upcoming, search_term: "ci")
  end

  @doc false
  def ci_query_explain_list_upcoming_confirmed_tickets_for_user_query do
    list_upcoming_confirmed_tickets_for_user_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      {:starts_on_or_after, Ysc.Ci.QueryExplain.Fixtures.now()},
      row_limit: 100
    )
  end

  @doc false
  def ci_query_explain_list_event_hosts_by_event_id_query do
    list_event_hosts_by_event_id_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_attendee_users_query do
    attendee_users_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_list_tickets_for_export_query do
    list_tickets_for_export_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_ticket_reservations_for_user_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()
    ticket_reservations_for_user_query(ulid, ulid)
  end

  @doc false
  def ci_query_explain_ticket_reservations_for_user_with_tier_query do
    ticket_reservations_for_user_with_tier_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end

  @doc false
  def ci_query_explain_ticket_reservations_for_tiers_query do
    ticket_reservations_for_tiers_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end
end
