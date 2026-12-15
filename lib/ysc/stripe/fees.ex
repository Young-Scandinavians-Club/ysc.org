defmodule Ysc.Stripe.Fees do
  @moduledoc """
  Stripe processing fees for payments.

  Prefers the actual fee from the charge's balance transaction (retrying for a
  charge whose transaction is not attached yet), and falls back to an estimate
  from the amount. `Ysc.Stripe.WebhookHandler` delegates its public fee
  functions here.
  """
  require Ysc.Logging

  alias Ysc.MoneyHelper
  alias Ysc.Repo
  alias Ysc.Stripe.PaymentIntentHelpers
  alias Ysc.Stripe.BalanceTransactions

  # A very fresh charge's balance transaction is sometimes not attached yet
  # when the webhook fires (seen on Stripe Link charges) - Stripe typically
  # settles it within a couple of seconds. Retry a few times before falling
  # back to the (domestic-card-rate) estimate, which understates the real
  # fee for foreign-card charges - a real gap for a club whose members often
  # pay with non-US cards.
  @balance_transaction_max_retries 3
  @balance_transaction_retry_delay_ms 1_000

  # Helper functions for extracting data from payment intents

  @doc """
  Fetches the actual Stripe fee from a charge by retrieving the balance transaction.

  This is the preferred method for getting accurate fee information.
  Falls back to estimated fee calculation if the charge cannot be retrieved.

  ## Parameters:
  - `charge_id`: Stripe charge ID

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  def fetch_actual_stripe_fee_from_charge(charge_id)
      when is_binary(charge_id) do
    require Ysc.Logging

    try do
      fetch_actual_stripe_fee_from_charge(charge_id, 0)
    rescue
      error ->
        Ysc.Logging.error("Exception while fetching charge for fee calculation",
          charge_id: charge_id,
          error: Exception.message(error)
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)
    end
  end

  def fetch_actual_stripe_fee_from_charge(nil) do
    require Ysc.Logging
    Ysc.Logging.warning("No charge ID provided for fee calculation")
    # Return zero fee if no charge ID
    Money.new(0, :USD)
  end

  @doc false

  def fetch_actual_stripe_fee_from_charge(charge_id, attempt) do
    require Ysc.Logging

    # Fetch the charge with expanded balance transaction to get actual fees
    case stripe_client().retrieve_charge(charge_id,
           expand: ["balance_transaction"]
         ) do
      {:ok,
       %Stripe.Charge{
         balance_transaction: %Stripe.BalanceTransaction{fee: fee}
       }} ->
        # fee is already in cents, convert to dollars
        # Log the fee for debugging
        Ysc.Logging.info("Extracted Stripe fee from balance transaction",
          charge_id: charge_id,
          fee_cents: fee,
          fee_dollars: MoneyHelper.cents_to_dollars(fee)
        )

        Money.new(MoneyHelper.cents_to_dollars(fee), :USD)

      {:ok, %Stripe.Charge{}} when attempt < @balance_transaction_max_retries ->
        Ysc.Logging.info(
          "Balance transaction not yet attached to charge, retrying",
          charge_id: charge_id,
          attempt: attempt + 1
        )

        unless Ysc.Env.test?() do
          Process.sleep(@balance_transaction_retry_delay_ms)
        end

        fetch_actual_stripe_fee_from_charge(charge_id, attempt + 1)

      {:ok, %Stripe.Charge{}} ->
        Ysc.Logging.warning(
          "Charge retrieved but no balance transaction fee found after retries",
          charge_id: charge_id
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)

      {:error, reason} ->
        BalanceTransactions.log_stripe_fetch_failure(
          "Failed to fetch charge for fee calculation",
          charge_id: charge_id,
          error: reason
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)
    end
  end

  @doc """
  Calculates an estimated Stripe fee when we can't fetch the actual fee.

  Uses the charge amount to estimate: 2.9% + $0.30

  ## Parameters:
  - `charge_id`: Stripe charge ID

  ## Returns:
  - `%Money{}` - The estimated Stripe fee amount
  """
  def calculate_estimated_fee_from_charge_amount(charge_id) do
    require Ysc.Logging

    try do
      # Try to get the charge amount to calculate estimated fee
      case stripe_client().retrieve_charge(charge_id, []) do
        {:ok, %Stripe.Charge{amount: amount}} ->
          # amount is in cents, convert to dollars for calculation
          amount_dollars = MoneyHelper.cents_to_dollars(amount)
          calculate_estimated_fee(amount_dollars)

        {:error, reason} ->
          BalanceTransactions.log_stripe_fetch_failure(
            "Failed to fetch charge amount for fee estimation",
            charge_id: charge_id,
            error: reason
          )

          # Return zero fee as last resort
          Money.new(0, :USD)
      end
    rescue
      error ->
        Ysc.Logging.error(
          "Exception while fetching charge amount for fee estimation",
          charge_id: charge_id,
          error: Exception.message(error)
        )

        # Return zero fee as last resort
        Money.new(0, :USD)
    end
  end

  @doc """
  Calculates an estimated Stripe fee based on payment amount.

  Formula: 2.9% + $0.30

  ## Parameters:
  - `amount`: Payment amount as a Decimal (in dollars)

  ## Returns:
  - `%Money{}` - The estimated Stripe fee amount
  """
  def calculate_estimated_fee(amount) do
    # 2.9% + 30¢ for domestic cards
    # amount is a Decimal from cents_to_dollars, so 30¢ = 0.30
    estimated_fee =
      Decimal.add(
        Decimal.mult(amount, Decimal.new("0.029")),
        Decimal.new("0.30")
      )

    # Return Money directly with the fee in dollars (no need to convert back to cents)
    Money.new(estimated_fee, :USD)
  end

  @doc """
  Extracts Stripe fee from an invoice.

  First checks invoice metadata for a fee, then falls back to fetching from the charge.

  ## Parameters:
  - `invoice`: Stripe invoice (map or struct)

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  def extract_stripe_fee_from_invoice(invoice) do
    # Check if fee is provided in metadata first
    metadata = invoice[:metadata] || invoice["metadata"] || %{}

    charge_id =
      Ysc.Stripe.InvoiceHelpers.charge_id(invoice) ||
        invoice[:charge] || invoice["charge"]

    case metadata do
      %{"stripe_fee" => fee_str} ->
        # Try to parse as integer (cents) first
        case Integer.parse(fee_str) do
          {fee, _} ->
            # If fee seems too large (likely already in dollars), treat as dollars
            # A fee over $1000 would be unusual for most payments
            if fee > 100_000 do
              Ysc.Logging.warning(
                "Fee in metadata seems unusually large, treating as dollars",
                fee_value: fee,
                charge_id: charge_id
              )

              # Treat as dollars (already converted)
              Money.new(Decimal.new(fee_str), :USD)
            else
              # fee is in cents, convert to dollars
              Money.new(MoneyHelper.cents_to_dollars(fee), :USD)
            end

          :error ->
            # Try parsing as decimal (might be in dollars already)
            case Decimal.parse(fee_str) do
              {decimal, _} ->
                Ysc.Logging.info(
                  "Fee in metadata parsed as decimal (treating as dollars)",
                  fee_value: fee_str,
                  charge_id: charge_id
                )

                Money.new(decimal, :USD)

              :error ->
                Ysc.Logging.warning(
                  "Could not parse fee from metadata, fetching from charge",
                  fee_value: fee_str,
                  charge_id: charge_id
                )

                fetch_actual_stripe_fee_from_charge(charge_id)
            end
        end

      _ ->
        fetch_actual_stripe_fee_from_charge(charge_id)
    end
  end

  @doc """
  Extracts Stripe fee from a payment intent.

  Retrieves the charge from the payment intent and fetches the actual fee from the balance transaction.
  Falls back to estimated fee if the charge cannot be retrieved.

  ## Parameters:
  - `payment_intent`: Stripe payment intent (struct or map with :id or "id")

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  @dialyzer {:nowarn_function, extract_stripe_fee_from_payment_intent: 1}
  def extract_stripe_fee_from_payment_intent(payment_intent) do
    require Ysc.Logging

    # Try to get the charge from the payment intent
    case get_charge_from_payment_intent(payment_intent) do
      {:ok, %{id: charge_id}} when is_binary(charge_id) ->
        # We have a charge ID, fetch actual fee
        fetch_actual_stripe_fee_from_charge(charge_id)

      {:ok, charge} when is_map(charge) ->
        # We have a charge struct, extract the ID
        charge_id = Map.get(charge, :id) || Map.get(charge, "id")

        if charge_id do
          fetch_actual_stripe_fee_from_charge(charge_id)
        else
          # No charge ID found, estimate from payment intent
          estimate_fee_from_payment_intent(payment_intent)
        end

      {:error, _reason} ->
        # When callers already passed a payment intent (e.g. after checkout/ticket
        # retrieve), estimate from its amount instead of issuing another expanded
        # retrieve just for fee lookup.
        estimate_fee_from_payment_intent(payment_intent)
    end
  end

  # Helper to get charge from payment intent (latest_charge or legacy charges maps)
  defp get_charge_from_payment_intent(payment_intent) do
    case PaymentIntentHelpers.first_expanded_charge(payment_intent) do
      nil ->
        case PaymentIntentHelpers.charge_id(payment_intent) do
          id when is_binary(id) -> {:ok, %{id: id}}
          _ -> {:error, :no_charge_found}
        end

      charge ->
        {:ok, charge}
    end
  end

  # Helper to estimate fee from payment intent amount
  defp estimate_fee_from_payment_intent(payment_intent) do
    require Ysc.Logging

    amount_cents = get_payment_intent_amount(payment_intent)

    if amount_cents do
      amount_dollars = MoneyHelper.cents_to_dollars(amount_cents)
      calculate_estimated_fee(amount_dollars)
    else
      Ysc.Logging.warning(
        "Could not determine payment intent amount for fee estimation"
      )

      Money.new(0, :USD)
    end
  end

  # Helper to get amount from payment intent
  defp get_payment_intent_amount(%{amount: amount}) when is_integer(amount),
    do: amount

  defp get_payment_intent_amount(%{"amount" => amount}) when is_integer(amount),
    do: amount

  defp get_payment_intent_amount(_), do: nil

  # Fallback: Calculate fees from listing all balance transactions for the payout
  @doc false
  def try_calculate_fees_from_balance_transactions(payout, stripe_payout_id) do
    require Ysc.Logging

    try do
      case BalanceTransactions.list_payout_transactions(stripe_payout_id) do
        {:ok, balance_transactions} when is_list(balance_transactions) ->
          Ysc.Logging.info(
            "Found #{length(balance_transactions)} balance transactions for fee calculation",
            payout_id: stripe_payout_id
          )

          # Calculate total fees from balance transactions:
          # - charge/refund BTs: sum the `:fee` field (processing fees)
          # - stripe_fee / reporting_category "fee" BTs: use abs(:amount)
          #   (e.g. Billing - Usage Fee; these typically have fee: 0)
          # - skip type "payout" (the payout itself)
          total_fee_cents =
            BalanceTransactions.sum_fee_cents_from_balance_transactions(
              balance_transactions
            )

          if total_fee_cents > 0 do
            currency = payout.currency || "usd"

            currency_atom =
              BalanceTransactions.normalize_currency(String.downcase(currency))

            fee_total =
              Money.new(
                MoneyHelper.cents_to_dollars(total_fee_cents),
                currency_atom
              )

            Ysc.Logging.info(
              "Calculated total fees from balance transactions list",
              payout_id: stripe_payout_id,
              fee_cents: total_fee_cents,
              fee_total: Money.to_string!(fee_total)
            )

            changeset =
              Ysc.Ledgers.Payout.changeset(payout, %{fee_total: fee_total})

            case Repo.update(changeset) do
              {:ok, updated} ->
                Ysc.Logging.info(
                  "Updated payout fee_total from balance transactions list",
                  payout_id: stripe_payout_id,
                  fee_total: Money.to_string!(fee_total)
                )

                updated

              {:error, changeset} ->
                Ysc.Logging.error("Failed to update payout fee_total",
                  payout_id: stripe_payout_id,
                  errors: inspect(changeset.errors)
                )

                payout
            end
          else
            Ysc.Logging.debug("No fees found in balance transactions list",
              payout_id: stripe_payout_id
            )

            payout
          end

        {:error, reason} ->
          Ysc.Logging.warning(
            "Failed to fetch balance transactions for fee calculation",
            payout_id: stripe_payout_id,
            error: inspect(reason)
          )

          payout
      end
    rescue
      error ->
        Ysc.Logging.error(
          "Exception while calculating fees from balance transactions",
          payout_id: stripe_payout_id,
          error: Exception.message(error),
          error_type: error.__struct__,
          stacktrace: Exception.format_stacktrace(__STACKTRACE__)
        )

        payout
    end
  end

  defp stripe_client do
    Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)
  end
end
