defmodule Ysc.TahoeKitchenFundTest do
  use Ysc.DataCase, async: true

  import Ysc.LedgersFixtures

  alias Ysc.TahoeKitchenFund

  defp donation!(amount, attrs \\ %{}) do
    payment_fixture(
      Map.merge(
        %{
          amount: amount,
          entity_type: :donation,
          entity_id: nil,
          metadata: %{"quickbooks_income_account" => "Tahoe Kitchen Fund"}
        },
        attrs
      )
    )
  end

  defp assert_money(actual, expected) do
    assert Money.equal?(actual, expected),
           "expected #{inspect(expected)}, got #{inspect(actual)}"
  end

  describe "build_progress/2" do
    test "matches every donated dollar 100%" do
      progress = TahoeKitchenFund.build_progress(500_000, 12)

      assert_money(progress.donated, Money.new(5_000, :USD))
      assert_money(progress.matched, Money.new(5_000, :USD))
      assert_money(progress.raised, Money.new(10_000, :USD))
      assert_money(progress.remaining, Money.new(20_000, :USD))
      assert progress.donor_count == 12
      assert progress.donated_percent == 16.67
      assert progress.matched_percent == 16.67
      assert progress.raised_percent == 33.33
      refute progress.goal_reached?
    end

    test "starts empty" do
      progress = TahoeKitchenFund.build_progress(0)

      assert_money(progress.raised, Money.new(0, :USD))
      assert_money(progress.remaining, TahoeKitchenFund.goal())
      assert progress.raised_percent == 0.0
      refute progress.goal_reached?
    end

    test "goal is $30,000 including the match, so members fund half" do
      progress = TahoeKitchenFund.build_progress(1_500_000)

      assert_money(TahoeKitchenFund.goal(), Money.new(30_000, :USD))
      assert_money(progress.donated, Money.new(15_000, :USD))
      assert_money(progress.matched, Money.new(15_000, :USD))
      assert_money(progress.remaining, Money.new(0, :USD))
      assert progress.raised_percent == 100.0
      assert progress.goal_reached?
    end

    test "never matches past the goal or overflows the bar" do
      progress = TahoeKitchenFund.build_progress(2_000_000)

      assert_money(progress.donated, Money.new(20_000, :USD))
      assert_money(progress.matched, Money.new(10_000, :USD))
      assert_money(progress.raised, Money.new(30_000, :USD))
      assert progress.donated_percent + progress.matched_percent <= 100.0
      assert progress.raised_percent == 100.0
      assert progress.goal_reached?
    end
  end

  describe "progress/0" do
    test "is empty when nothing has been donated" do
      assert %{donor_count: 0, raised: raised} = TahoeKitchenFund.progress()
      assert_money(raised, Money.new(0, :USD))
    end

    test "sums completed kitchen fund donations and doubles them with the match" do
      donation!(Money.new(100, :USD))
      donation!(Money.new("250.50", :USD))

      progress = TahoeKitchenFund.progress()

      assert_money(progress.donated, Money.new("350.50", :USD))
      assert_money(progress.matched, Money.new("350.50", :USD))
      assert_money(progress.raised, Money.new("701.00", :USD))
      assert progress.donor_count == 2
    end

    test "ignores other payments and other donation funds" do
      donation!(Money.new(100, :USD))
      payment_fixture(%{amount: Money.new(999, :USD)})

      donation!(Money.new(777, :USD), %{
        metadata: %{"quickbooks_income_account" => "Some Other Fund"}
      })

      assert_money(TahoeKitchenFund.progress().donated, Money.new(100, :USD))
    end

    test "drops refunded donations" do
      keep = donation!(Money.new(100, :USD))
      refunded = donation!(Money.new(400, :USD))

      refunded
      |> Ecto.Changeset.change(status: :refunded)
      |> Ysc.Repo.update!()

      progress = TahoeKitchenFund.progress()

      assert_money(progress.donated, keep.amount)
      assert progress.donor_count == 1
    end

    test "aggregates in one payments query instead of loading each donation" do
      donation!(Money.new(100, :USD))
      donation!(Money.new(50, :USD))
      payment_fixture(%{amount: Money.new(999, :USD)})

      {progress, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn -> TahoeKitchenFund.progress() end,
          patterns: [
            payments: ~r/FROM "payments"/i,
            sum: ~r/sum\(/i
          ],
          caller_pids: [self()]
        )

      assert_money(progress.donated, Money.new(150, :USD))
      assert progress.donor_count == 2
      assert counts.payments == 1
      assert counts.sum == 1
    end
  end

  describe "progress/0 with refunds" do
    defp refund!(payment, dollars) do
      {:ok, _} =
        Ysc.Ledgers.process_refund(%{
          payment_id: payment.id,
          refund_amount: Money.new(dollars, :USD),
          reason: "test refund",
          external_refund_id: "re_test_#{System.unique_integer([:positive])}",
          send_email: false
        })
    end

    test "a partial refund only takes back what was refunded" do
      payment = donation!(Money.new(100, :USD))
      other = donation!(Money.new(50, :USD))
      refund!(payment, 25)

      progress = TahoeKitchenFund.progress()

      assert_money(progress.donated, Money.new(125, :USD))
      assert progress.donor_count == 2
      assert other.amount
    end

    test "refunds in several parts that add up to the gift remove it" do
      payment = donation!(Money.new(100, :USD))
      keep = donation!(Money.new(40, :USD))
      refund!(payment, 25)
      refund!(payment, 75)

      progress = TahoeKitchenFund.progress()

      assert_money(progress.donated, keep.amount)
      assert progress.donor_count == 1
    end

    test "a single full refund removes the gift" do
      payment = donation!(Money.new(100, :USD))
      refund!(payment, 100)

      progress = TahoeKitchenFund.progress()

      assert_money(progress.donated, Money.new(0, :USD))
      assert progress.donor_count == 0
    end
  end

  describe "fund_payment?/1" do
    test "is true only for kitchen fund donations" do
      fund = donation!(Money.new(10, :USD))
      other = payment_fixture(%{amount: Money.new(10, :USD)})

      assert TahoeKitchenFund.fund_payment?(fund.external_payment_id)
      refute TahoeKitchenFund.fund_payment?(other.external_payment_id)
      refute TahoeKitchenFund.fund_payment?("pi_unknown")
      refute TahoeKitchenFund.fund_payment?(nil)
    end
  end

  describe "subscribe/0 and broadcast_changed/0" do
    test "notifies subscribers" do
      TahoeKitchenFund.subscribe()
      TahoeKitchenFund.broadcast_changed()

      assert_receive {:tahoe_kitchen_fund_changed}
    end
  end
end
