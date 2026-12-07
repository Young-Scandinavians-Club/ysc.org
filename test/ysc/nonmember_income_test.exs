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
      payment =
        Repo.insert!(%Payment{
          reference_id: "PAY-T#{System.unique_integer([:positive])}",
          amount: Money.new(:USD, 300),
          status: :completed,
          payment_date: @in_june
        })

      order(event, 300, @in_june,
        guest_email: "guest@example.com",
        payment_id: payment.id
      )

      Repo.insert!(%Refund{
        reference_id: "REF-T#{System.unique_integer([:positive])}",
        amount: Money.new(:USD, 200),
        status: :completed,
        payment_id: payment.id
      })

      period =
        NonmemberIncome.period(:year_to_date, ~U[2026-01-01 08:00:00Z], @now)

      assert Decimal.equal?(period.public_revenue, 100)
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

  describe "ThresholdCheckWorker.job_result/3" do
    test "succeeds when both sends succeed or the webhook is not configured" do
      assert {:ok, :warning} =
               ThresholdCheckWorker.job_result(
                 {:ok, :sent},
                 %Oban.Job{},
                 :warning
               )

      assert {:ok, :warning} =
               ThresholdCheckWorker.job_result(
                 {:error, :no_webhook_url},
                 %Oban.Job{},
                 :warning
               )
    end

    test "fails on a Discord error or a board email error" do
      assert {:error, {:discord, :timeout}} =
               ThresholdCheckWorker.job_result(
                 {:error, :timeout},
                 %Oban.Job{},
                 :warning
               )

      assert {:error, {:board_email, :db_down}} =
               ThresholdCheckWorker.job_result(
                 {:ok, :sent},
                 {:error, :db_down},
                 :critical
               )
    end
  end

  describe "query explain targets" do
    test "return queries" do
      assert %Ecto.Query{} = NonmemberIncome.ci_query_explain_query()

      assert %Ecto.Query{} =
               NonmemberIncome.ci_query_explain_gross_receipts_query()
    end
  end
end
