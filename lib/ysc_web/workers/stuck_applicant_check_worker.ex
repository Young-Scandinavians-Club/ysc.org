defmodule YscWeb.Workers.StuckApplicantCheckWorker do
  @moduledoc """
  Checks whether a membership applicant who hit a problem got through.

  `YscWeb.UserRegistrationLive` schedules this when a session fails a
  submit, clicks a disabled Next / Submit button, or fills in the whole
  form (Submit enabled). It runs `@delay_minutes` later. If no account with
  the applicant's email was created since the session started, the
  applicant probably gave up or is stuck, and it reports that to Sentry with
  what we know, so the board can follow up and we can look for a bug.

  One job per form session: a later problem replaces the pending job's args
  and pushes its run time back, so each session gets one check after its
  last problem.
  """
  require Ysc.Logging

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [
      keys: [:session_id],
      period: :infinity,
      states: [:available, :scheduled, :retryable]
    ]

  alias Ysc.Accounts
  alias YscWeb.MembershipApplicationTelemetry, as: Telemetry

  @delay_minutes 30

  @doc "Minutes between the problem and the check."
  def delay_minutes, do: @delay_minutes

  @doc """
  Schedules (or reschedules) the check for a form session. `args` must have
  `"session_id"`, `"started_at"` (ISO 8601) and `"state"`.
  """
  @spec schedule(map()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def schedule(%{"session_id" => _, "started_at" => _, "state" => _} = args) do
    args
    |> new(
      schedule_in: {@delay_minutes, :minutes},
      replace: [scheduled: [:args, :scheduled_at]]
    )
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    if applied_since_start?(args["email"], args["started_at"]) do
      Telemetry.stuck_check(:resolved, args["state"])
    else
      Telemetry.stuck_check(:stuck, args["state"])
      report_stuck(args)
    end

    :ok
  end

  defp applied_since_start?(email, started_at)
       when is_binary(email) and email != "" and is_binary(started_at) do
    with {:ok, started, _offset} <- DateTime.from_iso8601(started_at),
         %{inserted_at: inserted_at} <- Accounts.get_user_by_email(email) do
      # An account created before this session (e.g. "email already
      # registered") doesn't count as getting through.
      DateTime.compare(inserted_at, DateTime.add(started, -60)) != :lt
    else
      _ -> false
    end
  end

  defp applied_since_start?(_email, _started_at), do: false

  defp report_stuck(args) do
    Ysc.Logging.error(
      "Membership applicant may be stuck: no application #{@delay_minutes} minutes after a problem",
      error: :membership_applicant_stuck,
      extra: %{
        email: args["email"],
        state: args["state"],
        last_step: args["last_step"],
        submit_failures: args["submit_failures"],
        blocked_clicks: args["blocked_clicks"],
        rejected_fields: args["rejected_fields"],
        last_outcome: args["last_outcome"],
        membership_type: args["membership_type"],
        started_at: args["started_at"],
        session_id: args["session_id"]
      },
      tags: %{
        feature: "membership_application",
        state: to_string(args["state"])
      }
    )
  end
end
