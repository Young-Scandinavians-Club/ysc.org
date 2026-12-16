defmodule Ysc.Stripe.BalanceTransactions do
  @moduledoc """
  Reads and classifies Stripe balance transactions.

  Shared by `Ysc.Stripe.Fees` (fee lookup for a charge) and
  `Ysc.Stripe.WebhookHandler` (linking a payout's transactions): field access
  for maps and structs, currency normalisation, listing a payout's
  transactions with retries, and the fee / reserve sums over a payout's
  balance transactions.
  """
  require Ysc.Logging

  # Every ISO 4217 currency code Money knows, keyed by the lowercase form Stripe
  # sends. Built at compile time from atoms that already exist, so no atom is
  # ever created from webhook input (atom exhaustion), and it stays in step
  # with the currencies `Money` can represent.
  @currencies Map.new(Money.Currency.known_current_currencies(), fn code ->
                {code |> Atom.to_string() |> String.downcase(), code}
              end)

  # Normalizes a Stripe currency string ("usd", "PLN") to the currency atom.
  # Unrecognised strings fall back to an existing atom of that name, else :USD.
  @doc false
  def normalize_currency(currency) when is_binary(currency) do
    case Map.fetch(@currencies, String.downcase(currency)) do
      {:ok, code} -> code
      :error -> normalize_unlisted_currency(currency)
    end
  end

  defp normalize_unlisted_currency(currency) do
    # Raises if the atom doesn't exist, which is safer than creating new atoms
    String.to_existing_atom(String.upcase(currency))
  rescue
    # Default to USD if currency atom doesn't exist
    ArgumentError -> :USD
  end

  # Helper to safely extract a field from a balance transaction (struct or map)
  @doc false
  def get_balance_transaction_field(balance_transaction, field, default \\ nil) do
    cond do
      is_struct(balance_transaction) ->
        # For structs, use Map.get to safely access fields
        try do
          Map.get(balance_transaction, field) ||
            Map.get(balance_transaction, to_string(field)) ||
            default
        rescue
          _ -> default
        end

      is_map(balance_transaction) ->
        balance_transaction[field] || balance_transaction[to_string(field)] ||
          default

      true ->
        default
    end
  end

  # Fetches ALL balance transactions for a given payout ID, handling pagination.
  # Uses Stripe.BalanceTransaction.list with expand to get source objects (charges/refunds).
  @doc false
  def list_payout_transactions(payout_id) do
    do_fetch_transactions(payout_id, [], nil)
  end

  defp do_fetch_transactions(payout_id, acc, starting_after) do
    require Ysc.Logging

    params = %{payout: payout_id, limit: 100}

    params =
      if starting_after,
        do: Map.put(params, :starting_after, starting_after),
        else: params

    case stripe_client().list_balance_transactions(params,
           expand: ["data.source"]
         ) do
      {:ok, %Stripe.List{data: data, has_more: true}} when is_list(data) ->
        last_id = List.last(data) |> extract_balance_transaction_id()

        Ysc.Logging.debug("Fetched balance transactions page",
          payout_id: payout_id,
          page_size: length(data),
          has_more: true,
          last_id: last_id
        )

        if last_id do
          do_fetch_transactions(payout_id, acc ++ data, last_id)
        else
          Ysc.Logging.warning(
            "Could not extract last_id from balance transactions, stopping pagination",
            payout_id: payout_id,
            page_size: length(data)
          )

          {:ok, acc ++ data}
        end

      {:ok, %Stripe.List{data: data, has_more: false}} when is_list(data) ->
        Ysc.Logging.debug("Fetched final balance transactions page",
          payout_id: payout_id,
          page_size: length(data),
          has_more: false
        )

        {:ok, acc ++ data}

      {:error, reason} ->
        log_stripe_fetch_failure("Failed to fetch balance transactions",
          payout_id: payout_id,
          error: inspect(reason),
          error_type: if(is_struct(reason), do: reason.__struct__, else: nil)
        )

        {:error, reason}
    end
  end

  # Helper to extract ID from balance transaction (handles both struct and map)
  @doc false
  def extract_balance_transaction_id(balance_transaction) do
    cond do
      is_struct(balance_transaction) ->
        # For structs, try to access the id field directly
        try do
          Map.get(balance_transaction, :id) ||
            Map.get(balance_transaction, "id")
        rescue
          _ -> nil
        end

      is_map(balance_transaction) ->
        balance_transaction[:id] || balance_transaction["id"]

      true ->
        nil
    end
  end

  @doc false
  # Sums fee cents across payout balance transactions for `fee_total`.
  # Per-charge fees use BT `:fee`; standalone Stripe fees (Billing Usage Fee, etc.)
  # use abs(BT `:amount`) because those rows typically have `fee: 0`.
  def sum_fee_cents_from_balance_transactions(balance_transactions)
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        acc + fee_cents_contribution(balance_transaction)
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for fee calculation",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  @doc false
  # Fees that should be booked to the ledger at payout time (not already booked
  # with individual payments): standalone stripe_fee rows and the payout BT's
  # own `:fee` (e.g. instant payout fee).
  def sum_payout_time_fee_cents_from_balance_transactions(balance_transactions)
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        acc + payout_time_fee_cents_contribution(balance_transaction)
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for payout-time fee calculation",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  defp fee_cents_contribution(balance_transaction) do
    transaction_type = get_balance_transaction_field(balance_transaction, :type)

    reporting_category =
      get_balance_transaction_field(balance_transaction, :reporting_category)

    cond do
      transaction_type == "payout" ->
        0

      stripe_fee_balance_transaction?(transaction_type, reporting_category) ->
        amount =
          get_balance_transaction_field(balance_transaction, :amount, 0) || 0

        abs(amount)

      true ->
        get_balance_transaction_field(balance_transaction, :fee, 0) || 0
    end
  end

  defp payout_time_fee_cents_contribution(balance_transaction) do
    transaction_type = get_balance_transaction_field(balance_transaction, :type)

    reporting_category =
      get_balance_transaction_field(balance_transaction, :reporting_category)

    cond do
      stripe_fee_balance_transaction?(transaction_type, reporting_category) ->
        amount =
          get_balance_transaction_field(balance_transaction, :amount, 0) || 0

        abs(amount)

      transaction_type == "payout" ->
        get_balance_transaction_field(balance_transaction, :fee, 0) || 0

      true ->
        0
    end
  end

  defp stripe_fee_balance_transaction?(type, reporting_category) do
    type in ["stripe_fee"] or reporting_category in ["stripe_fee", "fee"]
  end

  @reserve_balance_transaction_types [
    "payout_minimum_balance_hold",
    "payout_minimum_balance_release"
  ]

  defp reserve_balance_transaction?(type, reporting_category) do
    type in @reserve_balance_transaction_types or
      reporting_category in @reserve_balance_transaction_types
  end

  @doc false
  # Signed sum (in cents) of `payout_minimum_balance_hold` /
  # `payout_minimum_balance_release` balance transactions in the payout. Holds
  # carry a negative `:amount` (Stripe withheld funds), releases a positive one
  # (Stripe returned a previously withheld reserve). The net is what Stripe
  # added to / subtracted from the wired payout beyond payments, refunds and
  # fees.
  def sum_reserve_adjustment_cents_from_balance_transactions(
        balance_transactions
      )
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        type = get_balance_transaction_field(balance_transaction, :type)

        reporting_category =
          get_balance_transaction_field(
            balance_transaction,
            :reporting_category
          )

        if reserve_balance_transaction?(type, reporting_category) do
          acc +
            (get_balance_transaction_field(balance_transaction, :amount, 0) || 0)
        else
          acc
        end
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for reserve adjustment",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  # Helper to extract source from balance transaction (may be ID string or expanded object)
  @doc false
  def extract_source(balance_transaction) do
    get_balance_transaction_field(balance_transaction, :source)
  end

  # Helper to extract ID from source (handles both ID strings and expanded objects)
  @doc false
  def extract_source_id(nil), do: nil

  def extract_source_id(source) when is_binary(source), do: source

  def extract_source_id(source) when is_struct(source) do
    try do
      source.id
    rescue
      _ -> nil
    end
  end

  def extract_source_id(source) when is_map(source) do
    source[:id] || source["id"]
  end

  def extract_source_id(_), do: nil

  @doc false

  def log_stripe_fetch_failure(message, opts) do
    if expected_stripe_fetch_failure?(Keyword.get(opts, :error)) do
      Ysc.Logging.warning(message, opts)
    else
      Ysc.Logging.error(message, opts)
    end
  end

  defp expected_stripe_fetch_failure?(:not_implemented), do: true

  defp expected_stripe_fetch_failure?(error) when is_binary(error) do
    String.contains?(to_string(error), "not_implemented")
  end

  defp expected_stripe_fetch_failure?(_), do: false

  defp stripe_client do
    Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)
  end
end
