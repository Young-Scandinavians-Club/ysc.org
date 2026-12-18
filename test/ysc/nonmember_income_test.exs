defmodule Ysc.NonmemberIncomeTest do
  use Ysc.DataCase, async: true

  import Mox
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Ledgers
  alias Ysc.Ledgers.LedgerEntry
  alias Ysc.Ledgers.Payment
  alias Ysc.Ledgers.Refund
  alias Ysc.NonmemberIncome
  alias Ysc.NonmemberIncome.ThresholdCheckWorker
  alias Ysc.ReportingPeriods
  alias Ysc.Subscriptions.Subscription
  alias Ysc.Tickets.TicketOrder
  alias YscWeb.Workers.EmailNotifier

  setup :verify_on_exit!

  @now ~U[2026-06-15 19:00:00Z]
  @in_june ~U[2026-06-01 18:00:00Z]

  setup do
    Ledgers.ensure_basic_accounts()
    %{event: event_fixture()}
  end

  defp revenue(amount, at, account \\ "event_revenue") do
    %LedgerEntry{
      amount: Money.new(:USD, amount),
      debit_credit: :credit,
      account_id: Ledgers.get_account_by_name(account).id,
      description: "test revenue",
      inserted_at: at
    }
    |> Repo.insert!()
  end

  defp order(event, amount, at, attrs) do
    %TicketOrder{
      reference_id: "ORD-T#{System.unique_integer([:positive])}",
      status: :completed,
      total_amount: Money.new(:USD, amount),
      completed_at: DateTime.truncate(at, :second),
      expires_at: DateTime.truncate(at, :second),
      event_id: event.id
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  defp payment(amount) do
    Repo.insert!(%Payment{
      reference_id: "PAY-T#{System.unique_integer([:positive])}",
      amount: Money.new(:USD, amount),
      status: :completed,
      payment_date: @in_june
    })
  end

  # A refund row plus the revenue debit the ledger records for it; the two
  # are inserted separately, so their timestamps can differ.
  defp refund(payment, amount, at, debit_at \\ nil) do
    refund =
      Repo.insert!(%Refund{
        reference_id: "REF-T#{System.unique_integer([:positive])}",
        amount: Money.new(:USD, amount),
        status: :completed,
        payment_id: payment.id,
        inserted_at: at
      })

    Repo.insert!(%LedgerEntry{
      amount: Money.new(:USD, amount),
      debit_credit: :debit,
      account_id: Ledgers.get_account_by_name("event_revenue").id,
      payment_id: payment.id,
      refund_id: refund.id,
      description: "test refund reversal",
      inserted_at: debit_at || at
    })

    refund
  end

  defp guest_order(event, amount, at \\ @in_june) do
    order(event, amount, at, guest_email: "guest@example.com")
  end

  defp lifetime_member do
    user_fixture()
    |> Ecto.Changeset.change(
      lifetime_membership_awarded_at: ~U[2020-01-01 00:00:00Z]
    )
    |> Repo.update!()
  end

  defp subscription(user, start_date, period_end) do
    %Subscription{
      user_id: user.id,
      name: "single",
      stripe_id: "sub_#{System.unique_integer([:positive])}",
      stripe_status: "active",
      start_date: start_date,
      current_period_end: period_end
    }
    |> Repo.insert!()
  end

  describe "period/3 public revenue" do
    test "counts guest-checkout orders and non-member accounts only", %{
      event: event
    } do
      member = lifetime_member()

      subscriber = user_fixture()

      subscription(
        subscriber,
        ~U[2026-01-01 00:00:00Z],
        ~U[2027-01-01 00:00:00Z]
      )

      lapsed = user_fixture()
      subscription(lapsed, ~U[2025-01-01 00:00:00Z], ~U[2026-01-01 00:00:00Z])

      family =
        user_fixture()
        |> Ecto.Changeset.change(primary_user_id: member.id)
        |> Repo.update!()

      non_member = user_fixture()

      guest_order(event, 100)
      order(event, 20, @in_june, user_id: non_member.id)
      order(event, 3, @in_june, user_id: lapsed.id)
      order(event, 1_000, @in_june, user_id: member.id)
      order(event, 1_000, @in_june, user_id: subscriber.id)
      order(event, 1_000, @in_june, user_id: family.id)

      # Not completed, and outside the period: ignored.
      order(event, 500, @in_june,
        guest_email: "p@example.com",
        status: :pending
      )

      guest_order(event, 500, ~U[2025-12-31 12:00:00Z])

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 123)
    end
  end

  describe "period/3 edge cases" do
    test "a family sub-account is covered by the primary's subscription", %{
      event: event
    } do
      primary = user_fixture()

      subscription(
        primary,
        ~U[2026-01-01 00:00:00Z],
        ~U[2027-01-01 00:00:00Z]
      )

      family =
        user_fixture()
        |> Ecto.Changeset.change(primary_user_id: primary.id)
        |> Repo.update!()

      order(event, 1_000, @in_june, user_id: family.id)
      guest_order(event, 50)

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 50)
    end

    test "an incomplete subscription does not make the buyer a member", %{
      event: event
    } do
      user = user_fixture()

      %Subscription{
        user_id: user.id,
        name: "single",
        stripe_id: "sub_#{System.unique_integer([:positive])}",
        stripe_status: "incomplete",
        start_date: ~U[2026-01-01 00:00:00Z],
        current_period_end: ~U[2027-01-01 00:00:00Z]
      }
      |> Repo.insert!()

      order(event, 40, @in_june, user_id: user.id)

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 40)
    end

    test "a lifetime membership awarded after the purchase does not count", %{
      event: event
    } do
      later_member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at: ~U[2026-06-10 00:00:00Z]
        )
        |> Repo.update!()

      order(event, 40, @in_june, user_id: later_member.id)

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 40)
    end

    test "completed refunds are netted out of public revenue", %{event: event} do
      payment = payment(300)

      order(event, 300, @in_june,
        guest_email: "guest@example.com",
        payment_id: payment.id
      )

      refund(payment, 200, @in_june)

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 100)
    end

    test "refunds count in the window they are recorded, not the sale's", %{
      event: event
    } do
      # December sale, fully refunded (and so cancelled) in January.
      december = payment(3_000)

      order(event, 3_000, ~U[2025-12-10 18:00:00Z],
        guest_email: "dec@example.com",
        status: :cancelled,
        payment_id: december.id
      )

      refund(december, 3_000, ~U[2026-01-03 18:00:00Z])
      guest_order(event, 4_000, ~U[2026-01-20 18:00:00Z])

      public = fn from, to ->
        NonmemberIncome.period(:year_to_date, from, to).public_revenue
      end

      assert Decimal.equal?(
               public.(~U[2025-12-01 08:00:00Z], ~U[2026-01-01 08:00:00Z]),
               3_000
             )

      assert Decimal.equal?(
               public.(~U[2026-01-01 08:00:00Z], ~U[2026-02-01 08:00:00Z]),
               1_000
             )

      # Only the refund falls in this window; public revenue floors at zero.
      assert Decimal.equal?(
               public.(~U[2026-01-01 08:00:00Z], ~U[2026-01-10 08:00:00Z]),
               0
             )
    end

    test "a refund counts where its ledger debit lands, not its refund row", %{
      event: event
    } do
      december = payment(1_000)

      order(event, 1_000, ~U[2026-12-10 18:00:00Z],
        guest_email: "dec@example.com",
        payment_id: december.id
      )

      # Refund row at 11:59 PM Pacific on Dec 31, ledger debit just after
      # midnight (08:00 UTC) on Jan 1.
      refund(
        december,
        400,
        ~U[2027-01-01 07:59:00Z],
        ~U[2027-01-01 08:01:00Z]
      )

      guest_order(event, 2_000, ~U[2027-01-20 18:00:00Z])

      public = fn from, to ->
        NonmemberIncome.period(:year_to_date, from, to).public_revenue
      end

      assert Decimal.equal?(
               public.(~U[2026-12-01 08:00:00Z], ~U[2027-01-01 08:00:00Z]),
               1_000
             )

      assert Decimal.equal?(
               public.(~U[2027-01-01 08:00:00Z], ~U[2027-02-01 08:00:00Z]),
               1_600
             )
    end

    test "thresholds use the exact share, not the rounded one", %{event: event} do
      revenue(20_000, @in_june)
      # 9.96% displays as 10.0% but is still under the 10% warning line.
      guest_order(event, 1_992)

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.share_pct, Decimal.new("10.0"))
      assert period.status == :ok
    end
  end

  describe "check/1" do
    test "is ok well under the warning threshold", %{event: event} do
      revenue(20_000, @in_june)
      guest_order(event, 1_000)

      result = NonmemberIncome.check(@now)

      assert result.status == :ok
      assert Decimal.equal?(result.year_to_date.share_pct, Decimal.new("5.0"))
      assert Decimal.equal?(result.year_to_date.gross_receipts, 20_000)
    end

    test "warns at 10% and goes critical at 13%", %{event: event} do
      revenue(20_000, @in_june)
      guest_order(event, 2_200)
      assert NonmemberIncome.check(@now).status == :warning

      guest_order(event, 600)
      assert NonmemberIncome.check(@now).status == :critical
    end

    test "reports insufficient data below the revenue floor", %{event: event} do
      revenue(2_000, @in_june)
      guest_order(event, 1_000)

      result = NonmemberIncome.check(@now)

      assert result.status == :insufficient_data
      assert Decimal.equal?(result.year_to_date.share_pct, 50)
    end

    test "the trailing 12 months can warn before the year to date does", %{
      event: event
    } do
      # Last December's public-heavy event, then a quiet start to the year.
      revenue(20_000, ~U[2025-12-10 18:00:00Z])
      guest_order(event, 2_600, ~U[2025-12-10 18:00:00Z])
      revenue(5_000, ~U[2026-01-10 18:00:00Z])

      result = NonmemberIncome.check(~U[2026-01-15 19:00:00Z])

      assert result.year_to_date.status == :insufficient_data
      assert result.trailing_12_months.status == :warning
      assert result.status == :warning
    end
  end

  describe "ThresholdCheckWorker" do
    setup do
      %{
        at:
          DateTime.utc_now()
          |> DateTime.add(-60, :second)
          |> DateTime.truncate(:second)
      }
    end

    test "posts to Discord and emails the board when the share is high", %{
      event: event,
      at: at
    } do
      revenue(20_000, at)
      guest_order(event, 2_200, at)

      expect(Ysc.Alerts.DiscordHttpMock, :send_webhook, fn _url,
                                                           body,
                                                           _headers ->
        assert body =~ "Non-member income"
        {:ok, :sent}
      end)

      year = ReportingPeriods.local_date(DateTime.utc_now()).year
      idempotency_key = "nonmember_income_warning_#{year}"

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, :warning} = ThresholdCheckWorker.perform(%Oban.Job{})

        assert [
                 %Oban.Job{
                   args: %{
                     "recipient" => "board@ysc.org",
                     "idempotency_key" => ^idempotency_key,
                     "template" => "nonmember_income_board_alert",
                     "subject" => subject,
                     "params" => params
                   }
                 }
               ] = all_enqueued(worker: EmailNotifier)

        assert subject =~ "11.0%"

        assert [%{"name" => "Year to date", "share" => "11.0%"} | _] =
                 params["periods"]
      end)
    end

    test "fails the job when Discord fails, after still emailing the board", %{
      event: event,
      at: at
    } do
      revenue(20_000, at)
      guest_order(event, 2_200, at)

      expect(Ysc.Alerts.DiscordHttpMock, :send_webhook, fn _, _, _ ->
        {:error, :service_unavailable}
      end)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:error, {:discord, :service_unavailable}} =
                 ThresholdCheckWorker.perform(%Oban.Job{})

        assert [_] = all_enqueued(worker: EmailNotifier)
      end)
    end

    test "goes critical with the critical wording", %{event: event, at: at} do
      revenue(20_000, at)
      guest_order(event, 2_800, at)

      expect(Ysc.Alerts.DiscordHttpMock, :send_webhook, fn _, body, _ ->
        assert body =~ "close to the 15% limit"
        {:ok, :sent}
      end)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, :critical} = ThresholdCheckWorker.perform(%Oban.Job{})

        assert [%Oban.Job{args: %{"params" => params}}] =
                 all_enqueued(worker: EmailNotifier)

        assert params["headline"] =~ "close to the limit"
      end)
    end

    test "evaluates as of the now arg; an empty year to date is reported", %{
      event: event
    } do
      revenue(20_000, ~U[2025-12-10 18:00:00Z])
      guest_order(event, 2_600, ~U[2025-12-10 18:00:00Z])

      expect(Ysc.Alerts.DiscordHttpMock, :send_webhook, fn _, body, _ ->
        assert body =~ "Not enough revenue yet"
        {:ok, :sent}
      end)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, :critical} =
                 ThresholdCheckWorker.perform(%Oban.Job{
                   args: %{"now" => "2026-01-15T19:00:00Z"}
                 })

        assert [%Oban.Job{args: %{"idempotency_key" => key}}] =
                 all_enqueued(worker: EmailNotifier)

        assert key == "nonmember_income_critical_2026"
      end)
    end

    test "stays quiet when the share is low", %{event: event, at: at} do
      revenue(20_000, at)
      guest_order(event, 100, at)

      expect(Ysc.Alerts.DiscordHttpMock, :send_webhook, 0, fn _, _, _ ->
        {:ok, :sent}
      end)

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, :ok} = ThresholdCheckWorker.perform(%Oban.Job{})
        assert [] = all_enqueued(worker: EmailNotifier)
      end)
    end
  end

  describe "ThresholdCheckWorker.deliver/3" do
    test "succeeds when both sends succeed or the webhook is not configured" do
      assert {:ok, :warning} =
               ThresholdCheckWorker.deliver(
                 :warning,
                 fn -> %Oban.Job{} end,
                 fn -> {:ok, :sent} end
               )

      assert {:ok, :warning} =
               ThresholdCheckWorker.deliver(
                 :warning,
                 fn -> %Oban.Job{} end,
                 fn -> {:error, :no_webhook_url} end
               )
    end

    test "a board email failure retries before anything is posted to Discord" do
      assert {:error, {:board_email, :db_down}} =
               ThresholdCheckWorker.deliver(
                 :critical,
                 fn -> {:error, :db_down} end,
                 fn -> send(self(), :posted_to_discord) end
               )

      refute_received :posted_to_discord
    end

    test "fails on a Discord error after the board email is scheduled" do
      assert {:error, {:discord, :timeout}} =
               ThresholdCheckWorker.deliver(
                 :warning,
                 fn -> send(self(), :board_emailed) end,
                 fn -> {:error, :timeout} end
               )

      assert_received :board_emailed
    end
  end

  describe "query explain targets" do
    test "return queries" do
      assert %Ecto.Query{} = NonmemberIncome.ci_query_explain_query()

      assert %Ecto.Query{} =
               NonmemberIncome.ci_query_explain_gross_receipts_query()

      assert %Ecto.Query{} =
               NonmemberIncome.ci_query_explain_public_ticket_refunds_query()
    end

    test "revenue joins the primary user instead of a per-order users EXISTS" do
      {sql, _params} =
        Repo.to_sql(:all, NonmemberIncome.ci_query_explain_query())

      refute sql =~ ~r/EXISTS \(\s*SELECT 1 FROM users/s
      assert sql =~ ~r/LEFT OUTER JOIN "users"/
      assert sql =~ "completed_at"
      assert sql =~ "subscriptions"
    end

    test "refunds start from dated ledger entries, not every paid order" do
      {sql, _params} =
        Repo.to_sql(
          :all,
          NonmemberIncome.ci_query_explain_public_ticket_refunds_query()
        )

      assert sql =~ ~r/^SELECT .* FROM "ledger_entries"/s
      assert sql =~ "refund_id"
      assert sql =~ ~r/"ledger_entries".*"inserted_at"/s
      refute sql =~ ~r/EXISTS \(\s*SELECT 1 FROM users/s
    end
  end

  describe "query count" do
    test "period/3 is three aggregates (revenue, refunds, gross receipts)", %{
      event: event
    } do
      guest_order(event, 100)
      revenue(20_000, @in_june)

      {_period, count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            NonmemberIncome.period(
              :year_to_date,
              ~U[2026-01-01 08:00:00Z],
              @now
            )
          end,
          pattern: ~r/SELECT/i,
          caller_pids: [self()]
        )

      assert count == 3
    end
  end
end
