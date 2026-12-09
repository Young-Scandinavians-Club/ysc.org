defmodule YscWeb.Workers.EventReminderWorkerTest do
  use Ysc.DataCase, async: true

  import Ecto.Query
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Events.Event
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias YscWeb.Workers.EmailNotifier
  alias YscWeb.Workers.EventReminderWorker

  @la "America/Los_Angeles"

  # Event dates are Pacific calendar days stored as midnight UTC and times are
  # Pacific wall-clock.
  defp start_fields(hours) do
    la =
      DateTime.utc_now()
      |> DateTime.add(hours * 3600)
      |> DateTime.shift_zone!(@la)

    %{
      start_date: DateTime.new!(DateTime.to_date(la), ~T[00:00:00], "Etc/UTC"),
      start_time: la |> DateTime.to_time() |> Time.truncate(:second)
    }
  end

  defp event_starting_in(hours), do: event_fixture(start_fields(hours))

  # Tickets can only be sold for a live, upcoming event, so tests set up the
  # event first and move or cancel it afterwards.
  defp update_event(event, changes) do
    from(e in Event, where: e.id == ^event.id)
    |> Repo.update_all(set: Enum.to_list(changes))
  end

  # Grants tickets and backdates the order, as if bought well before the
  # reminder time.
  defp buy_tickets(event, quantity) do
    Ysc.Ledgers.ensure_basic_accounts()
    admin = user_fixture()
    buyer = user_fixture(%{first_name: "Pat"})
    tier = ticket_tier_fixture(%{event_id: event.id, quantity: 20})

    {:ok, order} =
      Tickets.grant_admin_tickets(
        admin.id,
        buyer.id,
        event.id,
        %{tier.id => quantity},
        skip_email: true
      )

    long_ago = DateTime.add(DateTime.utc_now(), -3, :day)

    from(o in TicketOrder, where: o.id == ^order.id)
    |> Repo.update_all(
      set: [completed_at: DateTime.truncate(long_ago, :second)]
    )

    %{buyer: buyer, order: order}
  end

  defp reminder_jobs do
    all_enqueued(worker: EmailNotifier)
    |> Enum.filter(&(&1.args["template"] == "event_reminder"))
  end

  defp run_worker do
    Oban.Testing.with_testing_mode(:manual, fn ->
      assert :ok = EventReminderWorker.perform(%Oban.Job{args: %{}})
      reminder_jobs()
    end)
  end

  test "emails ticket holders of an event that is due and marks it sent" do
    event = event_starting_in(12)
    %{buyer: buyer} = buy_tickets(event, 2)

    Oban.Testing.with_testing_mode(:manual, fn ->
      assert :ok = EventReminderWorker.perform(%Oban.Job{args: %{}})

      assert [job] = reminder_jobs()
      assert job.args["recipient"] == String.downcase(buyer.email)
      assert job.args["user_id"] == buyer.id
      assert job.args["subject"] =~ event.title
      assert job.args["idempotency_key"] =~ "event_reminder_#{event.id}_"

      params = job.args["params"]
      assert params["first_name"] == "Pat"
      assert params["ticket_count"] == 2
      assert params["event"]["title"] == event.title
      assert [%{"url" => url, "label" => label}] = params["ticket_links"]
      assert url =~ "/t/"
      assert label =~ "Open your tickets"
    end)

    sent = Repo.get!(Event, event.id)
    assert sent.ticket_reminder_sent_at
    assert sent.ticket_reminder_recipient_count == 1
  end

  test "does not send a second time" do
    event = event_starting_in(12)
    buy_tickets(event, 1)

    assert [_] = run_worker()
    assert [_] = run_worker()
  end

  test "does not email people who buy after the reminder went out" do
    event = event_starting_in(12)
    buy_tickets(event, 1)

    assert [_] = run_worker()

    Oban.Testing.with_testing_mode(:manual, fn ->
      Ysc.Ledgers.ensure_basic_accounts()
      admin = user_fixture()
      late_buyer = user_fixture()

      [tier | _] =
        Repo.all(
          from(t in Ysc.Events.TicketTier, where: t.event_id == ^event.id)
        )

      {:ok, _} =
        Tickets.grant_admin_tickets(
          admin.id,
          late_buyer.id,
          event.id,
          %{tier.id => 1},
          skip_email: true
        )

      assert :ok = EventReminderWorker.perform(%Oban.Job{args: %{}})
      assert [_only_first] = reminder_jobs()
    end)
  end

  test "leaves an event with no ticket holders open for later orders" do
    event = event_starting_in(12)

    assert [] = run_worker()
    assert [] = run_worker()

    assert Repo.get!(Event, event.id).ticket_reminder_sent_at == nil
  end

  test "reminder emails expire an hour before the event starts" do
    event = event_starting_in(12)
    buy_tickets(event, 1)

    assert [job] = run_worker()

    {:ok, expires_at, _} = DateTime.from_iso8601(job.args["expires_at"])

    assert expires_at ==
             Ysc.Events.TicketReminders.delivery_deadline(event)
  end

  test "ignores events that are not due yet, cancelled or already over" do
    [far, cancelled, over] = for _ <- 1..3, do: event_starting_in(12)

    for event <- [far, cancelled, over], do: buy_tickets(event, 1)

    update_event(far, start_fields(72))
    update_event(cancelled, %{state: :cancelled})
    update_event(over, start_fields(-6))

    assert [] = run_worker()

    for event <- [far, cancelled, over] do
      assert Repo.get!(Event, event.id).ticket_reminder_sent_at == nil
    end
  end

  test "sends once the event comes due after being moved" do
    event = event_starting_in(72)
    buy_tickets(event, 1)

    assert [] = run_worker()

    update_event(event, start_fields(10))

    assert [_] = run_worker()
  end

  test "send_reminders/1 does nothing when another run already sent" do
    event = event_starting_in(12)
    buy_tickets(event, 1)

    Oban.Testing.with_testing_mode(:manual, fn ->
      assert :ok = EventReminderWorker.send_reminders(event)
      assert :ok = EventReminderWorker.send_reminders(event)

      assert [_only_once] = reminder_jobs()
    end)
  end

  test "send_reminders/1 skips the cover image when there is nobody to email" do
    event = event_starting_in(12)

    {:ok, image} =
      %Ysc.Media.Image{
        user_id: user_fixture().id,
        raw_image_path: "https://example.com/raw/cover.jpg",
        optimized_image_path: "https://example.com/opt/cover.jpg",
        processing_state: :completed,
        upload_data: %{"original" => "fat-json"}
      }
      |> Repo.insert()

    event
    |> Event.changeset(%{image_id: image.id})
    |> Repo.update!()

    {_result, image_selects} =
      Ysc.QueryCounter.with_query_counter(
        fn ->
          Oban.Testing.with_testing_mode(:manual, fn ->
            assert :ok = EventReminderWorker.send_reminders(event)
          end)
        end,
        pattern: ~r/FROM "images"/i,
        caller_pids: [self()]
      )

    assert image_selects == 0
    assert Repo.get!(Event, event.id).ticket_reminder_sent_at == nil
  end

  test "send_reminders/1 returns an error instead of raising" do
    broken = %Event{
      id: "not-a-valid-id",
      start_date: ~U[2026-12-12 00:00:00Z],
      start_time: ~T[18:00:00],
      title: "Broken"
    }

    assert {:error, _} = EventReminderWorker.send_reminders(broken)
  end

  test "is scheduled in the cron table" do
    crontab = Application.fetch_env!(:ysc, Oban)[:cron][:crontab]
    assert {"*/15 * * * *", EventReminderWorker} in crontab
  end
end
