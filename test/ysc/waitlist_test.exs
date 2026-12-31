defmodule Ysc.WaitlistTest do
  use Ysc.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Ysc.WaitlistFixtures

  alias Ysc.Events
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTier
  alias Ysc.Ledgers.Refund
  alias Ysc.Tickets
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Holds
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Listings
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.Seats
  alias Ysc.Waitlist.Refunds
  alias Ysc.Waitlist.RefundWorker
  alias Ysc.Waitlist.ReturnedDiscount

  # Jobs run only when a test asks, as in production where they run later.
  setup do
    Process.put(:oban_testing, :manual)
    :ok
  end

  # An event whose tier is sold out to one member, who bought `count` tickets.
  defp sold_out(count, event_attrs \\ %{}, tier_attrs \\ %{}) do
    %{event: event, tier: tier} =
      waitlist_event_fixture(event_attrs, Map.put(tier_attrs, :quantity, count))

    seller = member_fixture()
    order = buy(seller, event, %{tier.id => count})
    run_waitlist(event)

    %{
      event: event,
      tier: Repo.get!(TicketTier, tier.id),
      seller: seller,
      order: order,
      tickets: order.tickets
    }
  end

  defp offer_tickets(ctx, tickets) do
    Listings.offer_tickets(ctx.seller, ctx.event.id, Enum.map(tickets, & &1.id))
  end

  defp tier_fixture(event, name, price, quantity) do
    Ysc.EventsFixtures.ticket_tier_fixture(%{
      event_id: event.id,
      name: name,
      price: usd(price),
      quantity: quantity
    })
  end

  defp end_sales(tier) do
    past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)

    tier
    |> Ecto.Changeset.change(
      start_date: DateTime.add(past, -60),
      end_date: past
    )
    |> Repo.update!()
  end

  defp price(ticket), do: Repo.reload!(ticket).price_paid

  defp usd(amount), do: Money.new(amount, :USD)

  defp assert_money(actual, expected),
    do: assert(Money.equal?(actual, usd(expected)), inspect(actual))

  defp opened?(event),
    do: event.id |> Waitlist.get_event() |> Waitlist.opened?()

  describe "opening" do
    test "opens when the event sells out, and stays open" do
      ctx = sold_out(1)
      assert opened?(ctx.event)

      {:ok, _} =
        Tickets.refund_tickets(ctx.order, Enum.map(ctx.tickets, & &1.id))

      run_waitlist(ctx.event)
      assert opened?(ctx.event)
    end

    test "waits until every ticket type has sold out" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})
      other = tier_fixture(event, "Child", 20, 1)

      buy(member_fixture(), event, %{tier.id => 1})
      run_waitlist(event)
      refute opened?(event)

      buy(member_fixture(), event, %{other.id => 1})
      run_waitlist(event)
      assert opened?(event)
    end

    test "ignores unsold tickets of a type whose sales have ended" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})
      early = tier_fixture(event, "Early bird", 30, 5)
      buy(member_fixture(), event, %{early.id => 1})
      end_sales(early)

      run_waitlist(event)
      refute opened?(event)

      buy(member_fixture(), event, %{tier.id => 1})
      run_waitlist(event)
      assert opened?(event)

      # The four unsold early-bird tickets aren't handed out.
      member = member_fixture()
      join(member, event)
      assert open_offer(member, event) == nil

      assert [%{id: id}] =
               Waitlist.list_types(member, Waitlist.get_event(event.id))

      assert id == tier.id
    end

    test "does not offer a type whose sale ended after the waitlist opened" do
      %{event: event, tier: ga} = waitlist_event_fixture(%{}, %{quantity: 1})

      future_end =
        DateTime.utc_now()
        |> DateTime.add(86_400)
        |> DateTime.truncate(:second)

      early =
        event
        |> then(&tier_fixture(&1, "Early bird", 30, 1))
        |> Ecto.Changeset.change(
          start_date:
            DateTime.utc_now()
            |> DateTime.add(-86_400)
            |> DateTime.truncate(:second),
          end_date: future_end
        )
        |> Repo.update!()

      ga_seller = member_fixture()
      ga_order = buy(ga_seller, event, %{ga.id => 1})
      buy(member_fixture(), event, %{early.id => 1})
      run_waitlist(event)
      assert opened?(event)

      buyer = member_fixture()
      join(buyer, event)

      # Still on sale when the waitlist opened, so it is offered.
      open_types = Waitlist.list_types(buyer, Waitlist.get_event(event.id))
      assert Enum.any?(open_types, &(&1.id == early.id))
      assert Enum.any?(open_types, &(&1.id == ga.id))

      end_sales(early)

      loaded = Waitlist.get_event(event.id)
      types = Waitlist.list_types(buyer, loaded)
      refute Enum.any?(types, &(&1.id == early.id))
      assert Enum.any?(types, &(&1.id == ga.id))

      # Allocator batch uses the same on-sale filter as the page.
      limits =
        Waitlist.allocation_limits(
          [buyer],
          loaded,
          Seats.list_tiers(loaded.id)
        )

      assert limits[buyer.id].max == Waitlist.max_quantity(buyer, loaded)

      {:ok, _} =
        Listings.offer_tickets(ga_seller, event.id, [
          hd(ga_order.tickets).id
        ])

      run_waitlist(event)
      offer = open_offer(buyer, event)
      refute is_nil(offer)

      assert {:error, :invalid_ticket_types} =
               Tickets.create_waitlist_ticket_order(buyer, offer.id, %{
                 early.id => 1
               })

      order = buy_offer(buyer, event, ga)
      assert_money(order.total_amount, 50)
    end

    test "opens when the attendee limit is reached" do
      %{event: event, tier: tier} =
        waitlist_event_fixture(%{max_attendees: 1}, %{quantity: 50})

      buy(member_fixture(), event, %{tier.id => 1})
      run_waitlist(event)
      assert opened?(event)
    end

    test "stays closed while an unpaid checkout holds the last ticket" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})

      {:ok, _order} =
        Tickets.create_ticket_order(member_fixture().id, event.id, %{
          tier.id => 1
        })

      run_waitlist(event)
      refute opened?(event)

      assert {:error, :not_open} =
               Waitlist.join(member_fixture(), event.id, %{quantity: 1})
    end

    test "does nothing without the setting" do
      ctx = sold_out(1, %{waitlist_enabled: false})

      assert {:error, :waitlist_closed} =
               Waitlist.join(member_fixture(), ctx.event.id, %{quantity: 1})
    end
  end

  describe "joining" do
    test "needs an active membership" do
      ctx = sold_out(1)

      assert {:error, :membership_required} =
               Waitlist.join(
                 Ysc.AccountsFixtures.user_fixture(),
                 ctx.event.id,
                 %{
                   quantity: 1
                 }
               )
    end

    test "respects the per-buyer limit" do
      ctx = sold_out(2, %{}, %{max_per_buyer: 2})

      assert {:error, :purchase_limit_exceeded} =
               Waitlist.join(member_fixture(), ctx.event.id, %{quantity: 3})

      assert {:error, :purchase_limit_exceeded} =
               Waitlist.join(ctx.seller, ctx.event.id, %{quantity: 1})
    end

    test "max_quantity is remaining tickets, not a probe of every quantity" do
      ctx = sold_out(2, %{}, %{max_per_buyer: 2})
      member = member_fixture()
      event = Waitlist.get_event(ctx.event.id)

      {types, max} = Waitlist.types_and_max_quantity(member, event)
      assert max == 2
      assert Enum.map(types, & &1.id) == [ctx.tier.id]
      assert Waitlist.max_quantity(member, event) == 2
      assert Waitlist.list_types(member, event) == types

      # The seller already holds the per-buyer cap for the only type.
      assert Waitlist.types_and_max_quantity(ctx.seller, event) == {[], 0}
    end

    test "max_quantity sums remaining across types" do
      %{event: event, tier: first} =
        waitlist_event_fixture(%{}, %{quantity: 1, max_per_buyer: 1})

      second =
        event
        |> then(&tier_fixture(&1, "Guest", 20, 2))
        |> Ecto.Changeset.change(max_per_buyer: 1)
        |> Repo.update!()

      buy(member_fixture(), event, %{first.id => 1})
      run_waitlist(event)

      member = member_fixture()
      event = Waitlist.get_event(event.id)
      {types, max} = Waitlist.types_and_max_quantity(member, event)

      assert max == 2

      assert Enum.map(types, & &1.id) |> Enum.sort() ==
               Enum.sort([first.id, second.id])
    end

    test "allows one place per event" do
      ctx = sold_out(1)
      user = member_fixture()
      join(user, ctx.event)

      assert {:error, %Ecto.Changeset{}} =
               Waitlist.join(user, ctx.event.id, %{quantity: 1})
    end

    test "asking for more tickets moves to the end, other changes don't" do
      ctx = sold_out(1)
      [anna, bjorn] = [member_fixture(), member_fixture()]
      entry = join(anna, ctx.event, quantity: 2)
      join(bjorn, ctx.event)

      {:ok, entry} =
        Waitlist.update_entry(anna, entry.id, %{accept_fewer: false})

      assert Waitlist.position(entry) == 1

      {:ok, entry} = Waitlist.update_entry(anna, entry.id, %{quantity: 3})
      assert Waitlist.position(entry) == 2
    end
  end

  describe "who gets a ticket" do
    # Anna wants 2 together, Björn 1, Clara 3 but accepts fewer.
    setup do
      ctx = sold_out(4)
      [anna, bjorn, clara] = for _ <- 1..3, do: member_fixture()
      join(anna, ctx.event, quantity: 2, accept_fewer: false)
      join(bjorn, ctx.event)
      join(clara, ctx.event, quantity: 3)
      Map.merge(ctx, %{anna: anna, bjorn: bjorn, clara: clara})
    end

    defp offered(ctx) do
      for name <- [:anna, :bjorn, :clara] do
        offer = open_offer(ctx[name], ctx.event)
        if offer, do: offer.quantity, else: 0
      end
    end

    test "one ticket goes to Björn", ctx do
      {:ok, _} = offer_tickets(ctx, Enum.take(ctx.tickets, 1))
      assert offered(ctx) == [0, 1, 0]

      anna = Repo.get_by!(Entry, user_id: ctx.anna.id)
      assert anna.status == "waiting"
      assert anna.passed_over_at
    end

    test "two at once go to Anna", ctx do
      {:ok, _} = offer_tickets(ctx, Enum.take(ctx.tickets, 2))
      assert offered(ctx) == [2, 0, 0]
    end

    test "three at once go to Anna and Björn", ctx do
      {:ok, _} = offer_tickets(ctx, Enum.take(ctx.tickets, 3))
      assert offered(ctx) == [2, 1, 0]
    end

    test "one and then one more go to Björn and Clara", ctx do
      [first, second | _] = ctx.tickets
      {:ok, _} = offer_tickets(ctx, [first])
      {:ok, _} = offer_tickets(ctx, [second])
      assert offered(ctx) == [0, 1, 1]
    end

    test "a member who bought some of them keeps their place", ctx do
      [first, second | _] = ctx.tickets
      {:ok, _} = offer_tickets(ctx, [first])
      {:ok, _} = offer_tickets(ctx, [second])
      buy_offer(ctx.clara, ctx.event, ctx.tier)

      entry = Repo.get_by!(Entry, user_id: ctx.clara.id)
      assert %{status: "waiting", quantity_bought: 1} = entry
      assert Entry.needed(entry) == 2
    end

    test "a refunded ticket goes to the waitlist, not on public sale", ctx do
      [ticket | _] = ctx.tickets
      {:ok, _} = Tickets.refund_tickets(ctx.order, [ticket.id])
      public = member_fixture()

      # Before the waitlist has run, and while it is on offer.
      for _ <- 1..2 do
        assert {:error, _} =
                 Tickets.create_ticket_order(public.id, ctx.event.id, %{
                   ctx.tier.id => 1
                 })

        run_waitlist(ctx.event)
      end

      assert offered(ctx) == [0, 1, 0]
    end

    test "added capacity goes to the waitlist first", ctx do
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{quantity: 7})
      run_waitlist(ctx.event)
      assert offered(ctx) == [2, 1, 0]

      # 7 seats: 4 sold and 3 offered.
      assert Holds.for_event(ctx.event.id).tiers[ctx.tier.id] == 3
    end
  end

  describe "the end of an offer" do
    setup do
      ctx = sold_out(1)
      [first, second] = [member_fixture(), member_fixture()]
      join(first, ctx.event)
      join(second, ctx.event)
      {:ok, [listing]} = offer_tickets(ctx, ctx.tickets)
      Map.merge(ctx, %{first: first, second: second, listing: listing})
    end

    defp expire(offer) do
      past =
        DateTime.utc_now() |> DateTime.add(-1) |> DateTime.truncate(:second)

      offer |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
    end

    test "an unused offer goes to the next and the member leaves the line",
         ctx do
      ctx.first |> open_offer(ctx.event) |> expire()
      run_waitlist(ctx.event)

      assert open_offer(ctx.first, ctx.event) == nil
      assert Repo.get_by!(Entry, user_id: ctx.first.id).status == "expired"
      assert open_offer(ctx.second, ctx.event)
    end

    test "a checkout started in time can finish after the offer ran out",
         ctx do
      offer = open_offer(ctx.first, ctx.event)
      order = start_offer(ctx.first, ctx.event, ctx.tier)
      expire(offer)
      run_waitlist(ctx.event)

      assert %{status: :completed} = pay(order)
      assert Repo.reload!(ctx.listing).status == "sold"
    end

    test "saying no keeps the place, or leaves", ctx do
      offer = open_offer(ctx.first, ctx.event)
      :ok = Offers.decline(ctx.first, offer.id, true)

      # Not offered the same ticket again.
      assert open_offer(ctx.first, ctx.event) == nil
      assert Repo.get_by!(Entry, user_id: ctx.first.id).status == "waiting"

      offer = open_offer(ctx.second, ctx.event)
      :ok = Offers.decline(ctx.second, offer.id, false)
      assert Repo.get_by!(Entry, user_id: ctx.second.id).status == "left"
      assert Repo.reload!(ctx.listing).status == "listed"
    end

    test "the owner can take it back until someone is paying", ctx do
      order = start_offer(ctx.first, ctx.event, ctx.tier)

      assert {:error, :in_checkout} =
               Listings.withdraw(ctx.seller, ctx.listing.id)

      {:ok, _} = Tickets.cancel_ticket_order(order)
      assert {:ok, _} = Listings.withdraw(ctx.seller, ctx.listing.id)
      assert open_offer(ctx.first, ctx.event) == nil
      assert Repo.get_by!(Entry, user_id: ctx.first.id).status == "waiting"
    end

    test "an abandoned payment changes nothing for the owner", ctx do
      offer = open_offer(ctx.first, ctx.event)
      order = start_offer(ctx.first, ctx.event, ctx.tier)
      {:ok, _} = Tickets.expire_ticket_order(order)

      assert Repo.reload!(hd(ctx.tickets)).status == :confirmed
      assert Repo.reload!(ctx.listing).status == "listed"
      assert %{checkout_order_id: nil, status: "open"} = Repo.reload!(offer)
    end

    test "everything closes when the event starts", ctx do
      Allocator.run(ctx.event.id, DateTime.add(DateTime.utc_now(), 40, :day))

      assert Repo.reload!(ctx.listing).status == "unsold"
      assert Repo.reload!(hd(ctx.tickets)).status == :confirmed
      assert open_offer(ctx.first, ctx.event) == nil
      refute Repo.exists?(from e in Entry, where: e.status == "waiting")
    end

    test "everything closes when the event is cancelled", ctx do
      {:ok, _} = Events.cancel_event(ctx.event, actor: :system)
      run_waitlist(ctx.event)

      assert Repo.reload!(ctx.listing).status == "withdrawn"
      assert open_offer(ctx.first, ctx.event) == nil
    end
  end

  describe "selling a ticket" do
    setup do
      ctx = sold_out(2)
      buyer = member_fixture()
      join(buyer, ctx.event)
      {:ok, [listing]} = offer_tickets(ctx, Enum.take(ctx.tickets, 1))
      Map.merge(ctx, %{buyer: buyer, listing: listing, ticket: hd(ctx.tickets)})
    end

    test "tells the door list that tickets changed hands", ctx do
      Ysc.Scanning.subscribe_checkin(ctx.event.id)
      buy_offer(ctx.buyer, ctx.event, ctx.tier)

      event_id = ctx.event.id

      assert_received {Ysc.Scanning,
                       %Ysc.MessagePassingEvents.TicketsChanged{
                         event_id: ^event_id
                       }}
    end

    test "repeats the door-list signal once an outer transaction has committed",
         ctx do
      order = buy_offer(ctx.buyer, ctx.event, ctx.tier)
      Ysc.Scanning.subscribe_checkin(ctx.event.id)

      Tickets.broadcast_availability_for_order(order.id)

      event_id = ctx.event.id

      assert_received {Ysc.Scanning,
                       %Ysc.MessagePassingEvents.TicketsChanged{
                         event_id: ^event_id
                       }}
    end

    test "swaps the tickets and refunds the first buyer less the fee", ctx do
      order = buy_offer(ctx.buyer, ctx.event, ctx.tier)

      assert [%{status: :confirmed} = new_ticket] = order.tickets
      assert_money(new_ticket.price_paid, 50)
      assert new_ticket.replaces_ticket_id == ctx.ticket.id
      assert Repo.reload!(ctx.ticket).status == :cancelled

      # $100 order: $3.20 fee, half of it for this ticket.
      listing = Repo.reload!(ctx.listing)
      assert_money(listing.refund_amount, "48.40")
      assert_money(listing.fee_withheld, "1.60")

      assert :ok = perform_job(RefundWorker, %{"listing_id" => listing.id})
      assert %{refund_status: "refunded"} = Repo.reload!(listing)

      # Running it again sends no second refund.
      assert :ok = perform_job(RefundWorker, %{"listing_id" => listing.id})

      assert [%Refund{amount: amount}] =
               Repo.all(from r in Refund, where: r.user_id == ^ctx.seller.id)

      assert_money(amount, "48.40")

      assert Refunds.withheld_by_order_id([ctx.order.id]) ==
               %{ctx.order.id => listing.fee_withheld}
    end

    test "never sells more seats than there are", ctx do
      start_offer(ctx.buyer, ctx.event, ctx.tier)

      # The seat being bought isn't counted twice either.
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{quantity: 3})
      event = Waitlist.get_event(ctx.event.id)
      assert Seats.count(event, Seats.list_tiers(event.id)).free == 1
    end

    test "opening the offer twice continues the same purchase", ctx do
      offer = open_offer(ctx.buyer, ctx.event)
      order = start_offer(ctx.buyer, ctx.event, ctx.tier)

      {:ok, again} =
        Tickets.create_waitlist_ticket_order(ctx.buyer, offer.id, %{})

      assert again.id == order.id
    end

    test "nobody else can buy the offer", ctx do
      offer = open_offer(ctx.buyer, ctx.event)

      assert {:error, :offer_ended} =
               Tickets.create_waitlist_ticket_order(
                 member_fixture(),
                 offer.id,
                 %{
                   ctx.tier.id => 1
                 }
               )
    end

    test "a price change affects the next buyer but not the refund", ctx do
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{price: usd(80)})
      order = buy_offer(ctx.buyer, ctx.event, ctx.tier)

      assert_money(order.total_amount, 80)
      assert_money(Repo.reload!(ctx.listing).refund_amount, "48.40")
    end

    test "needs a type for exactly the tickets offered", ctx do
      offer = open_offer(ctx.buyer, ctx.event)

      for selections <- [
            %{},
            %{ctx.tier.id => 2},
            %{Ecto.ULID.generate() => 1}
          ] do
        assert {:error, :invalid_ticket_types} =
                 Tickets.create_waitlist_ticket_order(
                   ctx.buyer,
                   offer.id,
                   selections
                 )
      end
    end

    test "a payment that comes too late is refunded and the owner keeps the ticket",
         ctx do
      order = start_offer(ctx.buyer, ctx.event, ctx.tier)
      {:ok, _} = Tickets.expire_ticket_order(order)
      {:ok, _} = Listings.withdraw(ctx.seller, ctx.listing.id)

      order = Tickets.get_ticket_order(order.id)

      assert {:error, :waitlist_ticket_gone} =
               Tickets.process_ticket_order_payment(
                 order,
                 payment_intent(order)
               )

      assert Repo.reload!(ctx.ticket).status == :confirmed
      assert %{status: status} = Tickets.get_ticket_order(order.id)
      assert status in [:cancelled, :expired]
    end

    test "refunding the ticket some other way takes it off the waitlist",
         ctx do
      {:ok, _} = Tickets.refund_tickets(ctx.order, [ctx.ticket.id])
      assert Repo.reload!(ctx.listing).status == "withdrawn"
      assert Repo.get_by!(Entry, user_id: ctx.buyer.id).status == "waiting"
    end

    test "a refund Stripe couldn't pay out is flagged", ctx do
      buy_offer(ctx.buyer, ctx.event, ctx.tier)
      :ok = perform_job(RefundWorker, %{"listing_id" => ctx.listing.id})
      %{external_refund_id: id} = Repo.reload!(ctx.listing)

      :ok = Refunds.handle_stripe_failure(id, 4840, "lost_or_stolen_card")

      assert %{refund_status: "failed", refund_error: error} =
               Repo.reload!(ctx.listing)

      assert error =~ "lost_or_stolen_card"
      assert {:error, :settle_in_stripe} = Refunds.retry(ctx.listing.id)
    end
  end

  describe "ticket types" do
    # One member and one child ticket, both sold.
    setup do
      %{event: event, tier: member_tier} =
        waitlist_event_fixture(%{}, %{quantity: 1, name: "Member"})

      child_tier = tier_fixture(event, "Child", 20, 1)
      seller = member_fixture()
      order = buy(seller, event, %{member_tier.id => 1})
      buy(member_fixture(), event, %{child_tier.id => 1})
      run_waitlist(event)

      %{
        event: event,
        member_tier: member_tier,
        child_tier: child_tier,
        seller: seller,
        ticket: hd(order.tickets)
      }
    end

    test "a ticket can be bought as another, full, type", ctx do
      buyer = member_fixture()
      join(buyer, ctx.event)

      {:ok, [listing]} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])

      order = buy_offer(buyer, ctx.event, ctx.child_tier)
      assert %{status: :completed} = order
      assert_money(order.total_amount, 20)

      # The refund is still what the first buyer paid, less the fee.
      assert_money(Repo.reload!(listing).refund_amount, "48.25")

      # Two child tickets now, and no member ticket. The event is still full.
      assert {:error, _} =
               Tickets.create_ticket_order(member_fixture().id, ctx.event.id, %{
                 ctx.member_tier.id => 1
               })

      event = Waitlist.get_event(ctx.event.id)
      assert Seats.count(event, Seats.list_tiers(event.id)).free == 0
    end

    test "one purchase can mix types", ctx do
      {:ok, _} = Events.update_ticket_tier(ctx.member_tier, %{quantity: 3})
      buyer = member_fixture()
      join(buyer, ctx.event, quantity: 2)
      offer = open_offer(buyer, ctx.event)
      assert offer.quantity == 2

      {:ok, order} =
        Tickets.create_waitlist_ticket_order(buyer, offer.id, %{
          ctx.member_tier.id => 1,
          ctx.child_tier.id => 1
        })

      assert %{status: :completed} = pay(order)
      assert_money(order.total_amount, 70)
      event = Waitlist.get_event(ctx.event.id)
      assert Seats.count(event, Seats.list_tiers(event.id)).free == 0
    end

    test "a freed seat goes on public sale when nobody is waiting", ctx do
      buyer = member_fixture()
      join(buyer, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])

      child_order = buy_offer(buyer, ctx.event, ctx.child_tier)

      {:ok, _} =
        Tickets.refund_tickets(
          child_order,
          Enum.map(child_order.tickets, & &1.id)
        )

      run_waitlist(ctx.event)

      # The member type has one left again, and that is the event's last seat.
      order = buy(member_fixture(), ctx.event, %{ctx.member_tier.id => 1})
      assert order.status == :completed
    end

    test "isn't fooled by a stale membership plan in the cache", ctx do
      for tier <- [ctx.member_tier, ctx.child_tier] do
        {:ok, _} =
          Events.update_ticket_tier(tier, %{sale_audience: :members_only})
      end

      member = member_fixture()
      event = Waitlist.get_event(ctx.event.id)

      # Cached before the membership was in place.
      Cachex.put(
        :ysc_cache,
        "membership:#{member.id}:plan_type",
        {:cached, nil}
      )

      assert length(Waitlist.list_types(member, event)) == 2
    end

    test "doesn't offer tickets to a member who can no longer buy any", ctx do
      {:ok, child} = Events.update_ticket_tier(ctx.child_tier, %{quantity: 3})

      {:ok, member_tier} =
        Events.update_ticket_tier(ctx.member_tier, %{quantity: 3})

      member = member_fixture()
      buy(member, ctx.event, %{ctx.child_tier.id => 1, ctx.member_tier.id => 1})

      # Sold out again, so nothing is free but the seller's ticket.
      {:ok, child} = Events.update_ticket_tier(child, %{quantity: 2})

      {:ok, member_tier} =
        Events.update_ticket_tier(member_tier, %{quantity: 2})

      join(member, ctx.event)
      assert open_offer(member, ctx.event) == nil

      # The limit is lowered after they joined, and they hold a ticket already.
      for tier <- [member_tier, child] do
        tier |> Ecto.Changeset.change(max_per_buyer: 1) |> Repo.update!()
      end

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])

      run_waitlist(ctx.event)

      assert open_offer(member, ctx.event) == nil
      assert %{status: "waiting"} = Waitlist.get_entry(member.id, ctx.event.id)
    end

    test "looks the membership up again instead of trusting the user's loaded subscriptions",
         ctx do
      members_only(ctx)

      user = Ysc.AccountsFixtures.user_fixture()
      # Loaded before the membership existed, like a session user would be.
      stale = Repo.preload(user, :subscriptions)
      give_single_membership(user)

      event = Waitlist.get_event(ctx.event.id)
      assert length(Waitlist.list_types(stale, event)) == 2
    end

    test "a Single member can take one member-only ticket in all, not one per type",
         ctx do
      members_only(ctx)
      member = Ysc.AccountsFixtures.user_fixture() |> give_single_membership()
      event = Waitlist.get_event(ctx.event.id)

      assert length(Waitlist.list_types(member, event)) == 2
      assert Waitlist.max_quantity(member, event) == 1

      # A public type adds its own tickets to that one.
      public = tier_fixture(event, "Public", 20, 5)

      public
      |> Ecto.Changeset.change(sale_audience: :public, max_per_buyer: 2)
      |> Repo.update!()

      assert Waitlist.max_quantity(member, event) == 3
    end

    test "doesn't tell a member who can't buy anything that others went ahead",
         ctx do
      {:ok, child} = Events.update_ticket_tier(ctx.child_tier, %{quantity: 3})

      {:ok, member_tier} =
        Events.update_ticket_tier(ctx.member_tier, %{quantity: 3})

      blocked = member_fixture()
      buy(blocked, ctx.event, %{child.id => 1, member_tier.id => 1})

      {:ok, child} = Events.update_ticket_tier(child, %{quantity: 2})

      {:ok, member_tier} =
        Events.update_ticket_tier(member_tier, %{quantity: 2})

      # Wants two together, so one free ticket doesn't fit them.
      blocked_entry = join(blocked, ctx.event, quantity: 2, accept_fewer: false)

      for tier <- [member_tier, child] do
        tier |> Ecto.Changeset.change(max_per_buyer: 1) |> Repo.update!()
      end

      later = member_fixture()
      join(later, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])

      run_waitlist(ctx.event)

      assert Repo.reload!(blocked_entry).passed_over_at == nil
      assert open_offer(blocked, ctx.event) == nil
      assert %{quantity: 1} = open_offer(later, ctx.event)
    end

    defp members_only(ctx) do
      for tier <- [ctx.member_tier, ctx.child_tier] do
        {:ok, _} =
          Events.update_ticket_tier(tier, %{sale_audience: :members_only})
      end
    end

    defp give_single_membership(user) do
      plan =
        :ysc
        |> Application.fetch_env!(:membership_plans)
        |> Enum.find(&(&1.id == :single))

      {:ok, subscription} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_single_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.truncate(DateTime.utc_now(), :second),
          current_period_end:
            DateTime.utc_now()
            |> DateTime.add(30, :day)
            |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Ysc.Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_single_#{System.unique_integer([:positive])}",
          stripe_product_id: "prod_single",
          stripe_price_id: plan.stripe_price_id,
          quantity: 1
        })

      Ysc.Accounts.MembershipCache.invalidate_user(user.id)
      user
    end

    test "leaves out a type the member can't buy more of", ctx do
      ctx.child_tier
      |> Ecto.Changeset.change(max_per_buyer: 1, quantity: 2)
      |> Repo.update!()

      member = member_fixture()
      event = Waitlist.get_event(ctx.event.id)
      assert length(Waitlist.list_types(member, event)) == 2
      buy_as_admin(member, ctx.event, ctx.child_tier)

      assert [%{name: "Member"}] = Waitlist.list_types(member, event)
    end

    defp buy_as_admin(user, event, tier) do
      {:ok, _} =
        Tickets.grant_admin_tickets(user.id, user.id, event.id, %{tier.id => 1})
    end
  end

  describe "discounts" do
    defp discounted_sale(reservation_attrs \\ %{}) do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})
      seller = member_fixture()
      reserve(seller, tier, 50, reservation_attrs)
      order = buy(seller, event, %{tier.id => 1})
      run_waitlist(event)
      buyer = member_fixture()
      join(buyer, event)

      {:ok, [listing]} =
        Listings.offer_tickets(seller, event.id, [hd(order.tickets).id])

      %{
        event: event,
        tier: tier,
        seller: seller,
        buyer: buyer,
        listing: listing,
        ticket: hd(order.tickets)
      }
    end

    test "the buyer pays full price and the refund is what was paid" do
      ctx = discounted_sale()
      assert_money(price(ctx.ticket), 25)

      order = buy_offer(ctx.buyer, ctx.event, ctx.tier)
      assert_money(order.total_amount, 50)

      # $25 less $1.03 (2.9% + 30¢).
      assert_money(Repo.reload!(ctx.listing).refund_amount, "23.97")
    end

    test "the first buyer gets their discount back, for one use" do
      ctx = discounted_sale()
      buy_offer(ctx.buyer, ctx.event, ctx.tier)

      assert [%ReturnedDiscount{status: "available"} = discount] =
               Repo.all(ReturnedDiscount)

      assert Decimal.equal?(discount.discount_percentage, 50)

      # It holds no seat, and works when they buy from the waitlist.
      join(ctx.seller, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.buyer, ctx.event.id, [
          Repo.get_by!(Ticket, replaces_ticket_id: ctx.ticket.id).id
        ])

      order = buy_offer(ctx.seller, ctx.event, ctx.tier)
      assert_money(order.total_amount, 25)
      assert Repo.reload!(discount).status == "used"

      # The member who paid $50 is refunded from that, not from $25.
      listing = Repo.get_by!(Listing, user_id: ctx.buyer.id)
      assert_money(listing.refund_amount, "48.25")
    end

    test "works on a public ticket and comes back if checkout is abandoned" do
      ctx = discounted_sale()
      buy_offer(ctx.buyer, ctx.event, ctx.tier)
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{quantity: 3})

      {:ok, order} =
        Tickets.create_ticket_order(ctx.seller.id, ctx.event.id, %{
          ctx.tier.id => 2
        })

      assert_money(order.total_amount, 75)
      assert Repo.one!(ReturnedDiscount).status == "claimed"

      {:ok, _} = Tickets.cancel_ticket_order(order)
      assert Repo.one!(ReturnedDiscount).status == "available"

      {:ok, order} =
        Tickets.create_ticket_order(ctx.seller.id, ctx.event.id, %{
          ctx.tier.id => 2
        })

      order = pay(order)
      assert Repo.one!(ReturnedDiscount).status == "used"

      assert order.tickets
             |> Enum.map(
               &(&1.price_paid
                 |> Money.to_decimal()
                 |> Decimal.to_integer())
             )
             |> Enum.sort() == [25, 50]
    end

    test "is not returned when it has expired" do
      ctx =
        discounted_sale(%{
          expires_at: DateTime.add(DateTime.utc_now(), 1, :hour)
        })

      Repo.update_all(Events.TicketReservation,
        set: [
          expires_at:
            DateTime.utc_now()
            |> DateTime.add(-60)
            |> DateTime.truncate(:second)
        ]
      )

      buy_offer(ctx.buyer, ctx.event, ctx.tier)
      assert Repo.all(ReturnedDiscount) == []
    end
  end

  describe "tickets that can't be offered" do
    test "before the event sells out" do
      %{event: event, tier: tier} = waitlist_event_fixture()
      seller = member_fixture()
      order = buy(seller, event, %{tier.id => 1})

      assert [%{state: :not_open}] = Listings.list_for_owner(seller, event)

      assert {:error, :not_open} =
               Listings.offer_tickets(seller, event.id, [hd(order.tickets).id])
    end

    test "complimentary, checked in, or someone else's" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 2})
      member = member_fixture()

      {:ok, _} =
        Tickets.grant_admin_tickets(member.id, member.id, event.id, %{
          tier.id => 1
        })

      order = buy(member_fixture(), event, %{tier.id => 1})
      run_waitlist(event)

      assert [%{state: {:unavailable, :nothing_paid}}] =
               Listings.list_for_owner(member, event)

      paid = hd(order.tickets)

      assert {:error, :not_found} =
               Listings.offer_tickets(member, event.id, [paid.id])

      owner = Ysc.Accounts.get_user!(order.user_id)

      paid
      |> Repo.reload!()
      |> Ecto.Changeset.change(checked_in: true)
      |> Repo.update!()

      assert {:error, :checked_in} =
               Listings.offer_tickets(owner, event.id, [paid.id])
    end
  end

  test "list_for_owner can limit rows to one order" do
    %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 4})
    seller = member_fixture()
    first = buy(seller, event, %{tier.id => 1})
    second = buy(seller, event, %{tier.id => 1})
    buy(member_fixture(), event, %{tier.id => 2})
    run_waitlist(event)

    assert length(Listings.list_for_owner(seller, event)) == 2

    assert [%{ticket: %{id: id}}] =
             Listings.list_for_owner(seller, event, ticket_order_id: first.id)

    assert id == hd(first.tickets).id
    refute id == hd(second.tickets).id
  end

  describe "list_sellable_rows" do
    test "loads every opened waitlist in one pass, without Stripe fees" do
      first = waitlist_event_fixture(%{}, %{quantity: 1})
      second = waitlist_event_fixture(%{}, %{quantity: 1})
      seller = member_fixture()
      buy(seller, first.event, %{first.tier.id => 1})
      buy(seller, second.event, %{second.tier.id => 1})
      run_waitlist(first.event)
      run_waitlist(second.event)

      event_ids = [first.event.id, second.event.id]

      {sales, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Waitlist.list_sellable_rows(seller, event_ids) end,
          patterns: [
            events: ~r/FROM "events" AS \w0 WHERE \(\w0\."id" = ANY/i,
            tickets:
              ~r/FROM "tickets" AS \w0 INNER JOIN "ticket_orders".*"event_id" = ANY/is,
            listings: ~r/FROM "waitlist_listings"/i,
            offer_seats: ~r/FROM "waitlist_offer_seats"/i,
            stripe_fees: ~r/stripe_fees/i
          ],
          caller_pids: [self()]
        )

      assert map_size(sales) == 2

      assert Waitlist.sale_summary(sales[first.event.id]).status ==
               :can_sell

      assert Waitlist.sale_summary(sales[second.event.id]).status ==
               :can_sell

      assert counts.events == 1
      assert counts.tickets == 1
      assert counts.listings == 1
      assert counts.offer_seats == 0
      assert counts.stripe_fees == 0
    end

    test "states match list_for_owner, including tickets already for sale" do
      first = waitlist_event_fixture(%{}, %{quantity: 1})
      second = waitlist_event_fixture(%{}, %{quantity: 1})
      seller = member_fixture()
      order = buy(seller, first.event, %{first.tier.id => 1})
      buy(seller, second.event, %{second.tier.id => 1})
      run_waitlist(first.event)
      run_waitlist(second.event)

      {:ok, _} =
        Listings.offer_tickets(
          seller,
          first.event.id,
          [hd(order.tickets).id]
        )

      e1 = Waitlist.get_event(first.event.id)
      e2 = Waitlist.get_event(second.event.id)
      by_event = Waitlist.list_sellable_rows(seller, [e1.id, e2.id])

      assert Enum.map(by_event[e1.id], & &1.state) ==
               Enum.map(Listings.list_for_owner(seller, e1), & &1.state)

      assert Enum.map(by_event[e2.id], & &1.state) ==
               Enum.map(Listings.list_for_owner(seller, e2), & &1.state)

      assert Waitlist.sale_summary(by_event[e1.id]).status == :for_sale
      assert Waitlist.sale_summary(by_event[e2.id]).status == :can_sell
    end
  end

  test "donations on the same order are kept" do
    %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})

    donation =
      Ysc.EventsFixtures.ticket_tier_fixture(%{
        event_id: event.id,
        type: :donation,
        name: "Donation",
        price: nil,
        quantity: nil
      })

    seller = member_fixture()
    order = buy(seller, event, %{tier.id => 1, donation.id => 5_000})
    run_waitlist(event)

    assert_money(order.total_amount, 100)
    assert [row] = Listings.list_for_owner(seller, event)

    # Half of the $3.20 fee.
    assert_money(row.refund_amount, "48.40")
  end

  describe "allocator remaining lookups" do
    test "allocation_limits matches per-buyer max_quantity" do
      ctx = sold_out(2, %{}, %{max_per_buyer: 2})
      member = member_fixture()
      event = Waitlist.get_event(ctx.event.id)
      tiers = Seats.list_tiers(event.id)

      limits = Waitlist.allocation_limits([member, ctx.seller], event, tiers)

      assert limits[member.id].max == 2
      assert limits[member.id].member?
      assert limits[ctx.seller.id].max == 0
      assert limits[ctx.seller.id].member?
      assert limits[member.id].max == Waitlist.max_quantity(member, event)
    end

    test "does not re-list tiers or owned tickets per waiter" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 5})

      blocked =
        for _ <- 1..5 do
          user = member_fixture()
          buy(user, event, %{tier.id => 1})
          user
        end

      run_waitlist(event)
      for user <- blocked, do: join(user, event)

      eligible = member_fixture()
      join(eligible, event)

      # They joined while they could still buy. The cap now leaves them with
      # nothing, which is the allocator path that used to query per waiter.
      tier |> Ecto.Changeset.change(max_per_buyer: 1) |> Repo.update!()

      seller = hd(blocked)
      ticket = Repo.get_by!(Ticket, user_id: seller.id)

      {_result, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, _} = Listings.offer_tickets(seller, event.id, [ticket.id])
          end,
          patterns: [
            list_tiers: ~r/FROM "ticket_tiers" AS \w0 WHERE \(\w0\."event_id"/i,
            batch_owned:
              ~r/INNER JOIN "ticket_orders".*GROUP BY t0\."user_id"/is,
            sub_accounts: ~r/WHERE \(\w0\."primary_user_id" = \$/i
          ],
          caller_pids: [self()]
        )

      # One pass for the line, plus the offered member's confirmation email
      # (`Waitlist.list_types`). Not once per waiter.
      assert counts.list_tiers <= 2
      assert counts.batch_owned == 1
      assert counts.sub_accounts <= 1

      assert %{quantity: 1} = open_offer(eligible, event)

      for user <- tl(blocked) do
        assert open_offer(user, event) == nil
      end
    end
  end

  test "an offer in checkout outlives the start of the event" do
    ctx = sold_out(1)
    buyer = member_fixture()
    join(buyer, ctx.event)
    {:ok, [listing]} = offer_tickets(ctx, ctx.tickets)
    offer = open_offer(buyer, ctx.event)
    order = start_offer(buyer, ctx.event, ctx.tier)

    Allocator.run(ctx.event.id, DateTime.add(DateTime.utc_now(), 40, :day))
    assert %Offer{status: "open"} = Repo.reload!(offer)

    pay(order)
    assert Repo.reload!(listing).status == "sold"
  end
end
