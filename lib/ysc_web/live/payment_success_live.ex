defmodule YscWeb.PaymentSuccessLive do
  @moduledoc """
  LiveView for handling Stripe payment redirects from external payment methods
  (like Amazon Pay, CashApp, etc.) and redirecting to the appropriate page.

  Handles both successful and failed payments:
  - Successful payments: Redirects to booking receipt or order confirmation page with confetti
  - Failed payments: Redirects to booking checkout or event page with error message

  ## Retry Configuration

  The LiveView retries fetching payment intent metadata with configurable delays:

  - `:payment_success_retry_delay_ms` - Delay between retries in milliseconds (default: 500)
  - `:payment_success_total_timeout_ms` - Total timeout for all retries in milliseconds (default: 10,000)

  Example configuration for tests (disable delays for speed):

      config :ysc,
        payment_success_retry_delay_ms: 0,
        payment_success_total_timeout_ms: 1_000
  """
  use YscWeb, :live_view

  alias Ysc.Bookings
  alias Ysc.Tickets
  alias Ysc.Tickets.StripeService
  alias Ysc.Repo
  alias YscWeb.BookingUserMessages
  import Ecto.Query
  require Ysc.Logging

  # Retry configuration - configurable for test environments
  @max_retries 5

  defp retry_delay_ms do
    Application.get_env(:ysc, :payment_success_retry_delay_ms, 500)
  end

  defp total_timeout_ms do
    Application.get_env(:ysc, :payment_success_total_timeout_ms, 10_000)
  end

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_user

    if is_nil(user) do
      {:ok,
       socket
       |> YscWeb.Flash.put_toast(
         :error,
         "You must be signed in to view this page.",
         title: "Payment"
       )
       |> redirect(to: ~p"/")}
    else
      redirect_status = Map.get(params, "redirect_status")
      payment_intent_id = extract_payment_intent_id(params)

      socket =
        socket
        |> assign(:redirect_status, redirect_status)
        |> assign(:payment_intent_id, payment_intent_id)
        |> assign(:processing_payment?, true)

      cond do
        is_nil(redirect_status) ->
          {:ok,
           socket
           |> YscWeb.Flash.put_toast(
             :error,
             "We couldn't confirm your payment from this link. Click your name in the top-right corner and open My Bookings & Payments, or check your email for a confirmation. If you were charged, email #{Ysc.EmailConfig.contact_email()} with the date and amount.",
             title: "Payment"
           )
           |> redirect(to: ~p"/")}

        redirect_status == "succeeded" and is_nil(payment_intent_id) ->
          {:ok,
           socket
           |> YscWeb.Flash.put_toast(
             :error,
             "We couldn't confirm your payment from this link. If you were charged, check your email for a receipt or contact us at #{Ysc.EmailConfig.contact_email()} with the date and amount. Otherwise, try checking out again.",
             title: "Payment"
           )
           |> redirect(to: ~p"/")}

        redirect_status in ["failed", "canceled"] and is_nil(payment_intent_id) ->
          failure_message = get_failure_message(redirect_status)

          {:ok,
           socket
           |> YscWeb.Flash.put_toast(:error, failure_message, title: "Payment")
           |> redirect(to: ~p"/")}

        true ->
          if connected?(socket) do
            process_payment_redirect(
              socket,
              user,
              redirect_status,
              payment_intent_id
            )
          else
            {:ok, socket}
          end
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-8 lg:py-10 max-w-(--breakpoint-xl) mx-auto px-4">
      <div class="text-center">
        <.async_section_loader
          id="payment-processing"
          label="Processing your payment…"
          class="py-12"
        />
        <p class="text-sm text-zinc-500">
          This only takes a moment. Please keep this page open.
        </p>
      </div>
    </div>
    """
  end

  @impl true
  def handle_info({:attempt_success_redirect, start_time, attempt}, socket) do
    {:noreply,
     attempt_success_redirect(
       socket,
       socket.assigns.current_user,
       socket.assigns.payment_intent_id,
       start_time,
       attempt
     )}
  end

  ## Private Functions

  defp process_payment_redirect(
         socket,
         user,
         redirect_status,
         payment_intent_id
       ) do
    cond do
      redirect_status == "succeeded" ->
        # Even the first Stripe lookup runs outside `mount/3`, so the LiveView
        # joins immediately and the loader shows while Stripe is consulted.
        send(
          self(),
          {:attempt_success_redirect, System.monotonic_time(:millisecond), 0}
        )

        {:ok, socket}

      redirect_status in ["failed", "canceled"] ->
        case redirect_to_failure_page(payment_intent_id, user, redirect_status) do
          {:ok, redirect_path} ->
            {:ok,
             socket
             |> YscWeb.Flash.put_toast(
               :error,
               get_failure_message(
                 redirect_status,
                 failure_context(redirect_path)
               ),
               title: "Payment"
             )
             |> redirect(to: redirect_path)}

          {:fulfilled, redirect_path} ->
            {:ok, redirect(socket, to: redirect_path)}

          {:in_progress, redirect_path} ->
            {:ok,
             socket
             |> YscWeb.Flash.put_toast(
               :info,
               "Your payment is still processing. If you were charged, your tickets will appear shortly. Please don't pay again.",
               title: "Payment"
             )
             |> redirect(to: redirect_path)}

          {:error, reason} ->
            Ysc.Logging.error("Failed to redirect from payment failure",
              payment_intent_id: payment_intent_id,
              user_id: user.id,
              redirect_status: redirect_status,
              error: reason
            )

            {:ok,
             socket
             |> YscWeb.Flash.put_toast(
               :error,
               get_failure_message(redirect_status),
               title: "Payment"
             )
             |> redirect(to: ~p"/")}
        end

      true ->
        {:ok,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "We couldn't confirm your payment from this link. Click your name in the top-right corner and open My Bookings & Payments, or check your email for a confirmation. If you were charged, email #{Ysc.EmailConfig.contact_email()} with the date and amount.",
           title: "Payment"
         )
         |> redirect(to: ~p"/")}
    end
  end

  defp extract_payment_intent_id(params) do
    # Payment intent can come in different formats:
    # 1. payment_intent=pi_xxx
    # 2. payment_intent_client_secret=pi_xxx_secret_yyy
    cond do
      payment_intent = Map.get(params, "payment_intent") ->
        payment_intent

      client_secret = Map.get(params, "payment_intent_client_secret") ->
        # Extract payment intent ID from client secret (format: pi_xxx_secret_yyy)
        if String.contains?(client_secret, "_secret_") do
          client_secret
          |> String.split("_secret_")
          |> List.first()
        else
          client_secret
        end

      true ->
        nil
    end
  end

  # Stripe can take a moment to expose the PaymentIntent metadata after the
  # redirect. Every attempt, including the first, runs from `handle_info/2`, and
  # retries are scheduled with `Process.send_after/3` rather than slept, so the
  # LiveView process stays responsive between attempts.
  defp attempt_success_redirect(
         socket,
         user,
         payment_intent_id,
         start_time,
         attempt
       ) do
    elapsed = System.monotonic_time(:millisecond) - start_time

    cond do
      elapsed >= total_timeout_ms() ->
        Ysc.Logging.warning("Retry timeout exceeded",
          elapsed_ms: elapsed,
          attempt: attempt
        )

        redirect_after_failed_success(
          socket,
          user,
          payment_intent_id,
          :timeout
        )

      attempt >= @max_retries ->
        Ysc.Logging.warning("Max retries exceeded",
          attempt: attempt,
          elapsed_ms: elapsed
        )

        redirect_after_failed_success(
          socket,
          user,
          payment_intent_id,
          :max_retries_exceeded
        )

      true ->
        case redirect_to_success_page(payment_intent_id, user) do
          {:ok, redirect_path} ->
            if attempt > 0 do
              Ysc.Logging.info("Payment intent found after retry",
                attempt: attempt,
                elapsed_ms: elapsed
              )
            end

            redirect(socket, to: redirect_path)

          {:error, reason}
          when reason in [:payment_intent_not_found, :no_metadata] and
                 attempt + 1 < @max_retries ->
            # Not available yet and attempts remain: try again after the delay.
            Process.send_after(
              self(),
              {:attempt_success_redirect, start_time, attempt + 1},
              retry_delay_ms()
            )

            socket

          {:error, reason}
          when reason in [:payment_intent_not_found, :no_metadata] ->
            # That was the last attempt: don't make the member wait again.
            Ysc.Logging.warning("Max retries exceeded",
              attempt: attempt,
              elapsed_ms: elapsed
            )

            redirect_after_failed_success(
              socket,
              user,
              payment_intent_id,
              :max_retries_exceeded
            )

          {:error, _} = error ->
            # Don't retry for other errors (unauthorized, not found, etc.)
            redirect_after_failed_success(
              socket,
              user,
              payment_intent_id,
              elem(error, 1)
            )
        end
    end
  end

  defp redirect_after_failed_success(socket, user, payment_intent_id, reason) do
    Ysc.Logging.error(
      "Failed to redirect from payment success after retries",
      payment_intent_id: payment_intent_id,
      user_id: user.id,
      error: reason
    )

    socket
    |> YscWeb.Flash.put_toast(
      :error,
      "Your payment went through, but we couldn't load your confirmation. Please email #{Ysc.EmailConfig.contact_email()} with the date and amount charged, and we'll help right away.",
      title: "Payment"
    )
    |> redirect(to: ~p"/")
  end

  defp redirect_to_success_page(payment_intent_id, user) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{}) do
      {:ok, payment_intent} ->
        # Check metadata for booking_id or ticket_order_id
        # Stripe metadata is a map with string keys
        metadata = payment_intent.metadata || %{}

        booking_id = Map.get(metadata, "booking_id")
        ticket_order_id = Map.get(metadata, "ticket_order_id")

        cond do
          not is_nil(booking_id) ->
            # Verify booking belongs to user and redirect to booking receipt
            case verify_and_redirect_booking(booking_id, user) do
              {:ok, redirect_path} -> {:ok, redirect_path}
              error -> error
            end

          not is_nil(ticket_order_id) ->
            # Verify ticket order belongs to user, complete the order, then redirect.
            # Redirect-based methods (Amazon Pay, CashApp, etc.) never fire the
            # event-page payment-success handler, so this is the only completion path.
            with {:ok, _event_id} <-
                   verify_ticket_order_access(ticket_order_id, user),
                 {:ok, _order} <-
                   StripeService.process_successful_payment(payment_intent) do
              {:ok, ~p"/orders/#{ticket_order_id}/confirmation?confetti=true"}
            else
              {:error, :ticket_order_not_found} = error ->
                error

              {:error, reason} ->
                Ysc.Logging.error(
                  "Failed to complete ticket order after redirect payment",
                  payment_intent_id: payment_intent_id,
                  ticket_order_id: ticket_order_id,
                  user_id: user.id,
                  error: reason
                )

                {:error, reason}
            end

          true ->
            {:error, :no_metadata}
        end

      {:error, reason} ->
        Ysc.Logging.debug("Failed to retrieve payment intent (will retry)",
          payment_intent_id: payment_intent_id,
          error: reason
        )

        {:error, :payment_intent_not_found}
    end
  end

  defp verify_and_redirect_booking(booking_id, user) do
    # SECURITY: Filter by user_id in the database query to prevent unauthorized access
    booking_query =
      from(b in Bookings.Booking,
        where: b.id == ^booking_id and b.user_id == ^user.id
      )

    case Repo.one(booking_query) do
      nil ->
        {:error, :booking_not_found}

      _booking ->
        {:ok, ~p"/bookings/#{booking_id}/receipt?confetti=true"}
    end
  end

  defp redirect_to_failure_page(payment_intent_id, user, redirect_status) do
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{}) do
      {:ok, payment_intent} ->
        metadata = payment_intent.metadata || %{}

        booking_id = Map.get(metadata, "booking_id")
        ticket_order_id = Map.get(metadata, "ticket_order_id")

        cond do
          not is_nil(booking_id) ->
            # Redirect to booking checkout page with error
            case verify_booking_access(booking_id, user) do
              {:ok, _booking} ->
                {:ok, ~p"/bookings/checkout/#{booking_id}"}

              error ->
                error
            end

          not is_nil(ticket_order_id) ->
            # Redirect to event page with error — open ticket selection
            case verify_ticket_order_access(ticket_order_id, user) do
              {:ok, event_id} ->
                case release_failed_ticket_order(
                       payment_intent_id,
                       redirect_status
                     ) do
                  :ok ->
                    {:ok,
                     ticket_checkout_return_path(event_id, redirect_status)}

                  {:fulfilled, ticket_order} ->
                    {:fulfilled,
                     ~p"/orders/#{ticket_order.id}/confirmation?confetti=true"}

                  :in_progress ->
                    {:in_progress, ~p"/events/#{event_id}"}

                  {:error, reason} ->
                    {:error, {:ticket_order_release_failed, reason}}
                end

              error ->
                error
            end

          true ->
            {:error, :no_metadata}
        end

      {:error, reason} ->
        Ysc.Logging.debug(
          "Failed to retrieve payment intent for failure redirect",
          payment_intent_id: payment_intent_id,
          error: reason
        )

        {:error, :payment_intent_not_found}
    end
  end

  defp verify_booking_access(booking_id, user) do
    # SECURITY: Filter by user_id in the database query to prevent unauthorized access
    booking_query =
      from(b in Bookings.Booking,
        where: b.id == ^booking_id and b.user_id == ^user.id
      )

    case Repo.one(booking_query) do
      nil ->
        {:error, :booking_not_found}

      booking ->
        {:ok, booking}
    end
  end

  defp verify_ticket_order_access(ticket_order_id, user) do
    case Tickets.get_user_ticket_order_event_id(user.id, ticket_order_id) do
      nil -> {:error, :ticket_order_not_found}
      event_id -> {:ok, event_id}
    end
  end

  defp release_failed_ticket_order(payment_intent_id, redirect_status) do
    cancellation_reason =
      if redirect_status == "canceled",
        do: "Payment canceled",
        else: "Payment failed"

    case StripeService.handle_failed_payment(
           payment_intent_id,
           cancellation_reason
         ) do
      {:ok, %{status: :completed} = ticket_order} ->
        {:fulfilled, ticket_order}

      {:ok, _ticket_order} ->
        :ok

      {:error, :checkout_payment_in_progress} ->
        :in_progress

      {:error, reason} ->
        Ysc.Logging.warning(
          "Failed to proactively release ticket order on payment failure redirect",
          payment_intent_id: payment_intent_id,
          redirect_status: redirect_status,
          error: reason
        )

        {:error, reason}
    end
  end

  defp ticket_checkout_return_path(event_id, "canceled") do
    ~p"/events/#{event_id}?payment_canceled=1"
  end

  defp ticket_checkout_return_path(event_id, _redirect_status) do
    ~p"/events/#{event_id}?payment_failed=1"
  end

  defp failure_context(path) when is_binary(path) do
    if String.starts_with?(path, "/bookings/checkout/"),
      do: :booking,
      else: :other
  end

  defp get_failure_message(redirect_status, context \\ :other) do
    contact_email = Ysc.EmailConfig.contact_email()

    case {redirect_status, context} do
      {"failed", :booking} ->
        BookingUserMessages.checkout_redirect_payment_failed()

      {"canceled", :booking} ->
        BookingUserMessages.checkout_redirect_payment_canceled()

      {"failed", _} ->
        "Payment failed. Please try again, or email #{contact_email} if the problem persists."

      {"canceled", _} ->
        "Payment was canceled. You can try again when you're ready."

      _ ->
        "Payment was not successful. Please try again, or email #{contact_email} if the problem persists."
    end
  end
end
