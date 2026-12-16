defmodule YscWeb.PaymentSuccessLiveTest do
  @moduledoc """
  Tests for PaymentSuccessLive.

  This LiveView handles Stripe payment redirects for external payment methods.
  It processes success and failure callbacks, retrieves payment intents from Stripe,
  and redirects to appropriate pages based on payment status and metadata.

  ## Test Coverage

  - Mount scenarios (authenticated, unauthenticated)
  - Successful payments (booking, ticket order)
  - Failed/canceled payments
  - Payment intent extraction (different formats)
  - Error handling (missing parameters)
  - Security: unauthorized access attempts
  """
  use YscWeb.ConnCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures
  import Ecto.Query

  alias Ysc.Repo
  alias Ysc.Tickets

  describe "mount/3 - authentication" do
    test "redirects unauthenticated users to home with error", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/payment/success?redirect_status=succeeded")

      assert flash["error"] == "You must be signed in to view this page."
    end
  end

  describe "mount/3 - successful payment with booking" do
    setup %{conn: conn} do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})
      conn = log_in_user(conn, user)

      %{
        conn: conn,
        user: user,
        booking: booking
      }
    end

    test "redirects to booking receipt with confetti", %{
      conn: conn,
      booking: booking
    } do
      payment_intent_id = "pi_test_123"
      client_module = stripe_client_module(%{"booking_id" => booking.id})
      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        assert {:ok, view, _html} =
                 live(
                   conn,
                   ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
                 )

        {redirect_path, _flash} = assert_redirect(view, 2_000)

        assert redirect_path == "/bookings/#{booking.id}/receipt?confetti=true"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "extracts payment intent from client secret format", %{
      conn: conn,
      booking: booking
    } do
      payment_intent_id = "pi_test_456"
      client_secret = "#{payment_intent_id}_secret_abc123"
      client_module = stripe_client_module(%{"booking_id" => booking.id})
      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        assert {:ok, view, _html} =
                 live(
                   conn,
                   ~p"/payment/success?redirect_status=succeeded&payment_intent_client_secret=#{client_secret}"
                 )

        {redirect_path, _flash} = assert_redirect(view, 2_000)

        assert redirect_path == "/bookings/#{booking.id}/receipt?confetti=true"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end
  end

  describe "mount/3 - successful payment with ticket order" do
    setup %{conn: conn} do
      Ysc.Ledgers.ensure_basic_accounts()

      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Payment success event #{System.unique_integer()}",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
        end)

      cancel_timeout_jobs_for_order!(order.id)

      order =
        order
        |> Ecto.Changeset.change(
          expires_at:
            DateTime.utc_now()
            |> DateTime.add(1, :hour)
            |> DateTime.truncate(:second)
        )
        |> Repo.update!()

      %{
        conn: log_in_user(conn, user),
        user: user,
        event: event,
        order: order
      }
    end

    test "redirects to order confirmation with confetti", %{
      conn: conn,
      user: user,
      order: order
    } do
      payment_intent_id = "pi_ticket_success_#{order.id}"

      client_module =
        stripe_client_module(
          %{"ticket_order_id" => order.id, "user_id" => user.id},
          amount_cents: 5000
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        assert {:ok, view, _html} =
                 live(
                   conn,
                   ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
                 )

        {redirect_path, _flash} = assert_redirect(view, 2_000)

        assert redirect_path ==
                 "/orders/#{order.id}/confirmation?confetti=true"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "completes pending ticket order after redirect payment", %{
      conn: conn,
      user: user,
      order: order
    } do
      payment_intent_id = "pi_ticket_complete_#{order.id}"
      pending_order = Repo.get!(Ysc.Tickets.TicketOrder, order.id)
      assert pending_order.status == :pending

      client_module =
        stripe_client_module(
          %{"ticket_order_id" => order.id, "user_id" => user.id},
          amount_cents: 5000
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        assert {:ok, view, _html} =
                 live(
                   conn,
                   ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
                 )

        assert_redirect(view, 2_000)

        completed = Repo.get!(Ysc.Tickets.TicketOrder, order.id)
        assert completed.status == :completed
        assert completed.payment_id

        assert Enum.all?(
                 Repo.all(
                   from t in Ysc.Events.Ticket,
                     where: t.ticket_order_id == ^order.id
                 ),
                 &(&1.status == :confirmed)
               )
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "keeps attendee details saved before the redirect payment", %{
      conn: conn,
      user: user,
      order: order
    } do
      ticket = hd(Repo.preload(order, :tickets).tickets)

      {:ok, [saved]} =
        Ysc.Events.create_ticket_details([
          %{
            ticket_id: ticket.id,
            answers: %{
              "q1" => %{
                "label" => "Dietary restrictions",
                "type" => "text",
                "position" => 0,
                "value" => "Peanut allergy"
              }
            },
            identity: false
          }
        ])

      payment_intent_id = "pi_ticket_attendee_#{order.id}"

      client_module =
        stripe_client_module(
          %{"ticket_order_id" => order.id, "user_id" => user.id},
          amount_cents: 5000
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        assert {:ok, view, _html} =
                 live(
                   conn,
                   ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
                 )

        assert_redirect(view, 2_000)

        kept = Ysc.Events.get_ticket_detail_for_ticket(ticket.id)
        assert kept.id == saved.id
        assert kept.answers["q1"]["value"] == "Peanut allergy"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "refunds a captured redirect payment when the tier price changed after checkout",
         %{
           conn: conn,
           user: user,
           order: order
         } do
      order = Tickets.get_ticket_order(order.id)
      [%{ticket_tier: tier} | _] = order.tickets
      stale_amount_cents = Ysc.MoneyHelper.money_to_cents(order.total_amount)

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier, %{price: Money.new(99, :USD)})

      payment_intent_id = "pi_ticket_reprice_#{order.id}"

      client_module =
        stripe_client_module(
          %{"ticket_order_id" => order.id, "user_id" => user.id},
          amount_cents: stale_amount_cents,
          latest_charge: "ch_ticket_reprice_#{order.id}",
          notify: self()
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        {:ok, view, _html} =
          live(
            conn,
            ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
          )

        {_path, flash} = assert_redirect(view, 2_000)

        assert_received {:refund_retrieve, ^payment_intent_id}

        assert flash["error"] =~
                 "couldn't load your confirmation"

        reloaded = Tickets.get_ticket_order(order.id)
        assert reloaded.status == :cancelled
        assert reloaded.cancellation_reason == "Payment amount mismatch"
        assert Enum.all?(reloaded.tickets, &(&1.status == :cancelled))
        refute Enum.any?(reloaded.tickets, &(&1.status == :confirmed))
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end
  end

  describe "mount/3 - security and authorization" do
    test "prevents access to other user's booking", %{conn: conn} do
      Logger.put_module_level(YscWeb.PaymentSuccessLive, :none)

      user1 = user_fixture()
      user2 = user_fixture()
      booking = booking_fixture(%{user_id: user2.id})

      payment_intent_id = "pi_test_unauthorized"
      client_module = stripe_client_module(%{"booking_id" => booking.id})
      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        {:ok, view, _html} =
          conn
          |> log_in_user(user1)
          |> live(
            ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
          )

        {_path, flash} = assert_redirect(view, 2_000)

        assert flash["error"] =~
                 "Your payment went through, but we couldn't load your confirmation"

        assert flash["error"] =~
                 Ysc.EmailConfig.contact_email()
      after
        Logger.put_module_level(YscWeb.PaymentSuccessLive, :error)
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "prevents redirect to another user's ticket order", %{conn: conn} do
      Logger.put_module_level(YscWeb.PaymentSuccessLive, :none)

      owner =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Unauthorized ticket order event",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Tickets.create_ticket_order(owner.id, event.id, %{tier.id => 1})

      payment_intent_id = "pi_ticket_unauthorized_#{order.id}"
      client_module = stripe_client_module(%{"ticket_order_id" => order.id})
      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        {:ok, view, _html} =
          conn
          |> log_in_user(user_fixture())
          |> live(
            ~p"/payment/success?redirect_status=succeeded&payment_intent=#{payment_intent_id}"
          )

        {_path, flash} = assert_redirect(view, 2_000)

        assert flash["error"] =~
                 "Your payment went through, but we couldn't load your confirmation"

        assert flash["error"] =~
                 Ysc.EmailConfig.contact_email()
      after
        Logger.put_module_level(YscWeb.PaymentSuccessLive, :error)
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end
  end

  describe "mount/3 - failed and canceled payments" do
    setup %{conn: conn} do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})
      conn = log_in_user(conn, user)

      %{conn: conn, user: user, booking: booking}
    end

    test "redirects to booking checkout on failed payment", %{
      conn: conn,
      booking: booking
    } do
      payment_intent_id = "pi_test_failed"

      client_module =
        stripe_client_module(%{"booking_id" => booking.id}, status: "failed")

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          live(
            conn,
            ~p"/payment/success?redirect_status=failed&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert conn.request_path == "/bookings/checkout/#{booking.id}"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Payment failed"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "dates are still held"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "info@ysc.org"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "redirects to booking checkout on canceled payment", %{
      conn: conn,
      booking: booking
    } do
      payment_intent_id = "pi_test_canceled"

      client_module =
        stripe_client_module(%{"booking_id" => booking.id}, status: "canceled")

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          live(
            conn,
            ~p"/payment/success?redirect_status=canceled&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert conn.request_path == "/bookings/checkout/#{booking.id}"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "Payment was canceled"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "dates are still held"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "from this page"
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "redirects to event page on failed ticket order payment", %{conn: conn} do
      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Failed payment event #{System.unique_integer()}",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
        end)

      cancel_timeout_jobs_for_order!(order.id)

      payment_intent_id = "pi_ticket_failed_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      client_module =
        stripe_client_module(%{"ticket_order_id" => order.id},
          status: "requires_payment_method",
          notify: self()
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          conn
          |> log_in_user(user)
          |> live(
            ~p"/payment/success?redirect_status=failed&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert_received {:cancel_payment_intent, ^payment_intent_id}
        assert conn.request_path == "/events/#{event.id}"
        assert conn.query_params["payment_failed"] == "1"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Payment failed"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "info@ysc.org"
        refute Phoenix.Flash.get(conn.assigns.flash, :error) =~ "still held"
        assert Repo.get!(Ysc.Tickets.TicketOrder, order.id).status == :cancelled
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "redirects to event page on canceled ticket order payment without saying dates are held",
         %{conn: conn} do
      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Canceled payment event #{System.unique_integer()}",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
        end)

      cancel_timeout_jobs_for_order!(order.id)

      payment_intent_id = "pi_ticket_canceled_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      client_module =
        stripe_client_module(%{"ticket_order_id" => order.id},
          status: "requires_payment_method",
          notify: self()
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          conn
          |> log_in_user(user)
          |> live(
            ~p"/payment/success?redirect_status=canceled&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert_received {:cancel_payment_intent, ^payment_intent_id}
        assert conn.request_path == "/events/#{event.id}"
        assert conn.query_params["payment_canceled"] == "1"
        refute Map.has_key?(conn.query_params, "payment_failed")

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "Payment was canceled"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
                 "when you're ready"

        refute Phoenix.Flash.get(conn.assigns.flash, :error) =~ "still held"
        refute Phoenix.Flash.get(conn.assigns.flash, :error) =~ "from this page"
        assert Repo.get!(Ysc.Tickets.TicketOrder, order.id).status == :cancelled
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "keeps the ticket order pending when failure redirect hits a processing PaymentIntent",
         %{conn: conn} do
      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Processing payment event #{System.unique_integer()}",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
        end)

      cancel_timeout_jobs_for_order!(order.id)

      payment_intent_id = "pi_ticket_processing_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      client_module =
        stripe_client_module(%{"ticket_order_id" => order.id},
          status: "processing"
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          conn
          |> log_in_user(user)
          |> live(
            ~p"/payment/success?redirect_status=failed&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert conn.request_path == "/events/#{event.id}"
        refute Map.has_key?(conn.query_params, "payment_failed")

        assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
                 "still processing"

        assert Repo.get!(Ysc.Tickets.TicketOrder, order.id).status == :pending
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end

    test "redirects to order confirmation when failure redirect finds a succeeded PaymentIntent",
         %{conn: conn} do
      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      {:ok, event} =
        Ysc.Events.create_event(%{
          title: "Succeeded-on-failure event #{System.unique_integer()}",
          description: "Test",
          state: :published,
          organizer_id: user_fixture().id,
          start_date: DateTime.add(DateTime.utc_now(), 30, :day),
          max_attendees: 100,
          published_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
        end)

      cancel_timeout_jobs_for_order!(order.id)

      payment_intent_id = "pi_ticket_failed_succeeded_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      client_module =
        stripe_client_module(
          %{"ticket_order_id" => order.id, "user_id" => user.id},
          status: "succeeded",
          amount_cents: 5000
        )

      original_client = Application.get_env(:ysc, :stripe_client)
      Application.put_env(:ysc, :stripe_client, client_module)

      try do
        redirect =
          conn
          |> log_in_user(user)
          |> live(
            ~p"/payment/success?redirect_status=failed&payment_intent=#{payment_intent_id}"
          )

        {:ok, conn} = follow_redirect(redirect, conn)

        assert conn.request_path == "/orders/#{order.id}/confirmation"
        assert conn.query_params["confetti"] == "true"

        assert Repo.get!(Ysc.Tickets.TicketOrder, order.id).status ==
                 :completed
      after
        Application.put_env(:ysc, :stripe_client, original_client)
      end
    end
  end

  describe "retrying until Stripe has the payment intent metadata" do
    setup %{conn: conn} do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})
      original_client = Application.get_env(:ysc, :stripe_client)

      original_delay =
        Application.get_env(:ysc, :payment_success_retry_delay_ms)

      on_exit(fn ->
        Application.put_env(:ysc, :stripe_client, original_client)

        Application.put_env(
          :ysc,
          :payment_success_retry_delay_ms,
          original_delay
        )
      end)

      %{conn: log_in_user(conn, user), booking: booking}
    end

    test "mount returns before the first Stripe lookup finishes", %{
      conn: conn,
      booking: booking
    } do
      Application.put_env(
        :ysc,
        :stripe_client,
        gated_stripe_client(10_000, %{"booking_id" => booking.id})
      )

      started = System.monotonic_time(:millisecond)

      assert {:ok, view, _html} =
               live(
                 conn,
                 ~p"/payment/success?redirect_status=succeeded&payment_intent=pi_slow_first"
               )

      assert System.monotonic_time(:millisecond) - started < 1_000

      # Only now let the (still pending) Stripe lookup finish.
      send(view.pid, :release_stripe)

      assert_redirect(
        view,
        "/bookings/#{booking.id}/receipt?confetti=true",
        5_000
      )
    end

    test "mount returns without waiting out the retry delay", %{conn: conn} do
      Application.put_env(
        :ysc,
        :stripe_client,
        sequenced_stripe_client([%{}, %{}, %{}, %{}, %{}])
      )

      Application.put_env(:ysc, :payment_success_retry_delay_ms, 60_000)

      started = System.monotonic_time(:millisecond)

      assert {:ok, view, _html} =
               live(
                 conn,
                 ~p"/payment/success?redirect_status=succeeded&payment_intent=pi_slow"
               )

      assert System.monotonic_time(:millisecond) - started < 2_000
      # The LiveView process is free to answer while it waits for the retry.
      assert render(view) =~ "Processing your payment"
    end

    test "redirects once the metadata shows up on a later attempt", %{
      conn: conn,
      booking: booking
    } do
      Application.put_env(
        :ysc,
        :stripe_client,
        sequenced_stripe_client([%{}, %{}, %{"booking_id" => booking.id}])
      )

      Application.put_env(:ysc, :payment_success_retry_delay_ms, 5)

      assert {:ok, view, _html} =
               live(
                 conn,
                 ~p"/payment/success?redirect_status=succeeded&payment_intent=pi_late"
               )

      assert_redirect(
        view,
        "/bookings/#{booking.id}/receipt?confetti=true",
        2_000
      )
    end

    test "redirects home right after the last attempt without another wait", %{
      conn: conn
    } do
      Application.put_env(
        :ysc,
        :stripe_client,
        sequenced_stripe_client([%{}])
      )

      Application.put_env(:ysc, :payment_success_retry_delay_ms, 60_000)

      assert {:ok, view, _html} =
               live(
                 conn,
                 ~p"/payment/success?redirect_status=succeeded&payment_intent=pi_last"
               )

      start_time = System.monotonic_time(:millisecond)

      # Attempts 1-3 are retried; attempt 4 is the fifth and final lookup.
      for attempt <- 1..3 do
        send(view.pid, {:attempt_success_redirect, start_time, attempt})
        assert render(view) =~ "Processing your payment"
      end

      send(view.pid, {:attempt_success_redirect, start_time, 4})

      {path, flash} = assert_redirect(view, 1_000)
      assert path == "/"
      assert flash["error"] =~ "Your payment went through"
    end

    test "gives up after the retry budget and sends the member home", %{
      conn: conn
    } do
      Application.put_env(
        :ysc,
        :stripe_client,
        sequenced_stripe_client([%{}])
      )

      Application.put_env(:ysc, :payment_success_retry_delay_ms, 0)

      assert {:ok, view, _html} =
               live(
                 conn,
                 ~p"/payment/success?redirect_status=succeeded&payment_intent=pi_never"
               )

      {path, flash} = assert_redirect(view, 2_000)
      assert path == "/"
      assert flash["error"] =~ "Your payment went through"
    end
  end

  describe "mount/3 - error handling" do
    test "handles missing payment intent parameter", %{conn: conn} do
      user = user_fixture()

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               conn
               |> log_in_user(user)
               |> live(~p"/payment/success?redirect_status=succeeded")

      assert flash["error"] =~ "We couldn't confirm your payment from this link"
    end

    test "handles missing redirect_status parameter", %{conn: conn} do
      user = user_fixture()

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               conn
               |> log_in_user(user)
               |> live(~p"/payment/success?payment_intent=pi_test")

      assert flash["error"] =~
               "We couldn't confirm your payment from this link. Click your name in the top-right corner and open My Bookings & Payments"
    end
  end

  describe "render/1" do
    test "renders processing message while payment redirect is pending" do
      user = user_fixture()

      assigns = %{
        current_user: user,
        flash: %{},
        live_action: nil,
        processing_payment?: true
      }

      html = YscWeb.PaymentSuccessLive.render(assigns)
      html_string = Phoenix.HTML.Safe.to_iodata(html) |> IO.iodata_to_binary()

      assert html_string =~ "Processing your payment"
    end
  end

  defp cancel_timeout_jobs_for_order!(ticket_order_id) do
    import Ecto.Query

    from(j in Oban.Job,
      where: j.worker == "Ysc.Tickets.TimeoutWorker",
      where: fragment("?->>'ticket_order_id' = ?", j.args, ^ticket_order_id),
      where: j.state in ["available", "scheduled", "retryable"]
    )
    |> Repo.delete_all()
  end

  # A Stripe client whose lookup blocks until the LiveView process receives
  # `:release_stripe` (or `timeout_ms` passes), then returns `metadata`.
  defp gated_stripe_client(timeout_ms, metadata) do
    unique = System.unique_integer([:positive])
    module_name = Module.concat(__MODULE__, :"GatedStripeClient#{unique}")

    Module.create(
      module_name,
      quote do
        def retrieve_payment_intent(_id, _params) do
          receive do
            :release_stripe -> :ok
          after
            unquote(timeout_ms) -> :ok
          end

          {:ok,
           %{metadata: unquote(Macro.escape(metadata)), status: "succeeded"}}
        end
      end,
      Macro.Env.location(__ENV__)
    )

    module_name
  end

  # A Stripe client whose `retrieve_payment_intent/2` returns the given metadata
  # maps in order (the last one repeats), counting calls in an Agent.
  defp sequenced_stripe_client(metadata_sequence) do
    {:ok, agent} = Agent.start_link(fn -> metadata_sequence end)
    unique = System.unique_integer([:positive])
    module_name = Module.concat(__MODULE__, :"SequencedStripeClient#{unique}")

    Module.create(
      module_name,
      quote do
        def retrieve_payment_intent(_id, _params) do
          metadata =
            Agent.get_and_update(unquote(agent), fn
              [last] -> {last, [last]}
              [head | rest] -> {head, rest}
            end)

          {:ok, %{metadata: metadata, status: "succeeded"}}
        end
      end,
      Macro.Env.location(__ENV__)
    )

    module_name
  end

  defp stripe_client_module(metadata, opts \\ []) do
    status = Keyword.get(opts, :status, "succeeded")
    amount_cents = Keyword.get(opts, :amount_cents)
    latest_charge = Keyword.get(opts, :latest_charge)
    unique = System.unique_integer([:positive])

    notify_name =
      if Keyword.get(opts, :notify) do
        name = :"payment_success_stripe_cancel_#{unique}"
        Process.register(self(), name)
        name
      end

    module_name = Module.concat(__MODULE__, :"StripeClient#{unique}")

    Module.create(
      module_name,
      quote do
        @behaviour Ysc.StripeBehaviour
        @metadata unquote(Macro.escape(metadata))
        @status unquote(status)
        @amount_cents unquote(amount_cents)
        @latest_charge unquote(latest_charge)
        @notify unquote(notify_name)

        def create_payment_intent(_params, _opts),
          do: {:error, :not_implemented}

        def cancel_payment_intent(id, _opts) do
          if @notify do
            send(@notify, {:cancel_payment_intent, id})
          end

          if @status in [
               "succeeded",
               "processing",
               "requires_action",
               "requires_confirmation"
             ] do
            {:error,
             %Stripe.Error{
               source: :stripe,
               code: :payment_intent_unexpected_state,
               message: "cannot cancel",
               extra: %{}
             }}
          else
            {:ok,
             %Stripe.PaymentIntent{
               id: id,
               metadata: @metadata,
               status: "canceled"
             }}
          end
        end

        def create_customer(_params), do: {:error, :not_implemented}
        def update_customer(_id, _params), do: {:error, :not_implemented}
        def retrieve_payment_method(_id), do: {:error, :not_implemented}

        def retrieve_payment_intent(id, opts) do
          if @notify && opts == %{expand: ["latest_charge"]} do
            send(@notify, {:refund_retrieve, id})
          end

          payment_intent = %Stripe.PaymentIntent{
            id: id,
            metadata: @metadata,
            status: @status
          }

          payment_intent =
            case @amount_cents do
              nil -> payment_intent
              amount -> %{payment_intent | amount: amount}
            end

          payment_intent =
            case @latest_charge do
              nil -> payment_intent
              charge -> %{payment_intent | latest_charge: charge}
            end

          {:ok, payment_intent}
        end
      end,
      Macro.Env.location(__ENV__)
    )

    module_name
  end
end
