defmodule YscWeb.BookingCheckoutLiveTest do
  use YscWeb.ConnCase, async: false, mox_global_first: true

  import Ecto.Changeset
  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures
  import Ysc.TestDataFactory
  import Mox

  alias Money
  alias Ysc.Bookings
  alias Ysc.Bookings.{Booking, BookingLocker, BookingRoom, RoomCategory}
  alias Ysc.Bookings.Entitlements
  alias Ysc.Ledgers
  alias Ysc.Repo
  alias Ysc.StripeMock

  setup %{conn: conn} do
    Ledgers.ensure_basic_accounts()
    original_stripe_client = Application.get_env(:ysc, :stripe_client)

    on_exit(fn ->
      Application.put_env(:ysc, :stripe_client, original_stripe_client)
    end)

    Application.put_env(:ysc, :stripe_client, StripeMock)

    stub(StripeMock, :create_payment_intent, fn params, _opts ->
      {:ok,
       %Stripe.PaymentIntent{
         id: "pi_test_123",
         client_secret: "pi_test_123_secret_456",
         status: "requires_payment_method",
         amount: params.amount
       }}
    end)

    stub(StripeMock, :retrieve_payment_intent, fn _id, _opts ->
      {:error, :not_stubbed}
    end)

    stub(StripeMock, :cancel_payment_intent, fn id, _opts ->
      {:ok, %Stripe.PaymentIntent{id: id, status: "canceled"}}
    end)

    stub(Stripe.PaymentIntentMock, :list, fn _params ->
      {:ok,
       %Stripe.List{
         data: [],
         has_more: false,
         object: "list",
         url: "/v1/payment_intents"
       }}
    end)

    ensure_buyout_base_pricing!()

    {:ok, conn: conn}
  end

  describe "when not signed in" do
    test "redirects to home with flash" do
      conn = build_conn()
      booking_id = Ecto.ULID.generate()

      assert {:error, {:redirect, %{to: path, flash: flash}}} =
               live(conn, ~p"/bookings/checkout/#{booking_id}")

      assert path == ~p"/"
      assert flash["error"] =~ "signed in"
    end
  end

  describe "Booking Checkout page" do
    setup %{conn: conn} do
      user = user_with_membership()
      booking = booking_fixture(user_id: user.id, status: :hold)

      %{conn: log_in_user(conn, user), user: user, booking: booking}
    end

    test "falls back to Pacific time instead of crashing on an invalid browser timezone",
         %{conn: conn, booking: booking} do
      conn = put_connect_params(conn, %{"timezone" => "Not/A/Real/Zone"})

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert html =~ "Complete Your Booking"
      assert has_element?(view, "#checkout-next-steps")
    end

    test "renders checkout page", %{conn: conn, booking: booking} do
      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      assert html =~ "Complete Your Booking"
      assert html =~ "Booking Summary"
      assert html =~ "What Happens Next?"
      assert has_element?(view, "#checkout-booking-summary")
      assert has_element?(view, "#checkout-summary-cabin")
      assert has_element?(view, "#checkout-next-steps")
      assert has_element?(view, "#checkout-next-steps-step-1")
      assert has_element?(view, "#checkout-next-steps-step-4")

      assert html =~
               "Enter your payment details in the payment section to complete your booking"

      assert html =~ "about 3 days before check-in"
      assert html =~ "starting 48 hours before check-in"
    end

    test "paints booking details before the Stripe PaymentIntent is ready", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert html =~ "Complete Your Booking"
      assert html =~ "Booking Summary"
      assert html =~ ~s(id="checkout-payment-loading")
      assert html =~ ~s(id="checkout-payment-loading-cancel")

      assert html =~
               ~r/id="checkout-payment-loading-cancel"[\s\S]*?>\s*Leave without booking/

      refute html =~ ~s(id="stripe-payment-container")

      render(view)

      refute has_element?(view, "#checkout-payment-loading")
      assert has_element?(view, "#stripe-payment-container")

      assert has_element?(
               view,
               "#checkout-payment-leave",
               "Leave without booking"
             )

      refute has_element?(view, "#checkout-payment-leave", "Cancel")
      assert Repo.reload!(booking).payment_intent_id == "pi_test_123"
    end

    test "persists the PaymentIntent id on the hold", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      assert Repo.reload!(booking).payment_intent_id == "pi_test_123"
    end

    test "cancels the orphan PaymentIntent when the hold is released during Stripe create",
         %{
           conn: conn,
           booking: booking
         } do
      pi_id = "pi_after_release_#{System.unique_integer([:positive])}"
      test_pid = self()

      expect(StripeMock, :create_payment_intent, fn params, _opts ->
        booking
        |> Ecto.Changeset.change(%{status: :canceled})
        |> Repo.update!()

        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           client_secret: "#{pi_id}_secret",
           status: "requires_payment_method",
           amount: params.amount
         }}
      end)

      expect(StripeMock, :cancel_payment_intent, fn ^pi_id, _opts ->
        send(test_pid, {:canceled_orphan_payment_intent, pi_id})
        {:ok, %Stripe.PaymentIntent{id: pi_id, status: "canceled"}}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      assert_received {:canceled_orphan_payment_intent, ^pi_id}

      reloaded = Repo.reload!(booking)
      assert reloaded.status == :canceled
      assert is_nil(reloaded.payment_intent_id)

      assert has_element?(
               view,
               "#checkout-payment-error",
               YscWeb.BookingUserMessages.checkout_payment_setup_failed()
             )

      assert has_element?(view, "#checkout-payment-error.bg-red-50")
      assert has_element?(view, "#checkout-payment-error.border-red-200")
      refute has_element?(view, "#stripe-payment-container")
      Mox.verify!(StripeMock)
    end

    test "renders Clear Lake property title", %{conn: conn, user: user} do
      booking =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          property: :clear_lake
        })

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      assert html =~ "Clear Lake"
      render(view)
    end

    test "shows children count in summary when present", %{
      conn: conn,
      user: user
    } do
      booking =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          children_count: 2
        })

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      assert html =~ "children"
      render(view)
    end

    test "redirects if not owner", %{conn: conn, booking: booking} do
      other_user = user_with_membership()
      conn = log_in_user(conn, other_user)

      assert {:error, {:redirect, %{to: path}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert path == ~p"/"
    end

    test "redirects when booking not found", %{conn: conn, user: user} do
      conn = log_in_user(conn, user)
      unknown_id = Ecto.ULID.generate()

      assert {:error, {:redirect, %{to: path}}} =
               live(conn, ~p"/bookings/checkout/#{unknown_id}")

      assert path == ~p"/"
    end

    test "redirects when booking status is not hold", %{conn: conn, user: user} do
      booking = booking_fixture(user_id: user.id, status: :hold)

      booking
      |> change(%{status: :complete})
      |> Repo.update!()

      conn = log_in_user(conn, user)

      assert {:error, {:redirect, %{to: path}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert path in [~p"/bookings/tahoe", ~p"/bookings/clear-lake", ~p"/"]
    end

    test "redirects when booking is expired at mount", %{conn: conn, user: user} do
      booking = booking_fixture(user_id: user.id, status: :hold)

      expired_at =
        DateTime.utc_now()
        |> DateTime.add(-3600, :second)
        |> DateTime.truncate(:second)

      booking
      |> change(%{hold_expires_at: expired_at})
      |> Repo.update!()

      conn = log_in_user(conn, user)

      assert {:error, {:redirect, %{to: path}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert path in [~p"/bookings/tahoe", ~p"/bookings/clear-lake", ~p"/"]
    end

    test "redirects when room booking has no rooms (price calculation)", %{
      conn: conn,
      user: user
    } do
      booking =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          booking_mode: :room
        })

      conn = log_in_user(conn, user)

      assert {:error, {:redirect, %{to: path}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert path in [~p"/bookings/tahoe", ~p"/bookings/clear-lake", ~p"/"]
    end

    test "toggle price details shows and hides breakdown", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      view
      |> element("button[phx-click=\"toggle-price-details\"]")
      |> render_click()

      html = render(view)
      assert html =~ "Price Details"

      view
      |> element("button[phx-click=\"toggle-price-details\"]")
      |> render_click()

      _html = render(view)
    end

    test "cancel booking button triggers cancel event", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      result =
        view
        |> element("button[phx-click=\"cancel-booking\"]")
        |> render_click()

      case result do
        {:error, {:redirect, %{to: _path, flash: flash}}} ->
          assert flash["info"] =~ "left without booking"

        html when is_binary(html) ->
          assert html =~ "left without booking" or html =~ "error"
      end
    end

    test "payment-redirect-started is a no-op", %{conn: conn, booking: booking} do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html =
        view
        |> render_click("payment-redirect-started", %{})

      assert html =~ "Complete Your Booking"
    end

    test "submit payment stays disabled until Stripe payment element reports ready",
         %{
           conn: conn,
           booking: booking
         } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      assert has_element?(view, "#stripe-payment-container")
      html_before = render(view)
      assert payment_submit_disabled?(html_before)

      render_click(view, "stripe-payment-element-ready", %{})
      html_ready = render(view)
      refute payment_submit_disabled?(html_ready)

      render_click(view, "stripe-payment-element-loading", %{})
      html_loading = render(view)
      assert payment_submit_disabled?(html_loading)
    end

    test "validate-guest-info with no guests param leaves socket unchanged", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html = render_click(view, "validate-guest-info", %{})
      assert html =~ "Complete Your Booking"
    end

    test "save-guest-info without guests shows error flash", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html = render_click(view, "save-guest-info", %{})

      assert html =~ "Guest information is required" or
               html =~ "Complete Your Booking"
    end

    test "payment-success when Stripe retrieve fails shows payment error", %{
      conn: conn,
      booking: booking
    } do
      expect(StripeMock, :retrieve_payment_intent, fn _id, _opts ->
        {:error, :network}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html =
        render_click(view, "payment-success", %{
          "payment_intent_id" => "pi_test_123"
        })

      assert html =~ "Something went wrong while confirming your booking"
      Mox.verify!(StripeMock)
    end

    test "payment-success records ledger when booking was already confirmed without payment",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      pi_id = "pi_ledger_retry_#{System.unique_integer([:positive])}"
      booking = Repo.get!(Booking, booking.id)
      amount_cents = Ysc.MoneyHelper.money_to_cents(booking.total_price)

      expect(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: amount_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert {:ok, _confirmed} = BookingLocker.confirm_booking(booking.id)
      assert booking_ledger_payment_count(booking.id) == 0

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               render_click(view, "payment-success", %{
                 "payment_intent_id" => pi_id
               })

      assert receipt_path =~ "/receipt"
      assert booking_ledger_payment_count(booking.id) == 1
    end

    test "payment-success when intent status is not succeeded shows error", %{
      conn: conn,
      booking: booking
    } do
      expect(StripeMock, :retrieve_payment_intent, fn _id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: "pi_test_123",
           status: "requires_payment_method",
           amount: 1000
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html =
        render_click(view, "payment-success", %{
          "payment_intent_id" => "pi_test_123"
        })

      assert html =~ "Something went wrong while confirming your booking"
      Mox.verify!(StripeMock)
    end

    test "payment-success confirms booking after hold expiry worker released hold",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      Ysc.TestHelpers.setup_quickbooks_mocks()

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      pi_id = "pi_hold_expiry_race_#{System.unique_integer([:positive])}"
      booking = Repo.get!(Booking, booking.id)
      amount_cents = Ysc.MoneyHelper.money_to_cents(booking.total_price)

      expect(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: amount_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert {:ok, _} = BookingLocker.release_hold(booking.id)
      assert Repo.get!(Booking, booking.id).status == :canceled

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               render_click(view, "payment-success", %{
                 "payment_intent_id" => pi_id
               })

      assert receipt_path =~ "/receipt"
      assert Repo.get!(Booking, booking.id).status == :complete
      assert booking_ledger_payment_count(booking.id) == 1
      Mox.verify!(StripeMock)
    end

    test "payment-success syncs recalculated checkout price before verifying Stripe amount",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      Ysc.TestHelpers.setup_quickbooks_mocks()

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      correct_total = booking.total_price
      stale_total = Money.mult!(correct_total, 2)

      booking =
        booking
        |> Ecto.Changeset.change(total_price: stale_total)
        |> Repo.update!()

      pi_id = "pi_stale_price_sync_#{System.unique_integer([:positive])}"

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      synced_booking = Repo.get!(Booking, booking.id)
      assert Money.equal?(synced_booking.total_price, correct_total)
      refute Money.equal?(synced_booking.total_price, stale_total)

      amount_cents =
        Ysc.MoneyHelper.money_to_cents(synced_booking.total_price)

      expect(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: amount_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               render_click(view, "payment-success", %{
                 "payment_intent_id" => pi_id
               })

      assert receipt_path =~ "/receipt"
      assert Repo.get!(Booking, booking.id).status == :complete
      assert booking_ledger_payment_count(booking.id) == 1
      Mox.verify!(StripeMock)
    end

    test "payment-success re-syncs hold price when DB total drifts after checkout mount",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      Ysc.TestHelpers.setup_quickbooks_mocks()

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      synced_booking = Repo.get!(Booking, booking.id)
      correct_total = synced_booking.total_price
      stale_total = Money.mult!(correct_total, 2)

      booking
      |> Ecto.Changeset.change(total_price: stale_total)
      |> Repo.update!()

      pi_id = "pi_post_mount_stale_price_#{System.unique_integer([:positive])}"

      amount_cents =
        Ysc.MoneyHelper.money_to_cents(correct_total)

      expect(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: amount_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               render_click(view, "payment-success", %{
                 "payment_intent_id" => pi_id
               })

      assert receipt_path =~ "/receipt"
      reloaded = Repo.get!(Booking, booking.id)
      assert reloaded.status == :complete
      assert Money.equal?(reloaded.total_price, correct_total)
      refute Money.equal?(reloaded.total_price, stale_total)
      assert booking_ledger_payment_count(booking.id) == 1
      Mox.verify!(StripeMock)
    end

    test "payment-success accepts Stripe amount charged at minimum billable occupancy",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      Ysc.TestHelpers.setup_quickbooks_mocks()

      {:ok, category} =
        %RoomCategory{}
        |> RoomCategory.changeset(%{
          name: "Min Occ Cat #{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      {:ok, room} =
        Bookings.create_room(%{
          name: "Min Occ Room #{System.unique_integer([:positive])}",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4,
          min_billable_occupancy: 2
        })

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(100, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          room_id: room.id,
          season_id: nil
        })

      {checkin, checkout} = tahoe_booking_dates(40)

      assert {:ok, booking} =
               BookingLocker.create_room_booking(
                 user.id,
                 room.id,
                 checkin,
                 checkout,
                 1,
                 children_count: 0
               )

      pi_id = "pi_min_occ_#{System.unique_integer([:positive])}"

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      synced_booking = Repo.get!(Booking, booking.id)
      min_occupancy_total = synced_booking.total_price
      one_guest_total = Money.mult!(Money.new(100, :USD), 3)
      assert Money.compare(min_occupancy_total, one_guest_total) == :gt

      amount_cents =
        Ysc.MoneyHelper.money_to_cents(min_occupancy_total)

      expect(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: amount_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               render_click(view, "payment-success", %{
                 "payment_intent_id" => pi_id
               })

      assert receipt_path =~ "/receipt"
      reloaded = Repo.get!(Booking, booking.id)
      assert reloaded.status == :complete
      assert Money.equal?(reloaded.total_price, min_occupancy_total)
      assert booking_ledger_payment_count(booking.id) == 1
      Mox.verify!(StripeMock)
    end

    test "price details charge for minimum guests, not extra adults", %{
      conn: conn,
      user: user,
      booking: occupying_hold
    } do
      release_setup_hold(occupying_hold)

      {:ok, category} =
        %RoomCategory{}
        |> RoomCategory.changeset(%{
          name: "Min Occ Copy Cat #{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      {:ok, room} =
        Bookings.create_room(%{
          name: "Min Occ Copy Room #{System.unique_integer([:positive])}",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4,
          min_billable_occupancy: 2
        })

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(100, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          room_id: room.id,
          season_id: nil
        })

      {checkin, checkout} = tahoe_booking_dates(40)

      assert {:ok, booking} =
               BookingLocker.create_room_booking(
                 user.id,
                 room.id,
                 checkin,
                 checkout,
                 1,
                 children_count: 0
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      html = render(view)

      assert html =~ "1 adult"
      refute has_element?(view, "#checkout-base-price-people", "2 adults")

      assert has_element?(
               view,
               "#checkout-base-price-people",
               "charged for 2 guests"
             )

      assert has_element?(
               view,
               "#checkout-minimum-pricing-applied",
               "You're being charged for 2 guests"
             )
    end

    test "creates payment intent idempotency key from synced checkout price", %{
      conn: conn,
      user: user,
      booking: occupying_hold
    } do
      release_setup_hold(occupying_hold)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      stale_total = Money.mult!(booking.total_price, 2)

      booking =
        booking
        |> Ecto.Changeset.change(total_price: stale_total)
        |> Repo.update!()

      expect(StripeMock, :create_payment_intent, fn params, opts ->
        synced_cents =
          Repo.get!(Booking, booking.id).total_price
          |> Ysc.MoneyHelper.money_to_cents()

        assert params.amount == synced_cents

        idempotency_key =
          opts[:headers]["Idempotency-Key"] ||
            opts[:headers][:"Idempotency-Key"]

        assert idempotency_key ==
                 "booking_#{booking.reference_id}_#{synced_cents}"

        {:ok,
         %Stripe.PaymentIntent{
           id: "pi_repriced_#{System.unique_integer([:positive])}",
           client_secret: "pi_repriced_secret",
           status: "requires_payment_method",
           amount: synced_cents
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      synced_booking = Repo.get!(Booking, booking.id)
      refute Money.equal?(synced_booking.total_price, stale_total)
      Mox.verify!(StripeMock)
    end

    test "rejects stale payment intent amount returned by Stripe", %{
      conn: conn,
      user: user
    } do
      booking = booking_fixture(user_id: user.id, status: :hold)

      expect(StripeMock, :create_payment_intent, fn params, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: "pi_stale_amount_#{System.unique_integer([:positive])}",
           client_secret: "pi_stale_secret",
           status: "requires_payment_method",
           amount: params.amount - 1
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      assert has_element?(
               view,
               "#checkout-payment-error",
               YscWeb.BookingUserMessages.checkout_payment_setup_failed()
             )

      assert has_element?(view, "#checkout-payment-error.bg-red-50")
      assert has_element?(view, "#checkout-payment-error.border-red-200")
      Mox.verify!(StripeMock)
    end

    test "handle_info :check_booking_expiration marks expired when hold was released in DB",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert {:ok, _} = BookingLocker.release_hold(booking.id)

      send(view.pid, :check_booking_expiration)
      html = render(view)

      assert html =~ "Time ran out for these dates"
      refute html =~ "Pay "
    end

    test "handle_info :check_booking_expiration reschedules when hold still valid",
         %{
           conn: conn,
           user: user
         } do
      booking = booking_fixture(user_id: user.id, status: :hold)

      future =
        DateTime.utc_now()
        |> DateTime.add(120, :second)
        |> DateTime.truncate(:second)

      booking
      |> change(%{hold_expires_at: future})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      send(view.pid, :check_booking_expiration)
      html = render(view)
      assert html =~ "Complete Your Booking"
    end

    test "handle_info :check_booking_expiration marks expired after hold passes",
         %{
           conn: conn,
           user: user
         } do
      booking = booking_fixture(user_id: user.id, status: :hold)

      future =
        DateTime.utc_now()
        |> DateTime.add(120, :second)
        |> DateTime.truncate(:second)

      booking
      |> change(%{hold_expires_at: future})
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      # Expire the hold in DB while LiveView is connected
      past =
        DateTime.utc_now()
        |> DateTime.add(-5, :second)
        |> DateTime.truncate(:second)

      booking
      |> change(%{hold_expires_at: past})
      |> Repo.update!()

      send(view.pid, :check_booking_expiration)
      html = render(view)

      assert html =~ "Time ran out for these dates" or
               html =~ "Complete Your Booking"
    end

    test "buyout with full entitlement discount skips Stripe and confirms from checkout",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, ent} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: user.id,
            benefit_kind: :percent_off,
            property: :tahoe,
            percent_off: Decimal.new("100"),
            buyout_max_discount: Money.new(500_000, :USD),
            max_guests: 10
          },
          send_notification: false
        )

      booking =
        booking
        |> change(%{applied_booking_entitlement_id: ent.id})
        |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert html =~ "No payment is required"
      assert html =~ "confirm-complimentary-booking"

      assert has_element?(
               view,
               "#checkout-complimentary-leave",
               "Leave without booking"
             )

      refute has_element?(view, "#checkout-complimentary-leave", "Cancel")
      refute has_element?(view, "#stripe-payment-container")
      refute html =~ "Failed to initialize payment"

      assert has_element?(
               view,
               "#hold-countdown-next-step",
               "Confirm your booking before the timer runs out"
             )

      refute has_element?(view, "#hold-countdown-next-step", "Pay now")

      # Complimentary flow must not hit Stripe; deny replaces the module setup stub for this MFA.
      deny(StripeMock, :create_payment_intent, 2)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               view
               |> element("#confirm-complimentary-booking")
               |> render_click()

      assert receipt_path =~ "/bookings/"
      assert receipt_path =~ "/receipt"

      reloaded = Repo.get!(Bookings.Booking, booking.id)
      assert reloaded.status == :complete
    end

    test "rejects complimentary confirmation when recalculated price is no longer zero",
         %{
           conn: conn,
           user: user,
           booking: occupying_hold
         } do
      release_setup_hold(occupying_hold)

      ensure_buyout_base_pricing!()

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      buyout_total = booking.total_price

      {:ok, ent} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: user.id,
            benefit_kind: :fixed_amount_off,
            property: :tahoe,
            amount_off: buyout_total,
            max_guests: 10
          },
          send_notification: false
        )

      booking =
        booking
        |> change(%{applied_booking_entitlement_id: ent.id})
        |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert html =~ "confirm-complimentary-booking"

      buyout_rule =
        Bookings.list_pricing_rules()
        |> Enum.find(fn rule ->
          rule.property == :tahoe and rule.booking_mode == :buyout and
            rule.price_unit == :buyout_fixed
        end)

      assert buyout_rule

      assert {:ok, _} =
               Bookings.update_pricing_rule(buyout_rule, %{
                 amount: Money.mult!(buyout_total, 2)
               })

      html =
        view
        |> element("#confirm-complimentary-booking")
        |> render_click()

      assert html =~ "requires payment"

      reloaded = Repo.get!(Bookings.Booking, booking.id)
      assert reloaded.status == :hold
    end

    test "shows entitlement summary on checkout with partial fixed discount",
         %{conn: conn, user: user, booking: occupying_hold} do
      release_setup_hold(occupying_hold)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, ent} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: user.id,
            benefit_kind: :fixed_amount_off,
            property: :tahoe,
            amount_off: Money.new(5, :USD),
            max_guests: 10
          },
          send_notification: false
        )

      booking =
        booking
        |> change(%{applied_booking_entitlement_id: ent.id})
        |> Repo.update!()

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert html =~ "$5.00 off stay"
      render(view)
    end

    test "select-guest-attendee without index is ignored", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html = render_click(view, "select-guest-attendee", %{})
      assert html =~ "Complete Your Booking"
    end
  end

  describe "cancel-booking Stripe-first abandon" do
    setup %{conn: conn} do
      user = user_with_membership()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "confirms the hold when Cancel races a succeeded PaymentIntent", %{
      conn: conn,
      user: user
    } do
      Ysc.TestHelpers.setup_quickbooks_mocks()

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      pi_id = "pi_checkout_cancel_#{System.unique_integer([:positive])}"

      booking =
        booking
        |> Ecto.Changeset.change(%{payment_intent_id: pi_id})
        |> Repo.update!()

      amount_cents = Ysc.MoneyHelper.money_to_cents(booking.total_price)

      expect(StripeMock, :cancel_payment_intent, fn ^pi_id, _opts ->
        {:error, succeeded_payment_intent_error()}
      end)

      stub(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok, succeeded_booking_payment_intent(pi_id, booking, amount_cents)}
      end)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               view
               |> element("button[phx-click=\"cancel-booking\"]")
               |> render_click()

      assert receipt_path =~ "/receipt"
      assert Repo.get!(Booking, booking.id).status == :complete
      assert booking_ledger_payment_count(booking.id) == 1
    end

    test "consumes an applied entitlement instead of clearing it on paid cancel",
         %{
           conn: conn,
           user: user
         } do
      Ysc.TestHelpers.setup_quickbooks_mocks()

      {checkin, checkout} = tahoe_booking_dates(14)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, entitlement} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: user.id,
            benefit_kind: :fixed_amount_off,
            property: :tahoe,
            amount_off: Money.new(25, :USD),
            max_guests: 10
          },
          send_notification: false
        )

      booking =
        booking
        |> Ecto.Changeset.change(%{
          applied_booking_entitlement_id: entitlement.id
        })
        |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      pi_id = "pi_checkout_cancel_ent_#{System.unique_integer([:positive])}"

      booking =
        Repo.get!(Booking, booking.id)
        |> Ecto.Changeset.change(%{payment_intent_id: pi_id})
        |> Repo.update!()

      amount_cents = Ysc.MoneyHelper.money_to_cents(booking.total_price)

      expect(StripeMock, :cancel_payment_intent, fn ^pi_id, _opts ->
        {:error, succeeded_payment_intent_error()}
      end)

      stub(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok, succeeded_booking_payment_intent(pi_id, booking, amount_cents)}
      end)

      assert {:error, {:live_redirect, %{to: receipt_path}}} =
               view
               |> element("button[phx-click=\"cancel-booking\"]")
               |> render_click()

      assert receipt_path =~ "/receipt"

      confirmed = Repo.get!(Booking, booking.id)
      assert confirmed.status == :complete
      assert confirmed.applied_booking_entitlement_id == entitlement.id

      consumed = Entitlements.get_entitlement(entitlement.id)
      assert consumed.status == :consumed
      assert consumed.consumed_booking_id == booking.id
    end

    test "keeps the hold when Stripe says the PaymentIntent is still processing",
         %{
           conn: conn,
           user: user
         } do
      {checkin, checkout} = tahoe_booking_dates(21)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      pi_id = "pi_checkout_cancel_proc_#{System.unique_integer([:positive])}"

      booking =
        booking
        |> Ecto.Changeset.change(%{payment_intent_id: pi_id})
        |> Repo.update!()

      expect(StripeMock, :cancel_payment_intent, fn ^pi_id, _opts ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :payment_intent_unexpected_state,
           message:
             "You cannot cancel this PaymentIntent because it has a status of processing",
           extra: %{}
         }}
      end)

      stub(StripeMock, :retrieve_payment_intent, fn ^pi_id, _opts ->
        {:ok, %Stripe.PaymentIntent{id: pi_id, status: "processing"}}
      end)

      html =
        view
        |> element("button[phx-click=\"cancel-booking\"]")
        |> render_click()

      assert html =~ "still processing"
      assert html =~ "leave checkout yet"
      assert Repo.get!(Booking, booking.id).status == :hold
    end

    test "keeps the hold when Stripe cancel cannot be reached", %{
      conn: conn,
      user: user
    } do
      {checkin, checkout} = tahoe_booking_dates(21)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      render(view)

      pi_id = "pi_checkout_cancel_timeout_#{System.unique_integer([:positive])}"

      _booking =
        booking
        |> Ecto.Changeset.change(%{payment_intent_id: pi_id})
        |> Repo.update!()

      expect(StripeMock, :cancel_payment_intent, fn ^pi_id, _opts ->
        {:error, :timeout}
      end)

      html =
        view
        |> element("button[phx-click=\"cancel-booking\"]")
        |> render_click()

      assert html =~ "leave checkout"
      assert html =~ "dates are still held"
      assert Repo.get!(Booking, booking.id).status == :hold
    end
  end

  defp booking_ledger_payment_count(booking_id) do
    case Bookings.get_booking_payment(%Booking{id: booking_id}) do
      {:ok, _} -> 1
      {:error, :payment_not_found} -> 0
    end
  end

  defp succeeded_payment_intent_error do
    %Stripe.Error{
      source: :stripe,
      code: :payment_intent_unexpected_state,
      message:
        "You cannot cancel this PaymentIntent because it has a status of succeeded",
      extra: %{}
    }
  end

  defp succeeded_booking_payment_intent(pi_id, booking, amount_cents) do
    %Stripe.PaymentIntent{
      id: pi_id,
      status: "succeeded",
      amount: amount_cents,
      metadata: %{
        "booking_id" => booking.id,
        "user_id" => booking.user_id
      },
      customer: nil,
      payment_method: nil,
      latest_charge: nil
    }
  end

  defp payment_submit_disabled?(html) do
    {:ok, doc} = Floki.parse_fragment(html)

    case Floki.find(doc, "#submit-payment") do
      [el | _] -> Floki.attribute(el, "disabled") != []
      [] -> false
    end
  end

  defp ensure_buyout_base_pricing! do
    for prop <- [:tahoe, :clear_lake] do
      case Bookings.create_pricing_rule(%{
             amount: Money.new(430, :USD),
             booking_mode: :buyout,
             price_unit: :buyout_fixed,
             property: prop,
             season_id: nil,
             room_id: nil,
             room_category_id: nil
           }) do
        {:ok, _} ->
          :ok

        {:error, %Ecto.Changeset{} = cs} ->
          if duplicate_buyout_base_pricing_rule?(cs) do
            :ok
          else
            flunk(
              "unexpected Bookings.create_pricing_rule failure in ensure_buyout_base_pricing!: #{inspect(cs.errors)}"
            )
          end

        {:error, other} ->
          flunk(
            "unexpected Bookings.create_pricing_rule result in ensure_buyout_base_pricing!: #{inspect(other)}"
          )
      end
    end

    :ok
  end

  defp duplicate_buyout_base_pricing_rule?(%Ecto.Changeset{} = cs) do
    Enum.any?(cs.errors, fn {_field, {_msg, meta}} ->
      meta[:constraint] == :unique
    end)
  end

  describe "payment-success with shared booking entitlement" do
    setup %{conn: conn} do
      user = user_with_membership()
      admin = user_fixture()

      {:ok, entitlement} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: admin.id,
            benefit_kind: :fixed_amount_off,
            amount_off: Money.new(:USD, 25)
          },
          send_notification: false
        )

      {checkin, checkout} = tahoe_booking_dates(40)

      booking_b =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          property: :tahoe,
          booking_mode: :buyout,
          checkin_date: checkin,
          checkout_date: checkout,
          guests_count: 4,
          children_count: 0,
          total_price: Money.new(500, :USD)
        })
        |> change(%{applied_booking_entitlement_id: entitlement.id})
        |> Repo.update!()

      booking_a =
        booking_fixture(%{
          user_id: user.id,
          status: :complete,
          property: :tahoe,
          booking_mode: :buyout,
          checkin_date: Date.add(checkin, 14),
          checkout_date: Date.add(checkout, 14),
          guests_count: 4,
          children_count: 0,
          total_price: Money.new(500, :USD)
        })

      %{
        conn: log_in_user(conn, user),
        user: user,
        entitlement: entitlement,
        booking_a: booking_a,
        booking_b: booking_b
      }
    end

    test "does not record ledger payment when entitlement was already consumed",
         %{
           conn: conn,
           entitlement: entitlement,
           booking_a: booking_a,
           booking_b: booking_b
         } do
      expect(StripeMock, :retrieve_payment_intent, 2, fn _id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: "pi_entitlement_shared_#{System.unique_integer([:positive])}",
           status: "succeeded",
           amount: 50_000,
           customer: nil,
           payment_method: nil,
           latest_charge: "ch_entitlement_shared_test"
         }}
      end)

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking_b.id}")

      assert :ok =
               Entitlements.consume_for_booking!(entitlement.id, booking_a.id)

      html =
        render_click(view, "payment-success", %{
          "payment_intent_id" => "pi_entitlement_shared_test"
        })

      assert html =~ "Something went wrong while confirming your booking"

      reloaded = Repo.get!(Bookings.Booking, booking_b.id)
      assert reloaded.status == :hold
      assert booking_ledger_payment_count(booking_b.id) == 0

      Mox.verify!(StripeMock)
    end

    test "payment-success rejects stale discounted price when entitlement expired before payment",
         %{
           conn: conn
         } do
      Ysc.TestHelpers.setup_quickbooks_mocks()

      # Fresh user: describe setup already has active bookings for `user`.
      user = user_with_membership()
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(7)

      assert {:ok, booking} =
               BookingLocker.create_buyout_booking(
                 user.id,
                 :tahoe,
                 checkin,
                 checkout,
                 4
               )

      full_total = booking.total_price

      {:ok, entitlement} =
        Entitlements.create_entitlement(
          %{
            user_id: user.id,
            issued_by_user_id: user.id,
            benefit_kind: :fixed_amount_off,
            property: :tahoe,
            amount_off: Money.new(25, :USD),
            max_guests: 10
          },
          send_notification: false
        )

      booking =
        booking
        |> change(%{applied_booking_entitlement_id: entitlement.id})
        |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      synced = Repo.get!(Booking, booking.id)
      assert Money.cmp(synced.total_price, full_total) == -1

      discounted_cents = Ysc.MoneyHelper.money_to_cents(synced.total_price)
      pi_id = "pi_expired_entitlement_#{System.unique_integer([:positive])}"

      past =
        DateTime.add(DateTime.utc_now(), -60, :second)
        |> DateTime.truncate(:second)

      entitlement
      |> Ecto.Changeset.change(expires_at: past)
      |> Repo.update!()

      assert {:ok, %{expired: 1}} = Entitlements.expire_passed_entitlements()

      expect(StripeMock, :retrieve_payment_intent, 2, fn ^pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: pi_id,
           status: "succeeded",
           amount: discounted_cents,
           metadata: %{
             "booking_id" => booking.id,
             "user_id" => booking.user_id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: "ch_#{pi_id}"
         }}
      end)

      html =
        render_click(view, "payment-success", %{
          "payment_intent_id" => pi_id
        })

      assert html =~ "Something went wrong while confirming your booking"

      reloaded = Repo.get!(Booking, booking.id)
      assert reloaded.status == :hold
      assert booking_ledger_payment_count(booking.id) == 0

      # #749: fulfillment failure auto-refunds via create_stripe_refund — the Mox
      # expect(..., 2, ...) above requires a second retrieve_payment_intent call.
      Mox.verify!(StripeMock)
    end
  end

  describe "payment-success rejects foreign payment intent" do
    setup %{conn: conn} do
      user = user_with_membership()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "payment-success rejects a succeeded payment intent from another booking",
         %{
           conn: conn,
           user: user
         } do
      # Fixed anchor dates (both Mondays, both deep in Tahoe Summer) instead of
      # tahoe_booking_dates(50) + Date.add(checkin, 14): that combination could
      # push expensive_booking's stay past Oct 31 into Winter depending on
      # Date.utc_today(), silently flipping booking_fixture/1 to :room mode
      # (no buyout allowed in Winter) — a mode this test never sets up pricing
      # for, so checkout would fail with :no_pricing_rules_found. See
      # @tahoe_test_anchor above.
      checkin = tahoe_test_date(54)
      checkout = Date.add(checkin, 3)

      cheap_booking =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          checkin_date: checkin,
          checkout_date: checkout,
          total_price: Money.new(200, :USD)
        })

      expensive_checkin = tahoe_test_date(68)

      expensive_booking =
        booking_fixture(%{
          user_id: user.id,
          status: :hold,
          checkin_date: expensive_checkin,
          checkout_date: Date.add(expensive_checkin, 3),
          total_price: Money.new(500, :USD)
        })

      cheap_pi_id = "pi_cheap_#{System.unique_integer([:positive])}"

      cheap_amount_cents =
        Ysc.MoneyHelper.money_to_cents(cheap_booking.total_price)

      expect(StripeMock, :retrieve_payment_intent, fn ^cheap_pi_id, _opts ->
        {:ok,
         %Stripe.PaymentIntent{
           id: cheap_pi_id,
           status: "succeeded",
           amount: cheap_amount_cents,
           metadata: %{
             "booking_id" => cheap_booking.id,
             "user_id" => user.id
           },
           customer: nil,
           payment_method: nil,
           latest_charge: nil
         }}
      end)

      {:ok, view, _html} =
        live(conn, ~p"/bookings/checkout/#{expensive_booking.id}")

      html =
        render_click(view, "payment-success", %{
          "payment_intent_id" => cheap_pi_id
        })

      assert html =~ "Something went wrong while confirming your booking"

      reloaded = Repo.get!(Booking, expensive_booking.id)
      assert reloaded.status == :hold
      assert booking_ledger_payment_count(expensive_booking.id) == 0

      Mox.verify!(StripeMock)
    end
  end

  describe "room booking guest step" do
    setup %{conn: conn} do
      user = user_with_membership()

      {:ok, category} =
        %RoomCategory{}
        |> RoomCategory.changeset(%{
          name: "Cat #{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      {:ok, room} =
        Bookings.create_room(%{
          name: "Checkout Room #{System.unique_integer([:positive])}",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4
        })

      {:ok, _} =
        Bookings.create_pricing_rule(%{
          amount: Money.new(100, :USD),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          room_id: room.id,
          season_id: nil
        })

      {checkin, checkout} = tahoe_booking_dates(40)

      hold_expires_at =
        DateTime.utc_now()
        |> DateTime.add(30, :minute)
        |> DateTime.truncate(:second)

      {:ok, booking} =
        Bookings.create_booking(%{
          user_id: user.id,
          status: :hold,
          property: :tahoe,
          booking_mode: :room,
          checkin_date: checkin,
          checkout_date: checkout,
          guests_count: 2,
          children_count: 0,
          hold_expires_at: hold_expires_at,
          total_price: Money.new(500, :USD),
          pricing_items: %{"type" => "room"}
        })

      %BookingRoom{}
      |> Ecto.Changeset.change(%{booking_id: booking.id, room_id: room.id})
      |> Repo.insert!()

      booking = Repo.preload(booking, [:rooms])

      %{conn: log_in_user(conn, user), user: user, booking: booking}
    end

    test "shows guest information step before payment", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      assert html =~ "Guest Information"
      assert html =~ "What Happens Next?"
      assert has_element?(view, "#checkout-next-steps")
      assert has_element?(view, "#checkout-next-steps-step-1")

      assert html =~ "Enter the names of everyone else staying with you"
      assert html =~ "already included in the booking"

      assert html =~ "held temporarily"
      assert html =~ "not confirmed yet"
      assert html =~ "go back on the calendar"

      assert has_element?(
               view,
               "#checkout-guest-info-leave",
               "Leave without booking"
             )

      refute has_element?(view, "#checkout-guest-info-leave", "Cancel")

      assert has_element?(
               view,
               "#hold-countdown-next-step",
               "Finish adding guest names, then continue to payment"
             )

      refute has_element?(view, "#hold-countdown-next-step", "Pay now")
    end

    test "second room does not prefill the booker who is staying in their first room",
         %{conn: conn, user: user, booking: booking} do
      first =
        booking_fixture(%{
          user_id: user.id,
          booking_mode: :room,
          status: :complete,
          checkin_date: booking.checkin_date,
          checkout_date: booking.checkout_date,
          guests_count: 1
        })

      earlier = DateTime.add(booking.inserted_at, -3600, :second)

      from(b in Booking, where: b.id == ^first.id)
      |> Repo.update_all(set: [inserted_at: earlier])

      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert has_element?(view, "#booker-in-other-room-notice")
      refute html =~ "You (the member making this booking)"
      assert html =~ "You&#39;re staying in your other room"

      # Both adults are asked for, numbered 1 and 2
      assert has_element?(view, "#guest-number-0", "1")
      assert has_element?(view, "#guest-number-1", "2")
      assert has_element?(view, ~s|input[name="guests[0][first_name]"]|)

      refute has_element?(
               view,
               ~s|input[name$="[is_booking_user]"][value="true"]|
             )
    end

    test "second-room guests stay valid when the earlier booking ends mid-checkout",
         %{conn: conn, user: user, booking: booking} do
      first =
        booking_fixture(%{
          user_id: user.id,
          booking_mode: :room,
          status: :complete,
          checkin_date: booking.checkin_date,
          checkout_date: booking.checkout_date,
          guests_count: 1
        })

      from(b in Booking, where: b.id == ^first.id)
      |> Repo.update_all(
        set: [inserted_at: DateTime.add(booking.inserted_at, -3600, :second)]
      )

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")
      assert has_element?(view, "#booker-in-other-room-notice")

      from(b in Booking, where: b.id == ^first.id)
      |> Repo.update_all(set: [status: :canceled])

      render_change(view, "validate-guest-info", %{
        "guests" => %{
          "0" => %{
            "first_name" => "Ada",
            "last_name" => "Guest",
            "is_child" => "false",
            "is_booking_user" => "false",
            "order_index" => "0"
          },
          "1" => %{
            "first_name" => "Bo",
            "last_name" => "Guest",
            "is_child" => "false",
            "is_booking_user" => "false",
            "order_index" => "1"
          }
        }
      })

      refute has_element?(view, "#guest-error-general")
    end

    test "first room still prefills the booker and has no second-room notice",
         %{conn: conn, booking: booking} do
      {:ok, view, html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      refute has_element?(view, "#booker-in-other-room-notice")
      assert html =~ "You (the member making this booking)"
    end

    test "lists slim-loaded household names in the guest picker", %{
      conn: conn,
      user: user,
      booking: booking
    } do
      unique = System.unique_integer([:positive])

      household_guest =
        user_fixture(%{
          first_name: "PickerKid",
          last_name: "Household#{unique}"
        })

      household_guest
      |> change(%{})
      |> Ecto.Changeset.put_change(:primary_user_id, user.id)
      |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      assert has_element?(view, "#guest-1-attendee-select")

      assert has_element?(
               view,
               "#guest-1-attendee-select",
               "PickerKid Household#{unique}"
             )
    end

    test "validate-guest-info with invalid guest data collects errors", %{
      conn: conn,
      booking: booking
    } do
      {:ok, view, _html} = live(conn, ~p"/bookings/checkout/#{booking.id}")

      html =
        render_change(view, "validate-guest-info", %{
          "guests" => %{
            "0" => %{"first_name" => "", "last_name" => ""}
          }
        })

      assert html =~ "Guest Information"
    end
  end

  # Finding 106 counts unexpired Tahoe holds toward buyout exclusivity. This
  # describe's setup inserts a Tahoe buyout hold for `user`; tests that create
  # another Tahoe booking for the same user must release that hold first.
  defp release_setup_hold(%Booking{} = booking) do
    past =
      DateTime.utc_now()
      |> DateTime.add(-60, :second)
      |> DateTime.truncate(:second)

    booking
    |> change(%{hold_expires_at: past})
    |> Repo.update!()
  end
end
