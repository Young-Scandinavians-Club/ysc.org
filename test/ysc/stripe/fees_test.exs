defmodule Ysc.Stripe.FeesTest do
  use ExUnit.Case, async: true

  alias Ysc.Stripe.BalanceTransactions
  alias Ysc.Stripe.Fees
  alias Ysc.Stripe.WebhookHandler

  describe "calculate_estimated_fee/1" do
    test "is 2.9% + 30 cents of the amount" do
      assert Money.equal?(
               Fees.calculate_estimated_fee(Decimal.new("100.00")),
               Money.new(:USD, "3.20")
             )
    end

    test "WebhookHandler delegates to it" do
      amount = Decimal.new("42.50")

      assert Money.equal?(
               WebhookHandler.calculate_estimated_fee(amount),
               Fees.calculate_estimated_fee(amount)
             )
    end
  end

  describe "fetch_actual_stripe_fee_from_charge/1" do
    test "a missing charge id is a zero fee" do
      assert Money.equal?(
               Fees.fetch_actual_stripe_fee_from_charge(nil),
               Money.new(0, :USD)
             )

      assert Money.equal?(
               WebhookHandler.fetch_actual_stripe_fee_from_charge(nil),
               Money.new(0, :USD)
             )
    end
  end

  describe "BalanceTransactions" do
    test "normalize_currency/1 maps common Stripe currencies and is case-insensitive via the caller" do
      assert BalanceTransactions.normalize_currency("usd") == :USD
      assert BalanceTransactions.normalize_currency("sek") == :SEK
      assert BalanceTransactions.normalize_currency("EUR") == :EUR
    end

    test "get_balance_transaction_field/3 reads maps with atom or string keys" do
      assert BalanceTransactions.get_balance_transaction_field(
               %{type: "charge"},
               :type
             ) ==
               "charge"

      assert BalanceTransactions.get_balance_transaction_field(
               %{"type" => "refund"},
               :type
             ) ==
               "refund"

      assert BalanceTransactions.get_balance_transaction_field(
               %{},
               :type,
               "unknown"
             ) ==
               "unknown"
    end

    test "fee sums are delegated by WebhookHandler and agree" do
      bts = [
        %{id: "txn_1", type: "charge", amount: 10_000, fee: 320},
        %{id: "txn_2", type: "charge", amount: 5_000, fee: 175}
      ]

      assert BalanceTransactions.sum_fee_cents_from_balance_transactions(bts) ==
               WebhookHandler.sum_fee_cents_from_balance_transactions(bts)

      assert BalanceTransactions.sum_fee_cents_from_balance_transactions(bts) ==
               495
    end
  end
end
