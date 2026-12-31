defmodule YscWeb.Workers.FreeNightReminderWorkerTest do
  use Ysc.DataCase, async: false

  import Swoosh.TestAssertions
  import Ysc.AccountsFixtures

  alias Ysc.Bookings.{BookingEntitlement, MembershipFreeNight}
  alias YscWeb.Emails.MembershipFreeNightReminder
  alias YscWeb.Workers.FreeNightReminderWorker

  @subject MembershipFreeNightReminder.get_subject()

  # A member whose first-payment night was granted `days_ago`.
  defp member_with_night(days_ago, user_changes \\ []) do
    user = user_fixture()
    {:ok, night} = MembershipFreeNight.grant_for_signup(user, "sub_reminder")

    granted_at =
      DateTime.utc_now()
      |> DateTime.add(-days_ago, :day)
      |> DateTime.truncate(:second)

    night =
      night
      |> Ecto.Changeset.change(inserted_at: granted_at)
      |> Repo.update!()

    # A lifetime award stands in for an active membership here.
    changes =
      Keyword.merge(
        [
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        ],
        user_changes
      )

    user |> Ecto.Changeset.change(changes) |> Repo.update!()

    night
  end

  defp run, do: FreeNightReminderWorker.perform(%Oban.Job{})

  test "reminds a member whose night is unused three months on, once" do
    night = member_with_night(91)

    assert [%BookingEntitlement{id: id}] =
             MembershipFreeNight.list_due_for_reminder()

    assert id == night.id

    assert :ok = run()
    assert_email_sent(subject: @subject)

    assert :ok = run()
    refute_email_sent(subject: @subject)
  end

  test "does not remind once the night has been used" do
    night = member_with_night(91)

    night
    |> Ecto.Changeset.change(
      status: :consumed,
      consumed_at: DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update!()

    assert :ok = run()
    refute_email_sent(subject: @subject)
  end

  test "leaves recent, long-past and used nights alone" do
    member_with_night(30)
    member_with_night(200)

    member_with_night(91)
    |> Ecto.Changeset.change(
      status: :consumed,
      consumed_at: DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update!()

    assert MembershipFreeNight.list_due_for_reminder() == []
  end

  test "skips suspended accounts and members who can no longer book" do
    member_with_night(91, state: :suspended)
    member_with_night(91, lifetime_membership_awarded_at: nil)

    assert :ok = run()
    refute_email_sent(subject: @subject)
  end

  test "does not remind about renewal nights" do
    user = user_fixture()
    {:ok, night} = MembershipFreeNight.grant_for_renewal(user, "in_reminder")

    night
    |> Ecto.Changeset.change(
      inserted_at:
        DateTime.utc_now()
        |> DateTime.add(-91, :day)
        |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    assert MembershipFreeNight.list_due_for_reminder() == []
  end

  test "the email names the book-by date and links the rules" do
    night = member_with_night(91)
    user = Repo.get!(Ysc.Accounts.User, night.user_id)
    data = MembershipFreeNightReminder.prepare_email_data(user, night)
    html = MembershipFreeNightReminder.render(data)

    assert html =~ data.free_night_book_by
    assert html =~ "/terms-of-service#free-clear-lake-night"
  end
end
