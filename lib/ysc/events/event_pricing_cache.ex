defmodule Ysc.Events.EventPricingCache do
  @moduledoc """
  Per-event cache for pricing enrichment (tiers, counts, images).
  """

  @cache_name :ysc_cache
  @cache_version_key "event_pricing:version"
  @default_ttl :timer.hours(24)

  # The cache stores ONLY the enrichment computed by
  # `Ysc.Events.enrich_events_with_pricing_from_db/1`, never the event's own
  # columns. Entries are keyed by event id but written from many different
  # queries with different column sets: the public page selects
  # `partiful_link` / `rendered_details`, the TV poster query selects
  # `Event.summary_fields/0` (no `partiful_link`, lat/lng), the mobile app
  # query selects `age_restriction` but not `inserted_at`, and so on. When a
  # cache entry carried the whole seeding row, whichever query ran first after
  # an invalidation decided what every other reader saw, so e.g. the poster
  # job silently erased the Partiful RSVP button from the public event page.
  #
  # Callers instead always keep their own row and have the enrichment layered
  # on top of it, so event columns (`partiful_link`, body HTML, list-only
  # `selling_fast`, `inserted_at`, ...) are always exactly what the caller
  # selected.
  @enrichment_fields [
    :pricing_info,
    :ticket_tiers,
    :ticket_count,
    :image,
    :cover_image
  ]

  def enrich_events(events) when is_list(events) do
    if events == [] do
      []
    else
      events
      |> Enum.map(fn event ->
        {event, lookup_cached(cache_key_for(event))}
      end)
      |> enrich_cache_misses()
      |> Enum.map(fn {source_event, enrichment} ->
        apply_enrichment(source_event, enrichment)
      end)
    end
  end

  def enrich_event(event) do
    enrich_events([event]) |> List.first()
  end

  @doc """
  Recomputes pricing for `event` from the database and force-writes the
  result into this node's cache, instead of trusting whatever is already
  cached.

  Callers reacting to an `EventUpdated` broadcast already hold the fresh,
  authoritative event — they must not read through `enrich_event/1` there.
  `invalidate/0`'s version bump is replicated to other nodes by
  `Ysc.DistributedCache` as a *separate* PubSub message from the
  `EventUpdated` broadcast, so a node can receive `EventUpdated` before it
  has applied its own cache invalidation and would otherwise hand back a
  stale cached value until the next invalidation or TTL expiry.
  """
  def refresh_event(event) do
    cache_key = "event:pricing:#{event.id}"
    version = version_before_read()

    enrichment =
      event
      |> Ysc.Events.enrich_single_event_with_pricing_from_db()
      |> take_enrichment()

    if version do
      cache_with_version(cache_key, enrichment, version)
    end

    apply_enrichment(event, enrichment)
  end

  def invalidate do
    if Ysc.ProcessCache.enabled?() do
      new_version = System.unique_integer([:monotonic, :positive])
      Ysc.DistributedCache.put(@cache_name, @cache_version_key, new_version)
      Ysc.Events.EventListCache.invalidate()
    end

    :ok
  end

  def invalidate_event(_event_id) do
    invalidate()
  end

  defp cache_key_for(%{id: id}), do: "event:pricing:#{id}"

  defp lookup_cached(cache_key) do
    if Ysc.ProcessCache.enabled?() do
      do_lookup_cached(cache_key)
    else
      :miss
    end
  end

  defp do_lookup_cached(cache_key) do
    case Cachex.get(@cache_name, cache_key) do
      {:ok, nil} ->
        :miss

      {:ok, {:version, version, value}} ->
        case Cachex.get(@cache_name, @cache_version_key) do
          {:ok, current_version} when current_version == version ->
            {:ok, value}

          _ ->
            :miss
        end

      {:ok, value} ->
        {:ok, value}

      {:error, _reason} ->
        :miss
    end
  end

  defp enrich_cache_misses(event_lookups) do
    miss_events =
      event_lookups
      |> Enum.filter(fn {_event, lookup} -> lookup == :miss end)
      |> Enum.map(fn {event, :miss} -> event end)

    enrichment_by_id =
      if miss_events == [] do
        %{}
      else
        version = version_before_read()

        miss_events
        |> Ysc.Events.enrich_events_with_pricing_from_db()
        |> Map.new(fn enriched -> {enriched.id, take_enrichment(enriched)} end)
        |> tap(&cache_batch_results(&1, version))
      end

    Enum.map(event_lookups, fn
      {event, {:ok, enrichment}} ->
        {event, enrichment}

      {event, :miss} ->
        {event, Map.fetch!(enrichment_by_id, event.id)}
    end)
  end

  defp cache_batch_results(_enrichment_by_id, nil), do: :ok

  defp cache_batch_results(enrichment_by_id, version) do
    Enum.each(enrichment_by_id, fn {id, enrichment} ->
      cache_with_version("event:pricing:#{id}", enrichment, version)
    end)
  end

  defp take_enrichment(enriched), do: Map.take(enriched, @enrichment_fields)

  # Layers the cached enrichment onto the caller's own event row (struct or
  # slim list map). Event columns are never taken from the cache.
  defp apply_enrichment(source, enrichment) do
    # Enriched events are plain maps with `:image`, not `%Event{}` with
    # `:cover_image`. Always set `:cover_image` so templates can use dot access
    # without KeyError, preferring a cover the caller already preloaded when
    # the enrichment has none.
    cover_image =
      Map.get(enrichment, :cover_image) ||
        Map.get(enrichment, :image) ||
        source_cover_image(source)

    source
    |> Map.merge(enrichment)
    |> Map.put(:cover_image, cover_image)
  end

  defp source_cover_image(source) do
    case Map.get(source, :cover_image) do
      %Ecto.Association.NotLoaded{} -> nil
      value -> value
    end
  end

  # Read before querying, and stored with the result: if an `invalidate/0` lands
  # while the query runs, the entry is already out of date when written. Reading
  # the version at write time would mark pre-sale counts as current.
  defp version_before_read do
    if Ysc.ProcessCache.enabled?() do
      case Cachex.get(@cache_name, @cache_version_key) do
        {:ok, version} when is_integer(version) ->
          version

        _ ->
          version = System.unique_integer([:monotonic, :positive])

          Cachex.put(@cache_name, @cache_version_key, version,
            expire: pricing_cache_ttl_ms()
          )

          version
      end
    end
  end

  defp cache_with_version(key, value, version) do
    Cachex.put(@cache_name, key, {:version, version, value},
      expire: pricing_cache_ttl_ms()
    )
  end

  defp pricing_cache_ttl_ms do
    Application.get_env(:ysc, :event_pricing_cache_ttl_ms, @default_ttl)
  end
end
