defmodule Ysc.WaitlistTest do
  use Ysc.DataCase, async: true

  import Ecto.Query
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

  defp open_offer(user, event) do
    case Offers.list_open(user.id, event.id) do
      [offer] -> offer
      [] -> nil
    end
  end

  defp buy_offer(user, event) do
    offer = open_offer(user, event)
    {:ok, order} = Tickets.create_waitlist_ticket_order(user, offer.id)
    pay(order)
  end

  defp price(ticket), do: Repo.reload!(ticket).price_paid

  defp usd(amount), do: Money.new(amount, :USD)

  defp assert_money(actual, expected),
    do: assert(Money.equal?(actual, usd(expected)), inspect(actual))

  describe "opening" do
    test "opens a tier's waitlist when it sells out, and keeps it open" do
      ctx = sold_out(1)
      assert ctx.tier.waitlist_opened_at

      {:ok, _} = Tickets.refund_tickets(ctx.order, Enum.map(ctx.tickets, & &1.id))
      run_waitlist(ctx.event)

      assert [%{id: id}] = Waitlist.list_open_tiers(ctx.event.id)
      assert id == ctx.tier.id
    end

    test "opens every tier when the whole event is full" do
      %{event: event, tier: tier} =
        waitlist_event_fixture(%{max_attendees: 1}, %{quantity: 50})

      buy(member_fixture(), event, %{tier.id => 1})
      run_waitlist(event)

      assert [_] = Waitlist.list_open_tiers(event.id)
    end

    test "stays closed while an unpaid checkout holds the last ticket" do
      %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})

      {:ok, _order} =
        Tickets.create_ticket_order(member_fixture().id, event.id, %{
          tier.id => 1
        })

      run_waitlist(event)
      assert Waitlist.list_open_tiers(event.id) == []

      assert {:error, :not_open} =
               Waitlist.join(member_fixture(), tier.id, %{quantity: 1})
    end

    test "does nothing without the setting" do
      ctx = sold_out(1, %{waitlist_enabled: false})
      refute ctx.tier.waitlist_opened_at

      assert {:error, :waitlist_closed} =
               Waitlist.join(member_fixture(), ctx.tier.id, %{quantity: 1})
    end
  end

  describe "joining" do
    test "needs an active membership" do
      ctx = sold_out(1)

      assert {:error, :membership_required} =
               Waitlist.join(Ysc.AccountsFixtures.user_fixture(), ctx.tier.id, %{
                 quantity: 1
               })
    end

    test "respects the per-buyer limit" do
      ctx = sold_out(2, %{}, %{max_per_buyer: 2})

      assert {:error, :tier_purchase_limit_exceeded} =
               Waitlist.join(member_fixture(), ctx.tier.id, %{quantity: 3})

      assert {:error, :tier_purchase_limit_exceeded} =
               Waitlist.join(ctx.seller, ctx.tier.id, %{quantity: 1})
    end

    test "allows one place per ticket type" do
      ctx = sold_out(1)
      user = member_fixture()
      join(user, ctx.tier)

      assert {:error, %Ecto.Changeset{}} =
               Waitlist.join(user, ctx.tier.id, %{quantity: 1})
    end

    test "asking for more tickets moves to the end, other changes don't" do
      ctx = sold_out(1)
      [anna, bjorn] = [member_fixture(), member_fixture()]
      entry = join(anna, ctx.tier, quantity: 2)
      join(bjorn, ctx.tier)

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
      join(anna, ctx.tier, quantity: 2, accept_fewer: false)
      join(bjorn, ctx.tier)
      join(clara, ctx.tier, quantity: 3)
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
      buy_offer(ctx.clara, ctx.event)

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

      # A free seat is left: 7 seats, 4 sold and 3 offered.
      assert Holds.for_event(ctx.event.id).tiers[ctx.tier.id] == 3
    end
  end

  describe "the end of an offer" do
    setup do
      ctx = sold_out(1)
      [first, second] = [member_fixture(), member_fixture()]
      join(first, ctx.tier)
      join(second, ctx.tier)
      {:ok, [listing]} = offer_tickets(ctx, ctx.tickets)
      Map.merge(ctx, %{first: first, second: second, listing: listing})
    end

    defp expire(offer) do
      past = DateTime.utc_now() |> DateTime.add(-1) |> DateTime.truncate(:second)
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
      {:ok, order} = Tickets.create_waitlist_ticket_order(ctx.first, offer.id)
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
      offer = open_offer(ctx.first, ctx.event)
      {:ok, order} = Tickets.create_waitlist_ticket_order(ctx.first, offer.id)

      assert {:error, :in_checkout} =
               Listings.withdraw(ctx.seller, ctx.listing.id)

      {:ok, _} = Tickets.cancel_ticket_order(order)
      assert {:ok, _} = Listings.withdraw(ctx.seller, ctx.listing.id)
      assert open_offer(ctx.first, ctx.event) == nil
      assert Repo.get_by!(Entry, user_id: ctx.first.id).status == "waiting"
    end

    test "an abandoned payment changes nothing for the owner", ctx do
      offer = open_offer(ctx.first, ctx.event)
      {:ok, order} = Tickets.create_waitlist_ticket_order(ctx.first, offer.id)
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
      join(buyer, ctx.tier)
      {:ok, [listing]} = offer_tickets(ctx, Enum.take(ctx.tickets, 1))
      Map.merge(ctx, %{buyer: buyer, listing: listing, ticket: hd(ctx.tickets)})
    end

    test "swaps the tickets and refunds the first buyer less the fee", ctx do
      order = buy_offer(ctx.buyer, ctx.event)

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
      offer = open_offer(ctx.buyer, ctx.event)
      {:ok, _order} = Tickets.create_waitlist_ticket_order(ctx.buyer, offer.id)

      # The seat being bought isn't counted twice either.
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{quantity: 3})
      free = Holds.free_seats(ctx.event, [Repo.reload!(ctx.tier)])
      assert free.tiers[ctx.tier.id] == 1
    end

    test "opening the offer twice continues the same purchase", ctx do
      offer = open_offer(ctx.buyer, ctx.event)
      {:ok, order} = Tickets.create_waitlist_ticket_order(ctx.buyer, offer.id)
      {:ok, again} = Tickets.create_waitlist_ticket_order(ctx.buyer, offer.id)
      assert again.id == order.id
    end

    test "nobody else can buy the offer", ctx do
      offer = open_offer(ctx.buyer, ctx.event)

      assert {:error, :offer_ended} =
               Tickets.create_waitlist_ticket_order(member_fixture(), offer.id)
    end

    test "a later price change affects neither price nor refund", ctx do
      {:ok, _} = Events.update_ticket_tier(ctx.tier, %{price: usd(80)})
      order = buy_offer(ctx.buyer, ctx.event)

      assert_money(order.total_amount, 50)
      assert_money(Repo.reload!(ctx.listing).refund_amount, "48.40")
    end

    test "a payment that comes too late is refunded and the owner keeps the ticket",
         ctx do
      offer = open_offer(ctx.buyer, ctx.event)
      {:ok, order} = Tickets.create_waitlist_ticket_order(ctx.buyer, offer.id)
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
      buy_offer(ctx.buyer, ctx.event)
      :ok = perform_job(RefundWorker, %{"listing_id" => ctx.listing.id})
      %{external_refund_id: id} = Repo.reload!(ctx.listing)

      :ok = Refunds.handle_stripe_failure(id, 4840, "lost_or_stolen_card")

      assert %{refund_status: "failed", refund_error: error} =
               Repo.reload!(ctx.listing)

      assert error =~ "lost_or_stolen_card"
      assert {:error, :settle_in_stripe} = Refunds.retry(ctx.listing.id)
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
      join(buyer, tier)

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

      order = buy_offer(ctx.buyer, ctx.event)
      assert_money(order.total_amount, 50)

      # $25 less $1.03 (2.9% + 30¢).
      assert_money(Repo.reload!(ctx.listing).refund_amount, "23.97")
    end

    test "the first buyer gets their discount back, for one use" do
      ctx = discounted_sale()
      buy_offer(ctx.buyer, ctx.event)

      assert [%ReturnedDiscount{status: "available"} = discount] =
               Repo.all(ReturnedDiscount)

      assert Decimal.equal?(discount.discount_percentage, 50)

      # It holds no seat, and works when they buy from the waitlist.
      join(ctx.seller, ctx.tier)

      {:ok, _} =
        Listings.offer_tickets(ctx.buyer, ctx.event.id, [
          Repo.get_by!(Ticket, replaces_ticket_id: ctx.ticket.id).id
        ])

      order = buy_offer(ctx.seller, ctx.event)
      assert_money(order.total_amount, 25)
      assert Repo.reload!(discount).status == "used"

      # The member who paid $50 is refunded from that, not from $25.
      listing = Repo.get_by!(Listing, user_id: ctx.buyer.id)
      assert_money(listing.refund_amount, "48.25")
    end

    test "works on a public ticket and comes back if checkout is abandoned" do
      ctx = discounted_sale()
      buy_offer(ctx.buyer, ctx.event)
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
             |> Enum.map(&(&1.price_paid |> Money.to_decimal() |> Decimal.to_integer()))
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
            DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
        ]
      )

      buy_offer(ctx.buyer, ctx.event)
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
      paid |> Repo.reload!() |> Ecto.Changeset.change(checked_in: true) |> Repo.update!()

      assert {:error, :checked_in} =
               Listings.offer_tickets(owner, event.id, [paid.id])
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

  test "an offer in checkout outlives the start of the event" do
    ctx = sold_out(1)
    buyer = member_fixture()
    join(buyer, ctx.tier)
    {:ok, [listing]} = offer_tickets(ctx, ctx.tickets)
    offer = open_offer(buyer, ctx.event)
    {:ok, order} = Tickets.create_waitlist_ticket_order(buyer, offer.id)

    Allocator.run(ctx.event.id, DateTime.add(DateTime.utc_now(), 40, :day))
    assert %Offer{status: "open"} = Repo.reload!(offer)

    pay(order)
    assert Repo.reload!(listing).status == "sold"
  end
end
