defmodule YscWeb.MembershipApplicationTelemetry do
  @moduledoc """
  Telemetry for the membership application form (`YscWeb.UserRegistrationLive`).

  The application is the club's front door and gets about one submission a
  day, so a broken form can go unnoticed for days (December 2026: a family
  applicant tried three times before a hidden, browser-validated field was
  found to cancel her submit). These events describe the funnel and flag
  applicants who look stuck.

  Events, all prefixed `[:ysc, :membership_application]` and exported by
  `Ysc.PromEx` (see `docs/MONITORING.md`):

    * `:started` - a connected form mount. `remount` is true after a
      reconnect (deploy, network drop), so the funnel can leave those out.
    * `:step_reached` - the applicant reached a wizard step for the first
      time in this session (0 eligibility, 1 about you, 2 questions).
    * `:submitted` - a submit reached the server. `outcome` is `created`,
      `invalid`, `email_taken` or `rate_limited`; `duration` is in ms.
    * `:field_rejected` - one per field that stopped the applicant, with the
      `step` it is on and its `source`: `save` (a submit failed) or
      `blocked_click` (they clicked a disabled Next / Submit button). A
      `step` of `unmapped` is an error the form shows on no step, which
      means the applicant can't see what to fix: always a bug.
    * `:abandoned` - the form closed without an application. `state` is
      `incomplete`, `ready` (everything valid, Submit enabled),
      `blocked` (clicked a disabled button) or `failed_submit`. Includes
      network drops the applicant recovers from, so read it as a rate.
    * `:stuck_check` - `YscWeb.Workers.StuckApplicantCheckWorker` looked
      at a session that hit a problem; `outcome` is `resolved` (they applied
      after all) or `stuck` (also reported to Sentry).

  Tags hold no personal data. The applicant's email only goes into the
  stuck-check job and its Sentry report, so the board can reach out.
  """

  @prefix [:ysc, :membership_application]

  @type step :: 0 | 1 | 2
  @type session_state :: :incomplete | :ready | :blocked | :failed_submit

  @doc "A connected mount of the application form."
  @spec started(keyword()) :: :ok
  def started(opts) do
    execute(:started, %{count: 1}, %{
      remount: Keyword.get(opts, :remount, false),
      via_invite: Keyword.get(opts, :via_invite, false)
    })
  end

  @doc "The applicant reached `step` for the first time this session."
  @spec step_reached(step()) :: :ok
  def step_reached(step) when step in 0..2 do
    execute(:step_reached, %{count: 1}, %{step: step})
  end

  @doc """
  A submit reached the server. `metadata` needs `:outcome`; it may carry
  `:membership_type` and `:attempt` (the applicant's nth submit).
  """
  @spec submitted(atom(), non_neg_integer(), map()) :: :ok
  def submitted(outcome, duration_ms, metadata \\ %{}) do
    execute(
      :submitted,
      %{count: 1, duration: duration_ms},
      Map.merge(
        %{
          outcome: outcome,
          membership_type: Map.get(metadata, :membership_type, :unknown),
          attempt: attempt_bucket(Map.get(metadata, :attempt, 1))
        },
        Map.take(metadata, [:error_step])
      )
    )
  end

  @doc """
  One `:field_rejected` event per `{step, field}` pair. `source` is `:save`
  or `:blocked_click`.
  """
  @spec fields_rejected([{step() | :unmapped, atom()}], :save | :blocked_click) ::
          :ok
  def fields_rejected(fields, source) do
    Enum.each(fields, fn {step, field} ->
      execute(:field_rejected, %{count: 1}, %{
        step: step,
        field: field,
        source: source
      })
    end)
  end

  @doc "The form closed without an application being created."
  @spec abandoned(map()) :: :ok
  def abandoned(%{last_step: last_step, state: state} = metadata) do
    execute(:abandoned, %{count: 1}, %{
      last_step: last_step,
      state: state,
      reason: Map.get(metadata, :reason, :unknown),
      submit_failures: attempt_bucket(Map.get(metadata, :submit_failures, 0))
    })
  end

  @doc "Result of a delayed stuck-applicant check."
  @spec stuck_check(:resolved | :stuck, String.t()) :: :ok
  def stuck_check(outcome, state) do
    execute(:stuck_check, %{count: 1}, %{outcome: outcome, state: state})
  end

  # Bounded tag values for counts: "0", "1", "2", "3+".
  defp attempt_bucket(n) when is_integer(n) and n >= 3, do: "3+"
  defp attempt_bucket(n) when is_integer(n) and n >= 0, do: Integer.to_string(n)
  defp attempt_bucket(_), do: "unknown"

  defp execute(event, measurements, metadata) do
    :telemetry.execute(@prefix ++ [event], measurements, metadata)
  end
end
