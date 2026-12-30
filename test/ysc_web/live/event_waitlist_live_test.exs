defmodule YscWeb.EventWaitlistLiveTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.WaitlistFixtures

  alias Ysc.Events
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Listings

  # The background run is started by hand, as the job would.
  setup do
    Process.put(:oban_testing, :manual)
    :ok
  end

  defp sold_out(_context) do
    %{event: event, tier: tier} =
      waitlist_event_fixture(%{}, %{quantity: 2, name: "Member"})

    seller = member_fixture()
    order = buy(seller, event, %{tier.id => 2})
    run_waitlist(event)

    %{
      event: Waitlist.get_event(event.id),
      tier: tier,
      seller: seller,
      tickets: order.tickets,
      member: member_fixture()
    }
  end

  defp open(conn, user, path) do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(path)
    view
  end

  defp open_dashboard(conn, user) do
    view = open(conn, user, ~p"/")
    render_async(view, 5_000)
    view
  end

  defp set_event(event, changes) do
    Events.Event
    |> Repo.get!(event.id)
    |> Ecto.Changeset.change(changes)
    |> Repo.update!()
  end

  defp set_ticket(ticket, changes) do
    ticket |> Repo.reload!() |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  describe "the waitlist page" do
    setup :sold_out

    test "needs a sign-in", %{conn: conn, event: event} do
      assert {:error, {:redirect, %{to: "/users/log-in" <> _}}} =
               live(conn, ~p"/events/#{event.id}/waitlist")
    end

    test "a member joins, changes and leaves", ctx do
      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")

      view
      |> form("#waitlist-form", entry: %{quantity: "2"})
      |> render_change()

      assert has_element?(view, "#waitlist-accept-fewer")

      view
      |> form("#waitlist-form",
        entry: %{quantity: "2", accept_fewer: "false"}
      )
      |> render_submit()

      entry = Waitlist.get_entry(ctx.member.id, ctx.event.id)
      assert %{quantity: 2, accept_fewer: false} = entry
      assert has_element?(view, "#waitlist-entry-#{entry.id}", "number 1")

      view |> element("#waitlist-edit") |> render_click()

      view
      |> form("#waitlist-form", entry: %{quantity: "3"})
      |> render_change()

      assert has_element?(view, "#waitlist-moves-back")
      view |> element("#waitlist-cancel-edit") |> render_click()
      refute has_element?(view, "#waitlist-form")

      view |> element("#waitlist-leave") |> render_click()
      assert Waitlist.get_entry(ctx.member.id, ctx.event.id) == nil
      assert has_element?(view, "#waitlist-form")
    end

    test "someone without a membership can't join", ctx do
      view =
        open(ctx.conn, user_fixture(), ~p"/events/#{ctx.event.id}/waitlist")

      assert has_element?(view, "#waitlist-members-only")
      refute has_element?(view, "#waitlist-form")
    end

    test "shows when the member has reached the limit", ctx do
      TicketTier
      |> Repo.get!(ctx.tier.id)
      |> Ecto.Changeset.change(max_per_buyer: 2)
      |> Repo.update!()

      view = open(ctx.conn, ctx.seller, ~p"/events/#{ctx.event.id}/waitlist")
      assert has_element?(view, "#waitlist-limit-reached")
      refute has_element?(view, "#waitlist-form")
    end

    test "an offer is bought with a type for each ticket", ctx do
      child =
        Ysc.EventsFixtures.ticket_tier_fixture(%{
          event_id: ctx.event.id,
          name: "Child",
          price: Money.new(20, :USD),
          quantity: 1
        })

      {:ok, _} =
        Listings.offer_tickets(
          ctx.seller,
          ctx.event.id,
          Enum.map(ctx.tickets, & &1.id)
        )

      join(ctx.member, ctx.event, quantity: 2)
      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
      offer = open_offer(ctx.member, ctx.event)
      form = "#waitlist-offer-form-#{offer.id}"
      refute has_element?(view, "#waitlist-offer-total")

      types = %{"ticket_1" => ctx.tier.id, "ticket_2" => child.id}
      view |> form(form, offer: types) |> render_change()
      assert has_element?(view, "#waitlist-offer-total", "$70")

      view |> form(form, offer: types) |> render_submit()
      order = Repo.get_by!(TicketOrder, waitlist_offer_id: offer.id)

      assert_redirect(
        view,
        ~p"/events/#{ctx.event.id}?#{[checkout: "payment", order_id: order.id]}"
      )

      # Back on the waitlist page, the same purchase can be continued.
      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
      refute has_element?(view, "#waitlist-type-1")
      view |> element(form) |> render_submit()

      assert_redirect(
        view,
        ~p"/events/#{ctx.event.id}?#{[checkout: "payment", order_id: order.id]}"
      )
    end

    test "an offer can be turned down", ctx do
      join(ctx.member, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
      offer = open_offer(ctx.member, ctx.event)

      view |> element("#waitlist-decline-#{offer.id}") |> render_click()
      view |> element("#waitlist-decline-keep-#{offer.id}") |> render_click()

      refute has_element?(view, "#waitlist-offer-#{offer.id}")
      entry = Waitlist.get_entry(ctx.member.id, ctx.event.id)
      assert has_element?(view, "#waitlist-entry-#{entry.id}")
    end

    test "an offer can be turned down by leaving the line", ctx do
      join(ctx.member, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
      offer = open_offer(ctx.member, ctx.event)

      view |> element("#waitlist-decline-#{offer.id}") |> render_click()
      render_click(view, "cancel-decline")
      refute has_element?(view, "#waitlist-decline-keep-#{offer.id}")

      render_click(view, "confirm-decline", %{"keep" => "false"})
      assert Waitlist.get_entry(ctx.member.id, ctx.event.id) == nil
      assert has_element?(view, "#waitlist-form")
    end

    test "changes made while the page is open are explained", ctx do
      entry = join(ctx.member, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      offer = open_offer(ctx.member, ctx.event)
      path = ~p"/events/#{ctx.event.id}/waitlist"

      # No type chosen, and a change to a place that has an offer.
      view = open(ctx.conn, ctx.member, path)
      assert render_click(view, "buy", %{"offer" => %{}}) =~ "Choose a type"

      assert render_click(view, "save", %{"entry" => %{"quantity" => "2"}}) =~
               "Buy or turn down the ticket"

      # The offer ends elsewhere before the member answers.
      other = open(ctx.conn, ctx.member, path)
      :ok = Ysc.Waitlist.Offers.end_as_admin(offer.id)
      render_click(other, "confirm-decline", %{"keep" => "true"})
      refute has_element?(other, "#waitlist-offer-#{offer.id}")

      :ok = Ysc.Waitlist.Admin.remove_entry(entry.id)
      render_click(other, "leave")
      assert has_element?(other, "#waitlist-form")
    end

    test "shows a discount that came back", ctx do
      Repo.insert!(%Ysc.Waitlist.ReturnedDiscount{
        user_id: ctx.member.id,
        ticket_tier_id: ctx.tier.id,
        source_ticket_id: hd(ctx.tickets).id,
        discount_percentage: Decimal.new(25)
      })

      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")

      assert has_element?(
               view,
               "#waitlist-returned-discounts",
               "25% off one Member ticket"
             )
    end

    test "a missing or unpublished event sends the member away", ctx do
      conn = log_in_user(ctx.conn, ctx.member)
      missing = Ecto.ULID.generate()

      assert {:error, {:redirect, %{to: "/events"}}} =
               live(conn, ~p"/events/#{missing}/waitlist")

      assert {:error, {:redirect, %{to: "/users/tickets"}}} =
               live(conn, ~p"/events/#{missing}/waitlist/offer-tickets")

      set_event(ctx.event, state: :draft)

      assert {:error, {:redirect, %{to: "/events"}}} =
               live(conn, ~p"/events/#{ctx.event.id}/waitlist")
    end

    test "a cancelled event says so", ctx do
      set_event(ctx.event, state: :cancelled)
      view = open(ctx.conn, ctx.seller, ~p"/events/#{ctx.event.id}/waitlist")
      assert has_element?(view, "#waitlist-closed", "cancelled")

      path = ~p"/events/#{ctx.event.id}/waitlist/offer-tickets"
      view = open(ctx.conn, ctx.seller, path)
      assert has_element?(view, "#offer-tickets-closed", "cancelled")
    end

    test "says so when it is closed or hasn't opened", ctx do
      {:ok, _} =
        Events.update_event(Events.get_event!(ctx.event.id), %{
          waitlist_enabled: false
        })

      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
      assert has_element?(view, "#waitlist-closed")

      %{event: event} = waitlist_event_fixture()
      view = open(ctx.conn, ctx.member, ~p"/events/#{event.id}/waitlist")
      assert has_element?(view, "#waitlist-not-open")
      refute has_element?(view, "#waitlist-form")
    end
  end

  describe "offering tickets" do
    setup :sold_out

    test "a ticket is offered after confirming, and taken back", ctx do
      [ticket, other] = ctx.tickets
      path = ~p"/events/#{ctx.event.id}/waitlist/offer-tickets"
      view = open(ctx.conn, ctx.seller, path)

      view
      |> form("#offer-tickets-form", %{"tickets" => %{ticket.id => "true"}})
      |> render_change()

      view |> element("#offer-tickets-form") |> render_submit()
      assert has_element?(view, "#offer-tickets-refund", "$48.40")
      view |> element("#offer-tickets-submit") |> render_click()

      assert %{status: "listed"} = Repo.get_by!(Listing, ticket_id: ticket.id)
      refute Repo.get_by(Listing, ticket_id: other.id)

      view
      |> element("#offer-ticket-withdraw-#{ticket.id}")
      |> render_click()

      assert %{status: "withdrawn"} =
               Repo.get_by!(Listing, ticket_id: ticket.id)

      assert has_element?(view, "#offer-ticket-checkbox-#{ticket.id}")
    end

    test "explains why a ticket can't be offered", ctx do
      [used, unknown] = ctx.tickets
      set_ticket(used, checked_in: true)
      set_ticket(unknown, price_paid: nil)
      path = ~p"/events/#{ctx.event.id}/waitlist/offer-tickets"
      html = ctx.conn |> open(ctx.seller, path) |> render()

      assert html =~ "This ticket has been used at the door."
      assert html =~ "We need to check what you paid for this ticket first."

      # Free, and given to someone else.
      set_ticket(used, checked_in: false, price_paid: Money.new(0, :USD))
      set_ticket(unknown, user_id: ctx.member.id)
      html = ctx.conn |> open(ctx.seller, path) |> render()

      assert html =~ "This ticket was free"
      assert html =~ "Only the member who bought this ticket can sell it."
    end

    test "keeps up with a ticket that is being sold", ctx do
      ticket = hd(ctx.tickets)
      path = ~p"/events/#{ctx.event.id}/waitlist/offer-tickets"
      view = open(ctx.conn, ctx.seller, path)

      view
      |> form("#offer-tickets-form", %{"tickets" => %{ticket.id => "true"}})
      |> render_change()

      view |> element("#offer-tickets-form") |> render_submit()
      render_click(view, "cancel-review")
      refute has_element?(view, "#offer-tickets-submit")

      assert render_click(view, "offer") =~ "For sale to the waitlist."
      listing = Repo.get_by!(Listing, ticket_id: ticket.id)

      join(ctx.member, ctx.event)
      start_offer(ctx.member, ctx.event, ctx.tier)

      assert render_click(view, "withdraw", %{"id" => listing.id}) =~
               YscWeb.WaitlistMessages.error(:in_checkout)

      assert render(view) =~ "Someone is buying this ticket right now."
    end

    test "a member without tickets has nothing to offer", ctx do
      path = ~p"/events/#{ctx.event.id}/waitlist/offer-tickets"
      view = open(ctx.conn, ctx.member, path)
      assert has_element?(view, "#offer-tickets-none")
      assert render_click(view, "offer") =~ "Choose at least one ticket."
    end

    test "waits for the event to sell out", ctx do
      %{event: event, tier: tier} = waitlist_event_fixture()
      buy(ctx.member, event, %{tier.id => 1})
      path = ~p"/events/#{event.id}/waitlist/offer-tickets"
      view = open(ctx.conn, ctx.member, path)

      assert has_element?(view, "#offer-tickets-not-open")
      refute has_element?(view, "#offer-tickets-review")
    end
  end

  describe "elsewhere on the site" do
    setup :sold_out

    test "the sold-out event links to the waitlist", ctx do
      view = open(ctx.conn, ctx.member, ~p"/events/#{ctx.event.id}")
      render_async(view)

      assert has_element?(view, "#event-join-waitlist", "Join waitlist")
      assert has_element?(view, "#event-join-waitlist-mobile", "Join waitlist")

      assert has_element?(
               view,
               "#event-join-waitlist-hint",
               "We'll email you if a ticket opens up."
             )
    end

    test "the buyer can offer tickets from the event and their tickets", ctx do
      view = open(ctx.conn, ctx.seller, ~p"/events/#{ctx.event.id}")
      render_async(view)
      assert has_element?(view, "#event-offer-tickets")

      view = open(ctx.conn, ctx.seller, ~p"/users/tickets")
      render_async(view)
      order_id = hd(ctx.tickets).ticket_order_id
      assert has_element?(view, "#sell-tickets-#{order_id}", "Sell to waitlist")

      assert has_element?(
               view,
               "#sell-tickets-note-#{order_id}",
               "minus the credit card transaction fee"
             )
    end

    test "the dashboard follows a ticket from sold out to being bought", ctx do
      [first, second] = ctx.tickets
      id = ctx.event.id
      button = "#home-sell-tickets-#{id}"
      badge = "#home-ticket-sale-#{id}"

      view = open_dashboard(ctx.conn, ctx.seller)
      assert has_element?(view, button, "Sell to waitlist")
      assert has_element?(view, badge, "Sold out · Waitlist open")

      assert has_element?(
               view,
               "#home-ticket-sale-note-#{id}",
               "minus the credit card transaction fee"
             )

      {:ok, _} = Listings.offer_tickets(ctx.seller, id, [first.id])
      view = open_dashboard(ctx.conn, ctx.seller)
      assert has_element?(view, button, "Manage sale")
      assert has_element?(view, badge, "1 of 2 for sale to the waitlist")

      {:ok, _} = Listings.offer_tickets(ctx.seller, id, [second.id])
      view = open_dashboard(ctx.conn, ctx.seller)
      assert has_element?(view, badge, "For sale to the waitlist")

      join(ctx.member, ctx.event, quantity: 2)
      run_waitlist(ctx.event)
      start_offer(ctx.member, ctx.event, ctx.tier)
      view = open_dashboard(ctx.conn, ctx.seller)
      refute has_element?(view, button)
      assert has_element?(view, badge, "Your tickets are being bought")
    end

    test "nothing can be sold before the event sells out", ctx do
      %{event: event, tier: tier} = waitlist_event_fixture()
      order = buy(ctx.member, event, %{tier.id => 1})

      view = open_dashboard(ctx.conn, ctx.member)
      assert has_element?(view, "#home-ticket-#{event.id}")
      refute has_element?(view, "#home-sell-tickets-#{event.id}")
      refute has_element?(view, "#home-ticket-sale-#{event.id}")

      view = open(ctx.conn, ctx.member, ~p"/users/tickets")
      assert has_element?(view, "#show-checkin-tickets-#{order.id}")
      refute has_element?(view, "#sell-tickets-#{order.id}")
    end

    test "nothing can be sold once the waitlist closes, or for free", ctx do
      button = "#home-sell-tickets-#{ctx.event.id}"

      Enum.each(ctx.tickets, &set_ticket(&1, price_paid: Money.new(0, :USD)))
      refute has_element?(open_dashboard(ctx.conn, ctx.seller), button)

      Enum.each(ctx.tickets, &set_ticket(&1, price_paid: Money.new(50, :USD)))
      assert has_element?(open_dashboard(ctx.conn, ctx.seller), button)

      set_event(ctx.event, waitlist_enabled: false)
      refute has_element?(open_dashboard(ctx.conn, ctx.seller), button)
    end

    test "selling needs a membership", ctx do
      ctx.seller
      |> Ecto.Changeset.change(lifetime_membership_awarded_at: nil)
      |> Repo.update!()

      view = open_dashboard(ctx.conn, Repo.reload!(ctx.seller))
      assert has_element?(view, "#home-ticket-#{ctx.event.id}")
      refute has_element?(view, "#home-sell-tickets-#{ctx.event.id}")
    end

    test "the event page shows the checkout of an offer", ctx do
      join(ctx.member, ctx.event)

      {:ok, _} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      order = start_offer(ctx.member, ctx.event, ctx.tier)

      {:ok, _view, html} =
        ctx.conn
        |> log_in_user(ctx.member)
        |> live(
          ~p"/events/#{ctx.event.id}?#{[checkout: "payment", order_id: order.id]}"
        )

      assert html =~ ~s(id="payment-modal")
      assert html =~ order.reference_id
      assert html =~ "$50"
    end
  end

  describe "for admins" do
    setup :sold_out

    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture(%{role: "admin"}))}
    end

    test "the tab shows the waitlist and lets them act on it", ctx do
      join(ctx.member, ctx.event)
      waiting = join(member_fixture(), ctx.event)

      {:ok, [listing]} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      offer = open_offer(ctx.member, ctx.event)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/admin/events/#{ctx.event.id}/waitlist")

      render_async(view)

      assert has_element?(view, "#waitlist-line-#{waiting.id}")
      assert has_element?(view, "#waitlist-listing-#{listing.id}")
      assert has_element?(view, "#waitlist-open-offer-#{offer.id}")

      view |> element("#waitlist-end-offer-#{offer.id}") |> render_click()
      refute has_element?(view, "#waitlist-open-offer-#{offer.id}")

      view |> element("#waitlist-remove-#{waiting.id}") |> render_click()
      refute has_element?(view, "#waitlist-line-#{waiting.id}")

      view |> element("#waitlist-withdraw-#{listing.id}") |> render_click()
      assert Repo.reload!(listing).status == "withdrawn"
    end

    test "the tables show people with their picture and club-time dates", ctx do
      join(ctx.member, ctx.event)
      waiting = join(member_fixture(), ctx.event)

      {:ok, [listing]} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      offer = open_offer(ctx.member, ctx.event)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/admin/events/#{ctx.event.id}/waitlist")

      render_async(view)

      for row <- [
            "#waitlist-line-#{waiting.id}",
            "#waitlist-listing-#{listing.id}",
            "#waitlist-open-offer-#{offer.id}"
          ] do
        assert has_element?(view, "#{row} [data-admin-user-chip=user] img")
      end

      assert has_element?(
               view,
               "#waitlist-line-#{waiting.id}",
               ~r/[A-Z][a-z]{2} \d{1,2}, \d{4} at \d{1,2}:\d{2}(am|pm)/
             )

      # The ticket is shown by type, with its reference underneath.
      assert has_element?(
               view,
               "#waitlist-listing-#{listing.id}",
               hd(ctx.tickets).reference_id
             )

      # Admin tables name these columns the same way everywhere.
      for id <- ["waitlist-line", "waitlist-listings", "waitlist-offers"] do
        assert has_element?(view, "##{id} th", "Created")
        assert has_element?(view, "##{id} th", "User")
        refute has_element?(view, "##{id} th", "Member")
      end

      refute has_element?(view, "#waitlist-line th", "Joined")
    end

    test "the tab shows sales and their refund status", ctx do
      join(ctx.member, ctx.event)

      {:ok, [listing]} =
        Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

      buy_offer(ctx.member, ctx.event, ctx.tier)

      listing
      |> Repo.reload!()
      |> Ecto.Changeset.change(
        refund_status: "failed",
        refund_error: "Declined"
      )
      |> Repo.update!()

      {:ok, view, _html} =
        live(ctx.conn, ~p"/admin/events/#{ctx.event.id}/waitlist")

      render_async(view)

      assert has_element?(view, "#waitlist-sale-#{listing.id}", "Declined")
      view |> element("#waitlist-retry-refund-#{listing.id}") |> render_click()
      assert Repo.reload!(listing).refund_status == "refunded"
    end

    test "an admin records what was paid for a ticket", ctx do
      ticket = set_ticket(hd(ctx.tickets), price_paid: nil)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/admin/events/#{ctx.event.id}/waitlist")

      render_async(view)
      form = "#unknown-price-form-#{ticket.id}"

      for amount <- ["500", "fifty"] do
        view |> form(form, price: %{amount: amount}) |> render_submit()
        assert has_element?(view, form)
      end

      view |> form(form, price: %{amount: "50"}) |> render_submit()
      refute has_element?(view, form)
      assert Money.equal?(Repo.reload!(ticket).price_paid, Money.new(50, :USD))
    end

    test "the tab shows how many tickets each member wants", ctx do
      fewer = join(ctx.member, ctx.event, quantity: 2, accept_fewer: true)

      together =
        join(member_fixture(), ctx.event, quantity: 2, accept_fewer: false)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/admin/events/#{ctx.event.id}/waitlist")

      render_async(view)
      assert has_element?(view, "#waitlist-line-#{fewer.id}", "2, or fewer")

      assert has_element?(
               view,
               "#waitlist-line-#{together.id}",
               "2, all together"
             )
    end

    test "the Tickets tab turns the waitlist on and off", ctx do
      %{event: event} = waitlist_event_fixture(%{waitlist_enabled: false})
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/events/#{event.id}/tickets")
      render_async(view)

      assert has_element?(view, "#event-waitlist-section #waitlist_form")
      refute Repo.reload!(event).waitlist_enabled

      view
      |> form("#waitlist_form", waitlist: %{waitlist_enabled: "true"})
      |> render_change()

      assert Repo.reload!(event).waitlist_enabled

      view
      |> form("#waitlist_form", waitlist: %{waitlist_enabled: "false"})
      |> render_change()

      refute Repo.reload!(event).waitlist_enabled
    end

    test "the Edit tab no longer has the waitlist setting", ctx do
      %{event: event} = waitlist_event_fixture(%{waitlist_enabled: false})
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/events/#{event.id}/edit")
      render_async(view)

      refute has_element?(view, "#event-waitlist-section")
    end
  end

  test "an offer with nothing the member can buy says so instead of an empty list",
       %{conn: conn} do
    ctx = sold_out(%{})

    {:ok, _} =
      Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

    join(ctx.member, ctx.event)
    offer = open_offer(ctx.member, ctx.event)

    # Sales of the only type are moved to the future, so there is none to pick.
    ctx.tier
    |> Repo.reload!()
    |> Ecto.Changeset.change(
      start_date:
        DateTime.add(DateTime.utc_now(), 1, :day) |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    view = open(conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")

    assert has_element?(view, "#waitlist-no-types")
    refute has_element?(view, "#waitlist-type-1")
    refute has_element?(view, "#waitlist-buy-#{offer.id}")
    assert has_element?(view, "#waitlist-decline-#{offer.id}")
  end

  test "a cancelled checkout leaves the offer open", %{conn: conn} do
    ctx = sold_out(%{})
    join(ctx.member, ctx.event)

    {:ok, _} =
      Listings.offer_tickets(ctx.seller, ctx.event.id, [hd(ctx.tickets).id])

    order = start_offer(ctx.member, ctx.event, ctx.tier)
    {:ok, _} = Tickets.cancel_ticket_order(order)

    view = open(conn, ctx.member, ~p"/events/#{ctx.event.id}/waitlist")
    assert has_element?(view, "#waitlist-type-1")
  end
end
