defmodule Ysc.RefundPathsCharacterizationTest do
  @moduledoc """
  Characterization tests for the "create a Stripe refund, then record it in the
  ledger" flow.

  Several callers implement that sequence independently:

    * `Ysc.Tickets.refund_via_stripe/4`
    * `Ysc.Bookings.approve_pending_refund/4`
    * `YscWeb.Admin.AdminBookingsLive` (`process-booking-refund` event)
    * `Ysc.Bookings.cancel_booking/3` (Stripe only; ledger is left to the
      refund webhook)

  `Ysc.Subscriptions.CancelAndRefund.run/1` is a fifth caller. It is covered
  end to end in `Ysc.Subscriptions.CancelAndRefundRunTest` (its Stripe
  cancel goes through the `:stripe_subscription_module` seam).

  The primitive and the shared "Stripe, then ledger" step now live in
  `Ysc.Refunds`; `Ysc.RefundsTest` covers them directly.

  In the test environment `Ysc.Refunds.create_stripe_refund/4` returns a
  stub refund whose id is `"re_test_" <> (idempotency_key || payment_intent_id)`.
  That makes the id observable evidence of the idempotency key each caller
  sends to Stripe, and of whether it sends one at all. The stub is a test
  artifact: with real Stripe, a call with no key produces a new refund each
  time.

  This file pins CURRENT behavior so the refund flow can be consolidated
  safely. It does not argue about what the behavior should be.
  """
  use YscWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Bookings
  alias Ysc.Bookings.PendingRefund
  alias Ysc.Ledgers
  alias Ysc.Ledgers.Refund
  alias Ysc.Repo
  alias Ysc.Tickets

  setup do
    previous = Application.get_env(:ysc, :stripe_client)
    Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)
    on_exit(fn -> Application.put_env(:ysc, :stripe_client, previous) end)
    Ysc.Ledgers.ensure_basic_accounts()
    :ok
  end

  # ---------------------------------------------------------------------------
  # Fixtures
  # ---------------------------------------------------------------------------

  defp first_monday_on_or_after(%Date{} = date) do
    case Date.day_of_week(date, :monday) do
      1 -> date
      n -> Date.add(date, 8 - n)
    end
  end

  # A completed Tahoe buyout booking ($500) with a Stripe-backed ledger payment.
  defp booking_with_payment!(attrs \\ %{}) do
    guest = user_fixture()

    checkin =
      Date.utc_today() |> Date.add(100) |> first_monday_on_or_after()

    checkin = Date.add(checkin, Map.get(attrs, :checkin_offset_days, 0))
    checkout = Date.add(checkin, 3)

    {:ok, booking} =
      Bookings.BookingLocker.create_admin_booking(
        %{
          user_id: guest.id,
          property: :tahoe,
          checkin_date: checkin,
          checkout_date: checkout,
          booking_mode: :buyout,
          guests_count: 4,
          total_price: Money.new(:USD, "500.00")
        },
        skip_email: true,
        skip_reminders: true
      )

    {:ok, {payment, _, _}} =
      Ledgers.process_payment(%{
        user_id: guest.id,
        amount: booking.total_price,
        entity_type: :booking,
        entity_id: booking.id,
        external_payment_id:
          "pi_refundchar_#{System.unique_integer([:positive])}",
        stripe_fee: Money.new(100, :USD),
        description: "Booking payment",
        property: booking.property,
        payment_method_id: nil
      })

    %{guest: guest, booking: booking, payment: payment}
  end

  defp pending_refund!(booking, payment, amount) do
    {:ok, pr} =
      %PendingRefund{}
      |> PendingRefund.changeset(%{
        booking_id: booking.id,
        payment_id: payment.id,
        policy_refund_amount: amount,
        status: :pending
      })
      |> Repo.insert()

    pr
  end

  defp refunds_for(payment) do
    Repo.all(
      from(r in Refund, where: r.payment_id == ^payment.id, order_by: r.id)
    )
  end

  defp usd(amount), do: Money.new(:USD, amount)

  defp deactivate_tahoe_buyout_refund_policies do
    from(p in Ysc.Bookings.RefundPolicy,
      where: p.property == :tahoe and p.booking_mode == :buyout
    )
    |> Repo.update_all(set: [is_active: false])

    Ysc.Bookings.RefundPolicyCache.invalidate()
  end

  # ---------------------------------------------------------------------------
  # Path 1: Tickets.refund_via_stripe/4
  # ---------------------------------------------------------------------------

  describe "Tickets.refund_via_stripe/4" do
    test "sends an `admin_refund_...` idempotency key and records the refund inline" do
      %{payment: payment} = booking_with_payment!()

      assert {:ok, {%Refund{} = refund, _tx, _entries}} =
               Tickets.refund_via_stripe(payment, usd(40), "char test")

      assert refund.external_refund_id ==
               "re_test_admin_refund_#{payment.id}_n0_4000"

      assert Money.equal?(refund.amount, usd(40))
      assert [%Refund{id: id}] = refunds_for(payment)
      assert id == refund.id
    end

    test "replaying the Stripe refund id (as the webhook does) is a no-op" do
      %{payment: payment} = booking_with_payment!()

      assert {:ok, {refund, _, _}} =
               Tickets.refund_via_stripe(payment, usd(40), "char test")

      # A replay returns the EXISTING refund (no new entries) rather than an
      # error, and writes nothing.
      assert {:ok, {replayed, _tx, []}} =
               Ledgers.process_refund(%{
                 payment_id: payment.id,
                 refund_amount: usd(40),
                 reason: "webhook replay",
                 external_refund_id: refund.external_refund_id
               })

      assert replayed.id == refund.id
      assert length(refunds_for(payment)) == 1
    end
  end

  # ---------------------------------------------------------------------------
  # Path 2: Bookings.approve_pending_refund/4
  # ---------------------------------------------------------------------------

  describe "Bookings.approve_pending_refund/4" do
    test "sends an `approve_pending_refund_<id>` key and records the refund inline" do
      %{booking: booking, payment: payment} = booking_with_payment!()
      admin = user_fixture(%{role: :admin})
      pr = pending_refund!(booking, payment, usd(200))

      assert {:ok, approved, stripe_refund_id} =
               Bookings.approve_pending_refund(pr, nil, "ok", admin)

      assert stripe_refund_id == "re_test_approve_pending_refund_#{pr.id}"
      assert approved.status == :approved

      assert [%Refund{} = refund] = refunds_for(payment)
      assert refund.external_refund_id == stripe_refund_id
      assert Money.equal?(refund.amount, usd(200))
    end

    test "approving again does not create a second refund" do
      %{booking: booking, payment: payment} = booking_with_payment!()
      admin = user_fixture(%{role: :admin})
      pr = pending_refund!(booking, payment, usd(200))

      assert {:ok, approved, first_id} =
               Bookings.approve_pending_refund(pr, nil, "ok", admin)

      assert {:ok, _again, second_id} =
               Bookings.approve_pending_refund(approved, nil, "ok", admin)

      assert second_id == first_id
      assert length(refunds_for(payment)) == 1
    end
  end

  # ---------------------------------------------------------------------------
  # Path 3: AdminBookingsLive "process-booking-refund"
  # ---------------------------------------------------------------------------

  describe "AdminBookingsLive process-booking-refund" do
    test "sends NO idempotency key (id is keyed on the payment intent) and records the refund inline",
         %{conn: conn} do
      %{booking: booking, payment: payment} = booking_with_payment!()
      admin = user_fixture(%{role: "admin"})
      conn = log_in_user(conn, admin)

      {:ok, view, _html} = live(conn, ~p"/admin/bookings/#{booking.id}")
      render_click(view, "show-booking-refund-modal")

      view
      |> form("#booking-refund-form", %{
        "refund" => %{"amount" => "125.00", "reason" => "char test"}
      })
      |> render_submit()

      assert [%Refund{} = refund] = refunds_for(payment)

      # No idempotency key => the test stub falls back to the payment intent id.
      assert refund.external_refund_id ==
               "re_test_#{payment.external_payment_id}"

      assert Money.equal?(refund.amount, usd(125))
    end
  end

  # ---------------------------------------------------------------------------
  # Path 4: Bookings.cancel_booking/3 (Stripe only, ledger via webhook)
  # ---------------------------------------------------------------------------

  describe "Bookings.cancel_booking/3 with a full (no-policy) refund" do
    test "creates the Stripe refund WITHOUT a key and leaves the ledger to the webhook" do
      deactivate_tahoe_buyout_refund_policies()
      %{booking: booking, payment: payment} = booking_with_payment!()

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, _booking, refund_amount, stripe_refund_id} =
                 Bookings.cancel_booking(booking, Date.utc_today(), "char")

        assert Money.equal?(refund_amount, usd(500))

        # No idempotency key => stub id keyed on the payment intent.
        assert stripe_refund_id == "re_test_#{payment.external_payment_id}"

        # Nothing recorded inline: the refund.created webhook does that.
        assert refunds_for(payment) == []

        # The webhook then records it exactly once, however often it is replayed.
        attrs = %{
          payment_id: payment.id,
          refund_amount: usd(500),
          reason: "webhook",
          external_refund_id: stripe_refund_id
        }

        assert {:ok, {recorded, _tx, entries}} = Ledgers.process_refund(attrs)
        assert entries != []

        assert {:ok, {replayed, _tx, []}} = Ledgers.process_refund(attrs)
        assert replayed.id == recorded.id
        assert length(refunds_for(payment)) == 1
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # Cross-path behavior
  # ---------------------------------------------------------------------------

  describe "mixing paths on one payment" do
    test "the paths use different idempotency key schemes, so they never dedupe each other" do
      %{booking: booking, payment: payment} = booking_with_payment!()
      admin = user_fixture(%{role: :admin})

      assert {:ok, {via_tickets, _, _}} =
               Tickets.refund_via_stripe(payment, usd(100), "a")

      pr = pending_refund!(booking, payment, usd(100))

      assert {:ok, _approved, via_approve_id} =
               Bookings.approve_pending_refund(pr, nil, "b", admin)

      ids = [via_tickets.external_refund_id, via_approve_id]
      assert length(Enum.uniq(ids)) == 2
      assert length(refunds_for(payment)) == 2
    end

    # CURRENT BEHAVIOR (pinned, not endorsed): nothing between the callers and
    # the ledger caps total refunds at the payment amount. Approving a pending
    # refund after the payment was already fully refunded still creates a
    # Stripe refund and books a second ledger refund, so refunds ($700) exceed
    # the payment ($500). Real Stripe would reject the second refund, which
    # this test environment's stub cannot show.
    test "approving a pending refund after the payment is already fully refunded books refunds above the payment amount" do
      %{booking: booking, payment: payment} = booking_with_payment!()
      admin = user_fixture(%{role: :admin})

      assert {:ok, {_refund, _, _}} =
               Tickets.refund_via_stripe(payment, usd(500), "full")

      pr = pending_refund!(booking, payment, usd(200))

      assert {:ok, approved, _stripe_refund_id} =
               Bookings.approve_pending_refund(pr, nil, "late", admin)

      assert approved.status == :approved

      refunds = refunds_for(payment)
      assert length(refunds) == 2

      total =
        Enum.reduce(refunds, usd(0), fn refund, acc ->
          Money.add!(acc, refund.amount)
        end)

      assert Money.equal?(total, usd(700))
      assert Money.compare(total, payment.amount) == :gt
    end
  end
end
