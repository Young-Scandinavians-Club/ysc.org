defmodule YscWeb.EventDetailsLive.StalePricingCacheTest do
  @moduledoc """
  The event page must not take sold counts from `EventPricingCache`. A copy
  that misses an invalidation lasts up to 24 hours, and showed tickets left on
  a sold-out event.
  """
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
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
  end

  test "counts tickets sold since the cache was filled", %{conn: conn} do
    ctx = setup_single_tier_event(max_attendees: 10, tier_quantity: nil)

    # Fill the cache, then sell without invalidating it.
    EventPricingCache.enrich_event(ctx.event)

    insert_sold_tickets!(3, %{
      user: ctx.stranger,
      event: ctx.event,
      tier: ctx.tier
    })

    conn = log_in_user(conn, ctx.holder)
    {:ok, view, _html} = live(conn, ~p"/events/#{ctx.event.id}/tickets")
    render_async(view)

    assert view
           |> element("#tier-availability-#{ctx.tier.id}")
           |> render() =~ "7 remaining"
  end

  test "checks out a free tier added since the cache was filled", %{conn: conn} do
    ctx = setup_single_tier_event()
    EventPricingCache.enrich_event(ctx.event)

    # Add the tier without invalidating, as a node that missed it would see it.
    Application.put_env(:ysc, :process_caches_enabled, false)

    {:ok, free_tier} =
      Ysc.Events.create_ticket_tier(%{
        name: "Free Entry",
        type: :free,
        price: Money.new(0, :USD),
        quantity: 10,
        event_id: ctx.event.id
      })

    Application.put_env(:ysc, :process_caches_enabled, true)

    conn = log_in_user(conn, ctx.holder)
    {:ok, view, _html} = live(conn, ~p"/events/#{ctx.event.id}/tickets")
    render_async(view)

    render_click(view, "increase-ticket-quantity", %{"tier-id" => free_tier.id})
    html = render_click(view, "proceed-to-checkout")

    assert html =~ "Free Entry × 1"
  end
end
