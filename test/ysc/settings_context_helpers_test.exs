defmodule Ysc.SettingsContextHelpersTest do
  @moduledoc """
  The user settings page used to call `Repo` directly for these. They now live
  in `Ysc.Accounts`, `Ysc.Avatars` and `Ysc.Subscriptions`.
  """
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias Ysc.Accounts
  alias Ysc.Avatars
  alias Ysc.Subscriptions

  describe "Accounts.preload_billing_address/1" do
    test "loads the association and leaves it loaded on a second call" do
      user = user_fixture()

      loaded = Accounts.preload_billing_address(user)

      refute match?(%Ecto.Association.NotLoaded{}, loaded.billing_address)
      assert Accounts.preload_billing_address(loaded) == loaded
    end
  end

  describe "Accounts.update_verified_email/2" do
    test "changes the email and records when it was verified" do
      user = user_fixture()
      new_email = "changed-#{System.unique_integer([:positive])}@example.com"

      assert {:ok, updated} = Accounts.update_verified_email(user, new_email)

      assert updated.email == new_email
      assert %DateTime{} = updated.email_verified_at
      assert Accounts.get_user_from_db!(user.id).email == new_email
    end

    test "rejects an address that is unchanged or malformed" do
      user = user_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_verified_email(user, user.email)

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_verified_email(user, "not an email")
    end
  end

  describe "Avatars.current_avatar_url/2" do
    test "is nil for a user with no avatar" do
      assert Avatars.current_avatar_url(user_fixture()) == nil
    end

    test "reads the current avatar from the database, not the struct passed in" do
      user = user_fixture()

      {:ok, avatar} =
        Avatars.create_avatar(user, %{
          source: :upload,
          original_path: "https://example.com/original.webp"
        })

      {:ok, avatar} =
        Avatars.update_processed_avatar(avatar, %{
          processing_state: :completed,
          thumb_path: "https://example.com/thumb.webp",
          profile_path: "https://example.com/profile.webp",
          large_path: "https://example.com/large.webp"
        })

      assert {:ok, updated} = Avatars.set_current_avatar(user, avatar.id)

      # A copy that still carries the old (empty) loaded association.
      stale = %{updated | current_avatar: nil}

      assert Avatars.current_avatar_url(stale) ==
               Avatars.avatar_url(avatar, :profile)

      assert Avatars.current_avatar_url(stale) =~ "profile.webp"
    end
  end

  describe "Subscriptions.preload_subscription_items/1" do
    test "loads the items association" do
      user = user_fixture()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_preload_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription = Ysc.Repo.reload!(subscription)

      assert match?(
               %Ecto.Association.NotLoaded{},
               subscription.subscription_items
             )

      assert %{subscription_items: items} =
               Subscriptions.preload_subscription_items(subscription)

      assert is_list(items)
    end
  end
end
