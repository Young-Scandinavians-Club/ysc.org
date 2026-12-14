defmodule Ysc.Bookings do
  @moduledoc """
  Context module for managing bookings, seasons, rooms, and pricing rules.

  ## Booking Rules

  - **Check-in Time**: 3:00 PM (15:00)
  - **Check-out Time**: 11:00 AM (11:00)

  These times allow same-day turnarounds: a booking ending on a date
  (check-out at 11 AM) can be followed by another booking starting on the same
  date (check-in at 3 PM), with a 4-hour gap for cleaning/preparation.

  Example:
  - Booking 1: Nov 1 - Nov 3 (checks out Nov 3 at 11 AM)
  - Booking 2: Nov 3 - Nov 5 (checks in Nov 3 at 3 PM)
  - These bookings do NOT overlap and can both be accepted.
  """
  import Ecto.Query, warn: false
  require Ysc.Logging

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Avatars.Avatar
  alias Ysc.Repo
  alias Stripe
  alias Ysc.Ledgers
  alias Ysc.Stripe.InvoiceHelpers
  alias Ysc.Stripe.PaymentIntentHelpers

  alias Ysc.Bookings.{
    Season,
    SeasonCache,
    AvailabilityCache,
    PricingRule,
    Room,
    RoomCategory,
    Blackout,
    Booking,
    BookingGuest,
    BookingLocker,
    DoorCode,
    RefundPolicy,
    RefundPolicyRule,
    PendingRefund,
    PropertyInventory,
    CheckIn,
    CheckInSignature,
    CheckInVehicle,
    CheckInBooking,
    WaiverRoster,
    WaiverVersion,
    CabinMaster
  }

  # Check-in and check-out times
  @checkin_time ~T[15:00:00]
  @checkout_time ~T[11:00:00]

  @doc """
  Returns `:ok` when `user` may create or pay for a cabin booking.

  Mirrors the booking LiveViews' UI eligibility checks: account must be
  `:active` and the user (or their primary account) must have active membership.
  """
  def ensure_user_may_book(%Accounts.User{} = user) do
    cond do
      user.state != :active ->
        {:error, :application_pending_approval}

      not Accounts.has_active_membership?(user) ->
        {:error, :membership_required}

      true ->
        :ok
    end
  end

  ## Seasons

  @doc """
  Lists all seasons, optionally filtered by property.

  Uses cache when filtering by property for better performance.
  """
  def list_seasons(property \\ nil) do
    if property do
      # Check if season cache is enabled (disabled in tests to avoid race conditions)
      cache_enabled = Application.get_env(:ysc, :season_cache_enabled, true)

      if cache_enabled do
        # Use cache for property-specific lookups
        SeasonCache.get_all_for_property(property)
      else
        # Query directly when cache is disabled
        Season.list_all_for_property_db(property)
      end
    else
      # For all seasons, query directly (less common, no cache needed)
      query = from s in Season, order_by: [asc: s.property, asc: s.name]
      Repo.all(query)
    end
  end

  @doc """
  Gets a single season.
  """
  def get_season!(id) do
    Repo.get!(Season, id)
  end

  @doc """
  Creates a season.
  """
  def create_season(attrs \\ %{}) do
    result =
      %Season{}
      |> Season.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _season} ->
        invalidate_season_dependent_caches()
        result

      _ ->
        result
    end
  end

  @doc """
  Updates a season.
  """
  def update_season(%Season{} = season, attrs) do
    result =
      season
      |> Season.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _season} ->
        invalidate_season_dependent_caches()
        result

      _ ->
        result
    end
  end

  @doc """
  Marks the "first bookable weekend" notification as sent for a season's
  current occurrence (see `Ysc.Bookings.SeasonWeekendAvailabilityWorker`).

  Doesn't invalidate the season cache — these fields don't affect any
  booking/date logic, only notification bookkeeping. When the season was
  already marked for the same cycle year, returns `{:ok, season}` without
  updating timestamps.
  """
  def mark_weekend_notification_sent(
        %Season{} = season,
        cycle_year,
        recipient_count
      ) do
    if season.weekend_notification_sent_cycle_year == cycle_year do
      {:ok, season}
    else
      season
      |> Ecto.Changeset.change(%{
        weekend_notification_sent_cycle_year: cycle_year,
        weekend_notification_sent_at:
          DateTime.truncate(DateTime.utc_now(), :second),
        weekend_notification_recipient_count: recipient_count
      })
      |> Repo.update()
    end
  end

  @doc """
  Deletes a season.
  """
  def delete_season(%Season{} = season) do
    result = Repo.delete(season)

    case result do
      {:ok, _season} ->
        invalidate_season_dependent_caches()
        result

      _ ->
        result
    end
  end

  defp invalidate_season_dependent_caches do
    SeasonCache.invalidate()
    # Buyout availability depends on season windows
    AvailabilityCache.invalidate()
  end

  ## Pricing Rules

  @doc """
  Lists all pricing rules, with preloaded associations.

  Optionally filters by `property` so admin views can load only the active
  property's rules instead of fetching every rule and filtering in memory.
  """
  def list_pricing_rules(property \\ nil) do
    query =
      from(pr in PricingRule,
        order_by: [asc: pr.property, asc: pr.booking_mode, asc: pr.price_unit],
        preload: [:room, :room_category, :season]
      )

    query =
      if property do
        from pr in query, where: pr.property == ^property
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Gets a single pricing rule.
  """
  def get_pricing_rule!(id) do
    Repo.get!(PricingRule, id)
    |> Repo.preload([:room, :room_category, :season])
  end

  @doc """
  Creates a pricing rule.
  """
  def create_pricing_rule(attrs \\ %{}) do
    result =
      %PricingRule{}
      |> PricingRule.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Updates a pricing rule.
  """
  def update_pricing_rule(%PricingRule{} = pricing_rule, attrs) do
    result =
      pricing_rule
      |> PricingRule.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a pricing rule.
  """
  def delete_pricing_rule(%PricingRule{} = pricing_rule) do
    result = Repo.delete(pricing_rule)

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  ## Rooms

  @doc """
  Lists all rooms, optionally filtered by property.
  """
  def list_rooms(property \\ nil) do
    if property do
      Ysc.Bookings.RoomsListCache.list(property)
    else
      list_rooms_from_db(property)
    end
  end

  def list_rooms_from_db(property \\ nil) do
    query =
      from r in Room,
        order_by: [asc: r.property, asc: r.name],
        preload: [:room_category, :image]

    query =
      if property do
        from r in query, where: r.property == ^property
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Gets a single room.
  """
  def get_room!(id) do
    Repo.get!(Room, id)
    |> Repo.preload([:room_category, :image])
  end

  @doc """
  Fetches rooms by ID in a single query.

  Used for pricing helpers when selected room IDs are not yet in
  `available_rooms` — avoids one `get_room!/1` call per room.
  """
  def list_rooms_by_ids(ids) when is_list(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] do
      []
    else
      from(r in Room, where: r.id in ^ids)
      |> Repo.all()
    end
  end

  @doc """
  Creates a room.
  """
  def create_room(attrs \\ %{}) do
    result =
      %Room{}
      |> Room.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  @doc """
  Updates a room.
  """
  def update_room(%Room{} = room, attrs) do
    result =
      room
      |> Room.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  @doc """
  Deletes a room.
  """
  def delete_room(%Room{} = room) do
    result = Repo.delete(room)

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  ## Room Categories

  @doc """
  Lists all room categories.
  """
  def list_room_categories do
    Repo.all(from rc in RoomCategory, order_by: [asc: rc.name])
  end

  ## Bookings

  @doc """
  Lists all bookings, optionally filtered by property and date range.

  A booking is included if it overlaps with the date range, meaning:
  - The booking's check-in date is <= end_date
  - The booking's checkout date is >= start_date

  ## Parameters
  - `property`: Optional atom property filter (e.g., `:tahoe`, `:clear_lake`)
  - `start_date`: Optional start date for filtering (inclusive)
  - `end_date`: Optional end date for filtering (inclusive)

  ## Options

    * `:preload` - association preloads (default `[:rooms, :user]`)
    * `:statuses` - include only bookings with these statuses
    * `:exclude_statuses` - omit bookings with these statuses
    * `:exclude_booking_modes` - omit bookings with these modes (e.g. `[:day]` for calendar views)

  ## Examples
      # Get all bookings for Tahoe
      list_bookings(:tahoe)

      # Get bookings for Tahoe in November 2025
      list_bookings(:tahoe, ~D[2025-11-01], ~D[2025-11-30])

      # Get all bookings in a date range across all properties
      list_bookings(nil, ~D[2025-11-01], ~D[2025-11-30])
  """
  def list_bookings(
        property \\ nil,
        start_date \\ nil,
        end_date \\ nil,
        opts \\ []
      ) do
    preloads = Keyword.get(opts, :preload, [:rooms, :user])
    statuses = Keyword.get(opts, :statuses)
    exclude_statuses = Keyword.get(opts, :exclude_statuses)
    exclude_booking_modes = Keyword.get(opts, :exclude_booking_modes)

    query =
      from b in Booking, order_by: [asc: b.checkin_date], preload: ^preloads

    query =
      cond do
        is_list(statuses) ->
          from b in query, where: b.status in ^statuses

        is_list(exclude_statuses) ->
          from b in query, where: b.status not in ^exclude_statuses

        true ->
          query
      end

    query =
      if is_list(exclude_booking_modes) do
        from b in query, where: b.booking_mode not in ^exclude_booking_modes
      else
        query
      end

    query =
      if property do
        from b in query, where: b.property == ^property
      else
        query
      end

    query =
      if start_date && end_date do
        from b in query,
          where:
            fragment(
              "(? <= ? AND ? >= ?)",
              b.checkin_date,
              ^end_date,
              b.checkout_date,
              ^start_date
            )
      else
        query
      end

    Repo.all(query)
  end

  # Admin calendar bars need guest name/email, default-avatar country, thumb
  # path, room ids, dates, and guest counts. Skip password hashes, bios,
  # booking JSON (`pricing_items`, `modification_hold_attrs`), and room copy.
  @admin_calendar_booking_fields [
    :id,
    :checkin_date,
    :checkout_date,
    :guests_count,
    :children_count,
    :booking_mode,
    :status,
    :property,
    :user_id
  ]

  @admin_calendar_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :most_connected_country,
    :current_avatar_id,
    :lifetime_membership_awarded_at,
    :primary_user_id
  ]

  @admin_calendar_avatar_fields [
    :id,
    :user_id,
    :processing_state,
    :thumb_path,
    :profile_path,
    :large_path
  ]

  @occupancy_booking_fields [
    :id,
    :checkin_date,
    :checkout_date,
    :status,
    :booking_mode,
    :guests_count,
    :property
  ]

  @occupancy_room_fields [:id]

  # Admin reservations table + user-detail bookings tab. Guest name/email,
  # room name + category name, stay dates, status, and the Flop sort columns.
  # Skip password hashes, bios, booking JSON, room descriptions, and
  # category notes.
  @admin_list_booking_fields [
    :id,
    :reference_id,
    :user_id,
    :checkin_date,
    :checkout_date,
    :guests_count,
    :children_count,
    :booking_mode,
    :status,
    :checked_in,
    :property,
    :inserted_at
  ]

  @admin_list_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :lifetime_membership_awarded_at,
    :primary_user_id
  ]

  @admin_list_room_fields [:id, :name, :room_category_id]

  @admin_list_room_category_fields [:id, :name]

  @doc """
  Bookings for the admin calendar grid.

  Member is a slim `select: struct` preload (name/email/country + avatar
  thumb). Rooms are id-only — the grid already has the room catalog from
  `list_rooms/1`. Booking JSON (`pricing_items`, `modification_hold_attrs`)
  is not selected.

  Day/spot bookings are omitted; the Clear Lake day row uses
  `get_clear_lake_daily_availability/2` instead.
  """
  def list_bookings_for_admin_calendar(property, start_date, end_date) do
    property
    |> list_bookings_for_admin_calendar_query(start_date, end_date)
    |> Repo.all()
  end

  defp list_bookings_for_admin_calendar_query(property, start_date, end_date) do
    from(b in overlapping_bookings_query(property, start_date, end_date),
      select: struct(b, ^@admin_calendar_booking_fields),
      where: b.status not in [:canceled, :refunded],
      where: b.booking_mode not in [:day],
      preload: [
        rooms: ^occupancy_room_preload_query(),
        user: ^admin_calendar_user_preload_query()
      ]
    )
  end

  @doc """
  Overnight occupancy rows for date pickers and daily availability maps.

  Only stay dates, status, mode, guest count, and room ids are loaded —
  not users, room descriptions, or booking JSON. Pass `:statuses` to
  restrict (e.g. `[:hold, :complete]` for Tahoe availability).
  """
  def list_occupancy_bookings(property, start_date, end_date, opts \\ []) do
    property
    |> occupancy_bookings_query(start_date, end_date, opts)
    |> Repo.all()
  end

  defp occupancy_bookings_query(property, start_date, end_date, opts) do
    statuses = Keyword.get(opts, :statuses)

    query =
      from(b in overlapping_bookings_query(property, start_date, end_date),
        select: struct(b, ^@occupancy_booking_fields),
        preload: [rooms: ^occupancy_room_preload_query()]
      )

    if is_list(statuses) do
      from(b in query, where: b.status in ^statuses)
    else
      query
    end
  end

  defp overlapping_bookings_query(property, start_date, end_date) do
    from(b in Booking,
      where: b.property == ^property,
      where:
        fragment(
          "(? <= ? AND ? >= ?)",
          b.checkin_date,
          ^end_date,
          b.checkout_date,
          ^start_date
        ),
      order_by: [asc: b.checkin_date]
    )
  end

  defp occupancy_room_preload_query do
    from(r in Room, select: struct(r, ^@occupancy_room_fields))
  end

  defp admin_calendar_user_preload_query do
    from(u in User,
      select: struct(u, ^@admin_calendar_user_fields),
      preload: [current_avatar: ^admin_calendar_avatar_preload_query()]
    )
  end

  defp admin_calendar_avatar_preload_query do
    from(a in Avatar, select: struct(a, ^@admin_calendar_avatar_fields))
  end

  defp admin_list_user_preload_query do
    from(u in User, select: struct(u, ^@admin_list_user_fields))
  end

  defp admin_list_room_preload_query do
    from(r in Room,
      select: struct(r, ^@admin_list_room_fields),
      preload: [room_category: ^admin_list_room_category_preload_query()]
    )
  end

  defp admin_list_room_category_preload_query do
    from(rc in RoomCategory,
      select: struct(rc, ^@admin_list_room_category_fields)
    )
  end

  defp apply_admin_list_booking_load(query) do
    from(b in query,
      select: struct(b, ^@admin_list_booking_fields),
      preload: [
        user: ^admin_list_user_preload_query(),
        rooms: ^admin_list_room_preload_query()
      ]
    )
  end

  defp paginated_bookings_base_query do
    apply_admin_list_booking_load(Booking)
  end

  @doc """
  Lists bookings with guests staying overnight on the given date.

  A guest is considered staying on `date` when check-in is on or before `date`
  and check-out is after `date` (checkout day is excluded — guests depart at 11 AM).

  ## Options

    * `:preload` - association preloads (default `[:rooms, :user]`)
    * `:statuses` - include only bookings with these statuses
    * `:exclude_statuses` - omit bookings with these statuses (default `[:canceled, :refunded]`)

  ## Examples

      # Guests staying at Clear Lake on a specific day
      list_guests_staying_on_date(:clear_lake, ~D[2025-07-15])
  """
  def list_guests_staying_on_date(property, date, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:rooms, :user])
    statuses = Keyword.get(opts, :statuses)

    exclude_statuses =
      Keyword.get(opts, :exclude_statuses, [:canceled, :refunded])

    query =
      from b in Booking,
        where: b.property == ^property,
        where: b.checkin_date <= ^date,
        where: b.checkout_date > ^date,
        order_by: [asc: b.checkin_date],
        preload: ^preloads

    query =
      cond do
        is_list(statuses) ->
          from b in query, where: b.status in ^statuses

        is_list(exclude_statuses) ->
          from b in query, where: b.status not in ^exclude_statuses

        true ->
          query
      end

    Repo.all(query)
  end

  @doc """
  Overnight guests for the admin calendar day-guests modal.

  Same slim member/avatar preload as `list_bookings_for_admin_calendar/3`.
  """
  def list_guests_staying_on_date_for_admin(property, date) do
    list_guests_staying_on_date(property, date,
      preload: [user: admin_calendar_user_preload_query()]
    )
  end

  @doc """
  Lists bookings with pagination, filtering, and search support.

  Supports fuzzy search by user name, email, or booking reference.
  Supports date range filtering by booking dates.

  Member is a slim `select: struct` preload (name/email). Rooms are
  name + category name. Booking JSON (`pricing_items`,
  `modification_hold_attrs`) is not selected — the reservations table
  never renders it. Clicking a row still refetches via
  `get_booking_for_admin_view!/1`.
  """
  def list_paginated_bookings(params) do
    # Extract date range filters if present
    {date_range_filters, other_params} = extract_date_range_filters(params)
    # Extract property filter if present
    {property_filter, other_params} = extract_property_filter(other_params)

    base_query = paginated_bookings_base_query()

    # Apply property filter
    base_query =
      if property_filter do
        from b in base_query, where: b.property == ^property_filter
      else
        base_query
      end

    # Apply date range filters
    base_query =
      if date_range_filters[:filter_start_date] &&
           date_range_filters[:filter_end_date] do
        from b in base_query,
          where:
            fragment(
              "(? <= ? AND ? >= ?)",
              b.checkin_date,
              ^date_range_filters[:filter_end_date],
              b.checkout_date,
              ^date_range_filters[:filter_start_date]
            )
      else
        base_query
      end

    case Flop.validate_and_run(base_query, other_params, for: Booking) do
      {:ok, {bookings, meta}} ->
        {:ok, {bookings, meta}}

      error ->
        error
    end
  end

  def list_paginated_bookings(params, nil), do: list_paginated_bookings(params)

  def list_paginated_bookings(params, search_term) when search_term == "",
    do: list_paginated_bookings(params)

  @spec list_paginated_bookings(
          %{
            optional(:__struct__) => Flop,
            optional(atom() | binary()) => any()
          },
          any()
        ) :: {:error, Flop.Meta.t()} | {:ok, {list(), Flop.Meta.t()}}
  def list_paginated_bookings(params, search_term) do
    # Extract date range filters if present
    {date_range_filters, other_params} = extract_date_range_filters(params)
    # Extract property filter if present
    {property_filter, other_params} = extract_property_filter(other_params)

    base_query = fuzzy_search_booking(search_term)

    # Apply property filter
    base_query =
      if property_filter do
        from b in base_query, where: b.property == ^property_filter
      else
        base_query
      end

    # Apply date range filters
    base_query =
      if date_range_filters[:filter_start_date] &&
           date_range_filters[:filter_end_date] do
        from b in base_query,
          where:
            fragment(
              "(? <= ? AND ? >= ?)",
              b.checkin_date,
              ^date_range_filters[:filter_end_date],
              b.checkout_date,
              ^date_range_filters[:filter_start_date]
            )
      else
        base_query
      end

    case Flop.validate_and_run(base_query, other_params, for: Booking) do
      {:ok, {bookings, meta}} ->
        {:ok, {bookings, meta}}

      error ->
        error
    end
  end

  @doc """
  Lists paginated bookings for a specific user with Flop.

  Same slim member/room/category preload as `list_paginated_bookings/1`.
  """
  def list_user_bookings_paginated(user_id, params) do
    base_query =
      from(b in paginated_bookings_base_query(),
        where: b.user_id == ^user_id
      )

    case Flop.validate_and_run(base_query, params, for: Booking) do
      {:ok, {bookings, meta}} ->
        {:ok, {bookings, meta}}

      error ->
        error
    end
  end

  defp fuzzy_search_booking(search_term) do
    search_like = "%" <> Ysc.Text.escape_like(search_term) <> "%"

    from(b in Booking,
      left_join: u in assoc(b, :user),
      where:
        fragment("SIMILARITY(?, ?) > 0.2", u.email, ^search_term) or
          fragment("SIMILARITY(?, ?) > 0.2", u.first_name, ^search_term) or
          fragment("SIMILARITY(?, ?) > 0.2", u.last_name, ^search_term) or
          ilike(b.reference_id, ^search_like)
    )
    |> apply_admin_list_booking_load()
  end

  defp extract_property_filter(params) do
    if params["filter"] && params["filter"]["property"] do
      property_str = params["filter"]["property"]
      property_atom = String.to_existing_atom(property_str)
      filtered_params = delete_in(params, ["filter", "property"])
      {property_atom, filtered_params}
    else
      {nil, params}
    end
  end

  defp extract_date_range_filters(params) do
    filter_start_date =
      if params["filter"] && params["filter"]["filter_start_date"] do
        case Date.from_iso8601(params["filter"]["filter_start_date"]) do
          {:ok, date} -> date
          _ -> nil
        end
      else
        nil
      end

    filter_end_date =
      if params["filter"] && params["filter"]["filter_end_date"] do
        case Date.from_iso8601(params["filter"]["filter_end_date"]) do
          {:ok, date} -> date
          _ -> nil
        end
      else
        nil
      end

    filtered_params =
      params
      |> delete_in(["filter", "filter_start_date"])
      |> delete_in(["filter", "filter_end_date"])

    {%{filter_start_date: filter_start_date, filter_end_date: filter_end_date},
     filtered_params}
  end

  defp delete_in(map, [key | rest]) when is_map(map) do
    case rest do
      [] ->
        Map.delete(map, key)

      [next_key | remaining] ->
        delete_nested_key(map, key, next_key, remaining)
    end
  end

  defp delete_in(map, _), do: map

  defp delete_nested_key(map, key, next_key, remaining) do
    if is_map(map[key]) do
      Map.update(map, key, %{}, fn nested_map ->
        delete_in(nested_map, [next_key | remaining])
      end)
    else
      map
    end
  end

  @doc """
  Loads a booking straight from the database (never cached) with its rooms and
  user, for flows that must see the row as it is right now, such as a payment
  confirmation racing a webhook.
  """
  def get_booking_with_rooms_and_user!(id) do
    Booking
    |> Repo.get!(id)
    |> Repo.preload([:rooms, :user])
  end

  @doc """
  The most recent pending refund for a booking, or `nil`.
  """
  def get_pending_refund_for_booking(booking_id) do
    booking_id
    |> pending_refund_for_booking_query()
    |> Repo.one()
  end

  defp pending_refund_for_booking_query(booking_id) do
    from(pr in PendingRefund,
      where: pr.booking_id == ^booking_id,
      where: pr.status == :pending,
      order_by: [desc: pr.inserted_at],
      limit: 1
    )
  end

  @doc """
  Gets a single booking.
  """
  def get_booking!(id) do
    Repo.get!(Booking, id)
    |> Repo.preload([
      {:booking_guests,
       from(bg in BookingGuest, order_by: [asc: bg.order_index])},
      :rooms,
      :user
    ])
  end

  # Member checkout / change / detail / receipt pages only render room names
  # (and receipt avatars). Skip `room_category`, room descriptions, and the
  # full User row (`hashed_password`, `board_bio`, …). Keep `get_booking!/1`
  # fat for confirm/cancel mutations.
  @member_page_room_fields [:id, :name, :property, :capacity_max]

  @doc """
  Loads a member's booking for checkout or change-booking.

  Preloads ordered guests and slim rooms. Does not load `:user` (the LiveView
  already has `current_user`) or `rooms: :room_category`.
  """
  def get_user_booking_for_member_checkout(booking_id, user_id) do
    member_checkout_query()
    |> where([b], b.id == ^booking_id and b.user_id == ^user_id)
    |> Repo.one()
  end

  @doc """
  Reloads a checkout/change booking by id after a mutation on that hold.
  """
  def get_booking_for_member_checkout!(booking_id) do
    member_checkout_query()
    |> where([b], b.id == ^booking_id)
    |> Repo.one!()
  end

  @doc """
  Loads a member's booking for the booking-detail page.

  Detail only lists room names — no guests, user row, or room category.
  """
  def get_user_booking_for_member_detail(booking_id, user_id) do
    from(b in Booking,
      where: b.id == ^booking_id and b.user_id == ^user_id,
      preload: [rooms: ^member_page_room_preload_query()]
    )
    |> Repo.one()
  end

  @doc """
  Loads a member's booking for the receipt page.

  Needs guest rows and a slim user + avatar for the booking-member badge.
  Does not load `room_category` or user password/bio columns.
  """
  def get_user_booking_for_receipt(booking_id, user_id) do
    from(b in Booking,
      where: b.id == ^booking_id and b.user_id == ^user_id,
      preload: [
        {:booking_guests, ^member_page_guests_preload_query()},
        user: ^member_receipt_user_preload_query(),
        rooms: ^member_page_room_preload_query()
      ]
    )
    |> Repo.one()
  end

  @doc """
  Same as `get_user_booking_for_receipt/2` but raises if the booking is missing.
  """
  def get_user_booking_for_receipt!(booking_id, user_id) do
    case get_user_booking_for_receipt(booking_id, user_id) do
      nil -> raise Ecto.NoResultsError, queryable: Booking
      booking -> booking
    end
  end

  defp member_checkout_query do
    from(b in Booking,
      preload: [
        {:booking_guests, ^member_page_guests_preload_query()},
        rooms: ^member_page_room_preload_query()
      ]
    )
  end

  defp member_page_guests_preload_query do
    from(bg in BookingGuest, order_by: [asc: bg.order_index])
  end

  defp member_page_room_preload_query do
    from(r in Room, select: struct(r, ^@member_page_room_fields))
  end

  defp member_receipt_user_preload_query do
    from(u in User,
      select: struct(u, ^@admin_calendar_user_fields),
      preload: [current_avatar: ^admin_calendar_avatar_preload_query()]
    )
  end

  @admin_booking_modal_preloads [
    {:booking_guests,
     from(bg in BookingGuest, order_by: [asc: bg.order_index])},
    rooms: :room_category,
    user: :current_avatar
  ]

  @doc """
  Gets a booking with associations needed for admin edit modals.

  Skips check-in preloads that are only rendered in the view modal.
  """
  def get_booking_for_admin_edit!(id) do
    Repo.get!(Booking, id)
    |> Repo.preload(@admin_booking_modal_preloads)
  end

  @doc """
  Gets a booking with associations needed for admin view and edit modals.

  Loads everything in one preload pass instead of `get_booking!/1` followed by
  a second `Repo.preload/2`.
  """
  def get_booking_for_admin_view!(id) do
    Repo.get!(Booking, id)
    |> Repo.preload(
      @admin_booking_modal_preloads ++
        [
          waiver_invitations: [
            signatures:
              {WaiverRoster.signature_display_query(),
               [waiver_version: WaiverRoster.waiver_display_query()]}
          ],
          check_ins: WaiverRoster.display_preloads()
        ]
    )
  end

  @doc """
  Gets a booking by reference_id.
  """
  def get_booking_by_reference_id(reference_id) do
    booking =
      from(b in Booking,
        where: b.reference_id == ^reference_id,
        preload: [:rooms, :user]
      )
      |> Repo.one()

    if booking do
      booking
      |> Repo.preload([
        {:booking_guests,
         from(bg in BookingGuest, order_by: [asc: bg.order_index])}
      ])
    else
      nil
    end
  end

  @doc """
  Creates a booking.
  """
  def create_booking(attrs \\ %{}) do
    result =
      %Booking{}
      |> Booking.changeset(attrs)
      |> Repo.insert()

    invalidate_availability_caches(result)
    result
  end

  @doc """
  Updates a booking.
  """
  def update_booking(%Booking{} = booking, attrs, opts \\ []) do
    result =
      booking
      |> Booking.changeset(attrs, opts)
      |> Repo.update()

    invalidate_availability_caches(result)
    result
  end

  @doc """
  Records the Stripe PaymentIntent created for a hold at checkout.

  Used later to cancel that intent by id when the hold is released, instead of
  listing recent PaymentIntents and scanning metadata.

  Only `:hold` bookings are updated. Deferred checkout can create a Stripe
  PaymentIntent after HoldExpiry / Cancel has already released the hold.
  Attaching anyway leaves a confirmable Intent on a `:canceled` row that
  HoldExpiry will never reconcile (`status != :hold`); cabin
  `payment_intent.succeeded` webhooks are a no-op, so a closed tab orphans
  the captured charge.
  """
  def attach_payment_intent(%Booking{} = booking, payment_intent_id)
      when is_binary(payment_intent_id) do
    previous_id = booking.payment_intent_id

    case reconcile_previous_hold_payment_intent(
           previous_id,
           payment_intent_id,
           booking.id
         ) do
      :ok ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        {count, _} =
          attach_hold_payment_intent_query(booking.id)
          |> Repo.update_all(
            set: [payment_intent_id: payment_intent_id, updated_at: now]
          )

        if count == 1 do
          {:ok,
           %{booking | payment_intent_id: payment_intent_id, updated_at: now}}
        else
          Ysc.Logging.warning(
            "Refusing to attach PaymentIntent to non-hold booking",
            booking_id: booking.id,
            payment_intent_id: payment_intent_id
          )

          {:error, :booking_not_on_hold}
        end

      {:error, _} = error ->
        error
    end
  end

  defp attach_hold_payment_intent_query(booking_id) do
    from(b in Booking, where: b.id == ^booking_id and b.status == :hold)
  end

  # Same Stripe-first replace as `attach_modification_payment_intent/2`. Blind
  # overwrite + StripeService.cancel (succeeds-as-ok) orphaned a captured hold
  # charge when checkout reminted a PI after the previous Intent had already
  # succeeded.
  defp reconcile_previous_hold_payment_intent(
         previous_id,
         payment_intent_id,
         booking_id
       )
       when is_binary(previous_id) and previous_id != "" and
              previous_id != payment_intent_id do
    case Ysc.Tickets.CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           previous_id,
           "attach_payment_intent"
         ) do
      {:cancel, _payment_intent} ->
        :ok

      {:already_succeeded, _payment_intent} ->
        {:error, {:hold_payment_already_succeeded, previous_id}}

      {:in_progress, _payment_intent} ->
        require Ysc.Logging

        Ysc.Logging.info(
          "Skipped replacing hold PaymentIntent while payment is in flight",
          booking_id: booking_id,
          previous_payment_intent_id: previous_id,
          new_payment_intent_id: payment_intent_id
        )

        {:error, :hold_payment_in_progress}

      {:error, reason} ->
        {:error, {:stripe_reconcile_failed, reason}}
    end
  end

  defp reconcile_previous_hold_payment_intent(
         _previous_id,
         _payment_intent_id,
         _booking_id
       ),
       do: :ok

  @doc """
  Stores the Stripe PaymentIntent id created for a paid booking modification
  on `modification_hold_attrs`.

  Checkout already has `payment_intent_id` (unique, the original stay charge).
  Modification payments must not overwrite that column. The expiry worker reads
  this hold-attrs id to Stripe-reconcile before releasing extra nights.

  When replacing a previously stored Intent, Stripe-cancels it first via
  `CheckoutCancel` — the same atomic abandon as hold expiry / remount resubmit.
  Blind overwrite would leave a displaced Intent open for a concurrent tab to
  pay while the DB and expiry worker only know about the replacement.

  Only a `:complete` booking that still has a modification hold row is updated
  (`modification_hold_attrs` and `modification_hold_expires_at` both non-nil).
  Deferred PI create can finish after release / complete-cancel cleared the
  hold; a plain `Repo.update` of a stale in-memory attrs map would rewrite the
  hold without `expires_at`, so ModHoldExpiry never reconciles and a closed-tab
  capture orphans (cabin `payment_intent.succeeded` is a no-op for
  modifications). Same WHERE fail-close as hold `attach_payment_intent/2`.

  An already-past `expires_at` is still attachable: ModHoldExpiry selects those
  rows and Stripe-reconciles. Cleared holds set both fields to nil.
  """
  def attach_modification_payment_intent(booking_id, payment_intent_id)

  def attach_modification_payment_intent(
        %Booking{id: booking_id},
        payment_intent_id
      )
      when is_binary(payment_intent_id) do
    attach_modification_payment_intent(booking_id, payment_intent_id)
  end

  def attach_modification_payment_intent(booking_id, payment_intent_id)
      when is_binary(booking_id) and is_binary(payment_intent_id) and
             payment_intent_id != "" do
    booking = Repo.get!(Booking, booking_id)

    case booking.modification_hold_attrs do
      %{} = attrs ->
        previous_id = modification_hold_payment_intent_id(booking)

        case reconcile_previous_modification_payment_intent(
               previous_id,
               payment_intent_id,
               booking.id
             ) do
          :ok ->
            persist_modification_payment_intent(
              booking,
              attrs,
              payment_intent_id
            )

          {:error, _} = error ->
            error
        end

      _ ->
        {:error, :no_modification_hold}
    end
  end

  defp persist_modification_payment_intent(booking, attrs, payment_intent_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    new_attrs = Map.put(attrs, "payment_intent_id", payment_intent_id)

    {count, _} =
      attach_modification_payment_intent_query(booking.id)
      |> Repo.update_all(
        set: [modification_hold_attrs: new_attrs, updated_at: now]
      )

    if count == 1 do
      {:ok, %{booking | modification_hold_attrs: new_attrs, updated_at: now}}
    else
      Ysc.Logging.warning(
        "Refusing to attach PaymentIntent to inactive modification hold",
        booking_id: booking.id,
        payment_intent_id: payment_intent_id,
        status: booking.status
      )

      {:error, :no_modification_hold}
    end
  end

  defp attach_modification_payment_intent_query(booking_id) do
    from(b in Booking,
      where: b.id == ^booking_id,
      where: b.status == :complete,
      where: not is_nil(b.modification_hold_attrs),
      where: not is_nil(b.modification_hold_expires_at)
    )
  end

  defp reconcile_previous_modification_payment_intent(
         previous_id,
         payment_intent_id,
         booking_id
       )
       when is_binary(previous_id) and previous_id != "" and
              previous_id != payment_intent_id do
    case Ysc.Tickets.CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           previous_id,
           "attach_modification_payment_intent"
         ) do
      {:cancel, _payment_intent} ->
        :ok

      {:already_succeeded, _payment_intent} ->
        {:error, {:modification_payment_already_succeeded, previous_id}}

      {:in_progress, _payment_intent} ->
        require Ysc.Logging

        Ysc.Logging.info(
          "Skipped replacing modification PaymentIntent while payment is in flight",
          booking_id: booking_id,
          previous_payment_intent_id: previous_id,
          new_payment_intent_id: payment_intent_id
        )

        {:error, :modification_payment_in_progress}

      {:error, reason} ->
        {:error, {:stripe_reconcile_failed, reason}}
    end
  end

  defp reconcile_previous_modification_payment_intent(
         _previous_id,
         _payment_intent_id,
         _booking_id
       ),
       do: :ok

  @doc """
  PaymentIntent id stored on an in-progress modification hold, if any.
  """
  def modification_hold_payment_intent_id(%Booking{
        modification_hold_attrs: %{"payment_intent_id" => id}
      })
      when is_binary(id) and id != "",
      do: id

  def modification_hold_payment_intent_id(_), do: nil

  @doc """
  Returns the total amount paid for a booking across all recorded Stripe payments.
  """
  def get_booking_total_paid_amount(booking) do
    import Ecto.Query

    entries =
      from(e in Ysc.Ledgers.LedgerEntry,
        join: a in Ysc.Ledgers.LedgerAccount,
        on: e.account_id == a.id,
        where: e.related_entity_type == ^:booking,
        where: e.related_entity_id == ^booking.id,
        where: e.debit_credit == "debit",
        where: a.name == "stripe_account",
        select: e.amount
      )
      |> Repo.all()

    case entries do
      [] ->
        if booking.total_price do
          {:ok, booking.total_price}
        else
          {:error, :payment_not_found}
        end

      amounts ->
        total =
          Enum.reduce(amounts, Money.new(0, :USD), fn amount, acc ->
            case Money.add(acc, amount) do
              {:ok, sum} -> sum
              {:error, _} -> acc
            end
          end)

        {:ok, total}
    end
  end

  @doc """
  Validates a proposed booking modification and returns pricing preview without persisting.
  """
  def prepare_modification(%Booking{} = booking, attrs, opts \\ []) do
    booking =
      if modification_preload_needed?(booking) do
        Repo.preload(booking, [:rooms, :user])
      else
        booking
      end

    with :ok <- validate_modification_eligible(booking),
         {:ok, parsed} <- parse_modification_attrs(booking, attrs),
         :ok <- validate_modification_checkin_not_past(parsed),
         :ok <- ensure_modification_changed(booking, parsed),
         {:ok, user} <- fetch_modification_user(booking),
         {:ok, _} <- validate_modification_changeset(booking, parsed, user),
         :ok <- maybe_validate_modification_availability(booking, parsed, opts),
         preview_booking = build_preview_booking(booking, parsed),
         {:ok, previous_priced} <- previous_pricing_or_fallback(booking),
         {:ok, priced} <- calculate_modification_pricing(preview_booking),
         {:ok, amount_paid} <- modification_amount_paid(booking, opts) do
      previous_total = booking.total_price || Money.new(0, :USD)

      {:ok,
       %{
         new_total: priced.total,
         previous_total: previous_total,
         amount_paid: amount_paid,
         delta: modification_delta(previous_total, priced.total),
         previous_breakdown:
           modification_preview_breakdown(previous_priced, booking),
         breakdown: modification_preview_breakdown(priced, preview_booking),
         previous_stay: modification_stay_summary(booking),
         new_stay: modification_stay_summary(preview_booking),
         attrs: parsed
       }}
    end
  end

  defp modification_preview_breakdown(priced, %Booking{} = booking) do
    priced.breakdown
    |> Map.put(:booking_mode, booking.booking_mode)
    |> Map.put(:subtotal, priced.subtotal)
    |> Map.put(:discount, priced.discount)
    |> Map.put_new(:guests_count, booking.guests_count)
    |> Map.put_new(:children_count, booking.children_count || 0)
  end

  defp modification_stay_summary(%Booking{} = booking) do
    %{
      checkin_date: booking.checkin_date,
      checkout_date: booking.checkout_date,
      guests_count: booking.guests_count,
      children_count: booking.children_count || 0,
      nights: Date.diff(booking.checkout_date, booking.checkin_date),
      booking_mode: booking.booking_mode
    }
  end

  defp previous_pricing_or_fallback(%Booking{} = booking) do
    case calculate_modification_pricing(booking) do
      {:ok, priced} ->
        {:ok, priced}

      {:error, _reason} ->
        {:ok, stored_modification_pricing_fallback(booking)}
    end
  end

  defp stored_modification_pricing_fallback(%Booking{} = booking) do
    total = booking.total_price || Money.new(0, :USD)

    %{
      total: total,
      subtotal: booking.subtotal_price || total,
      discount: booking.discount_total || Money.new(0, :USD),
      breakdown: %{}
    }
  end

  defp modification_delta(previous_total, new_total) do
    case Money.sub(new_total, previous_total) do
      {:ok, delta} ->
        if Money.negative?(delta), do: Money.new(0, :USD), else: delta

      {:error, _} ->
        Money.new(0, :USD)
    end
  end

  @doc """
  Applies a booking modification after optional payment verification.
  """
  def apply_modification(%Booking{} = booking, attrs, opts \\ []) do
    booking = Repo.get!(Booking, booking.id) |> Repo.preload([:rooms, :user])
    attrs = attrs_for_paid_modification_apply(booking, attrs, opts)
    prepare_opts = prepare_modification_opts_for_apply(opts)

    with :ok <- validate_modification_eligible(booking),
         {:ok, parsed} <- parse_modification_attrs(booking, attrs),
         {:ok, preview} <- prepare_modification(booking, attrs, prepare_opts),
         :ok <- verify_modification_payment(preview, booking, opts),
         :ok <-
           ensure_modification_hold_for_apply(booking, parsed, preview, opts) do
      previous_details = %{
        checkin_date: booking.checkin_date,
        checkout_date: booking.checkout_date,
        guests_count: booking.guests_count,
        children_count: booking.children_count || 0,
        total_price: booking.total_price,
        additional_payment:
          if(Money.positive?(preview.delta), do: preview.delta, else: nil)
      }

      case BookingLocker.modify_complete_booking(
             booking,
             parsed,
             previous_details: previous_details
           ) do
        {:ok, updated_booking} = result ->
          case record_modification_payment_if_needed(
                 updated_booking,
                 preview,
                 opts
               ) do
            :ok ->
              result

            {:error, reason} ->
              require Ysc.Logging

              Ysc.Logging.error(
                "Booking modification applied but payment ledger write failed",
                booking_id: updated_booking.id,
                error: reason
              )

              {:error, {:ledger_payment_failed, reason}}
          end

        other ->
          other
      end
    end
  end

  defp record_modification_payment_if_needed(booking, %{delta: delta}, opts) do
    if Money.positive?(delta) do
      case Keyword.get(opts, :payment_intent_id) do
        nil ->
          {:error, :payment_required}

        payment_intent_id ->
          record_modification_ledger_payment(booking, payment_intent_id, delta)
      end
    else
      :ok
    end
  end

  @doc """
  Idempotently records a modification payment in the ledger when the booking
  already reflects the change but the payment intent is not yet recorded.

  Used to recover from ledger write failures after `apply_modification/3`
  commits inventory and date changes.
  """
  def ensure_modification_ledger_recorded(
        %Booking{} = booking,
        payment_intent_id
      ) do
    booking = Repo.get!(Booking, booking.id) |> Repo.preload([:rooms, :user])

    if modification_ledger_recorded?(booking.id, payment_intent_id) do
      :ok
    else
      with {:ok, amount} <-
             modification_payment_amount_from_intent(
               payment_intent_id,
               booking.id,
               booking.user_id
             ),
           true <- modification_payment_balance_due?(booking, amount) do
        record_modification_ledger_payment(booking, payment_intent_id, amount)
      else
        false -> {:error, :modification_not_applied}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc false
  def modification_ledger_recorded?(booking_id, payment_intent_id) do
    case Ledgers.get_payment_by_external_id(payment_intent_id) do
      nil ->
        false

      payment ->
        from(e in Ysc.Ledgers.LedgerEntry,
          where: e.payment_id == ^payment.id,
          where: e.related_entity_type == ^:booking,
          where: e.related_entity_id == ^booking_id,
          limit: 1
        )
        |> Repo.exists?()
    end
  end

  @doc false
  def sync_hold_checkout_pricing(%Booking{status: :hold} = booking, attrs)
      when is_map(attrs) do
    total_price = Map.fetch!(attrs, :total_price)

    changeset =
      booking
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_change(:total_price, total_price)
      |> put_optional_checkout_money(:subtotal_price, attrs[:subtotal_price])
      |> put_optional_checkout_money(:discount_total, attrs[:discount_total])

    Repo.update(changeset)
  end

  def sync_hold_checkout_pricing(%Booking{}, _attrs),
    do: {:error, :invalid_status}

  @doc false
  def sync_hold_pricing_from_calculation(%Booking{} = booking) do
    case calculate_modification_pricing(booking) do
      {:ok, priced} ->
        sync_hold_checkout_pricing(booking, %{
          total_price: priced.total,
          subtotal_price: priced.subtotal,
          discount_total: priced.discount
        })

      {:error, _} = error ->
        error
    end
  end

  @doc false
  def maybe_sync_hold_pricing_from_calculation(
        %Booking{status: :hold} = booking
      ) do
    sync_hold_pricing_from_calculation(booking)
  end

  def maybe_sync_hold_pricing_from_calculation(%Booking{} = booking) do
    {:ok, booking}
  end

  defp put_optional_checkout_money(changeset, field, %Money{} = value) do
    Ecto.Changeset.put_change(changeset, field, value)
  end

  defp put_optional_checkout_money(changeset, _field, _), do: changeset

  @doc false
  def verify_booking_payment_intent(payment_intent, %Booking{} = booking) do
    metadata = payment_intent.metadata || %{}

    metadata_booking_id =
      Map.get(metadata, "booking_id") || Map.get(metadata, :booking_id)

    metadata_user_id =
      Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

    modification_flag =
      Map.get(metadata, "modification") || Map.get(metadata, :modification)

    expected_cents = Ysc.MoneyHelper.money_to_cents(booking.total_price)

    cond do
      payment_intent.status != "succeeded" ->
        {:error, :payment_not_succeeded}

      modification_flag in ["true", true] ->
        {:error, :payment_metadata_mismatch}

      to_string(metadata_booking_id || "") != to_string(booking.id) ->
        {:error, :payment_metadata_mismatch}

      to_string(metadata_user_id || "") != to_string(booking.user_id) ->
        {:error, :payment_metadata_mismatch}

      payment_intent.amount != expected_cents ->
        {:error, :payment_amount_mismatch}

      payment_intent_recorded_for_other_booking?(payment_intent.id, booking.id) ->
        {:error, :payment_already_used}

      true ->
        :ok
    end
  end

  @doc false
  def record_hold_checkout_ledger_payment(
        %Booking{} = booking,
        %Stripe.PaymentIntent{} = payment_intent
      ) do
    amount = Ysc.MoneyHelper.cents_to_money(payment_intent.amount, :USD)

    stripe_fee =
      payment_intent
      |> Ysc.Stripe.WebhookHandler.extract_stripe_fee_from_payment_intent()
      |> normalize_stripe_fee()

    attrs = %{
      user_id: booking.user_id,
      amount: amount,
      entity_type: :booking,
      entity_id: booking.id,
      external_payment_id: payment_intent.id,
      stripe_fee: stripe_fee,
      description: "Booking payment - #{booking.reference_id}",
      property: booking.property,
      payment_method_id: nil
    }

    case Ledgers.process_payment(attrs) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # Includes inventory-contention errors from confirm_booking/1 when a canceled
  # hold is reclaimed after HoldExpiryWorker released seats (Stripe already
  # succeeded). Those atoms are what confirm_*_from_available! roll back with;
  # without them, checkout/receipt pass the raw reason and skip the refund.
  @refundable_unfulfilled_checkout_errors ~w(
    entitlement_no_longer_valid
    entitlement_not_eligible_for_booking
    payment_amount_mismatch
    entitlement_consume_failed
    booking_confirmation_failed
    booking_confirmation_email_enqueue_failed
    inventory_update_failed
    buyout_unavailable
    room_unavailable
    insufficient_capacity
    property_buyout_active
    property_unavailable
    rooms_already_booked
    blackout_conflict
    invalid_status
  )a

  @doc """
  Refunds a captured Stripe payment when checkout fulfillment fails and the
  booking remains unconfirmed (for example, an entitlement expired after the
  payment intent was created).
  """
  def maybe_refund_unfulfilled_checkout_payment(
        %Booking{} = booking,
        %Stripe.PaymentIntent{} = payment_intent,
        reason
      ) do
    require Ysc.Logging

    normalized_reason = normalize_checkout_failure_reason(reason)

    if refund_unfulfilled_checkout_payment?(
         booking,
         payment_intent,
         normalized_reason
       ) do
      refund_reason = "unfulfilled_checkout:#{normalized_reason}"

      case create_stripe_refund(
             payment_intent.id,
             payment_intent.amount,
             refund_reason,
             idempotency_key: "unfulfilled_checkout_#{payment_intent.id}"
           ) do
        {:ok, refund} ->
          Ysc.Logging.info(
            "Refunded captured checkout payment after fulfillment failure",
            booking_id: booking.id,
            payment_intent_id: payment_intent.id,
            refund_id: refund.id,
            reason: normalized_reason
          )

          {:ok, refund}

        {:error, refund_error} ->
          Ysc.Logging.error(
            "Failed to refund captured checkout payment after fulfillment failure",
            booking_id: booking.id,
            payment_intent_id: payment_intent.id,
            reason: normalized_reason,
            refund_error: inspect(refund_error)
          )

          {:error, refund_error}
      end
    else
      :skipped
    end
  end

  @doc """
  After an unfulfillable succeeded checkout PaymentIntent, refund then decide
  whether inventory may be released.

  Same invariant as ticket `#1503`: never release while the Stripe refund still
  failed — HoldExpiry / member cancel would otherwise drop the hold (and clear
  `applied_booking_entitlement_id`) with money still captured and no cron retry
  path left (`status != :hold`). A successful or skipped refund is safe to
  release; a refund error returns `:skip` so the next expiry/cancel attempt can
  retry the idempotent refund.
  """
  def release_after_unfulfilled_checkout_refund(
        %Booking{} = booking,
        %Stripe.PaymentIntent{} = payment_intent,
        reason
      ) do
    require Ysc.Logging

    case maybe_refund_unfulfilled_checkout_payment(
           booking,
           payment_intent,
           reason
         ) do
      {:ok, _refund} ->
        :release

      :skipped ->
        :release

      {:error, refund_error} ->
        Ysc.Logging.error(
          "Not releasing booking hold after unfulfilled checkout payment; Stripe refund failed and will be retried",
          booking_id: booking.id,
          payment_intent_id: payment_intent.id,
          reason: normalize_checkout_failure_reason(reason),
          refund_error: inspect(refund_error)
        )

        :skip
    end
  end

  defp refund_unfulfilled_checkout_payment?(
         %Booking{} = booking,
         %Stripe.PaymentIntent{} = payment_intent,
         reason
       ) do
    payment_intent.status == "succeeded" and
      booking.status in [:hold, :canceled] and
      reason in @refundable_unfulfilled_checkout_errors
  end

  defp normalize_checkout_failure_reason({:error, reason}),
    do: normalize_checkout_failure_reason(reason)

  defp normalize_checkout_failure_reason(
         {:booking_confirmation_email_enqueue_failed, _reason}
       ),
       do: :booking_confirmation_email_enqueue_failed

  defp normalize_checkout_failure_reason(reason) when is_atom(reason),
    do: reason

  defp normalize_checkout_failure_reason(_), do: :unknown

  @refundable_unfulfilled_modification_errors ~w(
    blackout_conflict
    booking_canceled
    checkin_in_past
    entitlement_consume_failed
    entitlement_no_longer_valid
    entitlement_not_eligible_for_booking
    inventory_update_failed
    modification_hold_expired
    modification_hold_mismatch
    payment_amount_mismatch
    property_buyout_active
    property_unavailable
    room_unavailable
    rooms_already_booked
  )a

  @doc """
  Refunds a captured Stripe payment when paid booking modification fulfillment
  fails and the booking remains unchanged (for example, a modification hold
  expired and could not be refreshed before apply).
  """
  def maybe_refund_unfulfilled_modification_payment(
        %Booking{} = booking,
        payment_intent_id,
        reason
      )
      when is_binary(payment_intent_id) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{
           expand: ["latest_charge"]
         }) do
      {:ok, payment_intent} ->
        maybe_refund_unfulfilled_modification_payment(
          booking,
          payment_intent,
          reason
        )

      {:error, retrieve_error} ->
        require Ysc.Logging

        Ysc.Logging.error(
          "Failed to retrieve modification payment intent for unfulfilled refund",
          booking_id: booking.id,
          payment_intent_id: payment_intent_id,
          reason: normalize_modification_failure_reason(reason),
          retrieve_error: inspect(retrieve_error)
        )

        {:error, retrieve_error}
    end
  end

  def maybe_refund_unfulfilled_modification_payment(
        %Booking{} = booking,
        %Stripe.PaymentIntent{} = payment_intent,
        reason
      ) do
    require Ysc.Logging

    normalized_reason = normalize_modification_failure_reason(reason)

    if refund_unfulfilled_modification_payment?(
         booking,
         payment_intent,
         normalized_reason
       ) do
      refund_reason = "unfulfilled_modification:#{normalized_reason}"

      case create_stripe_refund(
             payment_intent.id,
             payment_intent.amount,
             refund_reason,
             idempotency_key: "unfulfilled_modification_#{payment_intent.id}"
           ) do
        {:ok, refund} ->
          Ysc.Logging.info(
            "Refunded captured modification payment after fulfillment failure",
            booking_id: booking.id,
            payment_intent_id: payment_intent.id,
            refund_id: refund.id,
            reason: normalized_reason
          )

          {:ok, refund}

        {:error, refund_error} ->
          Ysc.Logging.error(
            "Failed to refund captured modification payment after fulfillment failure",
            booking_id: booking.id,
            payment_intent_id: payment_intent.id,
            reason: normalized_reason,
            refund_error: inspect(refund_error)
          )

          {:error, refund_error}
      end
    else
      :skipped
    end
  end

  @doc """
  After an unfulfillable succeeded modification PaymentIntent, refund then
  decide whether the modification hold may be released.

  Mirror of `release_after_unfulfilled_checkout_refund/3`: do not clear
  `modification_hold_attrs` while the captured charge is still unrefunded.
  """
  def release_after_unfulfilled_modification_refund(
        %Booking{} = booking,
        payment_intent_or_id,
        reason
      ) do
    require Ysc.Logging

    case maybe_refund_unfulfilled_modification_payment(
           booking,
           payment_intent_or_id,
           reason
         ) do
      {:ok, _refund} ->
        :release

      :skipped ->
        :release

      {:error, refund_error} ->
        Ysc.Logging.error(
          "Not releasing modification hold after unfulfilled payment; Stripe refund failed and will be retried",
          booking_id: booking.id,
          reason: normalize_modification_failure_reason(reason),
          refund_error: inspect(refund_error)
        )

        :skip
    end
  end

  # `:canceled` / `:draft` / `:refunded` are heal paths: a complete booking was
  # released while a captured modification PI was still unapplied (before
  # cancel_complete Stripe-reconcile). ModHoldExpiryWorker and explicit refund
  # helpers must still return the money — requiring `:complete` only made the
  # orphan permanent once status left complete.
  defp refund_unfulfilled_modification_payment?(
         %Booking{} = booking,
         %Stripe.PaymentIntent{} = payment_intent,
         reason
       ) do
    payment_intent.status == "succeeded" and
      booking.status in [:complete, :canceled, :draft, :refunded] and
      modification_payment_intent_metadata?(payment_intent) and
      modification_payment_metadata_matches_booking?(payment_intent, booking) and
      not modification_ledger_recorded?(booking.id, payment_intent.id) and
      not modification_applied_pending_ledger?(booking, payment_intent) and
      reason in @refundable_unfulfilled_modification_errors
  end

  defp modification_payment_intent_metadata?(payment_intent) do
    metadata = payment_intent.metadata || %{}

    modification_flag =
      Map.get(metadata, "modification") || Map.get(metadata, :modification)

    modification_flag in ["true", true]
  end

  defp modification_payment_metadata_matches_booking?(
         payment_intent,
         %Booking{} = booking
       ) do
    metadata = payment_intent.metadata || %{}

    metadata_booking_id =
      Map.get(metadata, "booking_id") || Map.get(metadata, :booking_id)

    metadata_user_id =
      Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

    to_string(metadata_booking_id || "") == to_string(booking.id) and
      to_string(metadata_user_id || "") == to_string(booking.user_id)
  end

  defp modification_applied_pending_ledger?(
         %Booking{} = booking,
         payment_intent
       ) do
    amount = Ysc.MoneyHelper.cents_to_money(payment_intent.amount, :USD)
    modification_payment_balance_due?(booking, amount)
  end

  defp normalize_modification_failure_reason({:error, reason}),
    do: normalize_modification_failure_reason(reason)

  defp normalize_modification_failure_reason(reason) when is_atom(reason),
    do: reason

  defp normalize_modification_failure_reason(_), do: :unknown

  @doc false
  def verify_modification_redirect_payment_intent(
        payment_intent,
        %Booking{} = booking
      ) do
    metadata = payment_intent.metadata || %{}

    metadata_booking_id =
      Map.get(metadata, "booking_id") || Map.get(metadata, :booking_id)

    metadata_user_id =
      Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

    modification_flag =
      Map.get(metadata, "modification") || Map.get(metadata, :modification)

    cond do
      payment_intent.status != "succeeded" ->
        {:error, :payment_not_succeeded}

      booking.status != :complete ->
        {:error, :payment_metadata_mismatch}

      modification_flag not in ["true", true] ->
        {:error, :payment_metadata_mismatch}

      to_string(metadata_booking_id || "") != to_string(booking.id) ->
        {:error, :payment_metadata_mismatch}

      to_string(metadata_user_id || "") != to_string(booking.user_id) ->
        {:error, :payment_metadata_mismatch}

      true ->
        :ok
    end
  end

  defp payment_intent_recorded_for_other_booking?(payment_intent_id, booking_id) do
    case Ledgers.get_payment_by_external_id(payment_intent_id) do
      nil ->
        false

      _payment ->
        not modification_ledger_recorded?(booking_id, payment_intent_id)
    end
  end

  defp modification_payment_amount_from_intent(
         payment_intent_id,
         booking_id,
         user_id
       ) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{}) do
      {:ok, %{status: "succeeded"} = payment_intent} ->
        metadata = payment_intent.metadata || %{}

        metadata_booking_id =
          Map.get(metadata, "booking_id") || Map.get(metadata, :booking_id)

        metadata_user_id =
          Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

        modification_flag =
          Map.get(metadata, "modification") || Map.get(metadata, :modification)

        cond do
          modification_flag not in ["true", true] ->
            {:error, :payment_metadata_mismatch}

          to_string(metadata_booking_id || "") != to_string(booking_id) ->
            {:error, :payment_metadata_mismatch}

          to_string(metadata_user_id || "") != to_string(user_id) ->
            {:error, :payment_metadata_mismatch}

          true ->
            {:ok, Ysc.MoneyHelper.cents_to_money(payment_intent.amount, :USD)}
        end

      {:ok, _} ->
        {:error, :payment_not_succeeded}

      {:error, reason} ->
        {:error, {:payment_verification_failed, reason}}
    end
  end

  defp modification_payment_balance_due?(%Booking{} = booking, amount) do
    recorded_total = sum_booking_stripe_payment_entries(booking.id)

    case Money.sub(booking.total_price, recorded_total) do
      {:ok, remaining} ->
        Money.positive?(amount) and Money.cmp(remaining, amount) == 0

      {:error, _} ->
        false
    end
  end

  defp sum_booking_stripe_payment_entries(booking_id) do
    from(e in Ysc.Ledgers.LedgerEntry,
      join: a in Ysc.Ledgers.LedgerAccount,
      on: e.account_id == a.id,
      where: e.related_entity_type == ^:booking,
      where: e.related_entity_id == ^booking_id,
      where: e.debit_credit == "debit",
      where: a.name == "stripe_account",
      where: not is_nil(e.payment_id)
    )
    |> Repo.all()
    |> Enum.reduce(Money.new(0, :USD), fn entry, acc ->
      case Money.add(acc, entry.amount) do
        {:ok, sum} -> sum
        {:error, _} -> acc
      end
    end)
  end

  defp record_modification_ledger_payment(booking, payment_intent_id, amount) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{
           expand: ["payment_method", "latest_charge"]
         }) do
      {:ok, payment_intent} ->
        stripe_fee =
          payment_intent
          |> Ysc.Stripe.WebhookHandler.extract_stripe_fee_from_payment_intent()
          |> normalize_stripe_fee()

        attrs = %{
          user_id: booking.user_id,
          amount: amount,
          entity_type: :booking,
          entity_id: booking.id,
          external_payment_id: payment_intent.id,
          stripe_fee: stripe_fee,
          description: "Booking modification - #{booking.reference_id}",
          property: booking.property,
          payment_method_id: nil
        }

        case Ledgers.process_payment(attrs) do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, {:payment_verification_failed, reason}}
    end
  end

  defp validate_modification_eligible(booking) do
    if booking.status == :complete do
      :ok
    else
      {:error, :invalid_status}
    end
  end

  @doc """
  Places a short-lived inventory hold while the member completes modification payment.
  """
  def place_modification_hold(%Booking{} = booking, attrs, opts \\ []) do
    booking
    |> Ysc.Bookings.BookingLocker.place_modification_hold(attrs, opts)
    |> unwrap_transaction_rollback_error()
  end

  @doc """
  Releases a modification payment hold without applying the modification.
  """
  def release_modification_hold(booking_id, opts \\ []) do
    booking_id
    |> Ysc.Bookings.BookingLocker.release_modification_hold(opts)
    |> unwrap_transaction_rollback_error()
  end

  defp unwrap_transaction_rollback_error({:error, {:error, reason}}),
    do: {:error, reason}

  defp unwrap_transaction_rollback_error(result), do: result

  @doc """
  Returns modification form params stored on an active payment hold, if any.

  Accepts a `%Booking{}` (from `modification_hold_attrs`) or a parsed attrs map
  (string or atom keys, dates as binaries or `%Date{}`).
  """
  def modification_hold_form_params(%Booking{modification_hold_attrs: attrs})
      when is_map(attrs) do
    modification_attrs_to_form_params(attrs)
  end

  def modification_hold_form_params(attrs)
      when is_map(attrs) and not is_struct(attrs, Booking) do
    modification_attrs_to_form_params(attrs)
  end

  def modification_hold_form_params(_), do: nil

  defp modification_attrs_to_form_params(attrs) do
    checkin = Map.get(attrs, "checkin_date") || Map.get(attrs, :checkin_date)
    checkout = Map.get(attrs, "checkout_date") || Map.get(attrs, :checkout_date)

    with {:ok, checkin_str} <- normalize_modification_form_date(checkin),
         {:ok, checkout_str} <- normalize_modification_form_date(checkout) do
      guests = Map.get(attrs, "guests_count") || Map.get(attrs, :guests_count)

      children =
        Map.get(attrs, "children_count") || Map.get(attrs, :children_count, 0)

      %{
        "checkin_date" => checkin_str,
        "checkout_date" => checkout_str,
        "guests_count" => to_string(guests),
        "children_count" => to_string(children)
      }
    else
      :error -> nil
    end
  end

  defp normalize_modification_form_date(%Date{} = date),
    do: {:ok, Date.to_iso8601(date)}

  defp normalize_modification_form_date(date) when is_binary(date),
    do: {:ok, date}

  defp normalize_modification_form_date(_), do: :error

  defp maybe_validate_modification_availability(booking, parsed, opts) do
    if Keyword.get(opts, :skip_availability_check) do
      :ok
    else
      validate_modification_availability(booking, parsed, opts)
    end
  end

  defp attrs_for_paid_modification_apply(booking, attrs, opts) do
    if Keyword.get(opts, :payment_intent_id) do
      modification_hold_form_params(booking) ||
        modification_hold_form_params(attrs) ||
        attrs
    else
      attrs
    end
  end

  defp modification_preload_needed?(booking) do
    not (Ecto.assoc_loaded?(booking.rooms) and Ecto.assoc_loaded?(booking.user))
  end

  defp modification_amount_paid(booking, opts) do
    case Keyword.get(opts, :amount_paid) do
      %Money{} = amount -> {:ok, amount}
      _ -> get_booking_total_paid_amount(booking)
    end
  end

  defp prepare_modification_opts_for_apply(opts) do
    if Keyword.get(opts, :payment_intent_id) do
      Keyword.put(opts, :skip_availability_check, true)
    else
      opts
    end
  end

  defp validate_modification_checkin_not_past(parsed) do
    today_pst = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()

    if Date.compare(parsed.checkin_date, today_pst) == :lt do
      {:error, :checkin_in_past}
    else
      :ok
    end
  end

  defp parse_modification_attrs(booking, attrs) do
    with {:ok, checkin} <-
           parse_modification_date(attrs, :checkin_date, booking.checkin_date),
         {:ok, checkout} <-
           parse_modification_date(attrs, :checkout_date, booking.checkout_date),
         {:ok, guests} <-
           parse_modification_integer(
             attrs,
             "guests_count",
             booking.guests_count
           ),
         {:ok, children} <-
           parse_modification_integer(
             attrs,
             "children_count",
             booking.children_count || 0
           ) do
      {:ok,
       %{
         checkin_date: checkin,
         checkout_date: checkout,
         guests_count: guests,
         children_count: children
       }}
    end
  end

  defp parse_modification_date(attrs, key, default) do
    string_key = Atom.to_string(key)

    value =
      Map.get(attrs, key) ||
        Map.get(attrs, string_key) ||
        default

    case value do
      %Date{} = date ->
        {:ok, date}

      date when is_binary(date) ->
        case Date.from_iso8601(date) do
          {:ok, parsed} ->
            {:ok, parsed}

          {:error, _} ->
            case DateTime.from_iso8601(date) do
              {:ok, datetime, _} -> {:ok, DateTime.to_date(datetime)}
              _ -> {:error, :invalid_date}
            end
        end

      _ ->
        {:error, :invalid_date}
    end
  end

  defp parse_modification_integer(attrs, key, default) do
    value =
      Map.get(attrs, key) ||
        Map.get(attrs, String.to_existing_atom(key), default)

    case value do
      n when is_integer(n) and n >= 0 ->
        {:ok, n}

      n when is_binary(n) ->
        case Integer.parse(n) do
          {parsed, _} when parsed >= 0 -> {:ok, parsed}
          _ -> {:error, :invalid_guest_count}
        end

      _ ->
        {:error, :invalid_guest_count}
    end
  rescue
    ArgumentError -> {:error, :invalid_guest_count}
  end

  defp ensure_modification_changed(booking, parsed) do
    if booking.checkin_date == parsed.checkin_date and
         booking.checkout_date == parsed.checkout_date and
         booking.guests_count == parsed.guests_count and
         (booking.children_count || 0) == parsed.children_count do
      {:error, :no_changes}
    else
      :ok
    end
  end

  defp fetch_modification_user(booking) do
    case booking.user || Repo.get(Ysc.Accounts.User, booking.user_id) do
      nil -> {:error, :user_not_found}
      user -> {:ok, user}
    end
  end

  @doc """
  Validates that proposed modification dates and guest counts are available.

  Uses batched availability snapshots (see `ModificationDateAvailability`) instead
  of per-day `room_available?/4` queries. Pass `availability_snapshot:` in `opts`
  when the caller already built a snapshot for the change-reservation calendar.
  """
  def validate_modification_availability(
        %Booking{} = booking,
        parsed,
        opts \\ []
      ) do
    snapshot =
      Keyword.get_lazy(opts, :availability_snapshot, fn ->
        Ysc.Bookings.ModificationDateAvailability.build_snapshot_for_modification(
          booking,
          parsed.checkin_date,
          parsed.checkout_date
        )
      end)

    Ysc.Bookings.ModificationDateAvailability.validate_modification_dates(
      snapshot,
      parsed.checkin_date,
      parsed.checkout_date
    )
  end

  defp validate_modification_changeset(booking, parsed, user) do
    changeset =
      booking
      |> Booking.changeset(
        %{
          checkin_date: parsed.checkin_date,
          checkout_date: parsed.checkout_date,
          guests_count: parsed.guests_count,
          children_count: parsed.children_count
        },
        rooms: booking.rooms,
        user: user
      )

    if changeset.valid? do
      {:ok, changeset}
    else
      {:error, changeset}
    end
  end

  defp build_preview_booking(booking, parsed) do
    %{
      booking
      | checkin_date: parsed.checkin_date,
        checkout_date: parsed.checkout_date,
        guests_count: parsed.guests_count,
        children_count: parsed.children_count
    }
  end

  defp verify_modification_payment(%{delta: delta}, booking, opts) do
    if Money.positive?(delta) do
      case Keyword.get(opts, :payment_intent_id) do
        nil ->
          {:error, :payment_required}

        payment_intent_id ->
          verify_modification_payment_intent(
            payment_intent_id,
            delta,
            booking.id,
            booking.user_id
          )
      end
    else
      :ok
    end
  end

  defp ensure_modification_hold_for_apply(
         booking,
         parsed,
         %{delta: delta},
         opts
       ) do
    if Money.positive?(delta) do
      booking = Repo.get!(Booking, booking.id)

      hold_ok? =
        Ysc.Bookings.BookingLocker.modification_hold_active?(booking) and
          Ysc.Bookings.BookingLocker.modification_hold_matches?(booking, parsed)

      cond do
        hold_ok? ->
          :ok

        Keyword.get(opts, :payment_intent_id) ->
          case place_modification_hold(booking, parsed) do
            {:ok, _} -> :ok
            {:error, reason} -> {:error, reason}
          end

        true ->
          {:error, :modification_hold_expired}
      end
    else
      :ok
    end
  end

  defp verify_modification_payment_intent(
         payment_intent_id,
         expected_delta,
         booking_id,
         user_id
       ) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{}) do
      {:ok, %{status: "succeeded"} = payment_intent} ->
        expected_cents = Ysc.MoneyHelper.money_to_cents(expected_delta)
        metadata = payment_intent.metadata || %{}

        metadata_booking_id =
          Map.get(metadata, "booking_id") || Map.get(metadata, :booking_id)

        metadata_user_id =
          Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

        modification_flag =
          Map.get(metadata, "modification") || Map.get(metadata, :modification)

        cond do
          modification_flag not in ["true", true] ->
            {:error, :payment_metadata_mismatch}

          to_string(metadata_booking_id || "") != to_string(booking_id) ->
            {:error, :payment_metadata_mismatch}

          to_string(metadata_user_id || "") != to_string(user_id) ->
            {:error, :payment_metadata_mismatch}

          payment_intent.amount != expected_cents ->
            {:error, :payment_amount_mismatch}

          true ->
            :ok
        end

      {:ok, _} ->
        {:error, :payment_not_succeeded}

      {:error, reason} ->
        {:error, {:payment_verification_failed, reason}}
    end
  end

  @doc """
  Calculates pricing for a booking modification using locked entitlements.
  """
  def calculate_modification_pricing(%Booking{} = booking) do
    alias Ysc.Bookings.Entitlements

    booking = Repo.preload(booking, :rooms)
    nights = Date.diff(booking.checkout_date, booking.checkin_date)

    room_opts = fn ->
      room_ids =
        if Ecto.assoc_loaded?(booking.rooms) && booking.rooms != [] do
          Enum.map(booking.rooms, & &1.id)
        else
          []
        end

      [
        guests_count: booking.guests_count,
        children_count: booking.children_count || 0,
        room_ids: room_ids
      ]
    end

    base_result =
      case booking.booking_mode do
        :buyout ->
          calculate_booking_price(
            booking.property,
            booking.checkin_date,
            booking.checkout_date,
            :buyout,
            guests_count: booking.guests_count,
            children_count: 0
          )

        :room ->
          room_ids =
            if booking.rooms != [],
              do: Enum.map(booking.rooms, & &1.id),
              else: []

          if room_ids == [] do
            {:error, :rooms_required}
          else
            calculate_booking_price(
              booking.property,
              booking.checkin_date,
              booking.checkout_date,
              :room,
              room_id: List.first(room_ids),
              guests_count: booking.guests_count,
              children_count: booking.children_count || 0
            )
          end

        :day ->
          calculate_booking_price(
            booking.property,
            booking.checkin_date,
            booking.checkout_date,
            :day,
            guests_count: booking.guests_count,
            children_count: 0
          )

        _ ->
          {:error, :invalid_booking_mode}
      end

    with {:ok, base_total, breakdown} <- base_result,
         {:ok, priced} <-
           Entitlements.price_with_locked_entitlement(
             booking,
             base_total,
             booking.booking_mode,
             room_opts.()
           ) do
      pricing_items =
        build_modification_pricing_items(booking, priced, breakdown, nights)

      {:ok,
       %{
         total: priced.total,
         subtotal: priced.subtotal,
         discount: priced.discount,
         pricing_items: pricing_items,
         breakdown: Map.merge(breakdown, %{nights: nights})
       }}
    end
  end

  defp build_modification_pricing_items(booking, priced, breakdown, nights) do
    total_map = %{
      "amount" => Decimal.to_string(priced.total.amount),
      "currency" => to_string(priced.total.currency)
    }

    case booking.booking_mode do
      :room ->
        %{
          "type" => "room",
          "nights" => nights,
          "guests_count" => booking.guests_count,
          "children_count" => booking.children_count || 0,
          "total" => total_map,
          "entitlement_discount" => money_map(priced.discount),
          "entitlement_subtotal" => money_map(priced.subtotal)
        }

      :day ->
        %{
          "type" => "per_guest",
          "nights" => nights,
          "guests_count" => booking.guests_count,
          "total" => total_map
        }

      :buyout ->
        price_per_night_map =
          case Map.get(breakdown, :price_per_night) ||
                 Map.get(breakdown, "price_per_night") do
            %Money{} = money -> money_map(money)
            other -> other
          end

        segments =
          Map.get(breakdown, :segments) || Map.get(breakdown, "segments")

        buyout_items =
          %{
            "type" => "buyout",
            "nights" => nights,
            "guests_count" => booking.guests_count,
            "price_per_night" => price_per_night_map,
            "subtotal" => money_map(priced.subtotal),
            "total" => total_map
          }

        case segments do
          [_ | _] ->
            Map.put(buyout_items, "segments", encode_buyout_segments(segments))

          _ ->
            buyout_items
        end
    end
  end

  defp encode_buyout_segments(segments) when is_list(segments) do
    Enum.map(segments, fn segment ->
      %{
        "season_name" => segment.season_name,
        "nights" => segment.nights,
        "price_per_night" => money_map(segment.price_per_night),
        "total" => money_map(segment.total)
      }
    end)
  end

  defp money_map(%Money{} = money) do
    %{
      "amount" => Decimal.to_string(money.amount),
      "currency" => to_string(money.currency)
    }
  end

  defp money_map(_), do: nil

  defp normalize_stripe_fee(%Money{} = fee), do: fee
  defp normalize_stripe_fee(_), do: Money.new(0, :USD)

  @doc """
  Deletes a booking.
  """
  def delete_booking(%Booking{} = booking) do
    result = Repo.delete(booking)
    invalidate_availability_caches(result)
    result
  end

  @doc """
  Sends the booking cancellation confirmation (to the booking owner) and the
  cabin master/treasurer notifications for a booking an admin is deleting
  directly from the admin panel, bypassing the normal `cancel_booking/3`
  refund flow.

  Unlike `cancel_booking/3`, this does not change the booking's status or
  process any refund — it only reuses the existing cancellation emails so
  the owner and cabin master aren't left in the dark when a booking
  disappears. Call this before the booking row is deleted.
  """
  def send_admin_deletion_notifications(%Booking{} = booking, admin) do
    payment =
      case get_booking_payment(booking) do
        {:ok, payment} -> payment
        _ -> nil
      end

    reason =
      if admin && admin.email do
        "Booking deleted by administrator (#{admin.email})"
      else
        "Booking deleted by administrator"
      end

    send_booking_cancellation_confirmation_email(
      booking,
      payment,
      Money.new(0, :USD),
      false,
      reason
    )

    send_booking_cancellation_notifications(booking, payment, nil, reason)
  end

  ## Booking Guests

  @doc """
  Lists all guests for a booking, ordered by order_index.
  """
  def list_booking_guests(booking_id) do
    from(bg in BookingGuest,
      where: bg.booking_id == ^booking_id,
      order_by: [asc: bg.order_index]
    )
    |> Repo.all()
  end

  @doc """
  Creates multiple booking guests atomically.
  """
  def create_booking_guests(booking_id, guests_attrs)
      when is_list(guests_attrs) do
    import Ecto.Multi

    multi =
      Enum.reduce(guests_attrs, new(), fn {index, guest_attrs}, acc ->
        # Convert atom keys to string keys to avoid mixed key errors
        guest_attrs_string_keys =
          Enum.reduce(guest_attrs, %{}, fn
            {key, value}, acc_map when is_atom(key) ->
              Map.put(acc_map, Atom.to_string(key), value)

            {key, value}, acc_map ->
              Map.put(acc_map, key, value)
          end)

        guest_attrs_with_booking =
          Map.merge(guest_attrs_string_keys, %{
            "booking_id" => booking_id,
            "order_index" => index
          })

        changeset =
          BookingGuest.changeset(%BookingGuest{}, guest_attrs_with_booking)

        insert(acc, {:guest, index}, changeset)
      end)

    case Repo.transaction(multi) do
      {:ok, results} ->
        guests = Enum.map(results, fn {_key, guest} -> guest end)
        {:ok, guests}

      {:error, _key, changeset, _changes} ->
        {:error, changeset}
    end
  end

  @doc """
  Deletes all guests for a booking.
  """
  def delete_booking_guests(booking_id) do
    from(bg in BookingGuest, where: bg.booking_id == ^booking_id)
    |> Repo.delete_all()
  end

  @doc """
  Query for the same member's earlier Tahoe room bookings that overlap `booking`.

  Family and lifetime members may hold two rooms over the same dates. A booking
  counts as "earlier" when it was created before `booking`, so two bookings
  never both treat the other as the one the member is staying in. Only
  confirmed bookings and unexpired holds count.
  """
  def earlier_overlapping_room_stays_query(
        %Booking{} = booking,
        now \\ DateTime.utc_now()
      ) do
    from(b in Booking,
      where: b.user_id == ^booking.user_id,
      where: b.id != ^booking.id,
      where: b.property == :tahoe and b.booking_mode == :room,
      where: b.inserted_at < ^booking.inserted_at,
      where:
        b.checkin_date < ^booking.checkout_date and
          b.checkout_date > ^booking.checkin_date,
      where:
        b.status == :complete or
          (b.status == :hold and
             (is_nil(b.hold_expires_at) or b.hold_expires_at > ^now))
    )
  end

  @doc """
  True when the booking's member is already staying in another room they booked
  earlier for overlapping dates, so they can't also be the guest of this one.
  """
  def member_in_earlier_overlapping_room_stay?(
        %Booking{user_id: user_id, inserted_at: %DateTime{}} = booking
      )
      when not is_nil(user_id) do
    booking
    |> earlier_overlapping_room_stays_query()
    |> Repo.exists?()
  end

  def member_in_earlier_overlapping_room_stay?(%Booking{}), do: false

  ## Check-ins

  @doc """
  Validates that bookings are eligible for property check-in.

  Requires confirmed (`:complete`) status, an active stay window in PST
  (check-in date reached and checkout not yet passed), and that the booking
  has not already been marked checked in.
  """
  def validate_bookings_for_check_in(bookings) when is_list(bookings) do
    today_pst = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()

    Enum.reduce_while(bookings, :ok, fn booking, :ok ->
      case check_in_eligibility_error(booking, today_pst) do
        nil -> {:cont, :ok}
        message -> {:halt, {:error, message}}
      end
    end)
  end

  defp check_in_eligibility_error(%Booking{} = booking, today_pst) do
    label = booking_check_in_label(booking)

    cond do
      booking.status != :complete ->
        "booking #{label} is not confirmed (status: #{booking.status})"

      booking.checked_in ->
        "booking #{label} is already checked in"

      Date.compare(booking.checkin_date, today_pst) == :gt ->
        "booking #{label} is not yet active (check-in: #{booking.checkin_date})"

      Date.compare(booking.checkout_date, today_pst) != :gt ->
        "booking #{label} has already ended (checkout: #{booking.checkout_date})"

      true ->
        nil
    end
  end

  defp booking_check_in_label(%Booking{reference_id: ref})
       when is_binary(ref) and ref != "",
       do: ref

  defp booking_check_in_label(%Booking{id: id}), do: to_string(id)

  @doc """
  Creates a check-in with associated bookings, vehicles and (for kiosk
  check-ins) the electronic signatures, the exact waiver text that was shown,
  the member's host responsibility agreement and a per-stay arrival log.

  Accepted keys: `:rules_agreed`, `:bookings`, `:vehicles`, `:signatures`
  (string-keyed maps), `:returning` (string-keyed maps for people whose earlier
  signature is still valid), `:waiver` and `:host_agreement` (string-keyed maps
  with `"sha256"`, `"version"`, `"body"`), `:client_check_in_id`,
  `:kiosk_device_id`.

  Everything is written in one transaction, including the receipt emails'
  jobs. A replay with an existing `:client_check_in_id` returns the original
  check-in instead of a duplicate (and queues nothing).
  """
  @dialyzer {:nowarn_function, create_check_in: 1}
  def create_check_in(attrs \\ %{}) do
    import Ecto.Multi

    bookings = Map.get(attrs, :bookings, []) || []
    vehicles = Map.get(attrs, :vehicles, []) || []
    signatures = Map.get(attrs, :signatures, []) || []
    returning = Map.get(attrs, :returning, []) || []
    waiver = Map.get(attrs, :waiver)
    host_agreement = Map.get(attrs, :host_agreement)

    check_in_attrs =
      attrs
      |> Map.drop([
        :bookings,
        :vehicles,
        :signatures,
        :returning,
        :waiver,
        :host_agreement
      ])
      |> Map.put(:checked_in_at, DateTime.utc_now())

    multi =
      new()
      |> insert(:check_in, CheckIn.changeset(%CheckIn{}, check_in_attrs))
      |> insert_check_in_bookings(bookings)
      |> insert_check_in_vehicles(vehicles)
      |> mark_bookings_checked_in(bookings)
      # Before the signatures are written, so a returning entry can only be
      # covered by a waiver that was already on file before this request.
      |> resolve_returning(returning, waiver, bookings)
      |> insert_signatures(signatures, waiver, bookings)
      |> insert_host_agreement(host_agreement)
      |> insert_arrivals(signatures, returning, bookings)
      |> enqueue_receipts()

    case Repo.transaction(multi) do
      {:ok, %{check_in: check_in}} ->
        {:ok, Repo.preload(check_in, check_in_response_preloads(), force: true)}

      {:error, :check_in, %Ecto.Changeset{} = changeset, _changes} ->
        # Lost a race with an identical replay: return the winner.
        case replayed_check_in(changeset) do
          %CheckIn{} = existing -> {:ok, existing}
          nil -> {:error, changeset}
        end

      {:error, _key, changeset, _changes} ->
        {:error, changeset}
    end
  end

  defp replayed_check_in(%Ecto.Changeset{} = changeset) do
    with true <- Keyword.has_key?(changeset.errors, :client_check_in_id),
         id when is_binary(id) <-
           Ecto.Changeset.get_field(changeset, :client_check_in_id) do
      get_check_in_by_client_id(id)
    else
      _ -> nil
    end
  end

  @doc """
  Returns the check-in created for a kiosk's `client_check_in_id` (idempotency
  key), or `nil`.
  """
  def get_check_in_by_client_id(client_check_in_id)
      when is_binary(client_check_in_id) do
    CheckIn
    |> Repo.get_by(client_check_in_id: client_check_in_id)
    |> case do
      nil -> nil
      check_in -> Repo.preload(check_in, check_in_response_preloads())
    end
  end

  def get_check_in_by_client_id(_), do: nil

  @doc """
  Appends electronic signatures (and returning-visitor arrivals) to a booking
  that is already checked in, for people who arrive after the initial check-in
  (everyone signs for themselves).

  Signatures and arrivals that already exist (same client ids) are skipped, so a
  replayed offline submission is a no-op. Returns
  `{:ok, check_in, inserted_client_signature_ids}`; callers should only act on
  (e.g. send receipts for) the signatures this call inserted.
  """
  def add_late_signatures(%Booking{} = booking, signatures, returning, waiver)
      when is_list(signatures) and is_list(returning) do
    do_add_late_signatures(booking, signatures, returning, waiver, 2)
  end

  @dialyzer {:nowarn_function, do_add_late_signatures: 5}
  # `retries` bounds how often we re-read and retry after losing a race to an
  # overlapping submission that stored some of the same records.
  defp do_add_late_signatures(booking, signatures, returning, waiver, retries) do
    import Ecto.Multi

    today_pst = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()

    with {:ok, check_in, check_in_ids} <- late_check_in(booking, today_pst),
         {:ok, fresh_sigs, fresh_returning} <-
           split_fresh(check_in_ids, signatures, returning),
         {:ok, :write} <-
           late_write_gate(
             check_in,
             booking,
             today_pst,
             fresh_sigs,
             fresh_returning
           ) do
      multi =
        new()
        |> run(:check_in, fn _repo, _ -> {:ok, check_in} end)
        |> resolve_returning(fresh_returning, waiver, [booking])
        |> insert_signatures(fresh_sigs, waiver, [booking])
        |> insert_arrivals(fresh_sigs, fresh_returning, [booking])
        |> enqueue_receipts()

      inserted_ids = Enum.map(fresh_sigs, &Map.get(&1, "client_signature_id"))

      case Repo.transaction(multi) do
        {:ok, _} ->
          {:ok, get_check_in!(check_in.id), inserted_ids}

        {:error, _key, %Ecto.Changeset{} = changeset, _changes} ->
          cond do
            # Lost a race to an overlapping submission: our transaction rolled
            # back entirely, so re-read what is stored and insert only what is
            # still missing (a pure replay then ends up with nothing to insert).
            replay_conflict?(changeset) and retries > 0 ->
              do_add_late_signatures(
                booking,
                signatures,
                returning,
                waiver,
                retries - 1
              )

            replay_conflict?(changeset) ->
              {:error, "overlapping submissions conflicted; please retry"}

            true ->
              {:error, changeset}
          end

        {:error, _key, reason, _changes} ->
          {:error, reason}
      end
    else
      # Everything submitted is already stored on this booking's check-in(s):
      # a replay recovers the recorded result, even after checkout.
      {:replayed, check_in} -> {:ok, get_check_in!(check_in.id), []}
      {:error, _} = error -> error
    end
  end

  # The booking's latest check-in and the ids of all its check-ins. With no
  # check-in yet, report the stay-window problem first (as before), else that.
  defp late_check_in(%Booking{} = booking, today_pst) do
    case list_check_ins_by_booking(booking.id) do
      [check_in | _] = check_ins ->
        {:ok, check_in, Enum.map(check_ins, & &1.id)}

      [] ->
        {:error,
         signature_eligibility_error(booking, today_pst) ||
           "booking #{booking_check_in_label(booking)} has not been checked in yet"}
    end
  end

  # Splits the submission into records still to write. An id that is already
  # stored on one of this booking's check-ins is a replay and is skipped; an id
  # that belongs to anything else (another stay's check-in, a web signature) is
  # rejected rather than silently dropped.
  defp split_fresh(check_in_ids, signatures, returning) do
    sig_ids = Enum.map(signatures, &Map.get(&1, "client_signature_id"))
    arrival_ids = Enum.map(returning, &Map.get(&1, "client_arrival_id"))

    stored_sigs =
      from(s in CheckInSignature,
        where: s.client_signature_id in ^sig_ids,
        select: {s.client_signature_id, s.check_in_id}
      )
      |> Repo.all()
      |> Map.new()

    stored_arrivals =
      from(a in Ysc.Bookings.CheckInArrival,
        where: a.client_arrival_id in ^arrival_ids,
        select: {a.client_arrival_id, a.check_in_id}
      )
      |> Repo.all()
      |> Map.new()

    foreign =
      Enum.find_value(stored_sigs, fn {id, owner} ->
        if owner not in check_in_ids, do: "signature #{id}"
      end) ||
        Enum.find_value(stored_arrivals, fn {id, owner} ->
          if owner not in check_in_ids, do: "arrival #{id}"
        end)

    if foreign do
      {:error, "#{foreign} already belongs to a different check-in"}
    else
      {:ok,
       Enum.reject(
         signatures,
         &Map.has_key?(stored_sigs, Map.get(&1, "client_signature_id"))
       ),
       Enum.reject(
         returning,
         &Map.has_key?(stored_arrivals, Map.get(&1, "client_arrival_id"))
       )}
    end
  end

  # The stay window only matters for records that still have to be written.
  defp late_write_gate(check_in, _booking, _today, [], []),
    do: {:replayed, check_in}

  defp late_write_gate(_check_in, booking, today_pst, _sigs, _returning) do
    case signature_eligibility_error(booking, today_pst) do
      nil -> {:ok, :write}
      message -> {:error, message}
    end
  end

  defp replay_conflict?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {field, {_msg, opts}}
      when field in [:client_signature_id, :client_arrival_id] ->
        Keyword.get(opts, :constraint) == :unique

      _ ->
        false
    end)
  end

  defp signature_eligibility_error(%Booking{} = booking, today_pst) do
    label = booking_check_in_label(booking)

    cond do
      booking.status != :complete ->
        "booking #{label} is not confirmed (status: #{booking.status})"

      Date.compare(booking.checkin_date, today_pst) == :gt ->
        "booking #{label} is not yet active (check-in: #{booking.checkin_date})"

      Date.compare(booking.checkout_date, today_pst) != :gt ->
        "booking #{label} has already ended (checkout: #{booking.checkout_date})"

      true ->
        nil
    end
  end

  # Stores the exact waiver text once (deduped by SHA-256) and one append-only
  # signature row per signer, in the same transaction as the check-in.
  defp insert_signatures(multi, [], _waiver, _bookings), do: multi

  defp insert_signatures(multi, signatures, waiver, bookings)
       when is_list(signatures) do
    # The member account that signs: the one owner of the bookings being checked
    # in (nil if the bookings have different owners). Stored on the signature so
    # coverage stays with the signer if a booking is later reassigned.
    signer_user_id =
      case bookings
           |> Enum.map(& &1.user_id)
           |> Enum.reject(&is_nil/1)
           |> Enum.uniq() do
        [user_id] -> user_id
        _ -> nil
      end

    multi =
      upsert_text(multi, :waiver_version, :waiver_version_row, waiver, "waiver")

    signatures
    |> Enum.with_index()
    |> Enum.reduce(multi, fn {attrs, index}, acc ->
      Ecto.Multi.run(acc, {:signature, index}, fn repo, changes ->
        %CheckInSignature{}
        |> CheckInSignature.changeset(
          attrs,
          changes.check_in.id,
          changes.waiver_version_row,
          signer_user_id
        )
        |> repo.insert()
      end)
    end)
  end

  defp insert_host_agreement(multi, nil), do: multi

  defp insert_host_agreement(multi, host_agreement) do
    upsert_text(
      multi,
      :host_version,
      :host_version_row,
      host_agreement,
      "host_agreement"
    )
  end

  defp upsert_text(multi, insert_name, row_name, text_attrs, kind) do
    changeset =
      WaiverVersion.changeset(
        %WaiverVersion{},
        Map.put(text_attrs || %{}, "kind", kind)
      )

    multi
    |> Ecto.Multi.insert(insert_name, changeset,
      on_conflict: :nothing,
      conflict_target: :sha256
    )
    |> Ecto.Multi.run(row_name, fn repo, _changes ->
      {:ok, repo.get_by!(WaiverVersion, sha256: text_attrs["sha256"])}
    end)
  end

  # Works out, before anything of this request is written, which earlier
  # signature covers each returning adult. Resolving it ahead of
  # `insert_signatures/4` is what stops a person who signs in this very request
  # from also being "covered" by the signature just inserted.
  #
  # Coverage is loaded in one member query and one guest query for the whole
  # `returning` list (not one lookup per adult). Each arrival is then rematched
  # in memory so an OR of guest identities cannot mix Alice's name with Bob's
  # email.
  defp resolve_returning(multi, [], _waiver, _bookings), do: multi

  defp resolve_returning(multi, returning, waiver, bookings) do
    Ecto.Multi.run(multi, :returning_resolved, fn _repo, _changes ->
      current_sha = waiver && waiver["sha256"]
      user_ids = bookings |> Enum.map(& &1.user_id) |> Enum.reject(&is_nil/1)
      coverage = preload_returning_coverage(returning, user_ids)

      {:ok,
       Enum.map(returning, fn entry ->
         returning_arrival(entry, current_sha, coverage)
       end)}
    end)
  end

  # Receipt emails are queued in the same transaction as the signatures they
  # belong to, so a committed signature always has its receipt job.
  defp enqueue_receipts(multi) do
    YscWeb.Workers.CheckInReceiptWorker.enqueue_step(
      multi,
      :receipts,
      fn changes -> for {{:signature, _}, sig} <- changes, do: sig end
    )
  end

  # One arrival row per adult in the cabin for this stay: people who just signed
  # and people confirmed against a still-valid earlier signature.
  defp insert_arrivals(multi, [], [], _bookings), do: multi

  defp insert_arrivals(multi, signatures, _returning, bookings) do
    Ecto.Multi.run(multi, :arrivals, fn repo, changes ->
      host_version = Map.get(changes, :host_version_row)
      resolved = Map.get(changes, :returning_resolved, [])

      signed =
        signatures
        |> Enum.with_index()
        |> Enum.map(fn {attrs, index} ->
          sig = Map.fetch!(changes, {:signature, index})

          {:ok,
           %{
             client_arrival_id: "s:" <> sig.client_signature_id,
             kind: "signed",
             role: sig.role,
             full_name: sig.full_name,
             arrived_at: sig.signed_at,
             kiosk_device_id: sig.kiosk_device_id,
             signature_id: sig.id,
             ack:
               sig.role == "member" and
                 attrs["host_agreement_acknowledged"] == true
           }}
        end)

      candidates = link_arrivals(repo, bookings, signed ++ resolved)

      Enum.reduce_while(candidates, {:ok, []}, fn
        {:ok, attrs}, {:ok, acc} ->
          # An acknowledgment is only recorded together with the agreement text it
          # refers to; without it the arrival is stored as not acknowledged.
          ack = attrs.ack and not is_nil(host_version)

          cs =
            Ysc.Bookings.CheckInArrival.changeset(
              %Ysc.Bookings.CheckInArrival{},
              attrs
              |> Map.drop([:ack])
              |> Map.merge(%{
                check_in_id: changes.check_in.id,
                host_agreement_acknowledged: ack,
                host_agreement_version_id:
                  if(ack && host_version, do: host_version.id, else: nil)
              })
            )

          case repo.insert(cs) do
            {:ok, arrival} -> {:cont, {:ok, [arrival | acc]}}
            {:error, changeset} -> {:halt, {:error, changeset}}
          end

        {:error, message}, _acc ->
          {:halt, {:error, message}}
      end)
    end)
  end

  # Marks each arriving adult individually: the guest on the booking's guest
  # list they are (`booking_guest_id`, nil when nobody listed matches) and, for
  # the booking member's own arrival, the member account (`user_id`). Arrivals
  # already stored for these bookings keep the guests they claimed, so a late
  # arrival never takes over someone who has already signed in.
  defp link_arrivals(repo, bookings, candidates) do
    booking_ids = Enum.map(bookings, & &1.id)

    guests =
      from(g in BookingGuest,
        where: g.booking_id in ^booking_ids,
        order_by: [asc: g.order_index, asc: g.inserted_at]
      )
      |> repo.all()

    existing =
      from(a in Ysc.Bookings.CheckInArrival,
        join: cb in CheckInBooking,
        on: cb.check_in_id == a.check_in_id,
        where: cb.booking_id in ^booking_ids,
        order_by: [asc: a.arrived_at, asc: a.inserted_at]
      )
      |> repo.all()

    new_attrs = for {:ok, attrs} <- candidates, do: attrs
    assigned = WaiverRoster.assign_guests(guests, existing ++ new_attrs)
    member_user_id = bookings |> Enum.map(& &1.user_id) |> Enum.find(& &1)

    {linked, _next} =
      Enum.map_reduce(candidates, length(existing), fn
        {:ok, attrs}, position ->
          linked =
            Map.merge(attrs, %{
              booking_guest_id: Map.get(assigned, position),
              user_id: if(attrs.role == "member", do: member_user_id)
            })

          {{:ok, linked}, position + 1}

        {:error, _} = error, position ->
          {error, position}
      end)

    linked
  end

  defp returning_arrival(entry, current_sha, coverage) do
    name = to_string(entry["full_name"] || "")
    role = entry["role"]
    identity = returning_identity(entry)

    with true <-
           role in ["member", "adult_guest"] or
             {:error, "invalid role for returning arrival"},
         true <-
           is_binary(entry["arrived_at"]) or
             {:error, "arrived_at must be an ISO 8601 string"},
         {:ok, arrived_at, _} <- DateTime.from_iso8601(entry["arrived_at"]),
         {:ok, signature} <-
           identity
           |> coverage_from_preload(coverage)
           |> pick_waiver_coverage(current_sha) do
      {:ok,
       %{
         client_arrival_id: entry["client_arrival_id"],
         kind: "returning",
         role: role,
         full_name: String.trim(name),
         arrived_at: arrived_at,
         kiosk_device_id: entry["kiosk_device_id"],
         signature_id: signature.id,
         ack: role == "member" and entry["host_agreement_acknowledged"] == true
       }}
    else
      {:error, reason} when reason in [:none, :outdated, :expired] ->
        {:error,
         "#{String.trim(name)} has no current waiver on file (#{reason}); they must sign"}

      {:error, message} when is_binary(message) ->
        {:error, message}

      _ ->
        {:error, "invalid returning arrival for #{String.trim(name)}"}
    end
  end

  @waiver_validity_days 365

  @doc "How long a signed waiver stays valid for a returning adult."
  def waiver_validity_days, do: @waiver_validity_days

  @doc """
  Finds an adult's existing signature that still covers them.

  A signature covers a returning person when it is on the **current** waiver
  version (`current_sha256`) and was recorded within the last
  #{@waiver_validity_days} days. Identity is matched conservatively:

    * `role: "member"` – a prior `member` signature on a check-in for a booking
      owned by the same user (`member_user_ids`)
    * otherwise – the same full name (case/whitespace-insensitive) **and** a
      matching email or phone number

  Returns `{:ok, signature}` or `{:error, :none | :outdated | :expired}`.
  Children are never matched: a parent/guardian signs for them every visit.
  """
  def find_waiver_coverage(identity, current_sha256, member_user_ids \\ [])
      when is_map(identity) do
    identity
    |> coverage_candidates(member_user_ids)
    |> pick_waiver_coverage(current_sha256)
  end

  # Identity + waiver version/hash only. Returning arrivals use `id`;
  # kiosk lookup uses `inserted_at` and `waiver_version.version`.
  defp pick_waiver_coverage(candidates, current_sha256) do
    cutoff =
      DateTime.add(DateTime.utc_now(), -@waiver_validity_days * 86_400, :second)

    current = Enum.filter(candidates, &(&1.sha256 == current_sha256))

    cond do
      candidates == [] ->
        {:error, :none}

      current == [] ->
        {:error, :outdated}

      match =
          Enum.find(current, &(DateTime.compare(&1.inserted_at, cutoff) != :lt)) ->
        {:ok,
         %CheckInSignature{
           id: match.id,
           inserted_at: match.inserted_at,
           waiver_version: %WaiverVersion{
             sha256: match.sha256,
             version: match.version
           }
         }}

      true ->
        {:error, :expired}
    end
  end

  # Candidate signatures as slim rows (`id`, `inserted_at`, waiver hash/version),
  # newest first. Identity is matched in SQL, so a lookup never pulls the
  # signature strokes or the waiver body of every earlier signature of that name.
  defp coverage_candidates(%{role: "member"}, user_ids) when user_ids != [] do
    # `user_id` is the member account that signed (written at signing time),
    # not the booking's current owner, so reassigning a booking never moves
    # coverage to someone who did not sign. Kiosk and pre-arrival signatures
    # both carry it.
    user_ids |> member_waiver_coverage_query() |> Repo.all()
  end

  defp coverage_candidates(%{role: "member"}, _), do: []

  defp coverage_candidates(identity, _user_ids) do
    case guest_identity_match_dynamic(identity) do
      nil ->
        []

      match ->
        match
        |> guest_waiver_coverage_query()
        |> Repo.all()
    end
  end

  defp returning_identity(entry) do
    %{
      role: entry["role"],
      full_name: to_string(entry["full_name"] || ""),
      email: entry["email"],
      phone: entry["phone"]
    }
  end

  defp preload_returning_coverage(returning, user_ids) do
    {members, rest} =
      Enum.split_with(returning, &(&1["role"] == "member"))

    guests = Enum.filter(rest, &(&1["role"] == "adult_guest"))

    member_candidates =
      if members == [] do
        []
      else
        coverage_candidates(%{role: "member"}, user_ids)
      end

    guest_candidates =
      guests
      |> Enum.map(&returning_identity/1)
      |> load_guest_coverage_candidates()

    %{member: member_candidates, guests: guest_candidates}
  end

  defp coverage_from_preload(%{role: "member"}, %{member: candidates}),
    do: candidates

  defp coverage_from_preload(identity, %{guests: candidates}),
    do: match_guest_candidates(identity, candidates)

  defp load_guest_coverage_candidates(identities) do
    case guest_coverage_match_dynamic(identities) do
      nil ->
        []

      match ->
        match
        |> guest_waiver_coverage_batch_query()
        |> Repo.all()
    end
  end

  # Re-apply per-person (name ∧ (email ∨ phone)) after the batch OR, so a row
  # pulled for Alice cannot cover Bob.
  defp match_guest_candidates(identity, candidates) do
    name = normalize_name(identity_value(identity, :full_name))
    email = normalize_email(identity_value(identity, :email))
    phone = phone_key(identity_value(identity, :phone))

    if name == "" or (email == "" and phone == "") do
      []
    else
      Enum.filter(candidates, fn candidate ->
        normalize_name(candidate.full_name) == name and
          guest_contact_match?(candidate, email, phone)
      end)
    end
  end

  defp guest_contact_match?(candidate, email, phone) do
    (email != "" and normalize_email(candidate.email) == email) or
      (phone != "" and phone_key(candidate.phone) == phone)
  end

  defp member_waiver_coverage_query(user_ids) do
    from(s in CheckInSignature,
      join: v in assoc(s, :waiver_version),
      where: s.role == "member" and s.user_id in ^user_ids,
      order_by: [desc: s.inserted_at],
      select: %{
        id: s.id,
        inserted_at: s.inserted_at,
        sha256: v.sha256,
        version: v.version
      }
    )
  end

  defp guest_waiver_coverage_query(match) do
    from(s in CheckInSignature,
      join: v in assoc(s, :waiver_version),
      where: ^match,
      order_by: [desc: s.inserted_at],
      select: %{
        id: s.id,
        inserted_at: s.inserted_at,
        sha256: v.sha256,
        version: v.version
      }
    )
  end

  defp guest_waiver_coverage_batch_query(match) do
    from(s in CheckInSignature,
      join: v in assoc(s, :waiver_version),
      where: ^match,
      order_by: [desc: s.inserted_at],
      select: %{
        id: s.id,
        inserted_at: s.inserted_at,
        sha256: v.sha256,
        version: v.version,
        full_name: s.full_name,
        email: s.email,
        phone: s.phone
      }
    )
  end

  defp guest_coverage_match_dynamic(identities) do
    identities
    |> Enum.map(&guest_identity_match_dynamic/1)
    |> Enum.reject(&is_nil/1)
    |> or_dynamics()
  end

  defp guest_identity_match_dynamic(identity) do
    name = normalize_name(identity_value(identity, :full_name))
    email = normalize_email(identity_value(identity, :email))
    phone = phone_key(identity_value(identity, :phone))

    if name == "" or (email == "" and phone == "") do
      nil
    else
      guest_match_dynamic(name, email, phone)
    end
  end

  defp identity_value(identity, key) do
    Map.get(identity, key) || Map.get(identity, Atom.to_string(key))
  end

  defp or_dynamics([]), do: nil
  defp or_dynamics([one]), do: one

  defp or_dynamics([first | rest]) do
    Enum.reduce(rest, first, fn clause, acc ->
      dynamic([s], ^acc or ^clause)
    end)
  end

  defp guest_match_dynamic(name, email, phone) do
    name_match =
      dynamic(
        [s],
        fragment(
          "lower(regexp_replace(trim(?), '\\s+', ' ', 'g'))",
          s.full_name
        ) == ^name
      )

    email_match =
      if email == "",
        do: dynamic(false),
        else: dynamic([s], fragment("lower(btrim(?))", s.email) == ^email)

    phone_match =
      if phone == "",
        do: dynamic(false),
        else:
          dynamic(
            [s],
            fragment(
              "length(regexp_replace(?, '\\D', '', 'g')) >= 7 AND right(regexp_replace(?, '\\D', '', 'g'), 10) = ?",
              s.phone,
              s.phone,
              ^phone
            )
          )

    dynamic([s], ^name_match and (^email_match or ^phone_match))
  end

  defp normalize_name(nil), do: ""

  defp normalize_name(name) do
    name
    |> to_string()
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
    |> String.downcase()
  end

  defp normalize_email(nil), do: ""

  defp normalize_email(email),
    do: email |> to_string() |> String.trim() |> String.downcase()

  # Last 10 digits, and only when there are at least 7 (avoids matching junk).
  defp phone_key(nil), do: ""

  defp phone_key(phone) do
    digits = phone |> to_string() |> String.replace(~r/\D/, "")
    size = byte_size(digits)

    cond do
      size < 7 -> ""
      size > 10 -> binary_part(digits, size - 10, 10)
      true -> digits
    end
  end

  defp insert_check_in_bookings(multi, []) do
    multi
  end

  defp insert_check_in_bookings(multi, bookings) when is_list(bookings) do
    import Ecto.Multi

    Enum.reduce(bookings, multi, fn booking, acc ->
      insert(acc, {:check_in_booking, booking.id}, fn %{check_in: check_in} ->
        %CheckInBooking{}
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_change(:check_in_id, check_in.id)
        |> Ecto.Changeset.put_change(:booking_id, booking.id)
      end)
    end)
  end

  defp insert_check_in_vehicles(multi, []) do
    multi
  end

  defp insert_check_in_vehicles(multi, vehicles) when is_list(vehicles) do
    import Ecto.Multi

    Enum.with_index(vehicles)
    |> Enum.reduce(multi, fn {vehicle_attrs, index}, acc ->
      insert(acc, {:vehicle, index}, fn %{check_in: check_in} ->
        CheckInVehicle.changeset(
          %CheckInVehicle{},
          Map.merge(vehicle_attrs, %{"check_in_id" => check_in.id})
        )
      end)
    end)
  end

  defp mark_bookings_checked_in(multi, []) do
    multi
  end

  defp mark_bookings_checked_in(multi, bookings) when is_list(bookings) do
    # Extract booking IDs
    booking_ids = Enum.map(bookings, & &1.id)

    # Use update_all to directly update the database without touching relations
    Ecto.Multi.run(multi, :mark_bookings_checked_in, fn repo, _changes ->
      {count, _} =
        from(b in Booking, where: b.id in ^booking_ids)
        |> repo.update_all(set: [checked_in: true])

      {:ok, count}
    end)
  end

  @doc """
  Gets a single check-in with preloaded associations.
  """
  def get_check_in!(id) do
    Repo.get!(CheckIn, id)
    |> Repo.preload(check_in_response_preloads())
  end

  @doc """
  Lists all check-ins for a specific booking.
  """
  def list_check_ins_by_booking(booking_id) do
    preloads = check_in_response_preloads()

    from(ci in CheckIn,
      join: cib in CheckInBooking,
      on: ci.id == cib.check_in_id,
      where: cib.booking_id == ^booking_id,
      order_by: [desc: ci.checked_in_at],
      preload: ^preloads
    )
    |> Repo.all()
  end

  @doc """
  Searches bookings by the booking owner's last name (case-insensitive).
  Returns bookings that are active today (in PST) and belong to a user with matching last name.
  Filters by the specified property.

  A booking is considered active if:
  - checkin_date <= today (PST)
  - checkout_date > today (PST)

  ## Parameters
  - `last_name`: The last name to search for (case-insensitive)
  - `property`: The property to filter by (:tahoe or :clear_lake)
  """
  def search_bookings_by_last_name(last_name, property)
      when is_binary(last_name) and is_atom(property) do
    # Normalize input to lowercase for case-insensitive comparison
    normalized_last_name = String.downcase(String.trim(last_name))

    if normalized_last_name == "" do
      []
    else
      # Get today's date in PST timezone
      today_pst = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()

      bookings =
        from(b in Booking,
          join: u in assoc(b, :user),
          # Case-insensitive comparison: convert database value to lowercase
          where:
            b.property == ^property and
              b.checkin_date <= ^today_pst and
              b.checkout_date > ^today_pst and
              fragment(
                "LOWER(?) = LOWER(?)",
                u.last_name,
                ^normalized_last_name
              ),
          order_by: [desc: b.checkin_date],
          preload: [:rooms, {:user, :current_avatar}]
        )
        |> Repo.all()

      Repo.preload(bookings, [
        {:booking_guests,
         from(bg in BookingGuest, order_by: [asc: bg.order_index])},
        check_ins: Ysc.Bookings.WaiverRoster.check_in_preloads()
      ])
    end
  end

  @doc """
  Marks a booking as checked in.
  """
  def mark_booking_checked_in(booking_id) do
    booking = Repo.get!(Booking, booking_id) |> Repo.preload(:rooms)

    booking
    |> Booking.changeset(%{checked_in: true})
    |> Repo.update()
  end

  ## Blackouts

  @doc """
  Lists all blackouts, optionally filtered by property and date range.

  A blackout is included if it overlaps with the date range, meaning:
  - The blackout's start_date is <= end_date
  - The blackout's end_date is >= start_date

  ## Parameters
  - `property`: Optional atom property filter (e.g., `:tahoe`, `:clear_lake`)
  - `start_date`: Optional start date for filtering (inclusive)
  - `end_date`: Optional end date for filtering (inclusive)

  ## Examples
      # Get all blackouts for Tahoe
      list_blackouts(:tahoe)

      # Get blackouts for Tahoe in November 2025
      list_blackouts(:tahoe, ~D[2025-11-01], ~D[2025-11-30])

      # Get all blackouts in a date range across all properties
      list_blackouts(nil, ~D[2025-11-01], ~D[2025-11-30])
  """
  def list_blackouts(property \\ nil, start_date \\ nil, end_date \\ nil) do
    if property && start_date && end_date do
      Ysc.Bookings.BlackoutListCache.list(property, start_date, end_date)
    else
      list_blackouts_from_db(property, start_date, end_date)
    end
  end

  def list_blackouts_from_db(
        property \\ nil,
        start_date \\ nil,
        end_date \\ nil
      ) do
    query = from b in Blackout, order_by: [asc: b.property, asc: b.start_date]

    query =
      if property do
        from b in query, where: b.property == ^property
      else
        query
      end

    query =
      if start_date && end_date do
        from b in query,
          where:
            fragment(
              "(? <= ? AND ? >= ?)",
              b.start_date,
              ^end_date,
              b.end_date,
              ^start_date
            )
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Gets a single blackout.
  """
  def get_blackout!(id) do
    Repo.get!(Blackout, id)
  end

  @doc """
  Creates a blackout.
  """
  def create_blackout(attrs \\ %{}) do
    result =
      %Blackout{}
      |> Blackout.changeset(attrs)
      |> Repo.insert()

    invalidate_blackout_caches(result)
    result
  end

  @doc """
  Updates a blackout.
  """
  def update_blackout(%Blackout{} = blackout, attrs) do
    result =
      blackout
      |> Blackout.changeset(attrs)
      |> Repo.update()

    invalidate_blackout_caches(result)
    result
  end

  @doc """
  Deletes a blackout.
  """
  def delete_blackout(%Blackout{} = blackout) do
    result = Repo.delete(blackout)
    invalidate_blackout_caches(result)
    result
  end

  defp invalidate_availability_caches({:ok, _}) do
    Ysc.Bookings.AvailabilityCache.invalidate()
    :ok
  end

  defp invalidate_availability_caches(_), do: :ok

  defp invalidate_blackout_caches({:ok, _}) do
    Ysc.Bookings.BlackoutListCache.invalidate()
    :ok
  end

  defp invalidate_blackout_caches(_), do: :ok

  @doc """
  Occupied overnight dates for a stay `[checkin_date, checkout_date)`.

  A one-night stay check-in D / check-out D+1 occupies night D only.
  """
  def stay_occupied_nights(checkin_date, checkout_date)
      when not is_nil(checkin_date) and not is_nil(checkout_date) do
    if Date.compare(checkout_date, checkin_date) == :gt do
      Date.range(checkin_date, Date.add(checkout_date, -1)) |> Enum.to_list()
    else
      []
    end
  end

  def stay_occupied_nights(_, _), do: []

  @doc """
  Calendar nights a blackout occupies.

  Multi-day blackouts (`start < end`) occupy `start..end-1` so:
  - checkout on blackout start is allowed (leave by 11 AM before blackout)
  - check-in on blackout end is allowed (arrive after blackout ends at 11 AM)

  Single-day blackouts (`start == end`) occupy that night only, so overnight
  stays on that date conflict; checkout on that date is still allowed.
  """
  def blackout_occupied_nights(%{start_date: start_date, end_date: end_date})
      when not is_nil(start_date) and not is_nil(end_date) do
    case Date.compare(start_date, end_date) do
      :lt ->
        Date.range(start_date, Date.add(end_date, -1)) |> Enum.to_list()

      :eq ->
        [start_date]

      :gt ->
        []
    end
  end

  def blackout_occupied_nights(_), do: []

  @doc """
  Whether existing blackouts already occupy every night of `[start_date, end_date]`.

  Calendar overlap is not enough: a blackout that *touches* the range (for
  example ending on `start_date`) does not occupy the same nights. Event publish
  uses this so a leftover adjacent/partial blackout cannot skip creating a
  blackout for uncovered event nights.

  Multiple blackouts may jointly cover the range. An empty occupied-night set
  (reversed or missing dates) is treated as covered — there is nothing to block.
  """
  def blackout_range_fully_covered?(property, start_date, end_date)
      when is_atom(property) do
    needed =
      %{start_date: start_date, end_date: end_date}
      |> blackout_occupied_nights()
      |> MapSet.new()

    if MapSet.size(needed) == 0 do
      true
    else
      covered =
        property
        |> get_overlapping_blackouts(start_date, end_date)
        |> Enum.reduce(MapSet.new(), fn blackout, acc ->
          blackout
          |> blackout_occupied_nights()
          |> MapSet.new()
          |> MapSet.union(acc)
        end)

      MapSet.subset?(needed, covered)
    end
  end

  @doc """
  Dates that cannot be used as check-in because the first overnight would fall
  on a blackout-occupied night. Same set as `blackout_occupied_nights/1`.
  """
  def blackout_checkin_blocked_dates(blackout),
    do: blackout_occupied_nights(blackout)

  @doc """
  Checks if a blackout overlaps with a booking date range, accounting for check-in/check-out times.

  Conflict is defined as overlap between stay occupied nights
  (`checkin..checkout-1`) and blackout occupied nights
  (`start..end-1`, or `[start]` when `start == end`).

  ## Parameters
  - `property`: The property to check
  - `checkin_date`: Booking check-in date
  - `checkout_date`: Booking check-out date

  ## Returns
  - `true` if there's a blackout conflict
  - `false` if there's no conflict

  ## Examples
      # Blackout Jan 9-12, Booking Jan 7-9: No conflict (checkout at 11 AM, blackout starts at 3 PM)
      iex> Ysc.Bookings.has_blackout?(:tahoe, ~D[2025-01-07], ~D[2025-01-09])
      false

      # Blackout Jan 9-12, Booking Jan 9-10: Conflict (check-in at 3 PM conflicts with blackout)
      iex> Ysc.Bookings.has_blackout?(:tahoe, ~D[2025-01-09], ~D[2025-01-10])
      true
  """
  def has_blackout?(property, checkin_date, checkout_date)
      when is_atom(property) do
    stay_nights =
      stay_occupied_nights(checkin_date, checkout_date) |> MapSet.new()

    if MapSet.size(stay_nights) == 0 do
      false
    else
      property
      |> get_overlapping_blackouts(checkin_date, checkout_date)
      |> Enum.any?(fn blackout ->
        blackout
        |> blackout_occupied_nights()
        |> MapSet.new()
        |> MapSet.disjoint?(stay_nights)
        |> Kernel.not()
      end)
    end
  end

  @doc """
  Gets all blackouts that overlap with a date range for a property.
  """
  def get_overlapping_blackouts(property, start_date, end_date)
      when is_atom(property) do
    Ysc.Bookings.BlackoutListCache.list(property, start_date, end_date)
  end

  def get_overlapping_blackouts_from_db(property, start_date, end_date)
      when is_atom(property) do
    from(b in Blackout,
      where: b.property == ^property,
      where:
        fragment(
          "(? <= ? AND ? >= ?)",
          b.start_date,
          ^end_date,
          b.end_date,
          ^start_date
        ),
      order_by: [asc: b.start_date]
    )
    |> Repo.all()
  end

  ## Booking Availability

  @doc """
  Checks if two booking date ranges overlap, accounting for check-in/check-out times.

  Since check-out is at 11 AM and check-in is at 3 PM, bookings can share the
  same date if one ends and the other starts on that date.

  ## Parameters
  - `checkin_date1`, `checkout_date1`: First booking's dates
  - `checkin_date2`, `checkout_date2`: Second booking's dates

  ## Returns
  - `true` if the bookings overlap (conflict)
  - `false` if they don't overlap (can coexist)

  ## Examples
      iex> Ysc.Bookings.bookings_overlap?(~D[2025-11-01], ~D[2025-11-03], ~D[2025-11-03], ~D[2025-11-05])
      false
      # First booking ends Nov 3 at 11 AM, second starts Nov 3 at 3 PM - no overlap

      iex> Ysc.Bookings.bookings_overlap?(~D[2025-11-01], ~D[2025-11-04], ~D[2025-11-03], ~D[2025-11-05])
      true
      # First booking includes Nov 3 and Nov 4, second includes Nov 3 and Nov 4 - overlap

      iex> Ysc.Bookings.bookings_overlap?(~D[2025-11-01], ~D[2025-11-02], ~D[2025-11-02], ~D[2025-11-03])
      false
      # First ends Nov 2 at 11 AM, second starts Nov 2 at 3 PM - no overlap
  """
  def bookings_overlap?(
        checkin_date1,
        checkout_date1,
        checkin_date2,
        checkout_date2
      ) do
    # Bookings overlap if:
    # 1. The first booking's check-in date is before the second's checkout date
    #    AND the first booking's checkout date is after the second's check-in date
    # 2. BUT we need to account for same-day turnarounds:
    #    - If one booking ends on date X and another starts on date X, they don't overlap
    #    - So we exclude the case where checkout_date1 == checkin_date2
    #    - And we exclude the case where checkout_date2 == checkin_date1

    cond do
      # Same-day turnarounds: if one ends and the other starts on the same date, no overlap
      checkout_date1 == checkin_date2 ->
        false

      checkout_date2 == checkin_date1 ->
        false

      # Otherwise, check for standard overlap
      # Overlap occurs if: checkin1 < checkout2 AND checkout1 > checkin2
      Date.compare(checkin_date1, checkout_date2) == :lt &&
          Date.compare(checkout_date1, checkin_date2) == :gt ->
        true

      true ->
        false
    end
  end

  @doc """
  Returns whether any hold or complete bookings conflict with a date range.

  Uses strict overlap semantics (same-day turnarounds are allowed), matching
  `bookings_overlap?/4` and Tahoe buyout validation.
  """
  def has_conflicting_bookings?(
        property,
        checkin_date,
        checkout_date,
        opts \\ []
      ) do
    property
    |> conflicting_bookings_query(checkin_date, checkout_date, opts)
    |> Repo.exists?()
  end

  @doc false
  def conflicting_bookings_query(
        property,
        checkin_date,
        checkout_date,
        opts \\ []
      ) do
    statuses = Keyword.get(opts, :statuses, [:hold, :complete])

    from b in Booking,
      where: b.property == ^property,
      where: b.status in ^statuses,
      where:
        fragment(
          "? < ? AND ? > ?",
          b.checkin_date,
          ^checkout_date,
          b.checkout_date,
          ^checkin_date
        )
  end

  @doc """
  Gets the check-in time (3:00 PM).
  """
  def checkin_time, do: @checkin_time

  @doc """
  Gets the check-out time (11:00 AM).
  """
  def checkout_time, do: @checkout_time

  @doc """
  Checks if a room is available for the given date range.

  A room is available if:
  - There are no existing bookings that overlap with the date range
  - There are no blackouts for the property that overlap with the date range
  - The room is active

  ## Parameters
  - `room_id`: The room to check
  - `checkin_date`: Check-in date
  - `checkout_date`: Check-out date
  - `exclude_booking_id`: Optional booking ID to exclude from the check (for updates)

  ## Returns
  - `true` if available
  - `false` if not available
  """
  def room_available?(
        room_id,
        checkin_date,
        checkout_date,
        exclude_booking_id \\ nil
      ) do
    room = get_room!(room_id)

    if room.is_active do
      # Check for overlapping bookings using the booking_rooms join table
      # ULIDs are stored as binary UUIDs in PostgreSQL, but have different string representations
      # We need to compare the binary UUID column with the ULID string
      # Since ULIDs are binary-compatible with UUIDs, we can use the room's ID directly
      # and let Ecto handle the conversion by using type/2 to specify binary_id
      overlapping_bookings_query =
        from b in Booking,
          join: br in "booking_rooms",
          on: br.booking_id == b.id,
          where: br.room_id == type(^room.id, Ecto.ULID),
          where:
            fragment(
              "(? < ? AND ? > ?)",
              b.checkin_date,
              ^checkout_date,
              b.checkout_date,
              ^checkin_date
            ),
          where: b.status in [:hold, :complete]

      overlapping_bookings_query =
        if exclude_booking_id do
          from b in overlapping_bookings_query,
            where: b.id != ^exclude_booking_id
        else
          overlapping_bookings_query
        end

      has_overlapping_bookings = Repo.exists?(overlapping_bookings_query)

      # Check for property buyout
      # If there is a buyout, no rooms are available
      has_buyout =
        Repo.exists?(
          from pi in PropertyInventory,
            where: pi.property == ^room.property,
            where: pi.day >= ^checkin_date and pi.day < ^checkout_date,
            where: pi.buyout_held == true or pi.buyout_booked == true
        )

      if has_overlapping_bookings or has_buyout do
        false
      else
        # Check for blackouts
        not has_blackout?(room.property, checkin_date, checkout_date)
      end
    else
      false
    end
  end

  @doc """
  Gets available rooms for a property and date range.

  Returns a list of rooms that are available for the given dates.
  """
  def get_available_rooms(property, checkin_date, checkout_date) do
    list_rooms(property)
    |> Enum.filter(fn room ->
      room_available?(room.id, checkin_date, checkout_date)
    end)
  end

  @doc """
  Batch checks availability for multiple rooms at once.

  Returns a MapSet of room IDs that are available for the given dates.
  This is much more efficient than calling room_available? for each room individually.

  ## Parameters
  - `room_ids`: List of room IDs to check
  - `property`: The property
  - `checkin_date`: Check-in date
  - `checkout_date`: Check-out date

  ## Returns
  - `MapSet` of available room IDs
  """
  def batch_check_room_availability(
        room_ids,
        property,
        checkin_date,
        checkout_date
      ) do
    if Enum.empty?(room_ids) do
      MapSet.new()
    else
      # Get all active rooms (Room.id is ULID type, so Ecto handles conversion automatically)
      active_room_ids =
        from(r in Room,
          where: r.id in ^room_ids,
          where: r.property == ^property,
          where: r.is_active == true,
          select: r.id
        )
        |> Repo.all()
        |> MapSet.new()

      # Convert room_ids to binary format for comparison with booking_rooms.room_id (which is binary)
      room_ids_binary =
        room_ids
        |> Enum.map(&convert_room_id_to_binary/1)

      # Check for overlapping bookings for all rooms at once
      # booking_rooms.room_id is stored as binary UUID, so we use the binary format
      # Use fragment with ANY to properly handle the binary array
      booked_room_ids_binary =
        from(b in Booking,
          join: br in "booking_rooms",
          on: br.booking_id == b.id,
          where:
            fragment(
              "? = ANY(?)",
              br.room_id,
              ^room_ids_binary
            ),
          where:
            fragment(
              "(? < ? AND ? > ?)",
              b.checkin_date,
              ^checkout_date,
              b.checkout_date,
              ^checkin_date
            ),
          where: b.status in [:hold, :complete],
          select: br.room_id,
          distinct: true
        )
        |> Repo.all()
        |> MapSet.new()

      # Convert active_room_ids to binary for comparison with booked_room_ids_binary
      active_room_ids_binary =
        active_room_ids
        |> Enum.map(&convert_room_id_to_binary/1)
        |> MapSet.new()

      # Available rooms = active rooms (binary) - booked rooms (binary)
      available_room_ids_binary =
        MapSet.difference(active_room_ids_binary, booked_room_ids_binary)

      # Convert back to ULID strings by matching with original room_ids
      # We can do this by finding which room_ids (when converted to binary) match the available binary IDs
      available_room_ids =
        room_ids
        |> Enum.filter(fn room_id ->
          room_available?(room_id, available_room_ids_binary)
        end)
        |> MapSet.new()

      # Check for property buyout (if buyout exists, no rooms are available)
      has_buyout =
        Repo.exists?(
          from(pi in PropertyInventory,
            where: pi.property == ^property,
            where: pi.day >= ^checkin_date and pi.day < ^checkout_date,
            where: pi.buyout_held == true or pi.buyout_booked == true
          )
        )

      # Check for blackouts
      has_blackout = has_blackout?(property, checkin_date, checkout_date)

      if has_buyout or has_blackout do
        # If buyout or blackout exists, no rooms are available
        MapSet.new()
      else
        # available_room_ids was already calculated above
        available_room_ids
      end
    end
  end

  @doc """
  Calculates the total price for a booking.

  ## Parameters
  - `property`: The property (:tahoe or :clear_lake)
  - `checkin_date`: Check-in date
  - `checkout_date`: Check-out date
  - `booking_mode`: Booking mode (:room, :day, or :buyout)
  - `opts`: Optional keyword list with:
    - `:room_id` - Optional room ID (for room bookings)
    - `:guests_count` - Number of guests/people (default: 1)
    - `:children_count` - Number of children (default: 0)
    - `:exclude_booking_id` - Optional booking ID to exclude (for updates)
    - `:use_actual_guests` - Whether to use actual guests count (default: false)
    - `:seasons` - Optional preloaded seasons list (avoids per-night cache lookups)

  ## Returns
  - `{:ok, %Money{}}` with the total price
  - `{:error, reason}` if pricing cannot be calculated
  """
  def calculate_booking_price(
        property,
        checkin_date,
        checkout_date,
        booking_mode,
        opts \\ []
      ) do
    params = %{
      property: property,
      checkin_date: checkin_date,
      checkout_date: checkout_date,
      booking_mode: booking_mode,
      room_id: Keyword.get(opts, :room_id),
      guests_count: Keyword.get(opts, :guests_count, 1),
      children_count: Keyword.get(opts, :children_count, 0),
      use_actual_guests: Keyword.get(opts, :use_actual_guests, false),
      seasons: Keyword.get(opts, :seasons)
    }

    calculate_booking_price_impl(params)
  end

  defp calculate_booking_price_impl(params) do
    with {:ok, nights} <-
           validate_booking_dates(params.checkin_date, params.checkout_date),
         {:ok, _} <- validate_booking_mode(params.booking_mode, params.room_id) do
      case params.booking_mode do
        :buyout ->
          calculate_buyout_price(
            params.property,
            params.checkin_date,
            params.checkout_date,
            nights,
            params.seasons
          )

        :room ->
          calculate_room_price(
            params.property,
            params.checkin_date,
            params.checkout_date,
            params.room_id,
            params.guests_count,
            params.children_count,
            nights,
            params.use_actual_guests
          )

        :day ->
          calculate_day_price(
            params.property,
            params.checkin_date,
            params.checkout_date,
            params.guests_count,
            nights,
            params.seasons
          )

        _ ->
          {:error, :invalid_booking_mode}
      end
    end
  end

  defp validate_booking_dates(checkin_date, checkout_date) do
    cond do
      not is_struct(checkin_date, Date) ->
        Ysc.Logging.error(
          "[Bookings] calculate_booking_price: invalid checkin_date: #{inspect(checkin_date)}"
        )

        {:error, :invalid_checkin_date}

      not is_struct(checkout_date, Date) ->
        Ysc.Logging.error(
          "[Bookings] calculate_booking_price: invalid checkout_date: #{inspect(checkout_date)}"
        )

        {:error, :invalid_checkout_date}

      true ->
        nights = Date.diff(checkout_date, checkin_date)

        if nights <= 0 do
          {:error, :invalid_date_range}
        else
          {:ok, nights}
        end
    end
  end

  defp validate_booking_mode(:room, nil), do: {:error, :room_id_required}
  defp validate_booking_mode(_booking_mode, _room_id), do: {:ok, :valid}

  defp seasons_for_pricing(_property, seasons) when is_list(seasons),
    do: seasons

  defp seasons_for_pricing(property, _seasons) do
    if Application.get_env(:ysc, :season_cache_enabled, true) do
      SeasonCache.get_all_for_property(property)
    else
      Season.list_all_for_property_db(property)
    end
  end

  # Resolves season + pricing rule for each night, but looks up pricing rules
  # once per consecutive season segment instead of once per night. Callers with
  # seasons already loaded (e.g. Clear Lake booking LiveView) should pass them
  # via calculate_booking_price/5 opts to avoid repeated SeasonCache lookups on
  # long multi-season stays (up to 730 nights after #1002).
  defp nightly_rates_for_range(
         property,
         date_range,
         booking_mode,
         price_unit,
         seasons
       ) do
    seasons = seasons_for_pricing(property, seasons)

    date_range
    |> Enum.map(fn date ->
      {date, Season.find_season_for_date(seasons, date)}
    end)
    |> Enum.chunk_by(fn {_date, season} ->
      case season do
        nil -> :no_season
        %{id: id} -> id
      end
    end)
    |> Enum.flat_map(fn chunk ->
      [{_date, season} | _] = chunk
      season_id = if season, do: season.id, else: nil

      pricing_rule =
        PricingRule.find_most_specific(
          property,
          season_id,
          nil,
          nil,
          booking_mode,
          price_unit
        )

      Enum.map(chunk, fn {_date, s} -> {s, pricing_rule} end)
    end)
  end

  defp calculate_buyout_price(
         property,
         checkin_date,
         checkout_date,
         _nights,
         seasons
       ) do
    # For buyouts, we need to check the season for each night
    # and sum up the prices. Nights without a configured pricing rule
    # contribute $0 (matches prior behavior) rather than erroring, since a
    # buyout can be requested before every season has buyout pricing set up.
    date_range =
      Date.range(checkin_date, Date.add(checkout_date, -1)) |> Enum.to_list()

    nightly_rates =
      nightly_rates_for_range(
        property,
        date_range,
        :buyout,
        :buyout_fixed,
        seasons
      )

    segments = build_buyout_price_segments(nightly_rates)

    total =
      Enum.reduce(segments, Money.new(:USD, 0), fn segment, acc ->
        case Money.add(acc, segment.total) do
          {:ok, new_total} -> new_total
          {:error, _} -> acc
        end
      end)

    uniform_rate =
      case segments do
        [%{price_per_night: rate}] when not is_nil(rate) -> rate
        _ -> nil
      end

    breakdown = %{
      nights: length(date_range),
      price_per_night: uniform_rate,
      segments: segments
    }

    {:ok, total, breakdown}
  end

  # Groups consecutive nights that share the same buyout rate into segments,
  # so a buyout spanning a season boundary prices (and can display) each
  # part at its own season's rate instead of one blended figure.
  defp build_buyout_price_segments(nightly_rates) do
    nightly_rates
    |> Enum.chunk_by(fn {_season, rule} -> rule && rule.id end)
    |> Enum.map(fn chunk ->
      [{season, rule} | _] = chunk
      nights = length(chunk)

      total =
        if rule do
          {:ok, amount} = Money.mult(rule.amount, nights)
          amount
        else
          Money.new(:USD, 0)
        end

      %{
        season_name: season && season.name,
        nights: nights,
        price_per_night: rule && rule.amount,
        total: total
      }
    end)
  end

  defp calculate_room_price(
         property,
         checkin_date,
         checkout_date,
         room_id,
         guests_count,
         children_count,
         nights,
         use_actual_guests
       ) do
    # Basic validation
    case validate_room_price_params(
           property,
           checkin_date,
           checkout_date,
           guests_count,
           children_count
         ) do
      :ok ->
        calculate_room_price_impl(
          property,
          checkin_date,
          checkout_date,
          room_id,
          guests_count,
          children_count,
          nights,
          use_actual_guests
        )

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp validate_room_price_params(
         property,
         _checkin_date,
         _checkout_date,
         guests_count,
         children_count
       ) do
    # Dates and range are validated in calculate_booking_price_impl/1 via
    # validate_booking_dates/2 before calculate_room_price/8 is called.
    with :ok <- validate_property(property),
         :ok <- validate_guests_count(guests_count) do
      validate_children_count(children_count)
    end
  end

  defp validate_property(property) when is_atom(property), do: :ok
  defp validate_property(_), do: {:error, :invalid_property}

  defp validate_guests_count(guests_count)
       when is_integer(guests_count) and guests_count > 0,
       do: :ok

  defp validate_guests_count(_), do: {:error, :invalid_guests_count}

  defp validate_children_count(children_count)
       when is_integer(children_count) and children_count >= 0,
       do: :ok

  defp validate_children_count(_), do: {:error, :invalid_children_count}

  defp calculate_room_price_impl(
         property,
         checkin_date,
         checkout_date,
         room_id,
         guests_count,
         children_count,
         _nights,
         use_actual_guests
       ) do
    room = get_room!(room_id)

    # For multiple rooms, use actual guests_count; for single room, use billable_people (capped by capacity)
    billable_people =
      calculate_billable_people(use_actual_guests, room, guests_count)

    if is_nil(billable_people) or billable_people <= 0 do
      {:error, :invalid_guests_count}
    else
      date_range =
        Date.range(checkin_date, Date.add(checkout_date, -1)) |> Enum.to_list()

      {total, base_total, children_total, adult_price_per_night,
       children_price_per_night, found_pricing_rules} =
        calculate_room_price_for_date_range(
          date_range,
          property,
          room_id,
          room.room_category_id,
          billable_people,
          children_count
        )

      if found_pricing_rules do
        price_result_params = %{
          date_range: date_range,
          total: total,
          base_total: base_total,
          children_total: children_total,
          adult_price_per_night: adult_price_per_night,
          children_price_per_night: children_price_per_night,
          billable_people: billable_people,
          guests_count: guests_count,
          children_count: children_count
        }

        build_room_price_result(price_result_params)
      else
        {:error, :no_pricing_rules_found}
      end
    end
  end

  defp calculate_billable_people(use_actual_guests, room, guests_count) do
    if use_actual_guests do
      guests_count
    else
      Room.billable_people(room, guests_count) || guests_count
    end
  end

  defp calculate_room_price_for_date_range(
         date_range,
         property,
         room_id,
         room_category_id,
         billable_people,
         children_count
       ) do
    Enum.reduce(
      date_range,
      {Money.new(:USD, 0), Money.new(:USD, 0), Money.new(:USD, 0), nil, nil,
       false},
      fn date,
         {acc, base_acc, children_acc, adult_price, children_price, found_any} ->
        calculate_room_price_for_date(
          date,
          property,
          room_id,
          room_category_id,
          billable_people,
          children_count,
          {acc, base_acc, children_acc, adult_price, children_price, found_any}
        )
      end
    )
  end

  defp calculate_room_price_for_date(
         date,
         property,
         room_id,
         room_category_id,
         billable_people,
         children_count,
         {acc, base_acc, children_acc, adult_price, children_price, found_any}
       ) do
    season = Season.for_date(property, date)
    season_id = if season, do: season.id, else: nil

    pricing_rule =
      find_pricing_rule_for_room(property, season_id, room_id, room_category_id)

    if pricing_rule do
      process_pricing_rule_for_date(
        pricing_rule,
        property,
        season_id,
        room_id,
        room_category_id,
        billable_people,
        children_count,
        {acc, base_acc, children_acc, adult_price, children_price, found_any}
      )
    else
      {acc, base_acc, children_acc, adult_price, children_price, found_any}
    end
  end

  defp find_pricing_rule_for_room(
         property,
         season_id,
         room_id,
         room_category_id
       ) do
    # Fallback hierarchy (room mode only — never falls back to buyout pricing):
    # 1. Room-specific rule
    # 2. Category-level rule
    PricingRule.find_most_specific(
      property,
      season_id,
      room_id,
      room_category_id,
      :room,
      :per_person_per_night
    ) ||
      PricingRule.find_most_specific(
        property,
        season_id,
        nil,
        room_category_id,
        :room,
        :per_person_per_night
      ) ||
      PricingRule.find_most_specific(
        property,
        season_id,
        nil,
        nil,
        :room,
        :per_person_per_night
      )
  end

  defp process_pricing_rule_for_date(
         pricing_rule,
         property,
         season_id,
         room_id,
         room_category_id,
         billable_people,
         children_count,
         {acc, base_acc, children_acc, adult_price, children_price, _found_any}
       ) do
    # Store per-person-per-night price (use first one found)
    adult_price = adult_price || pricing_rule.amount

    # Calculate base price
    {:ok, base_price} = Money.mult(pricing_rule.amount, billable_people)

    # Look up children pricing rule using same hierarchy
    children_price_per_person =
      find_children_pricing(property, season_id, room_id, room_category_id)

    # Store children price per night (use first one found)
    children_price = children_price || children_price_per_person

    # Add children pricing for Tahoe
    children_price_for_night =
      calculate_children_price_for_night(
        property,
        children_count,
        children_price_per_person
      )

    {:ok, night_total} = Money.add(base_price, children_price_for_night)
    {:ok, new_total} = Money.add(acc, night_total)
    {:ok, new_base_total} = Money.add(base_acc, base_price)

    {:ok, new_children_total} =
      Money.add(children_acc, children_price_for_night)

    {new_total, new_base_total, new_children_total, adult_price, children_price,
     true}
  end

  defp find_children_pricing(property, season_id, room_id, room_category_id) do
    # Falls back to $25 if no children pricing rule found
    children_pricing_rule =
      PricingRule.find_children_pricing_rule(
        property,
        season_id,
        room_id,
        room_category_id,
        :room,
        :per_person_per_night
      ) ||
        PricingRule.find_children_pricing_rule(
          property,
          season_id,
          nil,
          room_category_id,
          :room,
          :per_person_per_night
        ) ||
        PricingRule.find_children_pricing_rule(
          property,
          season_id,
          nil,
          nil,
          :room,
          :per_person_per_night
        )

    # Use children_amount from rule if found, otherwise fallback to $25
    if children_pricing_rule && children_pricing_rule.children_amount do
      children_pricing_rule.children_amount
    else
      Money.new(:USD, 25)
    end
  end

  defp calculate_children_price_for_night(
         property,
         children_count,
         children_price_per_person
       ) do
    if property == :tahoe && children_count > 0 do
      {:ok, price} = Money.mult(children_price_per_person, children_count)
      price
    else
      Money.new(:USD, 0)
    end
  end

  defp build_room_price_result(params) do
    nights = length(params.date_range)

    base_per_night = calculate_per_night_price(params.base_total, nights)

    children_per_night =
      calculate_per_night_price(params.children_total, nights)

    # Ensure children_price_per_night has a fallback value
    children_price_per_night =
      params.children_price_per_night || Money.new(:USD, 25)

    {:ok, params.total,
     %{
       base: params.base_total,
       children: params.children_total,
       base_per_night: base_per_night,
       children_per_night: children_per_night,
       nights: nights,
       billable_people: params.billable_people,
       guests_count: params.guests_count,
       children_count: params.children_count,
       adult_price_per_night: params.adult_price_per_night,
       children_price_per_night: children_price_per_night
     }}
  end

  defp calculate_per_night_price(total, nights) do
    if nights > 0 do
      {:ok, price} = Money.div(total, nights)
      price
    else
      Money.new(:USD, 0)
    end
  end

  defp calculate_day_price(
         property,
         checkin_date,
         checkout_date,
         guests_count,
         _nights,
         seasons
       ) do
    # For day bookings, price is per guest per day. Clear Lake uses this
    # model. Pricing rules can be season-specific, and a stay may span a
    # season boundary, so each night's rate is looked up individually
    # (mirroring calculate_buyout_price/4) rather than pricing the whole
    # stay off the check-in date's season alone.
    date_range =
      Date.range(checkin_date, Date.add(checkout_date, -1)) |> Enum.to_list()

    nightly_rates =
      nightly_rates_for_range(
        property,
        date_range,
        :day,
        :per_guest_per_day,
        seasons
      )

    if Enum.any?(nightly_rates, fn {_season, rule} -> is_nil(rule) end) do
      {:error, :pricing_rule_not_found}
    else
      segments = build_day_price_segments(nightly_rates, guests_count)

      total =
        Enum.reduce(segments, Money.new(:USD, 0), fn segment, acc ->
          case Money.add(acc, segment.total) do
            {:ok, new_total} -> new_total
            {:error, _} -> acc
          end
        end)

      uniform_rate =
        case segments do
          [%{price_per_guest_per_night: rate}] -> rate
          _ -> nil
        end

      breakdown = %{
        nights: length(date_range),
        guests_count: guests_count,
        price_per_guest_per_night: uniform_rate,
        segments: segments
      }

      {:ok, total, breakdown}
    end
  end

  # Groups consecutive nights that share the same per-guest nightly rate into
  # segments, so a stay spanning a season boundary prices (and can display)
  # each part at its own season's rate instead of one blended figure.
  defp build_day_price_segments(nightly_rates, guests_count) do
    nightly_rates
    |> Enum.chunk_by(fn {_season, rule} -> rule.id end)
    |> Enum.map(fn chunk ->
      [{season, rule} | _] = chunk
      nights = length(chunk)

      {:ok, segment_total} = Money.mult(rule.amount, nights * guests_count)

      %{
        season_name: season && season.name,
        nights: nights,
        price_per_guest_per_night: rule.amount,
        total: segment_total
      }
    end)
  end

  ## Door Codes

  @doc """
  Gets the currently active door code for a property.
  Returns nil if no active code exists.
  """
  def get_active_door_code(property) do
    from(dc in DoorCode,
      where: dc.property == ^property,
      where: is_nil(dc.active_to),
      order_by: [desc: dc.active_from],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  Lists all door codes for a property, ordered by most recent first.
  """
  def list_door_codes(property) do
    from(dc in DoorCode,
      where: dc.property == ^property,
      order_by: [desc: dc.active_from, desc: dc.inserted_at],
      limit: 10
    )
    |> Repo.all()
  end

  @doc """
  Gets the last 3 door codes (excluding the current one if it matches) for a property.
  Used to check for code reuse warnings.
  """
  def get_recent_door_codes(property, exclude_code \\ nil) do
    query =
      from(dc in DoorCode,
        where: dc.property == ^property,
        order_by: [desc: dc.active_from, desc: dc.inserted_at],
        limit: 3
      )

    query =
      if exclude_code do
        from(dc in query, where: dc.code != ^exclude_code)
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Creates a new door code and invalidates all previous codes for the property.

  Sets active_from to the current datetime and active_to to nil (making it active).
  Sets active_to to the current datetime for all other door codes for this property.
  """
  def create_door_code(attrs \\ %{}) do
    property = attrs[:property] || attrs["property"]
    code = attrs[:code] || attrs["code"]

    if is_nil(property) or is_nil(code) do
      {:error, :invalid_attributes}
    else
      case Repo.transaction(fn ->
             now = DateTime.utc_now()

             # Invalidate all previous door codes for this property
             from(dc in DoorCode,
               where: dc.property == ^property,
               where: is_nil(dc.active_to)
             )
             |> Repo.update_all(set: [active_to: now])

             # Create the new door code - normalize all keys to strings
             door_code_attrs =
               attrs
               |> Enum.map(fn
                 {k, v} when is_atom(k) -> {Atom.to_string(k), v}
                 {k, v} -> {k, v}
               end)
               |> Enum.into(%{})
               |> Map.put("active_from", now)
               |> Map.put("active_to", nil)
               |> Map.put("property", property)
               |> Map.put("code", code)

             case %DoorCode{}
                  |> DoorCode.changeset(door_code_attrs)
                  |> Repo.insert() do
               {:ok, door_code} ->
                 door_code

               {:error, changeset} ->
                 Repo.rollback(changeset)
             end
           end) do
        {:ok, door_code} ->
          {:ok, door_code}

        {:error, changeset} ->
          {:error, changeset}

        error ->
          error
      end
    end
  end

  @doc """
  Gets a single door code.
  """
  def get_door_code!(id) do
    Repo.get!(DoorCode, id)
  end

  ## Refund Policies

  @doc """
  Lists all refund policies, optionally filtered by property and booking mode.
  """
  def list_refund_policies(property \\ nil, booking_mode \\ nil) do
    query =
      from rp in RefundPolicy,
        order_by: [asc: rp.property, asc: rp.booking_mode]

    query =
      if property do
        from rp in query, where: rp.property == ^property
      else
        query
      end

    query =
      if booking_mode do
        from rp in query, where: rp.booking_mode == ^booking_mode
      else
        query
      end

    # Preload rules with ordering in a single query to avoid N+1
    policies =
      query
      |> Repo.all()
      |> Repo.preload(
        rules:
          from(r in RefundPolicyRule,
            order_by: [desc: r.days_before_checkin, asc: r.priority]
          )
      )

    policies
  end

  @doc """
  Gets a single refund policy.
  """
  def get_refund_policy!(id) do
    Repo.get!(RefundPolicy, id)
    |> Repo.preload(:rules)
  end

  @doc """
  Gets the active refund policy for a property and booking mode.
  Returns nil if no active policy exists.

  Uses cache for improved performance.
  """
  def get_active_refund_policy(property, booking_mode) do
    alias Ysc.Bookings.RefundPolicyCache
    RefundPolicyCache.get_active(property, booking_mode)
  end

  @doc """
  Gets the active refund policy directly from the database, bypassing cache.
  Useful for seed scripts and migrations where the cache may not be initialized.
  """
  def get_active_refund_policy_db(property, booking_mode) do
    import Ecto.Query
    alias Ysc.Bookings.{RefundPolicy, RefundPolicyRule}

    policy =
      from(rp in RefundPolicy,
        where: rp.property == ^property,
        where: rp.booking_mode == ^booking_mode,
        where: rp.is_active == true,
        order_by: [desc: rp.inserted_at, desc: rp.id],
        limit: 1
      )
      |> Repo.one()

    if policy do
      # Load rules ordered by days_before_checkin descending
      rules =
        from(r in RefundPolicyRule,
          where: r.refund_policy_id == ^policy.id
        )
        |> RefundPolicyRule.ordered_by_days()
        |> Repo.all()

      %{policy | rules: rules}
    else
      nil
    end
  end

  @doc """
  Creates a refund policy.
  """
  def create_refund_policy(attrs \\ %{}) do
    result =
      %RefundPolicy{}
      |> RefundPolicy.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Creates a refund policy (bang version).
  """
  def create_refund_policy!(attrs \\ %{}) do
    result =
      %RefundPolicy{}
      |> RefundPolicy.changeset(attrs)
      |> Repo.insert!()

    # Invalidate refund policy cache
    Ysc.Bookings.RefundPolicyCache.invalidate()
    result
  end

  @doc """
  Updates a refund policy.
  """
  def update_refund_policy(%RefundPolicy{} = refund_policy, attrs) do
    result =
      refund_policy
      |> RefundPolicy.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a refund policy.
  """
  def delete_refund_policy(%RefundPolicy{} = refund_policy) do
    result = Repo.delete(refund_policy)

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  ## Refund Policy Rules

  @doc """
  Lists all rules for a refund policy, ordered by days_before_checkin descending.
  """
  def list_refund_policy_rules(refund_policy_id) do
    from(r in RefundPolicyRule,
      where: r.refund_policy_id == ^refund_policy_id
    )
    |> RefundPolicyRule.ordered_by_days()
    |> Repo.all()
  end

  @doc """
  Gets a single refund policy rule.
  """
  def get_refund_policy_rule!(id) do
    Repo.get!(RefundPolicyRule, id)
  end

  @doc """
  Creates a refund policy rule.
  """
  def create_refund_policy_rule(attrs \\ %{}) do
    result =
      %RefundPolicyRule{}
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Creates a refund policy rule (bang version).
  """
  def create_refund_policy_rule!(attrs \\ %{}) do
    result =
      %RefundPolicyRule{}
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.insert!()

    # Invalidate refund policy cache (rules are part of the policy)
    Ysc.Bookings.RefundPolicyCache.invalidate()
    result
  end

  @doc """
  Updates a refund policy rule.
  """
  def update_refund_policy_rule(%RefundPolicyRule{} = refund_policy_rule, attrs) do
    result =
      refund_policy_rule
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a refund policy rule.
  """
  def delete_refund_policy_rule(%RefundPolicyRule{} = refund_policy_rule) do
    result = Repo.delete(refund_policy_rule)

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  ## Refund Calculation

  @doc """
  Calculates the refund amount for a booking based on the cancellation date and refund policy.

  ## Parameters
  - `booking`: The booking to calculate refund for
  - `cancellation_date`: The date the booking is being cancelled (defaults to today)

  ## Returns
  - `{:ok, refund_amount, applied_rule}` if a policy exists and calculation succeeds
  - `{:ok, full_refund, nil}` if no policy exists (full refund by default)
  - `{:error, reason}` if calculation fails

  ## Examples
      iex> booking = %Booking{property: :tahoe, booking_mode: :buyout, checkin_date: ~D[2025-12-01]}
      iex> calculate_refund(booking, ~D[2025-11-10])
      {:ok, %Money{amount: 500, currency: :USD}, %RefundPolicyRule{}}
  """
  def calculate_refund(
        booking,
        cancellation_date \\ Date.utc_today(),
        opts \\ []
      ) do
    if booking.refund_forfeited_at do
      {:ok, Money.new(0, :USD), nil}
    else
      calculate_refund_from_policy(booking, cancellation_date, opts)
    end
  end

  defp calculate_refund_from_policy(
         booking,
         cancellation_date,
         opts
       ) do
    policy = get_active_refund_policy(booking.property, booking.booking_mode)

    days_before_checkin = Date.diff(booking.checkin_date, cancellation_date)

    if days_before_checkin < 0 do
      # Cancellation is after check-in date - no refund (regardless of policy)
      {:ok, Money.new(0, :USD), nil}
    else
      if is_nil(policy) or is_nil(policy.rules) or Enum.empty?(policy.rules) do
        # No policy exists - default to full refund
        {:ok, nil, nil}
      else
        # Find the most restrictive rule that applies
        # Rules are ordered by days_before_checkin DESC, so we need to find
        # the rule with the smallest days_before_checkin where cancellation_days <= rule.days_before_checkin
        # This means we want the LAST rule in the list that matches (most restrictive)
        matching_rules =
          Enum.filter(policy.rules, fn rule ->
            days_before_checkin <= rule.days_before_checkin
          end)

        applied_rule =
          if Enum.empty?(matching_rules) do
            nil
          else
            # Get the rule with the smallest days_before_checkin (most restrictive)
            Enum.min_by(matching_rules, fn rule -> rule.days_before_checkin end)
          end

        if applied_rule do
          # Get the original payment amount for this booking
          original_amount_result =
            case Keyword.get(opts, :original_amount) do
              %Money{} = amount -> {:ok, amount}
              _ -> get_booking_payment_amount(booking)
            end

          case original_amount_result do
            {:ok, original_amount} ->
              refund_percentage =
                Decimal.to_float(applied_rule.refund_percentage)

              refund_amount =
                calculate_refund_amount(original_amount, refund_percentage)

              {:ok, refund_amount, applied_rule}

            {:error, reason} ->
              {:error, reason}
          end
        else
          # No rule applies - default to full refund
          {:ok, nil, nil}
        end
      end
    end
  end

  @doc """
  Gets the payment amount for a booking by looking up ledger entries.
  """
  def get_booking_payment_amount(booking) do
    import Ecto.Query

    # Find ledger entries for this booking
    # Payment entries are debit entries to stripe_account
    entry =
      from(e in Ysc.Ledgers.LedgerEntry,
        join: a in Ysc.Ledgers.LedgerAccount,
        on: e.account_id == a.id,
        where: e.related_entity_type == ^:booking,
        where: e.related_entity_id == ^booking.id,
        where: e.debit_credit == "debit",
        where: a.name == "stripe_account",
        order_by: [desc: e.inserted_at],
        limit: 1
      )
      |> Repo.one()

    if entry do
      {:ok, entry.amount}
    else
      {:error, :payment_not_found}
    end
  end

  defp calculate_refund_amount(original_amount, refund_percentage)
       when is_float(refund_percentage) do
    # Convert percentage to decimal (e.g., 50.0 -> 0.5)
    multiplier = Decimal.from_float(refund_percentage / 100.0)

    case Money.mult(original_amount, multiplier) do
      {:ok, refund_amount} -> refund_amount
    end
  end

  @doc """
  Cancels a booking and processes the refund according to the refund policy.

  If the refund is 100% (full refund), it processes immediately.
  If the refund is less than 100% (partial refund), it creates a pending refund
  that requires admin review.

  ## Parameters
  - `booking`: The booking to cancel
  - `cancellation_date`: Optional cancellation date (defaults to today)
  - `reason`: Optional cancellation reason

  ## Returns
  - `{:ok, booking, refund_amount, refund_transaction_or_pending_refund}` if successful
  - `{:error, reason}` if cancellation fails

  ## Examples
      iex> cancel_booking(booking, ~D[2025-11-10], "User requested cancellation")
      {:ok, %Booking{}, %Money{}, %LedgerTransaction{}}
  """
  def cancel_booking(
        booking,
        cancellation_date \\ Date.utc_today(),
        reason \\ nil
      ) do
    alias Ysc.Bookings.{BookingLocker, PendingRefund}

    # First, always cancel the booking and free up inventory.
    # Holds must Stripe-reconcile *before* `release_hold/1`: a succeeded
    # PaymentIntent is treated as `:ok` by `StripeService.cancel_payment_intent/1`,
    # which would orphan the charge, clear the entitlement, and skip HoldExpiryWorker.
    # Complete bookings must likewise Stripe-reconcile any modification-hold
    # PaymentIntent before cancel: ModHoldExpiryWorker only selects
    # `status == :complete`, and unfulfilled mod refunds previously required
    # that status — cancel without reconcile permanently orphaned a captured
    # date-change charge (and left extra nights held).
    cancel_result =
      case booking.status do
        :hold ->
          BookingLocker.release_hold_with_stripe_reconcile(booking.id)

        :complete ->
          BookingLocker.cancel_complete_booking(booking.id)

        _ ->
          # Booking already canceled or in invalid state
          {:error, :invalid_status}
      end

    case cancel_result do
      {:confirmed, confirmed_booking} ->
        # Member tried to cancel an unpaid-looking hold whose PaymentIntent had
        # already captured (LiveView died before payment-success). Confirm +
        # ledger instead of orphaning the charge — same as checkout Cancel.
        {:ok, confirmed_booking, Money.new(0, :USD), :hold_payment_confirmed}

      {:ok, canceled_booking} ->
        # Get the original payment for this booking first
        case get_booking_payment(canceled_booking) do
          {:ok, payment} ->
            # Calculate refund amount
            case calculate_refund(canceled_booking, cancellation_date) do
              {:ok, refund_amount, applied_rule} ->
                # If refund_amount is nil, it means full refund (no policy)
                # In that case, use the full payment amount
                actual_refund_amount =
                  if is_nil(refund_amount) do
                    payment.amount
                  else
                    refund_amount
                  end

                # Process refund if amount > 0
                if actual_refund_amount && Money.positive?(actual_refund_amount) do
                  # Only process refund immediately if NO policy rule was applied (full refund outside policy)
                  # If ANY policy rule applies (even if it results in 100% refund), create pending refund for admin review
                  if is_nil(applied_rule) do
                    # No policy rule applied - full refund, process immediately
                    refund_reason =
                      "Booking cancellation: #{reason || "No reason provided"}. Full refund (no policy applied)."

                    # Get the payment intent ID from the payment
                    payment_intent_id = payment.external_payment_id

                    if payment_intent_id && payment.external_provider == :stripe do
                      # Convert refund amount to cents for Stripe
                      refund_amount_cents =
                        Ysc.MoneyHelper.money_to_cents(actual_refund_amount)

                      if refund_amount_cents < 1 do
                        {:error,
                         {:refund_failed,
                          "Refund amount must be at least $0.01 (Stripe minimum)."}}
                      else
                        case create_stripe_refund(
                               payment_intent_id,
                               refund_amount_cents,
                               refund_reason
                             ) do
                          {:ok, stripe_refund} ->
                            # Refund created in Stripe - ledger will be updated via webhook
                            # Send cancellation confirmation to user
                            send_booking_cancellation_confirmation_email(
                              canceled_booking,
                              payment,
                              actual_refund_amount,
                              false,
                              reason
                            )

                            # Send cancellation notifications to cabin master and treasurer
                            send_booking_cancellation_notifications(
                              canceled_booking,
                              payment,
                              nil,
                              reason
                            )

                            # Return the refund ID so we can track it
                            {:ok, canceled_booking, actual_refund_amount,
                             stripe_refund.id}

                          {:error, reason} ->
                            {:error, {:refund_failed, reason}}
                        end
                      end
                    else
                      {:error,
                       {:refund_failed,
                        "Payment does not have a valid Stripe payment intent ID"}}
                    end
                  else
                    # Policy rule applied (partial refund, full refund via policy, or $0) - create pending refund for admin review
                    applied_rule_days = applied_rule.days_before_checkin

                    applied_rule_percentage = applied_rule.refund_percentage

                    pending_refund_attrs = %{
                      booking_id: canceled_booking.id,
                      payment_id: payment.id,
                      policy_refund_amount: actual_refund_amount,
                      status: :pending,
                      cancellation_reason: reason,
                      applied_rule_days_before_checkin: applied_rule_days,
                      applied_rule_refund_percentage: applied_rule_percentage
                    }

                    case %PendingRefund{}
                         |> PendingRefund.changeset(pending_refund_attrs)
                         |> Repo.insert() do
                      {:ok, pending_refund} ->
                        # Send pending refund email (this also serves as cancellation confirmation)
                        send_booking_refund_pending_email(
                          pending_refund,
                          canceled_booking,
                          payment
                        )

                        # Send cancellation notifications to cabin master and treasurer
                        send_booking_cancellation_notifications(
                          canceled_booking,
                          payment,
                          pending_refund,
                          reason
                        )

                        {:ok, canceled_booking, actual_refund_amount,
                         pending_refund}

                      {:error, changeset} ->
                        {:error, {:pending_refund_failed, changeset}}
                    end
                  end
                else
                  # No refund (0% or nil) - check if a policy rule was applied
                  if applied_rule do
                    # Policy rule applied resulting in $0 refund - create pending refund for admin review
                    pending_refund_attrs = %{
                      booking_id: canceled_booking.id,
                      payment_id: payment.id,
                      policy_refund_amount: Money.new(0, :USD),
                      status: :pending,
                      cancellation_reason: reason,
                      applied_rule_days_before_checkin:
                        applied_rule.days_before_checkin,
                      applied_rule_refund_percentage:
                        applied_rule.refund_percentage
                    }

                    case %PendingRefund{}
                         |> PendingRefund.changeset(pending_refund_attrs)
                         |> Repo.insert() do
                      {:ok, pending_refund} ->
                        # Send pending refund email (this also serves as cancellation confirmation)
                        send_booking_refund_pending_email(
                          pending_refund,
                          canceled_booking,
                          payment
                        )

                        # Send cancellation notifications to cabin master and treasurer
                        send_booking_cancellation_notifications(
                          canceled_booking,
                          payment,
                          pending_refund,
                          reason
                        )

                        {:ok, canceled_booking, Money.new(0, :USD),
                         pending_refund}

                      {:error, changeset} ->
                        {:error, {:pending_refund_failed, changeset}}
                    end
                  else
                    # No refund and no policy rule applied
                    # Send cancellation confirmation to user
                    send_booking_cancellation_confirmation_email(
                      canceled_booking,
                      payment,
                      Money.new(0, :USD),
                      false,
                      reason
                    )

                    # Send cancellation notifications to cabin master and treasurer
                    send_booking_cancellation_notifications(
                      canceled_booking,
                      payment,
                      nil,
                      reason
                    )

                    {:ok, canceled_booking, Money.new(0, :USD), nil}
                  end
                end

              {:error, reason} ->
                {:error, {:calculation_failed, reason}}
            end

          {:error, reason} ->
            {:error, {:payment_not_found, reason}}
        end

      {:error, reason} ->
        {:error, {:cancellation_failed, reason}}
    end
  end

  @doc """
  Gets the payment for a booking by looking up ledger entries.

  Returns `{:ok, payment}` if found, or `{:error, :payment_not_found}` if not found.
  """
  def get_booking_payment(booking) do
    import Ecto.Query

    # Find the payment via ledger entries
    # Payment entries are debit entries to stripe_account
    entry =
      from(e in Ysc.Ledgers.LedgerEntry,
        join: a in Ysc.Ledgers.LedgerAccount,
        on: e.account_id == a.id,
        where: e.related_entity_type == ^:booking,
        where: e.related_entity_id == ^booking.id,
        where: e.debit_credit == "debit",
        where: a.name == "stripe_account",
        preload: [payment: :payment_method],
        order_by: [desc: e.inserted_at],
        limit: 1
      )
      |> Repo.one()

    if entry && entry.payment do
      {:ok, entry.payment}
    else
      {:error, :payment_not_found}
    end
  end

  @doc """
  Gets daily availability information for Clear Lake property.

  Returns a map where keys are dates (as Date structs) and values are maps with:
  - `day_bookings_count`: Number of guests already booked for day bookings
  - `spots_available`: Number of spots remaining vs 12 (informational, not used as a cap)
  - `has_buyout`: Whether there's a buyout booking on this date
  - `is_blacked_out`: Whether the date is in a blackout period
  - `can_book_day`: Whether day bookings are possible (not blacked out and no buyout)
  - `can_book_buyout`: Whether buyout is possible (not blacked out and no day bookings)

  ## Parameters
  - `start_date`: Start date of the range to check
  - `end_date`: End date of the range to check

  ## Returns
  A map of dates to availability information.
  """
  def get_clear_lake_daily_availability(start_date, end_date) do
    Ysc.Bookings.AvailabilityCache.get_clear_lake_daily_availability(
      start_date,
      end_date
    )
  end

  def get_clear_lake_daily_availability_from_db(start_date, end_date) do
    date_range = Date.range(start_date, end_date) |> Enum.to_list()

    # Get all bookings that overlap with the date range OR have checkout/checkin dates in the range
    # We need to expand the query to include bookings that checkout on start_date or checkin on end_date
    # to properly detect changeover days
    # Only preload what we need - we don't need user data for availability calculation
    # Only count :complete bookings here - :hold bookings are tracked via capacity_held in PropertyInventory
    # This prevents double-counting since capacity_held is the source of truth for held capacity
    # Expand the date range by 1 day on each side to capture all relevant checkouts and checkins
    expanded_start = Date.add(start_date, -1)
    expanded_end = Date.add(end_date, 1)

    all_bookings =
      list_occupancy_bookings(:clear_lake, expanded_start, expanded_end,
        statuses: [:complete]
      )

    bookings = all_bookings

    # Get all blackouts that overlap with the date range
    blackouts = get_overlapping_blackouts(:clear_lake, start_date, end_date)

    # Create a set of blacked out dates
    # Use MapSet.union to efficiently combine date ranges without creating intermediate lists
    blacked_out_dates =
      blackouts
      |> Enum.reduce(MapSet.new(), fn blackout, acc ->
        blackout_dates =
          Date.range(blackout.start_date, blackout.end_date)
          |> Enum.reduce(MapSet.new(), fn date, set -> MapSet.put(set, date) end)

        MapSet.union(acc, blackout_dates)
      end)

    # Initialize availability map
    availability =
      date_range
      |> Enum.map(fn date ->
        {date,
         %{
           day_bookings_count: 0,
           has_buyout: false,
           has_checkout: false,
           has_checkin: false
         }}
      end)
      |> Map.new()

    # Process bookings to count guests per day and check for buyouts
    # Note: Exclude checkout_date from the range since checkout is at 11:00 AM
    # and check-in is at 15:00 (3 PM), allowing same-day turnarounds
    availability =
      bookings
      |> Enum.reduce(availability, fn booking, acc ->
        # Track checkout and checkin dates for changeover day detection
        # Only track if the date is in the availability map (within the displayed range)
        acc =
          if Map.has_key?(acc, booking.checkout_date) do
            Map.update!(acc, booking.checkout_date, fn info ->
              %{info | has_checkout: true}
            end)
          else
            acc
          end

        acc =
          if Map.has_key?(acc, booking.checkin_date) do
            Map.update!(acc, booking.checkin_date, fn info ->
              %{info | has_checkin: true}
            end)
          else
            acc
          end

        # Only count dates from checkin_date to checkout_date - 1
        # The checkout_date itself is not occupied since guests leave at 11 AM
        # Use Date.range directly without converting to list for better performance
        if Date.compare(booking.checkout_date, booking.checkin_date) == :gt do
          # Exclude checkout_date - only count nights actually stayed
          booking_date_range =
            Date.range(
              booking.checkin_date,
              Date.add(booking.checkout_date, -1)
            )

          booking_date_range
          |> Enum.reduce(acc, fn date, date_acc ->
            if Map.has_key?(date_acc, date) do
              case booking.booking_mode do
                :day ->
                  # Only count :complete bookings here
                  # :hold bookings are tracked separately via capacity_held in PropertyInventory
                  current_count = date_acc[date].day_bookings_count

                  Map.put(date_acc, date, %{
                    date_acc[date]
                    | day_bookings_count: current_count + booking.guests_count
                  })

                :buyout ->
                  # Only count :complete buyout bookings here
                  # :hold buyout bookings are tracked via buyout_held in PropertyInventory
                  Map.put(date_acc, date, %{date_acc[date] | has_buyout: true})

                _ ->
                  date_acc
              end
            else
              date_acc
            end
          end)
        else
          # Edge case: same day check-in/check-out (shouldn't happen, but handle gracefully)
          acc
        end
      end)

    # Get capacity_held and buyout_held from PropertyInventory for each date to account for hold bookings
    # This ensures we account for :hold bookings that haven't been confirmed yet
    held_inventory_by_date =
      from(pi in PropertyInventory,
        where: pi.property == :clear_lake,
        where: pi.day >= ^start_date and pi.day <= ^end_date,
        select:
          {pi.day,
           %{capacity_held: pi.capacity_held, buyout_held: pi.buyout_held}}
      )
      |> Repo.all()
      |> Map.new()

    # Finalize availability information for each date
    availability
    |> Enum.map(fn {date, info} ->
      is_blacked_out = MapSet.member?(blacked_out_dates, date)

      # Account for both confirmed bookings and held capacity from PropertyInventory
      # This ensures we count :hold bookings that may not be in the bookings query
      held_inventory =
        Map.get(held_inventory_by_date, date, %{
          capacity_held: 0,
          buyout_held: false
        })

      capacity_held = held_inventory.capacity_held
      buyout_held = held_inventory.buyout_held

      # Total occupied includes both confirmed bookings and held capacity
      total_occupied = info.day_bookings_count + capacity_held
      spots_available = max(0, 12 - total_occupied)

      # Day bookings can be made if:
      # - Not blacked out
      # - No buyout (confirmed or held)
      # There is no cap on the number of guests for a la carte bookings
      can_book_day =
        not is_blacked_out and not info.has_buyout and
          not buyout_held

      # Buyout can only be booked if:
      # - Not blacked out
      # - No buyout already on that day (confirmed or held)
      # - No day bookings (shared/per person) on that day (day_bookings_count must be 0)
      # - No held capacity (capacity_held > 0 means there are :hold day bookings)
      can_book_buyout =
        not is_blacked_out and not info.has_buyout and not buyout_held and
          info.day_bookings_count == 0 and capacity_held == 0

      is_changeover = info.has_checkout && info.has_checkin

      {
        date,
        %{
          day_bookings_count: info.day_bookings_count,
          spots_available: spots_available,
          has_buyout: info.has_buyout,
          is_blacked_out: is_blacked_out,
          can_book_day: can_book_day,
          can_book_buyout: can_book_buyout,
          has_checkout: info.has_checkout,
          has_checkin: info.has_checkin,
          is_changeover_day: is_changeover
        }
      }
    end)
    |> Map.new()
  end

  @doc """
  Gets daily availability information for Tahoe property.

  Returns a map where keys are dates (as Date structs) and values are maps with:
  - `has_room_booking`: Whether there's any room booking on this date
  - `has_buyout`: Whether there's a buyout booking on this date
  - `is_blacked_out`: Whether the date is in a blackout period
  - `can_book_buyout`: Whether buyout is possible (not blacked out and no room bookings)
  - `can_book_room`: Whether room bookings are possible (not blacked out and no buyout)

  ## Parameters
  - `start_date`: Start date of the range to check
  - `end_date`: End date of the range to check

  ## Returns
  A map of dates to availability information.
  """
  def get_tahoe_daily_availability(start_date, end_date) do
    date_range = Date.range(start_date, end_date) |> Enum.to_list()

    seasons =
      if Application.get_env(:ysc, :season_cache_enabled, true) do
        SeasonCache.get_all_for_property(:tahoe)
      else
        Season.list_all_for_property_db(:tahoe)
      end

    # Get all bookings that overlap with the date range
    # Expand the date range by 1 day on each side to capture all relevant checkouts and checkins
    expanded_start = Date.add(start_date, -1)
    expanded_end = Date.add(end_date, 1)

    all_bookings =
      list_occupancy_bookings(:tahoe, expanded_start, expanded_end,
        statuses: [:hold, :complete]
      )

    bookings = all_bookings

    # Get all blackouts that overlap with the date range
    # Expand the range to include blackouts that might affect changeover days
    expanded_blackout_start = Date.add(start_date, -1)
    expanded_blackout_end = Date.add(end_date, 1)

    blackouts =
      get_overlapping_blackouts(
        :tahoe,
        expanded_blackout_start,
        expanded_blackout_end
      )

    # Create a set of blacked out dates
    # Blackouts block:
    # - The afternoon (check-in time) of start_date
    # - The morning (checkout time) of end_date
    # - All full days in between
    # The calendar component handles morning/afternoon split based on whether dates are blacked out
    blacked_out_dates =
      blackouts
      |> Enum.reduce(MapSet.new(), fn blackout, acc ->
        # Include all dates from start_date to end_date
        # The calendar will show:
        # - start_date as check-in day (afternoon blocked) if start_date is blacked out
        # - end_date as check-out day (morning blocked) if end_date is blacked out
        # - All dates in between as fully blocked
        blackout_dates =
          Date.range(blackout.start_date, blackout.end_date)
          |> Enum.reduce(MapSet.new(), fn date, set -> MapSet.put(set, date) end)

        MapSet.union(acc, blackout_dates)
      end)

    # Initialize availability map
    availability =
      date_range
      |> Enum.map(fn date ->
        {date, %{has_room_booking: false, has_buyout: false}}
      end)
      |> Map.new()

    # Process bookings to check for room bookings and buyouts
    # Note: Exclude checkout_date from the range since checkout is at 11:00 AM
    # and check-in is at 15:00 (3 PM), allowing same-day turnarounds
    availability =
      bookings
      |> Enum.reduce(availability, fn booking, acc ->
        # Only count dates from checkin_date to checkout_date - 1
        # The checkout_date itself is not occupied since guests leave at 11 AM
        if Date.compare(booking.checkout_date, booking.checkin_date) == :gt do
          # Exclude checkout_date - only count nights actually stayed
          booking_date_range =
            Date.range(
              booking.checkin_date,
              Date.add(booking.checkout_date, -1)
            )

          booking_date_range
          |> Enum.reduce(acc, fn date, date_acc ->
            if Map.has_key?(date_acc, date) do
              case booking.booking_mode do
                :room ->
                  # Any room booking makes buyout unavailable
                  Map.put(date_acc, date, %{
                    date_acc[date]
                    | has_room_booking: true
                  })

                :buyout ->
                  # Buyout makes everything unavailable
                  Map.put(date_acc, date, %{date_acc[date] | has_buyout: true})

                _ ->
                  date_acc
              end
            else
              date_acc
            end
          end)
        else
          # Edge case: same day check-in/check-out (shouldn't happen, but handle gracefully)
          acc
        end
      end)

    # Get buyout_held from PropertyInventory for each date to account for hold bookings
    held_inventory_by_date =
      from(pi in PropertyInventory,
        where: pi.property == :tahoe,
        where: pi.day >= ^start_date and pi.day <= ^end_date,
        select: {pi.day, %{buyout_held: pi.buyout_held}}
      )
      |> Repo.all()
      |> Map.new()

    # Check for held room bookings - these are bookings with :hold status
    # We already have them in the bookings list, so filter and extract dates
    held_room_dates =
      bookings
      |> Enum.filter(fn booking ->
        booking.status == :hold && booking.booking_mode == :room
      end)
      |> Enum.flat_map(fn booking ->
        if Date.compare(booking.checkout_date, booking.checkin_date) == :gt do
          Date.range(booking.checkin_date, Date.add(booking.checkout_date, -1))
          |> Enum.to_list()
        else
          []
        end
      end)
      |> MapSet.new()

    # Finalize availability information for each date
    availability
    |> Enum.map(fn {date, info} ->
      is_blacked_out = MapSet.member?(blacked_out_dates, date)

      # Check for held buyout
      held_inventory =
        Map.get(held_inventory_by_date, date, %{buyout_held: false})

      buyout_held = held_inventory.buyout_held

      # Check if there's a held room booking on this date
      has_held_room_booking = MapSet.member?(held_room_dates, date)

      # Room bookings can be made if:
      # - Not blacked out
      # - No buyout (confirmed or held)
      # - No room bookings don't block other room bookings (they can coexist)
      can_book_room =
        not is_blacked_out and not info.has_buyout and not buyout_held

      # Buyout can only be booked if:
      # - Not blacked out
      # - No buyout already on that day (confirmed or held)
      # - No room bookings (confirmed or held) on that day
      # - Season allows buyout (Tahoe winter is rooms-only)
      can_book_buyout =
        not is_blacked_out and not info.has_buyout and not buyout_held and
          not info.has_room_booking and not has_held_room_booking and
          Season.buyout_allowed_on_date?(seasons, date)

      {
        date,
        %{
          has_room_booking: info.has_room_booking || has_held_room_booking,
          has_buyout: info.has_buyout || buyout_held,
          is_blacked_out: is_blacked_out,
          can_book_room: can_book_room,
          can_book_buyout: can_book_buyout
        }
      }
    end)
    |> Map.new()
  end

  # Pending-refunds table: reference, stay dates, total, guest email.
  # Skip rooms, payments, booking JSON, and user hashes/bios.
  @admin_pending_refund_booking_fields [
    :id,
    :reference_id,
    :property,
    :checkin_date,
    :checkout_date,
    :total_price,
    :user_id,
    :status
  ]

  @admin_pending_refund_user_fields [:id, :email]

  @doc """
  Lists pending refunds that require admin review.

  Booking is a slim `select: struct` preload (reference, dates, total,
  property). Member is email-only. Rooms, payments, booking JSON, and
  password hashes are not loaded — the pending-refunds table never shows them.
  """
  def list_pending_refunds do
    list_pending_refunds_query()
    |> Repo.all()
  end

  @doc """
  Pending refunds for one cabin property, used by `AdminBookingsLive`.
  """
  def list_pending_refunds_for_admin(property) do
    property
    |> list_pending_refunds_for_admin_query()
    |> Repo.all()
  end

  defp list_pending_refunds_query do
    from(pr in PendingRefund,
      where: pr.status == :pending,
      order_by: [asc: pr.inserted_at],
      preload: [booking: ^admin_pending_refund_booking_preload_query()]
    )
  end

  defp list_pending_refunds_for_admin_query(property) do
    from(pr in PendingRefund,
      join: b in assoc(pr, :booking),
      where: pr.status == :pending,
      where: b.property == ^property,
      order_by: [asc: pr.inserted_at],
      preload: [booking: ^admin_pending_refund_booking_preload_query()]
    )
  end

  defp admin_pending_refund_booking_preload_query do
    from(b in Booking,
      select: struct(b, ^@admin_pending_refund_booking_fields),
      preload: [user: ^admin_pending_refund_user_preload_query()]
    )
  end

  defp admin_pending_refund_user_preload_query do
    from(u in User, select: struct(u, ^@admin_pending_refund_user_fields))
  end

  @checkout_time_pst ~T[11:00:00]
  @pst_timezone "America/Los_Angeles"

  @doc """
  Returns per-property booking stats for the admin dashboard in a single query.

  Buckets match the previous four-query implementation:

    * **staying** — checked in, not yet past checkout (11:00 AM PST on checkout day)
    * **checkins_today** / **checkouts_today** — complete bookings with check-in/out today
    * **upcoming_bookings** / **upcoming_guests** — complete stays overlapping the next 14 days
  """
  def admin_property_dashboard_stats do
    today = pst_today()
    now_pst = DateTime.now!(@pst_timezone)
    checkout_cutoff = DateTime.new!(today, @checkout_time_pst, @pst_timezone)
    now_before_checkout = DateTime.compare(now_pst, checkout_cutoff) == :lt
    two_weeks_out = Date.add(today, 14)

    staying_filter =
      if now_before_checkout do
        dynamic(
          [b],
          b.checkin_date <= ^today and b.checkout_date >= ^today
        )
      else
        dynamic(
          [b],
          b.checkin_date <= ^today and b.checkout_date > ^today
        )
      end

    upcoming_filter =
      dynamic(
        [b],
        b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
      )

    rows_filter =
      dynamic(
        [b],
        ^staying_filter or
          b.checkin_date == ^today or
          b.checkout_date == ^today or
          ^upcoming_filter
      )

    stats_by_property =
      from(b in Booking,
        where: b.status == :complete,
        where: ^rows_filter,
        group_by: b.property,
        select: %{
          property: b.property,
          staying:
            count(b.id)
            |> filter(
              b.checkin_date <= ^today and
                (b.checkout_date > ^today or
                   (^now_before_checkout and b.checkout_date == ^today))
            ),
          checkins_today: count(b.id) |> filter(b.checkin_date == ^today),
          checkouts_today: count(b.id) |> filter(b.checkout_date == ^today),
          upcoming_bookings:
            count(b.id)
            |> filter(
              b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
            ),
          upcoming_guests:
            coalesce(
              sum(b.guests_count)
              |> filter(
                b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
              ),
              0
            )
        }
      )
      |> Repo.all()
      |> Map.new(&{&1.property, Map.delete(&1, :property)})

    empty_stats = %{
      staying: 0,
      checkins_today: 0,
      checkouts_today: 0,
      upcoming_bookings: 0,
      upcoming_guests: 0
    }

    %{
      tahoe: Map.get(stats_by_property, :tahoe, empty_stats),
      clear_lake: Map.get(stats_by_property, :clear_lake, empty_stats)
    }
  end

  defp pst_today do
    @pst_timezone
    |> DateTime.now!()
    |> DateTime.to_date()
  end

  @doc false
  def checkout_still_active_dynamic do
    today = pst_today()
    now_pst = DateTime.now!(@pst_timezone)
    checkout_cutoff = DateTime.new!(today, @checkout_time_pst, @pst_timezone)

    if DateTime.compare(now_pst, checkout_cutoff) == :lt do
      dynamic([b], b.checkout_date >= ^today)
    else
      dynamic([b], b.checkout_date > ^today)
    end
  end

  # Home itinerary + cabin "your bookings" cards: destination, reference,
  # dates, guests, mode. Skip booking JSON. Tahoe still needs room names;
  # home and Clear Lake do not load rooms.
  @member_active_booking_fields [
    :id,
    :reference_id,
    :property,
    :checkin_date,
    :checkout_date,
    :guests_count,
    :booking_mode,
    :status,
    :user_id
  ]

  @member_active_room_fields [:id, :name]

  @doc """
  Lists upcoming active bookings for a user's home dashboard itinerary.

  Includes complete bookings whose checkout has not yet passed (11:00 AM PST on
  checkout day), ordered by check-in date.

  Only itinerary columns are selected — not rooms, users, or booking JSON
  (`pricing_items`, `modification_hold_attrs`). The home cards never read those.

  ## Options

    * `:limit` - max rows (default `10`)
  """
  def list_upcoming_active_bookings_for_user(user_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 10)

    user_id
    |> upcoming_active_bookings_for_user_query(limit)
    |> Repo.all()
  end

  defp upcoming_active_bookings_for_user_query(user_id, limit) do
    checkout_filter = checkout_still_active_dynamic()

    from(b in Booking,
      where: b.user_id == ^user_id,
      where: b.status == :complete,
      where: ^checkout_filter,
      order_by: [asc: b.checkin_date],
      limit: ^limit,
      select: struct(b, ^@member_active_booking_fields)
    )
  end

  @doc """
  Lists active Tahoe bookings for a family group (primary + sub-accounts).

  Applies the same 11:00 AM PST checkout cutoff as
  `list_upcoming_active_bookings_for_user/2` before `LIMIT`, so stale
  checkout-today rows cannot hide future stays.

  Rooms are `{id, name}` only for the "your bookings" cards and room-count
  eligibility checks. Users and booking JSON are not loaded — `user_id` is
  already on the booking.

  ## Options

    * `:limit` - max rows (default `10`)
  """
  def list_active_tahoe_bookings_for_family(family_user_ids, opts \\ []) do
    limit = Keyword.get(opts, :limit, 10)

    family_user_ids
    |> active_tahoe_bookings_for_family_query(limit)
    |> Repo.all()
  end

  defp active_tahoe_bookings_for_family_query(family_user_ids, limit) do
    checkout_filter = checkout_still_active_dynamic()

    from(b in Booking,
      where: b.user_id in ^family_user_ids,
      where: b.property == :tahoe,
      where: b.status == :complete,
      where: ^checkout_filter,
      order_by: [asc: b.checkin_date],
      limit: ^limit,
      select: struct(b, ^@member_active_booking_fields),
      preload: [rooms: ^member_active_room_preload_query()]
    )
  end

  defp member_active_room_preload_query do
    from(r in Room, select: struct(r, ^@member_active_room_fields))
  end

  @doc """
  Lists active Clear Lake bookings for a user.

  Applies the same 11:00 AM PST checkout cutoff as
  `list_upcoming_active_bookings_for_user/2` before `LIMIT`, so stale
  checkout-today rows cannot hide future stays.

  Same slim itinerary columns as the home dashboard — no rooms or booking JSON.

  ## Options

    * `:limit` - max rows (default `10`)
  """
  def list_active_clear_lake_bookings_for_user(user_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 10)

    user_id
    |> active_clear_lake_bookings_for_user_query(limit)
    |> Repo.all()
  end

  defp active_clear_lake_bookings_for_user_query(user_id, limit) do
    checkout_filter = checkout_still_active_dynamic()

    from(b in Booking,
      where: b.user_id == ^user_id,
      where: b.property == :clear_lake,
      where: b.status == :complete,
      where: ^checkout_filter,
      order_by: [asc: b.checkin_date],
      limit: ^limit,
      select: struct(b, ^@member_active_booking_fields)
    )
  end

  @doc """
  Returns pending refund counts for the admin dashboard: total and per property.
  """
  def pending_refunds_dashboard_summary do
    counts =
      from(pr in PendingRefund,
        join: b in assoc(pr, :booking),
        where: pr.status == :pending,
        group_by: b.property,
        select: {b.property, count(pr.id)}
      )
      |> Repo.all()
      |> Map.new()

    tahoe = Map.get(counts, :tahoe, 0)
    clear_lake = Map.get(counts, :clear_lake, 0)

    %{
      total: tahoe + clear_lake,
      tahoe: tahoe,
      clear_lake: clear_lake
    }
  end

  @doc """
  Gets a pending refund by ID with all associations preloaded.
  """
  def get_pending_refund!(id) do
    import Ecto.Query

    from(pr in PendingRefund,
      where: pr.id == ^id,
      preload: [:booking, :payment, :reviewed_by]
    )
    |> Repo.one!()
  end

  @doc """
  Approves and processes a pending refund.

  The admin can specify a different refund amount than the policy amount.
  If no admin_refund_amount is provided, the policy_refund_amount is used.

  ## Parameters
  - `pending_refund`: The pending refund to approve
  - `admin_refund_amount`: Optional custom refund amount (defaults to policy amount)
  - `admin_notes`: Optional notes from the admin
  - `reviewed_by`: The admin user approving the refund

  ## Returns
  - `{:ok, pending_refund, stripe_refund_id}` if successful. When the approved
    amount rounds to **zero** cents, Stripe is not called and the third value is
    `nil` (ledger refund records are not created).
  - `{:error, :invalid_refund_amount}` when the approved amount is negative.
  - `{:error, reason}` if processing fails
  """
  def approve_pending_refund(
        pending_refund,
        admin_refund_amount \\ nil,
        admin_notes \\ nil,
        reviewed_by
      ) do
    alias Ysc.MoneyHelper

    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    # Use admin amount if provided, otherwise use policy amount (rounded to USD cents)
    refund_amount = admin_refund_amount || pending_refund.policy_refund_amount

    refund_amount =
      case Money.round(refund_amount) do
        %Money{} = rounded -> rounded
        {:error, _} -> refund_amount
      end

    refund_reason =
      if admin_notes do
        "Booking cancellation refund (admin approved): #{admin_notes}. Policy amount: #{MoneyHelper.format_money!(pending_refund.policy_refund_amount)}, Refunded amount: #{MoneyHelper.format_money!(refund_amount)}."
      else
        "Booking cancellation refund (admin approved). Policy amount: #{MoneyHelper.format_money!(pending_refund.policy_refund_amount)}, Refunded amount: #{MoneyHelper.format_money!(refund_amount)}."
      end

    # Get the payment to find the payment intent ID
    payment = Repo.get!(Ysc.Ledgers.Payment, pending_refund.payment_id)

    if payment.external_payment_id && payment.external_provider == :stripe do
      refund_amount_cents = Ysc.MoneyHelper.money_to_cents(refund_amount)

      cond do
        refund_amount_cents < 0 ->
          Ysc.Logging.error(
            "Negative pending refund amount rejected",
            pending_refund_id: pending_refund.id,
            payment_id: payment.id,
            refund_amount_cents: refund_amount_cents
          )

          {:error, :invalid_refund_amount}

        refund_amount_cents == 0 ->
          if pending_refund.status != :pending do
            {:error,
             {:refund_failed, "Pending refund is not awaiting approval"}}
          else
            # Policy or admin amount is $0.00 — approve administratively; no Stripe charge-back.
            Ysc.Logging.info(
              "Pending refund approved with no Stripe refund (zero approved amount)",
              pending_refund_id: pending_refund.id,
              payment_id: payment.id
            )

            updated_pending_refund =
              pending_refund
              |> PendingRefund.changeset(%{
                status: :approved,
                admin_refund_amount: refund_amount,
                admin_notes: admin_notes,
                reviewed_by_id: reviewed_by.id,
                reviewed_at: DateTime.utc_now()
              })
              |> Repo.update!()

            {:ok, updated_pending_refund, nil}
          end

        true ->
          approve_pending_refund_with_stripe(
            pending_refund,
            payment,
            refund_amount,
            refund_amount_cents,
            refund_reason,
            admin_notes,
            reviewed_by
          )
      end
    else
      {:error,
       {:refund_failed,
        "Payment does not have a valid Stripe payment intent ID"}}
    end
  end

  defp approve_pending_refund_with_stripe(
         pending_refund,
         payment,
         refund_amount,
         refund_amount_cents,
         refund_reason,
         admin_notes,
         reviewed_by
       ) do
    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    case pending_refund.status do
      :approved ->
        {:ok, pending_refund,
         latest_stripe_refund_external_id_for_payment(payment.id)}

      :pending ->
        case claim_pending_refund_processing(pending_refund.id) do
          {:claimed, pr} ->
            finalize_stripe_pending_refund_approval(
              pr,
              payment,
              refund_amount,
              refund_amount_cents,
              refund_reason,
              admin_notes,
              reviewed_by
            )

          {:skipped, pr} ->
            case pr.status do
              :approved ->
                {:ok, pr,
                 latest_stripe_refund_external_id_for_payment(payment.id)}

              :processing ->
                finalize_stripe_pending_refund_approval(
                  pr,
                  payment,
                  refund_amount,
                  refund_amount_cents,
                  refund_reason,
                  admin_notes,
                  reviewed_by
                )

              :pending ->
                {:error,
                 {:refund_failed,
                  "Could not claim pending refund for processing"}}

              _ ->
                {:error, {:refund_failed, "Invalid pending refund status"}}
            end
        end

      :processing ->
        finalize_stripe_pending_refund_approval(
          pending_refund,
          payment,
          refund_amount,
          refund_amount_cents,
          refund_reason,
          admin_notes,
          reviewed_by
        )

      _ ->
        {:error, {:refund_failed, "Pending refund is not awaiting approval"}}
    end
  end

  defp claim_pending_refund_processing(pending_refund_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    {count, _} =
      from(pr in PendingRefund,
        where: pr.id == ^pending_refund_id and pr.status == :pending
      )
      |> Repo.update_all(set: [status: :processing, updated_at: now])

    pr = Repo.get!(PendingRefund, pending_refund_id)

    if count == 1 do
      {:claimed, pr}
    else
      {:skipped, pr}
    end
  end

  defp reset_pending_refund_after_stripe_failure(pending_refund_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    Repo.update_all(
      from(pr in PendingRefund,
        where: pr.id == ^pending_refund_id and pr.status == :processing
      ),
      set: [status: :pending, updated_at: now]
    )
  end

  defp finalize_stripe_pending_refund_approval(
         pending_refund,
         payment,
         refund_amount,
         refund_amount_cents,
         refund_reason,
         admin_notes,
         reviewed_by
       ) do
    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    cond do
      pending_refund.status == :approved ->
        {:ok, pending_refund,
         latest_stripe_refund_external_id_for_payment(payment.id)}

      pending_refund.status != :processing ->
        {:error, {:refund_failed, "Pending refund is not in processing state"}}

      true ->
        idempotency_key = "approve_pending_refund_#{pending_refund.id}"

        case create_stripe_refund(
               payment.external_payment_id,
               refund_amount_cents,
               refund_reason,
               idempotency_key: idempotency_key
             ) do
          {:ok, stripe_refund} ->
            ledger_result =
              Ledgers.process_refund(%{
                payment_id: payment.id,
                refund_amount: refund_amount,
                reason: refund_reason,
                external_refund_id: stripe_refund.id
              })

            changes =
              PendingRefund.changeset(pending_refund, %{
                status: :approved,
                admin_refund_amount: refund_amount,
                admin_notes: admin_notes,
                reviewed_by_id: reviewed_by.id,
                reviewed_at: DateTime.utc_now()
              })

            case Repo.update(changes) do
              {:ok, updated_pending_refund} ->
                log_ledger_result(
                  ledger_result,
                  pending_refund,
                  payment,
                  stripe_refund
                )

                {:ok, updated_pending_refund, stripe_refund.id}

              {:error, _} ->
                reloaded = Repo.get!(PendingRefund, pending_refund.id)

                if reloaded.status == :approved do
                  log_ledger_result(
                    ledger_result,
                    pending_refund,
                    payment,
                    stripe_refund
                  )

                  {:ok, reloaded, stripe_refund.id}
                else
                  {:error,
                   {:refund_failed,
                    "Could not finalize approved pending refund"}}
                end
            end

          {:error, reason} ->
            _ = reset_pending_refund_after_stripe_failure(pending_refund.id)
            {:error, {:refund_failed, reason}}
        end
    end
  end

  defp latest_stripe_refund_external_id_for_payment(payment_id) do
    from(r in Ysc.Ledgers.Refund,
      where: r.payment_id == ^payment_id,
      where: r.external_provider == :stripe,
      where: not is_nil(r.external_refund_id),
      order_by: [desc: r.inserted_at],
      limit: 1,
      select: r.external_refund_id
    )
    |> Repo.one()
  end

  @doc """
  Rejects a pending refund.

  ## Parameters
  - `pending_refund`: The pending refund to reject
  - `admin_notes`: Optional notes explaining why the refund was rejected
  - `reviewed_by`: The admin user rejecting the refund

  ## Returns
  - `{:ok, pending_refund}` if successful
  - `{:error, reason}` if update fails
  """
  def reject_pending_refund(pending_refund, admin_notes \\ nil, reviewed_by) do
    pending_refund
    |> PendingRefund.changeset(%{
      status: :rejected,
      admin_notes: admin_notes,
      reviewed_by_id: reviewed_by.id,
      reviewed_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp send_booking_refund_pending_email(pending_refund, booking, payment) do
    require Ysc.Logging

    try do
      # Reload associations
      booking =
        Repo.get(Ysc.Bookings.Booking, booking.id) |> Repo.preload(:user)

      payment = Ysc.Ledgers.get_payment_with_associations(payment.id)

      if booking && booking.user && payment do
        # Prepare email data
        email_data =
          YscWeb.Emails.BookingRefundPending.prepare_email_data(
            pending_refund,
            booking,
            payment
          )

        # Generate idempotency key
        idempotency_key = "booking_refund_pending_#{pending_refund.id}"

        # Schedule email
        result =
          YscWeb.Emails.Notifier.schedule_email(
            booking.user.email,
            idempotency_key,
            YscWeb.Emails.BookingRefundPending.get_subject(),
            "booking_refund_pending",
            email_data,
            "",
            booking.user_id,
            Ysc.EmailConfig.booking_reply_to(booking.property)
          )

        case result do
          %Oban.Job{} = job ->
            Ysc.Logging.info(
              "Booking refund pending email scheduled successfully",
              pending_refund_id: pending_refund.id,
              booking_id: booking.id,
              user_id: booking.user_id,
              user_email: booking.user.email,
              job_id: job.id
            )

          {:error, reason} ->
            Ysc.Logging.error("Failed to schedule booking refund pending email",
              pending_refund_id: pending_refund.id,
              booking_id: booking.id,
              user_id: booking.user_id,
              error: reason
            )
        end
      else
        Ysc.Logging.warning(
          "Skipping booking refund pending email - missing associations",
          pending_refund_id: pending_refund.id,
          booking_id: booking && booking.id,
          payment_id: payment && payment.id
        )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send booking refund pending email",
          pending_refund_id: pending_refund.id,
          booking_id: booking && booking.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp ensure_booking_with_user(%Booking{} = booking) do
    if Ecto.assoc_loaded?(booking.user) do
      booking
    else
      Repo.get(Booking, booking.id) |> Repo.preload(:user)
    end
  end

  defp send_booking_cancellation_notifications(
         booking,
         payment,
         pending_refund,
         reason
       ) do
    require Ysc.Logging

    try do
      booking = ensure_booking_with_user(booking)

      if booking && booking.user do
        cabin_master = CabinMaster.get_active(booking.property)
        treasurer = Accounts.get_active_board_member(:treasurer)

        # Send email to cabin master if found
        if cabin_master && cabin_master.email do
          send_cabin_master_cancellation_email(
            cabin_master,
            booking,
            payment,
            pending_refund,
            reason
          )
        else
          Ysc.Logging.warning("No cabin master found for property",
            property: booking.property,
            booking_id: booking.id
          )
        end

        # Send email to treasurer if found
        if treasurer do
          send_treasurer_cancellation_email(
            treasurer,
            booking,
            payment,
            pending_refund,
            reason
          )
        else
          Ysc.Logging.warning("No treasurer found",
            booking_id: booking.id
          )
        end
      else
        Ysc.Logging.warning(
          "Skipping cancellation notification emails - missing booking or user",
          booking_id: booking && booking.id
        )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send cancellation notification emails",
          booking_id: booking && booking.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp send_cabin_master_cancellation_email(
         cabin_master,
         booking,
         payment,
         pending_refund,
         reason
       ) do
    require Ysc.Logging

    try do
      # Prepare email data
      email_data =
        YscWeb.Emails.BookingCancellationCabinMasterNotification.prepare_email_data(
          booking,
          payment,
          pending_refund,
          reason
        )

      # Determine if review is required
      requires_review = not is_nil(pending_refund)

      # Generate idempotency key
      idempotency_key =
        "booking_cancellation_cabin_master_#{booking.id}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      # Schedule email
      result =
        YscWeb.Emails.Notifier.schedule_email(
          cabin_master.email,
          idempotency_key,
          YscWeb.Emails.BookingCancellationCabinMasterNotification.get_subject(
            requires_review
          ),
          "booking_cancellation_cabin_master_notification",
          email_data,
          "",
          cabin_master.id,
          Ysc.EmailConfig.booking_reply_to(booking.property)
        )

      case result do
        %Oban.Job{} = job ->
          Ysc.Logging.info(
            "Cabin master cancellation email scheduled successfully",
            booking_id: booking.id,
            cabin_master_id: cabin_master.id,
            cabin_master_email: cabin_master.email,
            job_id: job.id
          )

        {:error, reason} ->
          Ysc.Logging.error(
            "Failed to schedule cabin master cancellation email",
            booking_id: booking.id,
            cabin_master_id: cabin_master.id,
            error: reason
          )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send cabin master cancellation email",
          booking_id: booking.id,
          cabin_master_id: cabin_master.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp send_treasurer_cancellation_email(
         treasurer,
         booking,
         payment,
         pending_refund,
         reason
       ) do
    require Ysc.Logging

    try do
      # Prepare email data
      email_data =
        YscWeb.Emails.BookingCancellationTreasurerNotification.prepare_email_data(
          booking,
          payment,
          pending_refund,
          reason
        )

      # Determine if review is required
      requires_review = not is_nil(pending_refund)

      # Generate idempotency key
      idempotency_key =
        "booking_cancellation_treasurer_#{booking.id}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      # Schedule email
      result =
        YscWeb.Emails.Notifier.schedule_email(
          Ysc.EmailConfig.treasurer_email(),
          idempotency_key,
          YscWeb.Emails.BookingCancellationTreasurerNotification.get_subject(
            requires_review
          ),
          "booking_cancellation_treasurer_notification",
          email_data,
          "",
          treasurer.id,
          Ysc.EmailConfig.booking_reply_to(booking.property)
        )

      case result do
        %Oban.Job{} = job ->
          Ysc.Logging.info(
            "Treasurer cancellation email scheduled successfully",
            booking_id: booking.id,
            treasurer_id: treasurer.id,
            treasurer_email: Ysc.EmailConfig.treasurer_email(),
            job_id: job.id
          )

        {:error, reason} ->
          Ysc.Logging.error("Failed to schedule treasurer cancellation email",
            booking_id: booking.id,
            treasurer_id: treasurer.id,
            error: reason
          )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send treasurer cancellation email",
          booking_id: booking.id,
          treasurer_id: treasurer.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp send_booking_cancellation_confirmation_email(
         booking,
         payment,
         refund_amount,
         is_pending_refund,
         reason
       ) do
    require Ysc.Logging

    try do
      booking = ensure_booking_with_user(booking)

      if booking && booking.user && booking.user.email do
        # Prepare email data
        email_data =
          YscWeb.Emails.BookingCancellationConfirmation.prepare_email_data(
            booking,
            payment,
            refund_amount,
            is_pending_refund,
            reason
          )

        # Generate idempotency key
        idempotency_key =
          "booking_cancellation_confirmation_#{booking.id}_#{DateTime.utc_now() |> DateTime.to_unix()}"

        # Schedule email
        result =
          YscWeb.Emails.Notifier.schedule_email(
            booking.user.email,
            idempotency_key,
            YscWeb.Emails.BookingCancellationConfirmation.get_subject(),
            "booking_cancellation_confirmation",
            email_data,
            "",
            booking.user_id,
            Ysc.EmailConfig.booking_reply_to(booking.property)
          )

        case result do
          %Oban.Job{} = job ->
            Ysc.Logging.info(
              "Booking cancellation confirmation email scheduled successfully",
              booking_id: booking.id,
              user_id: booking.user_id,
              user_email: booking.user.email,
              job_id: job.id
            )

          {:error, reason} ->
            Ysc.Logging.error(
              "Failed to schedule booking cancellation confirmation email",
              booking_id: booking.id,
              user_id: booking.user_id,
              error: reason
            )
        end
      else
        Ysc.Logging.warning(
          "Skipping booking cancellation confirmation email - missing booking or user",
          booking_id: booking && booking.id
        )
      end
    rescue
      error ->
        Ysc.Logging.error(
          "Failed to send booking cancellation confirmation email",
          booking_id: booking && booking.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  ## Private Functions

  @doc """
  Creates a refund in Stripe for a payment intent (public version for admin use).

  ## Parameters
  - `payment_intent_id`: The Stripe payment intent ID
  - `amount_cents`: The refund amount in cents
  - `reason`: Reason for the refund
  - `opts`: Pass `idempotency_key: key` so a retried request (e.g. after the
    ledger write fails post-refund) reuses the original Stripe refund instead
    of creating a second one. `metadata: map` adds keys to the Stripe refund's
    metadata.

  ## Returns
  - `{:ok, %Stripe.Refund{}}` on success
  - `{:error, reason}` on failure
  """
  def create_stripe_refund_for_admin(
        payment_intent_id,
        amount_cents,
        reason,
        opts \\ []
      ) do
    create_stripe_refund(payment_intent_id, amount_cents, reason, opts)
  end

  # Creates a refund in Stripe for a ledger payment's external payment ID.
  #
  # ## Parameters
  # - `external_payment_id`: The Stripe payment intent ID, or the invoice ID
  #   for subscription payments (resolved to the invoice's payment intent)
  # - `amount_cents`: The refund amount in cents
  # - `reason`: Reason for the refund
  #
  # ## Returns
  # - `{:ok, %Stripe.Refund{}}` on success
  # - `{:error, reason}` on failure
  defp create_stripe_refund(
         external_payment_id,
         amount_cents,
         reason,
         opts \\ []
       ) do
    require Ysc.Logging

    case InvoiceHelpers.refundable_payment_intent_id(external_payment_id) do
      {:ok, payment_intent_id} ->
        create_stripe_refund_for_payment_intent(
          payment_intent_id,
          amount_cents,
          reason,
          opts
        )

      {:error, resolve_error} ->
        Ysc.Logging.warning("Failed to resolve payment intent for refund",
          external_payment_id: external_payment_id,
          error: inspect(resolve_error)
        )

        {:error, "Failed to resolve payment intent for invoice"}
    end
  end

  defp create_stripe_refund_for_payment_intent(
         payment_intent_id,
         amount_cents,
         reason,
         opts
       ) do
    require Ysc.Logging

    # First, retrieve the payment intent to get the charge ID
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{
           expand: ["latest_charge"]
         }) do
      {:ok, payment_intent} ->
        charge_id = PaymentIntentHelpers.charge_id(payment_intent)

        if charge_id do
          # Extract metadata from payment intent for refund metadata
          user_id = payment_intent.metadata["user_id"]

          booking_id =
            payment_intent.metadata["booking_id"] ||
              payment_intent.metadata["ticket_order_id"]

          # Create refund using the charge ID
          refund_params = %{
            charge: charge_id,
            amount: amount_cents,
            reason: "requested_by_customer",
            metadata:
              Map.merge(
                %{
                  reason: reason,
                  payment_intent_id: payment_intent_id,
                  user_id: user_id,
                  booking_id: booking_id
                },
                Keyword.get(opts, :metadata, %{})
              )
          }

          handle_stripe_refund_creation(
            refund_params,
            payment_intent_id,
            amount_cents,
            opts
          )
        else
          Ysc.Logging.error("No charge found in payment intent",
            payment_intent_id: payment_intent_id
          )

          {:error, "No charge found for payment intent"}
        end

      {:error, %Stripe.Error{} = error} ->
        Ysc.Logging.warning("Failed to retrieve payment intent for refund",
          payment_intent_id: payment_intent_id,
          error: error.message
        )

        {:error, "Failed to retrieve payment intent: #{error.message}"}

      {:error, reason} ->
        Ysc.Logging.warning("Failed to retrieve payment intent for refund",
          payment_intent_id: payment_intent_id,
          error: inspect(reason)
        )

        {:error, "Failed to retrieve payment intent"}
    end
  end

  defp room_available?(room_id, available_room_ids_binary) do
    case Ecto.ULID.dump(room_id) do
      {:ok, binary} -> MapSet.member?(available_room_ids_binary, binary)
      _ -> false
    end
  end

  defp convert_room_id_to_binary(room_id) do
    case Ecto.ULID.dump(room_id) do
      {:ok, binary} -> binary
      _ -> room_id
    end
  end

  defp log_ledger_result(ledger_result, pending_refund, payment, stripe_refund) do
    case ledger_result do
      {:ok, _} ->
        Ysc.Logging.info("Refund processed successfully in ledger",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id
        )

      {:error, {:already_processed, _, _}} ->
        # Refund was already processed (likely by webhook) - this is fine
        Ysc.Logging.info("Refund already processed in ledger (idempotency)",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id
        )

      {:error, reason} ->
        # Log error but don't fail - refund was created in Stripe
        Ysc.Logging.warning(
          "Failed to process refund in ledger (refund created in Stripe)",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id,
          error: inspect(reason)
        )
    end
  end

  @dialyzer {:nowarn_function, handle_stripe_refund_creation: 4}
  defp handle_stripe_refund_creation(
         refund_params,
         payment_intent_id,
         amount_cents,
         opts
       ) do
    idempotency_key = Keyword.get(opts, :idempotency_key)

    if Ysc.Env.test?() do
      refund = %Stripe.Refund{
        id: "re_test_#{idempotency_key || payment_intent_id}"
      }

      Ysc.Logging.info("Stripe refund created successfully (test stub)",
        refund_id: refund.id,
        payment_intent_id: payment_intent_id,
        amount_cents: amount_cents
      )

      {:ok, refund}
    else
      stripe_opts =
        case idempotency_key do
          nil -> []
          key -> [idempotency_key: Ysc.Stripe.Idempotency.key(key)]
        end

      case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
             stripe_refund_module().create(refund_params, stripe_opts)
           end) do
        {:ok, refund} ->
          Ysc.Logging.info("Stripe refund created successfully",
            refund_id: refund.id,
            payment_intent_id: payment_intent_id,
            amount_cents: amount_cents
          )

          {:ok, refund}

        {:error, %Stripe.Error{} = error} ->
          Ysc.Logging.warning("Stripe refund creation failed",
            payment_intent_id: payment_intent_id,
            error: error.message
          )

          {:error, error.message}

        {:error, reason} ->
          Ysc.Logging.warning("Stripe refund creation failed",
            payment_intent_id: payment_intent_id,
            error: inspect(reason)
          )

          {:error, "Failed to create refund in Stripe"}
      end
    end
  end

  defp stripe_refund_module do
    Application.get_env(:ysc, :stripe_refund_module, Stripe.Refund)
  end

  @doc false
  def ci_query_explain_earlier_overlapping_room_stays_query do
    today = Ysc.Ci.QueryExplain.Fixtures.today()

    earlier_overlapping_room_stays_query(
      %Booking{
        id: Ysc.Ci.QueryExplain.Fixtures.ulid(),
        user_id: Ysc.Ci.QueryExplain.Fixtures.ulid(),
        checkin_date: today,
        checkout_date: Date.add(today, 3),
        inserted_at: Ysc.Ci.QueryExplain.Fixtures.now()
      },
      Ysc.Ci.QueryExplain.Fixtures.now()
    )
  end

  @doc false
  def ci_query_explain_query do
    from(b in Booking,
      preload: [:user, rooms: :room_category, check_ins: :check_in_vehicles],
      limit: 50
    )
  end

  @doc false
  def ci_query_explain_pending_refund_for_booking_query do
    pending_refund_for_booking_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_conflicting_bookings_query do
    conflicting_bookings_query(
      :tahoe,
      Ysc.Ci.QueryExplain.Fixtures.today(),
      Date.add(Ysc.Ci.QueryExplain.Fixtures.today(), 3)
    )
  end

  @doc false
  def ci_query_explain_admin_property_dashboard_stats_query do
    today = Ysc.Ci.QueryExplain.Fixtures.today()
    two_weeks_out = Date.add(today, 14)

    staying =
      dynamic(
        [b],
        b.checkin_date <= ^today and
          b.checkout_date >= ^today and
          b.checkout_date > ^today
      )

    upcoming =
      dynamic(
        [b],
        b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
      )

    rows_filter =
      dynamic(
        [b],
        ^staying or
          b.checkin_date == ^today or
          b.checkout_date == ^today or
          ^upcoming
      )

    from(b in Booking,
      where: b.status == :complete,
      where: ^rows_filter,
      group_by: b.property,
      select: %{
        property: b.property,
        staying:
          count(b.id)
          |> filter(
            b.checkin_date <= ^today and
              b.checkout_date >= ^today and
              b.checkout_date > ^today
          ),
        checkins_today: count(b.id) |> filter(b.checkin_date == ^today),
        checkouts_today: count(b.id) |> filter(b.checkout_date == ^today),
        upcoming_bookings:
          count(b.id)
          |> filter(
            b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
          ),
        upcoming_guests:
          coalesce(
            sum(b.guests_count)
            |> filter(
              b.checkin_date <= ^two_weeks_out and b.checkout_date >= ^today
            ),
            0
          )
      }
    )
  end

  @doc false
  def ci_query_explain_list_upcoming_active_bookings_for_user_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id
    upcoming_active_bookings_for_user_query(user_id, 10)
  end

  @doc false
  def ci_query_explain_list_active_tahoe_bookings_for_family_query do
    family_user_ids = [Ysc.Ci.QueryExplain.Fixtures.ulid()]
    active_tahoe_bookings_for_family_query(family_user_ids, 10)
  end

  @doc false
  def ci_query_explain_list_active_clear_lake_bookings_for_user_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id
    active_clear_lake_bookings_for_user_query(user_id, 10)
  end

  @doc false
  def ci_query_explain_list_pending_refunds_for_admin_query do
    list_pending_refunds_for_admin_query(:tahoe)
  end

  @doc false
  def ci_query_explain_list_guests_staying_on_date_query do
    today = Ysc.Ci.QueryExplain.Fixtures.today()

    from(b in Booking,
      where: b.property == :clear_lake,
      where: b.checkin_date <= ^today,
      where: b.checkout_date > ^today,
      where: b.status not in [:canceled, :refunded],
      order_by: [asc: b.checkin_date],
      limit: 50
    )
  end

  @doc false
  def ci_query_explain_list_bookings_for_admin_calendar_query do
    today = Ysc.Ci.QueryExplain.Fixtures.today()

    list_bookings_for_admin_calendar_query(
      :tahoe,
      today,
      Date.add(today, 30)
    )
  end

  @doc false
  def ci_query_explain_list_occupancy_bookings_query do
    today = Ysc.Ci.QueryExplain.Fixtures.today()

    occupancy_bookings_query(
      :tahoe,
      today,
      Date.add(today, 30),
      statuses: [:hold, :complete]
    )
  end

  @doc false
  def ci_query_explain_list_paginated_bookings_query do
    from(b in paginated_bookings_base_query(),
      where: b.property == :tahoe,
      order_by: [desc: b.inserted_at],
      limit: 50
    )
  end

  @doc false
  def ci_query_explain_get_user_booking_for_member_checkout_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id

    member_checkout_query()
    |> where(
      [b],
      b.id == ^Ysc.Ci.QueryExplain.Fixtures.ulid() and b.user_id == ^user_id
    )
  end

  @doc false
  def ci_query_explain_get_user_booking_for_member_detail_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id

    from(b in Booking,
      where:
        b.id == ^Ysc.Ci.QueryExplain.Fixtures.ulid() and b.user_id == ^user_id,
      preload: [rooms: ^member_page_room_preload_query()]
    )
  end

  @doc false
  def ci_query_explain_get_user_booking_for_receipt_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id

    from(b in Booking,
      where:
        b.id == ^Ysc.Ci.QueryExplain.Fixtures.ulid() and b.user_id == ^user_id,
      preload: [
        {:booking_guests, ^member_page_guests_preload_query()},
        user: ^member_receipt_user_preload_query(),
        rooms: ^member_page_room_preload_query()
      ]
    )
  end

  @doc false
  def ci_query_explain_list_user_bookings_paginated_query do
    user_id = Ysc.Ci.QueryExplain.Fixtures.user().id

    from(b in paginated_bookings_base_query(),
      where: b.user_id == ^user_id,
      order_by: [desc: b.inserted_at],
      limit: 50
    )
  end

  @doc false
  def ci_query_explain_attach_payment_intent_query do
    attach_hold_payment_intent_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_attach_modification_payment_intent_query do
    attach_modification_payment_intent_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end

  @doc false
  def ci_query_explain_member_waiver_coverage_query do
    member_waiver_coverage_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_guest_waiver_coverage_query do
    guest_waiver_coverage_query(
      guest_match_dynamic(
        "greta guest",
        "greta@example.com",
        "4155550100"
      )
    )
  end

  @doc false
  def ci_query_explain_guest_waiver_coverage_batch_query do
    guest_waiver_coverage_batch_query(
      or_dynamics([
        guest_match_dynamic("greta guest", "greta@example.com", ""),
        guest_match_dynamic("gus guest", "", "4155550100")
      ])
    )
  end

  defp check_in_response_preloads, do: WaiverRoster.response_preloads()
end
