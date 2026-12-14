defmodule Ysc.Bookings.Seasons do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.Season
  alias Ysc.Bookings.SeasonCache
  alias Ysc.Bookings.AvailabilityCache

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

  @doc false
  def ci_query_explain_query do
    from(s in Season,
      where: s.property == :tahoe,
      order_by: [asc: s.start_date]
    )
  end
end
