defmodule Ysc.ObanWorkerUniquenessTest do
  @moduledoc """
  Guards how `unique:` is declared on Oban workers.

  Oban's uniqueness check only compares the `fields` a worker lists. With
  `fields: [:args]` and no `:worker`, an insert is treated as a duplicate of
  *any* incomplete job (from any worker) whose args contain the same keys, so
  one worker's job can silently swallow another worker's insert.
  """
  use Ysc.DataCase, async: true

  import Ecto.Query

  alias YscWeb.Workers.{
    BookingCheckinReminderWorker,
    BookingCheckoutReminderWorker,
    EventCancellationNotificationWorker,
    EventPhotoUploadWorker,
    EventUpdateNotificationWorker,
    ImageProcessor,
    SaveTheDateNotificationWorker
  }

  alias Ysc.GoogleWallet.MembershipUpdateWorker

  # Workers that deliberately have no `unique:`. Adding a worker without one
  # fails the coverage test below until it is either made unique or listed here
  # with the reason duplicates are acceptable.
  @exempt %{
    Ysc.Tickets.TimeoutWorker =>
      "one module for three job shapes (sweep, per-order, self-rescheduling); a uniqueness rule on empty args would block the chain",
    Ysc.Waitlist.Worker =>
      "a run scheduled for later must not swallow one needed now; runs lock the event and repeating one changes nothing",
    YscWeb.Workers.MerchPrintfulEvent =>
      "event handling is idempotent (Ysc.Merch.PrintfulEvents), so a redelivered webhook is harmless",
    YscWeb.Workers.QuickbooksBillPaymentProcessorWorker =>
      "guarded by Webhooks.lock_webhook_event/1 and an idempotent paid transition",
    YscWeb.Workers.QuickbooksBillDeletedProcessorWorker =>
      "guarded by Webhooks.lock_webhook_event/1 and an idempotent transition",
    YscWeb.Workers.BookingCheckoutReminderWorker =>
      "email is idempotent by key; unique would also pin the old send time after a booking change",
    YscWeb.Workers.MembershipPaymentReminderWorker =>
      "email is idempotent by key (membership_payment_reminder_*)",
    YscWeb.Workers.AvatarProcessor =>
      "enqueued once, in the same transaction that creates the avatar",
    YscWeb.Workers.AvatarCleanupWorker => "deleting an S3 object is idempotent",
    YscWeb.Workers.UserExporter =>
      "admin-triggered export; a second run just writes a second file",
    YscWeb.Workers.ImageReprocessor =>
      "daily enqueuer; the ImageProcessor jobs it creates are unique per image",
    YscWeb.Workers.FileExportCleanUp =>
      "hourly deletion of expired exports; idempotent",
    Ysc.VerificationCodeCleanupWorker => "deletes expired rows; idempotent",
    Ysc.PropertyOutages.OutageScraperWorker =>
      "read-only scrape; an overlapping run is wasted work, not wrong work",
    Ysc.Ledgers.BalanceCheckWorker => "read-only daily check",
    Ysc.Analytics.RetentionWorker => "daily purge; idempotent",
    YscWeb.Workers.NewsletterScheduleChecker =>
      "only enqueues NewsletterSender, which is unique per edition",
    YscWeb.Workers.EventPhotoReminderSweeperWorker =>
      "only enqueues EventPhotoReminderWorker, which is unique per event",
    YscWeb.Workers.FamilyMemberAgeOutWorker =>
      "daily; a member that has aged out is no longer selected",
    YscWeb.Workers.MembershipRenewalReminderWorker =>
      "daily; emails are idempotent by key",
    YscWeb.Workers.MembershipRenewalPaymentMethodCheckerWorker =>
      "daily; emails are idempotent by key",
    YscWeb.Workers.SeasonWeekendAvailabilityWorker =>
      "daily; idempotent notification",
    YscWeb.Workers.AnnualAccessReviewWorker =>
      "yearly; idempotent notification",
    Ysc.NonmemberIncome.ThresholdCheckWorker =>
      "weekly; idempotent notification"
  }

  # Cron sweepers that process "everything currently due". Starting a new tick
  # while the previous one is still pending, running or retrying only risks
  # two runs working through the same rows, so the tick is skipped instead.
  @sweepers [
    Ysc.Bookings.HoldExpiryWorker,
    Ysc.Bookings.ModificationHoldExpiryWorker,
    Ysc.Bookings.BookingEntitlementExpiryWorker,
    Ysc.Tickets.TicketReservationExpiryWorker,
    Ysc.Events.EventPublishWorker,
    YscWeb.Workers.EventReminderWorker,
    YscWeb.Workers.FreeNightReminderWorker,
    Ysc.Merch.StaleOrderWorker,
    Ysc.Merch.StatusSyncWorker,
    Ysc.Subscriptions.ExpirationWorker,
    YscWeb.Workers.WebhookRetryWorker,
    Ysc.Stripe.WebhookReconciliationWorker,
    Ysc.Ledgers.ReconciliationWorker,
    YscWeb.Workers.QuickbooksSyncRetryWorker,
    YscWeb.Workers.QuickbooksSyncExpenseReportBackupWorker
  ]

  defp worker_modules do
    {:ok, modules} = :application.get_key(:ysc, :modules)

    modules
    |> Enum.filter(fn module ->
      Code.ensure_loaded?(module) and function_exported?(module, :__opts__, 0) and
        function_exported?(module, :perform, 1)
    end)
    |> Enum.sort()
  end

  describe "unique: declarations" do
    test "finds the application's workers" do
      assert length(worker_modules()) > 50
    end

    test "every worker that declares unique: scopes it to its own worker" do
      offenders =
        for module <- worker_modules(),
            unique = Keyword.get(module.__opts__(), :unique),
            is_list(unique),
            # Fields default to [:args, :queue, :worker]; only an explicit list
            # can leave :worker out.
            fields = Keyword.get(unique, :fields),
            :worker not in fields do
          inspect(module)
        end

      assert offenders == []
    end
  end

  describe "booking reminders" do
    setup do
      %{
        booking_id: Ecto.ULID.generate(),
        at: DateTime.add(DateTime.utc_now(), 3600)
      }
    end

    # The checkout reminder for a booking stays scheduled until the evening
    # before checkout, so it is still incomplete when a modified booking
    # re-schedules its check-in reminder.
    test "a pending checkout reminder does not swallow the check-in reminder",
         %{
           booking_id: booking_id,
           at: at
         } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, checkout} =
          %{"booking_id" => booking_id}
          |> BookingCheckoutReminderWorker.new(scheduled_at: at)
          |> Oban.insert()

        {:ok, checkin} =
          %{"booking_id" => booking_id}
          |> BookingCheckinReminderWorker.new(scheduled_at: at)
          |> Oban.insert()

        refute checkin.conflict?
        assert checkin.id != checkout.id
      end)
    end

    test "the check-in reminder is still unique per booking", %{
      booking_id: booking_id,
      at: at
    } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, first} =
          %{"booking_id" => booking_id}
          |> BookingCheckinReminderWorker.new(scheduled_at: at)
          |> Oban.insert()

        {:ok, second} =
          %{"booking_id" => booking_id}
          |> BookingCheckinReminderWorker.new(scheduled_at: at)
          |> Oban.insert()

        assert second.conflict?
        assert second.id == first.id
      end)
    end
  end

  describe "coverage" do
    test "every worker is unique or listed as exempt with a reason" do
      missing =
        for module <- worker_modules(),
            is_nil(Keyword.get(module.__opts__(), :unique)),
            not Map.has_key?(@exempt, module) do
          inspect(module)
        end

      assert missing == []
    end

    test "the exempt list only names workers that exist and are not unique" do
      by_module =
        Map.new(worker_modules(), &{&1, Keyword.get(&1.__opts__(), :unique)})

      stale =
        for {module, _reason} <- @exempt,
            not Map.has_key?(by_module, module) or by_module[module] != nil do
          inspect(module)
        end

      assert stale == []
    end

    test "every exemption states a reason" do
      assert Enum.all?(@exempt, fn {_module, reason} ->
               is_binary(reason) and String.length(reason) > 10
             end)
    end
  end

  describe "cron sweepers do not overlap" do
    for module <- @sweepers do
      test "#{inspect(module)} skips a tick while the previous one is incomplete" do
        module = unquote(module)

        Oban.Testing.with_testing_mode(:manual, fn ->
          {:ok, first} = Oban.insert(module.new(%{}))
          {:ok, second} = Oban.insert(module.new(%{}))

          refute first.conflict?
          assert second.conflict?
          assert second.id == first.id
        end)
      end

      test "#{inspect(module)} runs the next tick once the previous one finished" do
        module = unquote(module)

        Oban.Testing.with_testing_mode(:manual, fn ->
          {:ok, first} = Oban.insert(module.new(%{}))

          Ysc.Repo.update_all(
            from(j in Oban.Job, where: j.id == ^first.id),
            set: [state: "completed", completed_at: DateTime.utc_now()]
          )

          {:ok, next} = Oban.insert(module.new(%{}))

          refute next.conflict?
          assert next.id != first.id
        end)
      end
    end
  end

  describe "per-entity workers" do
    @cases [
      EventPhotoUploadWorker,
      ImageProcessor,
      EventCancellationNotificationWorker,
      SaveTheDateNotificationWorker,
      EventUpdateNotificationWorker,
      MembershipUpdateWorker
    ]

    defp args_for(EventPhotoUploadWorker, n) do
      %{
        "collection_id" => "c",
        "s3_key" => "uploads/#{n}.jpg",
        "filename" => "a.jpg",
        "user_id" => "u"
      }
    end

    defp args_for(ImageProcessor, n), do: %{"id" => "image-#{n}"}

    defp args_for(EventCancellationNotificationWorker, n) do
      %{
        "event_id" => "event-#{n}",
        "cancelled_at" => "2026-01-01T00:00:00Z",
        "recipients" => []
      }
    end

    defp args_for(SaveTheDateNotificationWorker, n),
      do: %{"event_id" => "event-#{n}"}

    defp args_for(EventUpdateNotificationWorker, n),
      do: %{"event_update_id" => "update-#{n}"}

    defp args_for(MembershipUpdateWorker, n) do
      %{"user_id" => "user-#{n}", "period_end" => "2027-01-01T00:00:00Z"}
    end

    for module <- @cases do
      test "#{inspect(module)} collapses a duplicate and keeps distinct entities apart" do
        module = unquote(module)

        Oban.Testing.with_testing_mode(:manual, fn ->
          {:ok, first} = Oban.insert(module.new(args_for(module, 1)))
          {:ok, again} = Oban.insert(module.new(args_for(module, 1)))
          {:ok, other} = Oban.insert(module.new(args_for(module, 2)))

          assert again.conflict?
          assert again.id == first.id
          refute other.conflict?
          assert other.id != first.id
        end)
      end
    end

    test "a re-sent photo upload for the same stored file is a duplicate whatever the other args say" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        base = %{
          "collection_id" => "c",
          "s3_key" => "uploads/same.jpg",
          "filename" => "a.jpg",
          "user_id" => "u"
        }

        {:ok, first} = Oban.insert(EventPhotoUploadWorker.new(base))

        {:ok, again} =
          Oban.insert(
            EventPhotoUploadWorker.new(%{base | "filename" => "renamed.jpg"})
          )

        assert again.conflict?
        assert again.id == first.id
      end)
    end

    test "a second cancellation of the same event at a different time is not swallowed" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        args = fn at ->
          %{"event_id" => "event-x", "cancelled_at" => at, "recipients" => []}
        end

        {:ok, first} =
          Oban.insert(
            EventCancellationNotificationWorker.new(
              args.("2026-01-01T00:00:00Z")
            )
          )

        {:ok, later} =
          Oban.insert(
            EventCancellationNotificationWorker.new(
              args.("2026-02-01T00:00:00Z")
            )
          )

        refute later.conflict?
        assert later.id != first.id
      end)
    end

    test "re-scheduling the save-the-date moves the pending job instead of adding one" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        soon = DateTime.add(DateTime.utc_now(), 3600)
        later = DateTime.add(DateTime.utc_now(), 7200)

        {:ok, first} =
          Oban.insert(
            SaveTheDateNotificationWorker.new(%{"event_id" => "event-y"},
              scheduled_at: soon
            )
          )

        {:ok, again} =
          Oban.insert(
            SaveTheDateNotificationWorker.new(%{"event_id" => "event-y"},
              scheduled_at: later
            )
          )

        assert again.id == first.id

        assert DateTime.compare(Ysc.Repo.reload!(first).scheduled_at, later) ==
                 :eq
      end)
    end
  end

  describe "jobs that read state when they run" do
    # The save-the-date job skips while the event is still TBD. If a job that
    # already made that decision is executing, a fresh insert (the admin cleared
    # TBD again) must still create a job, or nothing sends once it finishes.
    test "a running save-the-date job does not swallow a new one" do
      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, running} =
          Oban.insert(
            SaveTheDateNotificationWorker.new(%{"event_id" => "event-z"})
          )

        Ysc.Repo.update_all(
          from(j in Oban.Job, where: j.id == ^running.id),
          set: [state: "executing", attempted_at: DateTime.utc_now()]
        )

        {:ok, next} =
          Oban.insert(
            SaveTheDateNotificationWorker.new(%{"event_id" => "event-z"})
          )

        refute next.conflict?
        assert next.id != running.id
      end)
    end
  end

  describe "reconciliation requests" do
    # `schedule_reconciliation/1` can queue a run for later. That request must
    # not stop the cron run that is due now, which would leave a gap in what the
    # run reconciles (it only looks back 24 hours from when it starts).
    for module <- [
          Ysc.Stripe.WebhookReconciliationWorker,
          Ysc.Ledgers.ReconciliationWorker
        ] do
      test "#{inspect(module)}: a delayed request does not block a run that is due" do
        module = unquote(module)

        Oban.Testing.with_testing_mode(:manual, fn ->
          {:ok, delayed} = module.schedule_reconciliation(schedule_in: 86_400)
          {:ok, due} = Oban.insert(module.new(%{}))

          refute due.conflict?
          assert due.id != delayed.id
        end)
      end

      test "#{inspect(module)}: a run that is already executing blocks the next insert" do
        module = unquote(module)

        Oban.Testing.with_testing_mode(:manual, fn ->
          {:ok, running} = Oban.insert(module.new(%{}))

          Ysc.Repo.update_all(
            from(j in Oban.Job, where: j.id == ^running.id),
            set: [state: "executing", attempted_at: DateTime.utc_now()]
          )

          {:ok, next} = Oban.insert(module.new(%{}))

          assert next.conflict?
          assert next.id == running.id
        end)
      end
    end
  end
end
