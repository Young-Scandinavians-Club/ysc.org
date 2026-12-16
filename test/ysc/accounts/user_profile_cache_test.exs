defmodule Ysc.Accounts.UserProfileCacheTest do
  use Ysc.DataCase, async: false

  @moduletag process_caches: true

  alias Ysc.Accounts
  alias Ysc.Accounts.UserProfileCache

  import Ysc.AccountsFixtures

  setup do
    Cachex.clear(:ysc_cache)
    :ok
  end

  test "get_user! caches user profile" do
    user = user_fixture()

    user1 = UserProfileCache.get_user!(user.id, [])
    user2 = UserProfileCache.get_user!(user.id, [])

    assert user1.id == user2.id
    assert user1.email == user2.email
  end

  test "invalidate_user refetches after profile update" do
    user = user_fixture()

    UserProfileCache.get_user!(user.id, [])

    {:ok, updated} =
      Accounts.update_user_profile(user, %{first_name: "CachedFirst"})

    UserProfileCache.invalidate_user(user.id)

    reloaded = UserProfileCache.get_user!(user.id, [])
    assert reloaded.first_name == updated.first_name
  end

  test "create_user_passkey invalidates cached profile preloads" do
    user = user_fixture()

    cached = UserProfileCache.get_user!(user.id, [:passkeys])
    assert cached.passkeys == []

    passkey_fixture(user)

    refreshed = UserProfileCache.get_user!(user.id, [:passkeys])
    assert length(refreshed.passkeys) == 1
  end

  test "delete_user_passkey invalidates cached profile preloads" do
    user = user_fixture()
    passkey_fixture(user)

    cached = UserProfileCache.get_user!(user.id, [:passkeys])
    assert length(cached.passkeys) == 1

    [passkey] = Accounts.get_user_passkeys(user)
    assert {:ok, _} = Accounts.delete_user_passkey(passkey)

    refreshed = UserProfileCache.get_user!(user.id, [:passkeys])
    assert refreshed.passkeys == []
  end

  describe "application review" do
    # The admin review page and the Edit User modal both load the applicant
    # through the cache, so a stale entry shows the old state and saving that
    # form would write it back.
    test "approving is visible through the cache straight away" do
      {applicant, application, admin} = pending_applicant_and_admin()

      assert {:ok, _} =
               Accounts.record_application_outcome(
                 :approved,
                 applicant,
                 application,
                 admin
               )

      assert UserProfileCache.get_user!(applicant.id, []).state == :active
    end

    test "rejecting is visible through the cache straight away" do
      {applicant, application, admin} = pending_applicant_and_admin()

      assert :ok =
               Accounts.record_application_outcome(
                 :rejected,
                 applicant,
                 application,
                 admin
               )

      assert UserProfileCache.get_user!(applicant.id, []).state == :rejected
    end
  end

  defp pending_applicant_and_admin do
    applicant =
      oauth_user_fixture(%{
        phone_number: unique_user_phone(),
        state: :pending_approval
      })

    application = signup_application_fixture(applicant)
    admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

    # Prime the cache with the pre-review state, as the review page does.
    assert UserProfileCache.get_user!(applicant.id, []).state ==
             :pending_approval

    {applicant, application, admin}
  end

  test "approving a family-linked application refreshes the primary's cached household" do
    primary =
      user_fixture()
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Ysc.Repo.update!()

    email = unique_user_email()
    {:ok, invite} = Ysc.Accounts.FamilyInvites.create_invite(primary, email)

    applicant =
      oauth_user_fixture(%{
        email: email,
        phone_number: unique_user_phone(),
        state: :pending_approval
      })

    application =
      applicant
      |> signup_application_fixture()
      |> Ecto.Changeset.change(family_invite_id: invite.id)
      |> Ysc.Repo.update!()

    admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

    assert UserProfileCache.get_user!(primary.id, [:sub_accounts]).sub_accounts ==
             []

    assert {:ok, _} =
             Accounts.record_application_outcome(
               :approved,
               applicant,
               application,
               admin
             )

    refreshed = UserProfileCache.get_user!(primary.id, [:sub_accounts])
    assert Enum.map(refreshed.sub_accounts, & &1.id) == [applicant.id]
  end

  test "get_user_by_session_token does not depend on UserProfileCache" do
    user = user_fixture()
    token = Accounts.generate_user_session_token(user)

    UserProfileCache.get_user!(user.id, [])

    session_user = Accounts.get_user_by_session_token(token)
    assert session_user.id == user.id
  end
end
