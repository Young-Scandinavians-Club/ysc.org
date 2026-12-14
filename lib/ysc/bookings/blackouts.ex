defmodule Ysc.Bookings.Blackouts do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.Blackout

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

  @doc false
  def ci_query_explain_query do
    from(b in Blackout,
      where: b.property == :tahoe,
      order_by: [asc: b.property, asc: b.start_date],
      limit: 50
    )
  end
end
