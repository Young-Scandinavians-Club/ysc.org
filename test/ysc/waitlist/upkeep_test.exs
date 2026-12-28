defmodule Ysc.Waitlist.UpkeepTest do
  @moduledoc """
  The waitlist's scheduled run, refunds that go wrong, prices an admin records,
  check-in at the door, and actions on things that have since changed.
  """
  use Ysc.DataCase, async: true

  import Ysc.WaitlistFixtures

  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Scanning
  alias Ysc.Tickets
  alias Ysc.Tickets.PricePaid
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Admin
  alias Ysc.Waitlist.Listings
  alias Ysc.Waitlist.Offers
  alias Ysc.Waitlist.Refunds
  alias Ysc.Waitlist.RefundWorker
  alias Ysc.Waitlist.Worker
  alias YscWeb.Workers.EmailNotifier

  setup do
    Process.put(:oban_testing, :manual)

    %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 2})
    seller = member_fixture()
    order = buy(seller, event, %{tier.id => 2})

    %{
      event: event,
      tier: tier,
      seller: seller,
      order: order,
      ticket: hd(order.tickets),
      buyer: member_fixture()
    }
  end

  defp list_ticket(ctx) do
    run_waitlist(ctx.event)
    entry = join(ctx.buyer, ctx.event)

    {:ok, [listing]} =
      Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])

    Map.merge(ctx, %{listing: listing, entry: entry})
  end

  defp usd(amount), do: Money.new(amount, :USD)

  defp session(ctx) do
    {:ok, session} =
      Scanning.create_session(%{
        name: "Door",
        type: :event,
        event_id: ctx.event.id,
        created_by_id: ctx.seller.id
      })

    session
  end

  describe "the scheduled run" do
    test "opens a sold-out waitlist without being told about the event", ctx do
      refute Waitlist.get_event(ctx.event.id).waitlist_opened_at
      assert :ok = perform_job(Worker, %{})
      assert Waitlist.get_event(ctx.event.id).waitlist_opened_at
    end

    test "retries a refund later and later, up to six hours apart" do
      waits = for n <- 1..8, do: RefundWorker.backoff(%Oban.Job{attempt: n})

      assert hd(waits) == 60
      assert List.last(waits) == 6 * 60 * 60
      assert waits == Enum.sort(waits)
    end
  end

  describe "a refund that fails" do
    setup :list_ticket

    setup ctx do
      buy_offer(ctx.buyer, ctx.event, ctx.tier)

      # Without a payment there is nothing to send the money back to.
      ctx.order
      |> Repo.reload!()
      |> Ecto.Changeset.change(payment_id: nil)
      |> Repo.update!()

      :ok
    end

    test "is flagged after the last attempt, and can be tried again", ctx do
      args = %{"listing_id" => ctx.listing.id}

      assert {:error, :no_stripe_payment} =
               perform_job(RefundWorker, args, attempt: 1)

      assert Repo.reload!(ctx.listing).refund_status == "pending"
      assert {:error, :not_failed} = Refunds.retry(ctx.listing.id)

      assert {:error, :no_stripe_payment} =
               perform_job(RefundWorker, args, attempt: 8)

      assert %{refund_status: "failed", refund_error: ":no_stripe_payment"} =
               Repo.reload!(ctx.listing)

      assert :ok = Refunds.retry(ctx.listing.id)
      assert Repo.reload!(ctx.listing).refund_status == "pending"
      assert_enqueued(worker: RefundWorker, args: args)
    end
  end

  test "a failed Stripe refund from elsewhere touches no listing", ctx do
    ctx = list_ticket(ctx)
    assert :ok = Refunds.handle_stripe_failure("re_other", nil, nil)
    assert Repo.reload!(ctx.listing).refund_status == ctx.listing.refund_status
  end

  test "fees kept on refunds are totalled per order", ctx do
    ctx = list_ticket(ctx)
    buy_offer(ctx.buyer, ctx.event, ctx.tier)
    assert Refunds.withheld_by_order_id([]) == %{}
    assert Refunds.withheld_by_order_id([ctx.order.id]) == %{}

    :ok = perform_job(RefundWorker, %{"listing_id" => ctx.listing.id})
    fee = Repo.reload!(ctx.listing).fee_withheld
    order_id = ctx.order.id
    assert %{^order_id => ^fee} = Refunds.withheld_by_order_id([order_id])
  end

  describe "a ticket whose price is unknown" do
    setup ctx do
      ctx.ticket
      |> Repo.reload!()
      |> Ecto.Changeset.change(price_paid: nil, full_price: nil)
      |> Repo.update!()

      run_waitlist(ctx.event)
      :ok
    end

    test "can be offered once an admin records what was paid", ctx do
      offer = fn ->
        Listings.offer_tickets(ctx.seller, ctx.event.id, [ctx.ticket.id])
      end

      assert {:error, :price_unknown} = offer.()
      assert [ticket] = PricePaid.list_unknown_for_event(ctx.event.id)

      assert {:error, :invalid_price} = PricePaid.set_by_admin(ticket, usd(-1))
      assert {:error, :invalid_price} = PricePaid.set_by_admin(ticket, usd(101))
      assert :ok = PricePaid.set_by_admin(ticket, usd(40))

      assert {:error, :already_recorded} =
               PricePaid.set_by_admin(ticket, usd(50))

      assert PricePaid.list_unknown_for_event(ctx.event.id) == []
      assert {:ok, [listing]} = offer.()
      assert Money.compare!(listing.refund_amount, usd(40)) == :lt
    end
  end

  describe "at the door" do
    setup :list_ticket

    test "checking in a ticket takes it off the waitlist", ctx do
      assert {:ok, _} =
               Scanning.check_in_single(session(ctx), ctx.ticket.id)

      assert Repo.reload!(ctx.listing).status == "withdrawn"
    end

    test "checking in the whole order does too", ctx do
      assert {:ok, :group_checked_in, 2} =
               Scanning.check_in_order(session(ctx), ctx.order.id)

      assert Repo.reload!(ctx.listing).status == "withdrawn"
    end

    test "a ticket someone is paying for can't be checked in", ctx do
      start_offer(ctx.buyer, ctx.event, ctx.tier)
      session = session(ctx)

      assert {:error, :invalid, message} =
               Scanning.check_in_single(session, ctx.ticket.id)

      assert message =~ "paying for this ticket"

      assert {:error, :invalid, message} =
               Scanning.check_in_order(session, ctx.order.id)

      assert message =~ "paying for a ticket in this order"
      refute Repo.reload!(ctx.ticket).checked_in
    end
  end

  test "the guest named on a sold ticket is told it no longer works", ctx do
    ctx = list_ticket(ctx)

    Repo.insert!(%TicketDetail{
      ticket_id: ctx.ticket.id,
      first_name: "Greta",
      last_name: "Guest",
      email: "greta@example.com"
    })

    buy_offer(ctx.buyer, ctx.event, ctx.tier)

    assert Repo.get!(Ticket, ctx.ticket.id).status != :confirmed

    assert_enqueued(
      worker: EmailNotifier,
      args: %{
        "recipient" => "greta@example.com",
        "template" => "waitlist_update"
      }
    )
  end

  describe "acting on something that has changed" do
    setup :list_ticket

    test "an offer or listing that is gone or someone else's", ctx do
      offer = open_offer(ctx.buyer, ctx.event)
      missing = Ecto.ULID.generate()

      assert {:error, :not_found} = Offers.decline(ctx.seller, offer.id, true)
      assert {:error, :not_found} = Offers.decline(ctx.buyer, missing, true)
      assert {:error, :not_found} = Offers.end_as_admin(missing)
      assert {:error, :not_found} = Listings.withdraw(ctx.buyer, ctx.listing.id)
      assert {:error, :not_found} = Listings.withdraw_as_admin(missing)
      assert {:error, :not_found} = Admin.remove_entry(missing)
    end

    test "an admin can't remove a member who is paying", ctx do
      order = start_offer(ctx.buyer, ctx.event, ctx.tier)
      assert {:error, :in_checkout} = Admin.remove_entry(ctx.entry.id)

      {:ok, _} = Tickets.cancel_ticket_order(order)
      assert :ok = Admin.remove_entry(ctx.entry.id)
      assert {:error, :not_waiting} = Admin.remove_entry(ctx.entry.id)
    end

    test "offering needs a ticket, a membership and an event", ctx do
      %{seller: seller, event: event, ticket: ticket} = ctx
      offer = &Listings.offer_tickets/3

      assert {:error, :no_tickets} = offer.(seller, event.id, [])
      assert {:error, :already_listed} = offer.(seller, event.id, [ticket.id])

      assert {:error, :event_unavailable} =
               offer.(seller, Ecto.ULID.generate(), [ticket.id])

      former =
        seller
        |> Ecto.Changeset.change(lifetime_membership_awarded_at: nil)
        |> Repo.update!()

      assert {:error, :membership_required} =
               offer.(former, event.id, [ticket.id])
    end
  end

  test "query plans can be checked in CI" do
    for module <- [
          Admin,
          Listings,
          Offers,
          PricePaid,
          Refunds,
          Waitlist,
          Worker,
          Waitlist.Allocator,
          Waitlist.Checkout,
          Waitlist.Discounts,
          Waitlist.Holds,
          Waitlist.Refusals,
          Waitlist.Seats
        ] do
      assert %Ecto.Query{} = module.ci_query_explain_query()
    end
  end
end
