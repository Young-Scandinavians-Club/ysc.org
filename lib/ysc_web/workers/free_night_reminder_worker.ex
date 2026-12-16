defmodule YscWeb.Workers.FreeNightReminderWorker do
  @moduledoc """
  Daily sweep that reminds new members, once, that their free Clear Lake night
  is still unused. See `MembershipFreeNight.list_due_for_reminder/1`.

  Skips members whose membership is no longer active, since they can't book.
  Safe to run repeatedly: the email is idempotent per night.
  """
  require Ysc.Logging

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 1800, states: :incomplete]

  alias Ysc.Accounts
  alias Ysc.Bookings.MembershipFreeNight
  alias YscWeb.Emails.{MembershipFreeNightReminder, Notifier}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Enum.each(MembershipFreeNight.list_due_for_reminder(), &remind/1)
  end

  defp remind(night) do
    user = Accounts.get_user_email_identity(night.user_id)

    if user && Accounts.has_active_membership?(user) &&
         MembershipFreeNight.still_unused?(night.id) do
      deliver(user, night)
    end
  end

  defp deliver(user, night) do
    data = MembershipFreeNightReminder.prepare_email_data(user, night)

    case Notifier.schedule_email(
           user.email,
           "free_night_reminder_#{night.id}",
           MembershipFreeNightReminder.get_subject(),
           MembershipFreeNightReminder.get_template_name(),
           data,
           MembershipFreeNightReminder.text_body(data),
           user.id
         ) do
      {:error, reason} ->
        Ysc.Logging.error("Failed to enqueue free night reminder",
          template: MembershipFreeNightReminder.get_template_name(),
          user_id: user.id,
          error: inspect(reason)
        )

      _job ->
        :ok
    end
  end
end
