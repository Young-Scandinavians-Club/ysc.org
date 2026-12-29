defmodule Ysc.Waitlist.TimeoutRecoveryTest do
  # Swaps the stripe client for the whole app, so it can't run alongside others.
  use Ysc.DataCase, async: false

  import Mox
  import Ysc.WaitlistFixtures

  alias Ysc.Events.TicketTier
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.Tickets.TimeoutWorker

  setup :verify_on_exit!

  setup do
    Process.put(:oban_testing, :manual)

    original_stripe_client = Application.get_env(:ysc, :stripe_client)
    original_quickbooks_client = Application.get_env(:ysc, :quickbooks_client)
    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)
    Ysc.TestHelpers.setup_quickbooks_mocks()

    on_exit(fn ->
      Application.put_env(:ysc, :stripe_client, original_stripe_client)
      Application.put_env(:ysc, :quickbooks_client, original_quickbooks_client)
    end)

    :ok
  end

  test "a swap completed by timeout recovery reaches the door list" do
    %{event: event, tier: tier} = waitlist_event_fixture(%{}, %{quantity: 1})
    seller = member_fixture()
    sold = buy(seller, event, %{tier.id => 1})
    tier = Repo.get!(TicketTier, tier.id)
    run_waitlist(event)

    buyer = member_fixture()
    join(buyer, event)

    {:ok, _listings} =
      Ysc.Waitlist.Listings.offer_tickets(
        seller,
        event.id,
        Enum.map(sold.tickets, & &1.id)
      )

    order = start_offer(buyer, event, tier)
    payment_intent_id = "pi_timeout_swap_#{order.id}"
    {:ok, order} = Tickets.update_payment_intent(order, payment_intent_id)

    order
    |> Ecto.Changeset.change(
      expires_at:
        DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    succeeded =
      struct(Stripe.PaymentIntent, %{
        id: payment_intent_id,
        status: "succeeded",
        amount: Ysc.MoneyHelper.money_to_cents(order.total_amount),
        metadata: %{"ticket_order_id" => order.id, "user_id" => order.user_id}
      })

    expect(Ysc.StripeMock, :cancel_payment_intent, fn ^payment_intent_id, _ ->
      {:error,
       %Stripe.Error{
         source: :stripe,
         code: :payment_intent_unexpected_state,
         message:
           "You cannot cancel this PaymentIntent because it has a status of succeeded",
         extra: %{}
       }}
    end)

    expect(Ysc.StripeMock, :retrieve_payment_intent, fn ^payment_intent_id, _ ->
      {:ok, succeeded}
    end)

    Ysc.Scanning.subscribe_checkin(event.id)

    assert :ok = TimeoutWorker.expire_specific_order(order.id)
    assert Repo.get!(TicketOrder, order.id).status == :completed

    event_id = event.id

    # One signal comes from inside the transaction, before the commit. The
    # second is the one sent once the change is visible.
    for _ <- 1..2 do
      assert_received {Ysc.Scanning,
                       %Ysc.MessagePassingEvents.TicketsChanged{
                         event_id: ^event_id
                       }}
    end
  end
end
