defmodule YscWeb.Workers.WelcomeEmailWorker do
  @moduledoc """
  Oban worker for sending the new-member welcome email, 3 days after a
  member's first membership payment clears.

  Only fires for genuinely new members: skips WP-migrated accounts
  (`Accounts.wp_migrated?/1`) and re-checks that membership is still active
  at send time, in case it was cancelled/refunded in the 3-day window.
  """
  require Ysc.Logging

  use Oban.Worker,
    queue: :mailers,
    max_attempts: 3,
    # `:worker` must be part of the uniqueness fields. Without it, Oban compares
    # only `args.user_id` across *every* worker, so the payment-confirmation
    # EmailNotifier job (which also carries `user_id`) made every welcome job a
    # silent "duplicate" and nothing was ever scheduled.
    unique: [fields: [:worker, :args], keys: [:user_id], period: :infinity]

  alias Ysc.Accounts
  alias YscWeb.Emails.Notifier

  @delay_seconds 3 * 24 * 60 * 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id}}) do
    case Accounts.get_user_email_identity(user_id) do
      nil ->
        Ysc.Logging.warning("User not found for welcome email",
          template: "welcome_email",
          user_id: user_id
        )

        :ok

      user ->
        cond do
          Accounts.wp_migrated?(user) ->
            Ysc.Logging.info("Skipping welcome email for WP-migrated user",
              template: "welcome_email",
              user_id: user_id
            )

            :ok

          not Accounts.has_active_membership?(user) ->
            Ysc.Logging.info(
              "User no longer has an active membership, skipping welcome email",
              template: "welcome_email",
              user_id: user_id
            )

            :ok

          true ->
            case Notifier.deliver_welcome_email(user) do
              {:error, reason} = error ->
                Ysc.Logging.error("Failed to enqueue welcome email",
                  template: "welcome_email",
                  user_id: user_id,
                  error: inspect(reason)
                )

                error

              _job ->
                Ysc.Logging.info("Welcome email enqueued for delivery",
                  template: "welcome_email",
                  user_id: user_id
                )

                :ok
            end
        end
    end
  end

  @doc """
  Schedules the welcome email for 3 days from now.

  Unique per `user_id` (forever, not just while pending), so calling this
  more than once for the same user — e.g. a retried webhook — only ever
  schedules one job.
  """
  def schedule_welcome_email(user_id) do
    result =
      %{"user_id" => user_id}
      |> new(schedule_in: @delay_seconds)
      |> Oban.insert()

    case result do
      {:ok, %Oban.Job{conflict?: true} = job} ->
        Ysc.Logging.info("Welcome email already scheduled, skipping",
          template: "welcome_email",
          user_id: user_id,
          job_id: job.id
        )

      {:ok, %Oban.Job{} = job} ->
        Ysc.Logging.info("Welcome email scheduled",
          template: "welcome_email",
          user_id: user_id,
          job_id: job.id,
          scheduled_at: DateTime.to_iso8601(job.scheduled_at)
        )

      {:error, _reason} ->
        :ok
    end

    result
  end
end
