defmodule YscWeb.Workers.StuckApplicantCheckWorkerTest do
  # Telemetry handlers are global: run alone so other tests' events can't
  # reach these assertions.
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures, only: [user_fixture: 1]

  alias YscWeb.Workers.StuckApplicantCheckWorker

  @event [:ysc, :membership_application, :stuck_check]

  setup do
    ref = :telemetry_test.attach_event_handlers(self(), [@event])
    on_exit(fn -> :telemetry.detach(ref) end)
    %{telemetry_ref: ref}
  end

  defp job_args(overrides) do
    Map.merge(
      %{
        "session_id" => Ecto.UUID.generate(),
        "started_at" => DateTime.to_iso8601(DateTime.utc_now()),
        "state" => "failed_submit",
        "email" => nil,
        "last_step" => 2,
        "submit_failures" => 1,
        "blocked_clicks" => 0,
        "rejected_fields" => ["1:family_members"]
      },
      overrides
    )
  end

  test "an applicant whose account was created since the session started is resolved",
       %{telemetry_ref: ref} do
    started_at = DateTime.add(DateTime.utc_now(), -10, :minute)
    user = user_fixture(%{})

    assert :ok =
             perform_job(
               StuckApplicantCheckWorker,
               job_args(%{
                 "email" => user.email,
                 "started_at" => DateTime.to_iso8601(started_at)
               })
             )

    assert_receive {@event, ^ref, %{count: 1},
                    %{outcome: :resolved, state: "failed_submit"}}
  end

  test "an applicant with no account is stuck", %{telemetry_ref: ref} do
    assert :ok =
             perform_job(
               StuckApplicantCheckWorker,
               job_args(%{
                 "email" => "nobody-#{System.unique_integer()}@example.com"
               })
             )

    assert_receive {@event, ^ref, _, %{outcome: :stuck, state: "failed_submit"}}
  end

  test "an account that existed before the session doesn't count", %{
    telemetry_ref: ref
  } do
    user = user_fixture(%{})
    started_at = DateTime.add(DateTime.utc_now(), 1, :hour)

    assert :ok =
             perform_job(
               StuckApplicantCheckWorker,
               job_args(%{
                 "email" => user.email,
                 "started_at" => DateTime.to_iso8601(started_at),
                 "state" => "ready"
               })
             )

    assert_receive {@event, ^ref, _, %{outcome: :stuck, state: "ready"}}
  end

  test "a session without an email is stuck", %{telemetry_ref: ref} do
    assert :ok =
             perform_job(
               StuckApplicantCheckWorker,
               job_args(%{"email" => nil, "state" => "blocked"})
             )

    assert_receive {@event, ^ref, _, %{outcome: :stuck, state: "blocked"}}
  end

  test "schedule/1 runs the check #{StuckApplicantCheckWorker.delay_minutes()} minutes later" do
    Oban.Testing.with_testing_mode(:manual, fn ->
      args = job_args(%{"state" => "ready"})
      assert {:ok, _job} = StuckApplicantCheckWorker.schedule(args)

      [job] = all_enqueued(worker: StuckApplicantCheckWorker)
      assert job.args["session_id"] == args["session_id"]

      minutes =
        DateTime.diff(job.scheduled_at, DateTime.utc_now(), :second) / 60

      assert_in_delta minutes, StuckApplicantCheckWorker.delay_minutes(), 1
    end)
  end

  test "a later problem in the same session replaces the pending check" do
    Oban.Testing.with_testing_mode(:manual, fn ->
      args = job_args(%{"state" => "ready", "submit_failures" => 0})
      {:ok, _} = StuckApplicantCheckWorker.schedule(args)

      {:ok, _} =
        StuckApplicantCheckWorker.schedule(%{
          args
          | "state" => "failed_submit",
            "submit_failures" => 1
        })

      assert [job] = all_enqueued(worker: StuckApplicantCheckWorker)
      assert job.args["state"] == "failed_submit"
      assert job.args["submit_failures"] == 1
    end)
  end
end
