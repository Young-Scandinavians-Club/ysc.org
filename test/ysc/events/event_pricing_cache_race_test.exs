defmodule Ysc.Events.EventPricingCacheRaceTest do
  @moduledoc """
  A sale can commit and invalidate the cache while another request is still
  reading the old counts. Those counts must not be cached as current.
  """
  use Ysc.DataCase, async: false

  import Ysc.ReservationPurchasingTestHelpers

  alias Ysc.Events.EventPricingCache

  setup do
    previous = Application.get_env(:ysc, :process_caches_enabled)
    Application.put_env(:ysc, :process_caches_enabled, true)
    Cachex.clear(:ysc_cache)

    on_exit(fn ->
      Application.put_env(:ysc, :process_caches_enabled, previous)
      Cachex.clear(:ysc_cache)
    end)

    %{ctx: setup_single_tier_event(max_attendees: 10)}
  end

  for {name, fun} <- [
        enrich_event: &EventPricingCache.enrich_event/1,
        refresh_event: &EventPricingCache.refresh_event/1
      ] do
    test "#{name} does not keep counts read before an invalidation", %{ctx: ctx} do
      read = unquote(fun)

      invalidate_during_next_count_query()
      read.(ctx.event)
      assert_received :invalidated_during_read

      insert_sold_tickets!(3, %{
        user: ctx.stranger,
        event: ctx.event,
        tier: ctx.tier
      })

      assert [%{sold_tickets_count: 3}] =
               EventPricingCache.enrich_event(ctx.event).ticket_tiers
    end
  end

  # Runs `invalidate/0` right after the sold counts have been read, before the
  # caller gets to cache them.
  defp invalidate_during_next_count_query do
    test_pid = self()
    handler_id = "pricing-cache-race-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      [:ysc, :repo, :query],
      fn _event, _measurements, %{query: query}, _config ->
        if self() == test_pid and query =~ ~s("tickets") do
          :telemetry.detach(handler_id)
          EventPricingCache.invalidate()
          send(test_pid, :invalidated_during_read)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end
end
