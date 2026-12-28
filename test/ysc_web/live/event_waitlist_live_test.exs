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
      assert has_element?(view, "#event-join-waitlist")
    end

    test "the buyer can offer tickets from the event and their tickets", ctx do
      view = open(ctx.conn, ctx.seller, ~p"/events/#{ctx.event.id}")
      render_async(view)
      assert has_element?(view, "#event-offer-tickets")

      view = open(ctx.conn, ctx.seller, ~p"/users/tickets")
      render_async(view)
      order_id = hd(ctx.tickets).ticket_order_id
      assert has_element?(view, "#offer-tickets-#{order_id}")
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

    test "the event form turns the waitlist on", ctx do
      %{event: event} = waitlist_event_fixture(%{waitlist_enabled: false})
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/events/#{event.id}/edit")
      render_async(view)

      assert has_element?(view, "#event-waitlist-section input[type=checkbox]")
    end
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
