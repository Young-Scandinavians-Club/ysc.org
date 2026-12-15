defmodule Ysc.Refunds do
  @moduledoc """
  Stripe refunds and the "refund in Stripe, then record it in the ledger" flow.

  Before this module the Stripe refund primitive lived privately inside
  `Ysc.Bookings` and five callers (tickets, membership cancel-and-refund, the
  admin booking refund, pending-refund approval, booking cancellation) each
  rebuilt the sequence around it. They stay separate callers because their
  idempotency-key schemes and failure handling genuinely differ, but they now
  share one primitive and, where the sequence is the same, one `issue/4`.

  ## Functions

    * `create_stripe_refund/4` — the primitive. Resolves invoice ids to payment
      intents, finds the charge and creates the Stripe refund.
    * `issue/4` — `create_stripe_refund/4` followed by `Ysc.Ledgers.process_refund/1`
      for a ledger `Payment`.
    * `refund_captured_payment/4` — refund a captured PaymentIntent whose
      fulfillment failed (checkout, modification, ticket).

  ## Idempotency

  Pass `idempotency_key:` so a retry after a post-refund failure (for example
  the ledger write erroring) reuses the original Stripe refund instead of
  creating a second one. Without a key Stripe creates a new refund per call.
  Keys are normalized through `Ysc.Stripe.Idempotency`.

  In the test environment no request is sent to Stripe: the primitive returns
  `%Stripe.Refund{id: "re_test_" <> (idempotency_key || payment_intent_id)}`,
  so a test can read the key a caller used from the refund id.
  """

  require Ysc.Logging

  alias Ysc.Ledgers
  alias Ysc.Ledgers.Payment
  alias Ysc.MoneyHelper
  alias Ysc.Stripe.InvoiceHelpers
  alias Ysc.Stripe.PaymentIntentHelpers

  @doc """
  Creates a refund in Stripe for a ledger payment's external payment id.

  `external_payment_id` is the Stripe payment intent id, or the invoice id for
  subscription payments (resolved to the invoice's payment intent).

  ## Options
    * `:idempotency_key` — see the module docs
    * `:metadata` — extra keys merged into the Stripe refund's metadata

  ## Returns
    * `{:ok, %Stripe.Refund{}}`
    * `{:error, message}` when the payment intent cannot be resolved or
      retrieved, has no charge, or Stripe declines the refund
  """
  def create_stripe_refund(
        external_payment_id,
        amount_cents,
        reason,
        opts \\ []
      ) do
    case InvoiceHelpers.refundable_payment_intent_id(external_payment_id) do
      {:ok, payment_intent_id} ->
        create_stripe_refund_for_payment_intent(
          payment_intent_id,
          amount_cents,
          reason,
          opts
        )

      {:error, resolve_error} ->
        Ysc.Logging.warning("Failed to resolve payment intent for refund",
          external_payment_id: external_payment_id,
          error: inspect(resolve_error)
        )

        {:error, "Failed to resolve payment intent for invoice"}
    end
  end

  @doc """
  Refunds `amount` of a Stripe-backed ledger `payment` in Stripe, then records
  it in the ledger.

  ## Options
    * `:idempotency_key`, `:metadata` — passed to `create_stripe_refund/4`
    * `:ledger_attrs` — extra attributes for `Ledgers.process_refund/1`, for
      example `send_email` or `donation_amount`

  ## Returns
    * whatever `Ledgers.process_refund/1` returns on success
      (`{:ok, {refund, transaction, entries}}`)
    * `{:error, {:stripe_error, reason}}` when Stripe declines the refund
      (nothing is written to the ledger)
    * `{:error, :no_stripe_payment}` when `payment` is not a Stripe payment
    * `{:error, {:exceeds_refundable, remaining}}` when `amount` is more than
      is left to refund on `payment` (`remaining` is a `Money`). Without an
      `:idempotency_key` Stripe is not called; with one, Stripe's own limit
      applies first and the ledger refuses to record a new refund over the cap
  """
  def issue(%Payment{} = payment, %Money{} = amount, reason, opts \\ []) do
    with :ok <- ensure_stripe_payment(payment),
         :ok <- ensure_refundable(payment, amount, opts) do
      amount_cents = MoneyHelper.money_to_cents(amount)

      stripe_opts = Keyword.take(opts, [:idempotency_key, :metadata])

      case create_stripe_refund(
             payment.external_payment_id,
             amount_cents,
             reason,
             stripe_opts
           ) do
        {:ok, stripe_refund} ->
          Ledgers.process_refund(
            Map.merge(
              %{
                payment_id: payment.id,
                refund_amount: amount,
                reason: reason,
                external_refund_id: stripe_refund.id,
                enforce_refund_cap: true
              },
              Map.new(Keyword.get(opts, :ledger_attrs, %{}))
            )
          )

        {:error, stripe_reason} ->
          Ysc.Logging.error("Admin Stripe refund failed",
            payment_id: payment.id,
            amount_cents: amount_cents,
            error: inspect(stripe_reason)
          )

          {:error, {:stripe_error, stripe_reason}}
      end
    end
  end

  defp ensure_stripe_payment(%Payment{} = payment) do
    if payment.external_payment_id && payment.external_provider == :stripe do
      :ok
    else
      {:error, :no_stripe_payment}
    end
  end

  # Refuse before asking Stripe when `amount` is more than is left to refund.
  # A call with an idempotency key is skipped: it may be a retry of a refund
  # already recorded (which Stripe and the ledger both return as is), so there
  # the ledger enforces the cap when it records a new refund.
  defp ensure_refundable(payment, amount, opts) do
    if Keyword.get(opts, :idempotency_key) do
      :ok
    else
      remaining = Ledgers.refundable_amount(payment)

      if Money.compare!(amount, remaining) == :gt do
        {:error, {:exceeds_refundable, remaining}}
      else
        :ok
      end
    end
  end

  @doc """
  Refunds the full amount of a captured PaymentIntent whose fulfillment failed.

  `kind` is `"checkout"`, `"modification"` or `"ticket"`. It prefixes the
  Stripe refund reason (`"unfulfilled_<kind>:<reason>"`) and the idempotency key
  (`"unfulfilled_<kind>_<payment_intent_id>"`), so a retry of the same failure
  reuses the same Stripe refund. `context` is logged with the outcome (for
  example `[booking_id: id]`).

  Returns `{:ok, %Stripe.Refund{}}` or `{:error, reason}`. Deciding whether a
  payment should be refunded, and releasing inventory afterwards, stay with the
  caller.
  """
  def refund_captured_payment(
        %Stripe.PaymentIntent{} = payment_intent,
        kind,
        normalized_reason,
        context
      )
      when kind in ["checkout", "modification", "ticket"] do
    case create_stripe_refund(
           payment_intent.id,
           payment_intent.amount,
           "unfulfilled_#{kind}:#{normalized_reason}",
           idempotency_key: "unfulfilled_#{kind}_#{payment_intent.id}"
         ) do
      {:ok, refund} ->
        Ysc.Logging.info(
          "Refunded captured #{kind} payment after fulfillment failure",
          context ++
            [
              payment_intent_id: payment_intent.id,
              refund_id: refund.id,
              reason: normalized_reason
            ]
        )

        {:ok, refund}

      {:error, refund_error} ->
        Ysc.Logging.error(
          "Failed to refund captured #{kind} payment after fulfillment failure",
          context ++
            [
              payment_intent_id: payment_intent.id,
              reason: normalized_reason,
              refund_error: inspect(refund_error)
            ]
        )

        {:error, refund_error}
    end
  end

  defp create_stripe_refund_for_payment_intent(
         payment_intent_id,
         amount_cents,
         reason,
         opts
       ) do
    # First, retrieve the payment intent to get the charge ID
    stripe_client = Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)

    case stripe_client.retrieve_payment_intent(payment_intent_id, %{
           expand: ["latest_charge"]
         }) do
      {:ok, payment_intent} ->
        charge_id = PaymentIntentHelpers.charge_id(payment_intent)

        if charge_id do
          # Extract metadata from payment intent for refund metadata
          user_id = payment_intent.metadata["user_id"]

          booking_id =
            payment_intent.metadata["booking_id"] ||
              payment_intent.metadata["ticket_order_id"]

          # Create refund using the charge ID
          refund_params = %{
            charge: charge_id,
            amount: amount_cents,
            reason: "requested_by_customer",
            metadata:
              Map.merge(
                %{
                  reason: reason,
                  payment_intent_id: payment_intent_id,
                  user_id: user_id,
                  booking_id: booking_id
                },
                Keyword.get(opts, :metadata, %{})
              )
          }

          handle_stripe_refund_creation(
            refund_params,
            payment_intent_id,
            amount_cents,
            opts
          )
        else
          Ysc.Logging.error("No charge found in payment intent",
            payment_intent_id: payment_intent_id
          )

          {:error, "No charge found for payment intent"}
        end

      {:error, %Stripe.Error{} = error} ->
        Ysc.Logging.warning("Failed to retrieve payment intent for refund",
          payment_intent_id: payment_intent_id,
          error: error.message
        )

        {:error, "Failed to retrieve payment intent: #{error.message}"}

      {:error, reason} ->
        Ysc.Logging.warning("Failed to retrieve payment intent for refund",
          payment_intent_id: payment_intent_id,
          error: inspect(reason)
        )

        {:error, "Failed to retrieve payment intent"}
    end
  end

  @dialyzer {:nowarn_function, handle_stripe_refund_creation: 4}
  defp handle_stripe_refund_creation(
         refund_params,
         payment_intent_id,
         amount_cents,
         opts
       ) do
    idempotency_key = Keyword.get(opts, :idempotency_key)

    if Ysc.Env.test?() do
      refund = %Stripe.Refund{
        id: "re_test_#{idempotency_key || payment_intent_id}"
      }

      Ysc.Logging.info("Stripe refund created successfully (test stub)",
        refund_id: refund.id,
        payment_intent_id: payment_intent_id,
        amount_cents: amount_cents
      )

      {:ok, refund}
    else
      stripe_opts =
        case idempotency_key do
          nil -> []
          key -> [idempotency_key: Ysc.Stripe.Idempotency.key(key)]
        end

      case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
             stripe_refund_module().create(refund_params, stripe_opts)
           end) do
        {:ok, refund} ->
          Ysc.Logging.info("Stripe refund created successfully",
            refund_id: refund.id,
            payment_intent_id: payment_intent_id,
            amount_cents: amount_cents
          )

          {:ok, refund}

        {:error, %Stripe.Error{} = error} ->
          Ysc.Logging.warning("Stripe refund creation failed",
            payment_intent_id: payment_intent_id,
            error: error.message
          )

          {:error, error.message}

        {:error, reason} ->
          Ysc.Logging.warning("Stripe refund creation failed",
            payment_intent_id: payment_intent_id,
            error: inspect(reason)
          )

          {:error, "Failed to create refund in Stripe"}
      end
    end
  end

  defp stripe_refund_module do
    Application.get_env(:ysc, :stripe_refund_module, Stripe.Refund)
  end
end
