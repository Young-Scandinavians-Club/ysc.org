defmodule Ysc.ObanWorkerUniquenessTest do
  @moduledoc """
  Guards how `unique:` is declared on Oban workers.

  Oban's uniqueness check only compares the `fields` a worker lists. With
  `fields: [:args]` and no `:worker`, an insert is treated as a duplicate of
  *any* incomplete job (from any worker) whose args contain the same keys, so
  one worker's job can silently swallow another worker's insert.
  """
  use Ysc.DataCase, async: true

  alias YscWeb.Workers.{
    BookingCheckinReminderWorker,
    BookingCheckoutReminderWorker
  }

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
end
