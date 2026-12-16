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
    test "normalize_currency/1 maps common Stripe currencies" do
      assert BalanceTransactions.normalize_currency("usd") == :USD
      assert BalanceTransactions.normalize_currency("sek") == :SEK
      assert BalanceTransactions.normalize_currency("eur") == :EUR
    end

    test "normalize_currency/1 is case-insensitive" do
      assert BalanceTransactions.normalize_currency("EUR") == :EUR
      assert BalanceTransactions.normalize_currency("Pln") == :PLN
    end

    test "normalize_currency/1 covers currencies beyond the original handful" do
      for {code, atom} <- [
            {"pln", :PLN},
            {"cny", :CNY},
            {"inr", :INR},
            {"krw", :KRW},
            {"zar", :ZAR},
            {"sgd", :SGD},
            {"hkd", :HKD},
            {"thb", :THB},
            {"isk", :ISK},
            {"huf", :HUF}
          ] do
        assert BalanceTransactions.normalize_currency(code) == atom
      end
    end

    test "normalize_currency/1 covers every currency Money knows, in either case" do
      for atom <- Money.Currency.known_current_currencies() do
        lower = atom |> Atom.to_string() |> String.downcase()

        assert BalanceTransactions.normalize_currency(lower) == atom

        assert BalanceTransactions.normalize_currency(Atom.to_string(atom)) ==
                 atom
      end
    end

    test "normalize_currency/1 falls back to USD for something that is not a currency" do
      assert BalanceTransactions.normalize_currency("not-a-currency-code") ==
               :USD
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
