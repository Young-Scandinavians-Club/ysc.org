defmodule Ysc.Events.EventPricingCacheTest do
  use Ysc.DataCase, async: false

  @moduletag process_caches: true

  alias Ysc.Events
  alias Ysc.Events.EventPricingCache

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures, only: [event_fixture: 1, ticket_tier_fixture: 1]
  import Ysc.TestDataFactory, only: [event_with_state: 2]

  setup do
    EventPricingCache.invalidate()
    Cachex.clear(:ysc_cache)
    :ok
  end

  test "enrich_event caches pricing fields" do
    event = event_fixture(%{title: "Pricing #{System.unique_integer()}"})
    _tier = ticket_tier_fixture(%{event_id: event.id})

    enriched1 = EventPricingCache.enrich_event(event)
    enriched2 = EventPricingCache.enrich_event(event)

    assert Map.has_key?(enriched1, :pricing_info)
    assert enriched1.id == enriched2.id
    assert enriched1.pricing_info == enriched2.pricing_info
  end

  test "enrich_event sets cover_image from image and preserves preloaded cover on cache hit" do
    event =
      event_with_state(:upcoming,
        with_image: true,
        attrs: %{title: "Cover Image #{System.unique_integer()}"}
      )

    _tier = ticket_tier_fixture(%{event_id: event.id})

    # Prime cache from a struct without a preloaded cover_image association
    EventPricingCache.enrich_event(event)

    event_with_cover = Ysc.Repo.preload(event, :cover_image)

    enriched = EventPricingCache.enrich_event(event_with_cover)

    assert enriched.cover_image != nil
    assert enriched.cover_image.id == event.image_id
    assert enriched.image.id == event.image_id
  end

  test "enrich_event preserves selling_fast from list query on cache hit" do
    event = event_fixture(%{title: "Selling Fast #{System.unique_integer()}"})
    _tier = ticket_tier_fixture(%{event_id: event.id})

    # Prime cache from a struct without list-query fields
    EventPricingCache.enrich_event(event)

    list_row =
      Map.merge(Map.from_struct(event), %{
        selling_fast: true,
        recent_tickets_count: 12
      })

    enriched = EventPricingCache.enrich_event(list_row)

    assert enriched.selling_fast == true
    assert enriched.recent_tickets_count == 12
    assert Map.has_key?(enriched, :pricing_info)
  end

  test "enrich_event preserves age_restriction from the caller on a cache primed without it" do
    event =
      event_fixture(%{
        title: "Age Restriction #{System.unique_integer()}",
        age_restriction: 21
      })

    _tier = ticket_tier_fixture(%{event_id: event.id})

    # Public list/card queries omit age_restriction, so the shared per-event
    # cache can be seeded from a row without it.
    slim_row = event |> Map.from_struct() |> Map.drop([:age_restriction])

    refute Map.has_key?(
             EventPricingCache.enrich_event(slim_row),
             :age_restriction
           )

    # The mobile app list query selects it and must get it back on a cache hit.
    app_row = Map.from_struct(event)

    assert EventPricingCache.enrich_event(app_row).age_restriction == 21
  end

  test "enrich_event preserves inserted_at and published_at from the caller on a cache primed without them" do
    published_at = DateTime.utc_now() |> DateTime.truncate(:second)

    event =
      event_fixture(%{
        title: "Just Added Fields #{System.unique_integer()}",
        published_at: published_at
      })

    _tier = ticket_tier_fixture(%{event_id: event.id})

    # Kiosk/app paginated queries omit inserted_at / published_at, so a shared
    # cache entry can be seeded without those keys.
    slim_row =
      event
      |> Map.from_struct()
      |> Map.drop([:inserted_at, :published_at])

    refute Map.has_key?(
             EventPricingCache.enrich_event(slim_row),
             :inserted_at
           )

    refute Map.has_key?(
             EventPricingCache.enrich_event(slim_row),
             :published_at
           )

    # Public list/card/home select both and must get them back on a cache hit.
    list_row = Map.from_struct(event)
    enriched = EventPricingCache.enrich_event(list_row)

    assert enriched.inserted_at == event.inserted_at
    assert enriched.published_at == published_at
  end

  test "enrich_event keeps the caller's partiful_link when the cache was primed from the TV poster query" do
    event =
      event_with_state(:upcoming,
        attrs: %{
          title: "Partiful Cache #{System.unique_integer()}",
          partiful_link: "https://partiful.com/e/cache-regression"
        }
      )

    # The poster job enriches rows selected with Event.summary_fields/0, which
    # omits partiful_link, so the shared cache entry is seeded from a row where
    # it is nil.
    assert %{partiful_link: nil} = Events.get_event_for_tv_poster(event.id)

    # The public event page selects partiful_link and must still get it back.
    page_event = Events.get_public_event(event.id)
    assert page_event.partiful_link == "https://partiful.com/e/cache-regression"

    enriched = EventPricingCache.enrich_event(page_event)

    assert enriched.partiful_link == "https://partiful.com/e/cache-regression"
    assert enriched.latitude == page_event.latitude
    assert Map.has_key?(enriched, :pricing_info)
  end

  test "enrich_event restores event body HTML when cache was primed from a body-less list row" do
    event = event_fixture(%{title: "Body HTML #{System.unique_integer()}"})
    _tier = ticket_tier_fixture(%{event_id: event.id})

    event
    |> Ecto.Changeset.change(%{
      raw_details: "<p>raw body</p>",
      rendered_details: "<p>rendered body</p>"
    })
    |> Ysc.Repo.update!()

    # Public list/card queries select slimmed rows without the body columns.
    # Priming the shared per-event cache from one must not blank the body for
    # the event page, which enriches a full %Event{} through the same key.
    list_row =
      event
      |> Map.from_struct()
      |> Map.drop([:raw_details, :rendered_details])
      |> Map.merge(%{selling_fast: false, recent_tickets_count: 0})

    EventPricingCache.enrich_event(list_row)

    refute Map.has_key?(
             EventPricingCache.enrich_event(list_row),
             :rendered_details
           )

    full_event = Ysc.Repo.get!(Ysc.Events.Event, event.id)
    enriched = EventPricingCache.enrich_event(full_event)

    assert enriched.raw_details == "<p>raw body</p>"
    assert enriched.rendered_details == "<p>rendered body</p>"
    assert Map.has_key?(enriched, :pricing_info)
  end

  test "create_ticket_reservation invalidates pricing cache" do
    admin = user_fixture(%{role: "admin"})
    event = event_fixture(%{organizer_id: admin.id})
    tier = ticket_tier_fixture(%{event_id: event.id})
    member = user_fixture()

    EventPricingCache.enrich_event(event)

    {:ok, version_before} = Cachex.get(:ysc_cache, "event_pricing:version")

    expires_at =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.add(2, :day)

    assert {:ok, _reservation} =
             Events.create_ticket_reservation(%{
               ticket_tier_id: tier.id,
               user_id: member.id,
               created_by_id: admin.id,
               quantity: 1,
               expires_at: expires_at
             })

    {:ok, version_after} = Cachex.get(:ysc_cache, "event_pricing:version")
    assert version_after != version_before
  end

  test "invalidate refetches pricing after tier change" do
    event = event_fixture(%{title: "Tier Change #{System.unique_integer()}"})

    tier =
      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA",
        price: Money.new(10, :USD)
      })

    EventPricingCache.enrich_event(event)

    Ysc.Events.EventPricingCache.invalidate()

    enriched = EventPricingCache.enrich_event(event)
    assert enriched.id == event.id
    assert enriched.ticket_tiers != []
    assert Enum.any?(enriched.ticket_tiers, &(&1.id == tier.id))
  end

  test "enrich_events batches cache misses into one tier query per list" do
    events =
      for i <- 1..3 do
        event =
          event_fixture(%{
            title: "Batch Pricing #{i} #{System.unique_integer()}"
          })

        _tier = ticket_tier_fixture(%{event_id: event.id})
        event
      end

    tier_query_pattern = ~r/FROM "ticket_tiers"/

    {_enriched, query_count} =
      Ysc.QueryCounter.with_query_counter(
        fn -> EventPricingCache.enrich_events(events) end,
        pattern: tier_query_pattern,
        caller_pids: [self()]
      )

    # Without batching, three cache misses would issue three tier queries.
    assert query_count == 1

    enriched_again = EventPricingCache.enrich_events(events)
    assert length(enriched_again) == 3
    assert Enum.all?(enriched_again, &Map.has_key?(&1, :pricing_info))
  end

  test "enrich_event skips ticket-tier and sold-count queries for external ticketing" do
    event =
      event_fixture(%{
        title: "External Pricing #{System.unique_integer()}",
        external_ticket_url: "https://example.org/tickets",
        external_organizer: "Norwegian Club"
      })

    _leftover = ticket_tier_fixture(%{event_id: event.id})

    tier_list_pattern = ~r/FROM "ticket_tiers".*GROUP BY/s
    sold_count_pattern = ~r/FROM "tickets".*JOIN "ticket_tiers"/s

    {enriched, tier_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn -> EventPricingCache.enrich_event(event) end,
        pattern: tier_list_pattern,
        caller_pids: [self()]
      )

    {_again, sold_count_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn ->
          EventPricingCache.invalidate()
          EventPricingCache.enrich_event(event)
        end,
        pattern: sold_count_pattern,
        caller_pids: [self()]
      )

    assert tier_queries == 0
    assert sold_count_queries == 0
    assert enriched.ticket_tiers == []
    assert enriched.ticket_count == 0
    assert enriched.pricing_info.display_text == "External Tickets"
  end

  test "enrich_events still batches internally ticketed events in one tier query" do
    internal =
      event_fixture(%{title: "Internal Mix #{System.unique_integer()}"})

    _tier = ticket_tier_fixture(%{event_id: internal.id})

    external =
      event_fixture(%{
        title: "External Mix #{System.unique_integer()}",
        external_ticket_url: "https://example.org/fair"
      })

    _leftover = ticket_tier_fixture(%{event_id: external.id})

    events = [internal, external]
    tier_list_pattern = ~r/FROM "ticket_tiers".*GROUP BY/s
    sold_count_pattern = ~r/FROM "tickets".*JOIN "ticket_tiers"/s

    {enriched, tier_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn -> EventPricingCache.enrich_events(events) end,
        pattern: tier_list_pattern,
        caller_pids: [self()]
      )

    {_again, sold_count_queries} =
      Ysc.QueryCounter.with_query_counter(
        fn ->
          EventPricingCache.invalidate()
          EventPricingCache.enrich_events(events)
        end,
        pattern: sold_count_pattern,
        caller_pids: [self()]
      )

    assert tier_queries == 1
    assert sold_count_queries == 1

    by_id = Map.new(enriched, &{&1.id, &1})
    assert by_id[internal.id].ticket_tiers != []
    assert by_id[external.id].ticket_tiers == []
    assert by_id[external.id].pricing_info.display_text == "External Tickets"
  end
end
