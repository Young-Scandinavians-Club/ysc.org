defmodule Ysc.AccountsTest do
  use Ysc.DataCase, async: false

  alias Ysc.Accounts
  alias Ysc.Repo

  import Ysc.AccountsFixtures
  alias Ysc.Accounts.{User, UserPasskey, UserToken, UserProfileCache, UserEvent}
  alias Ysc.Payments.PaymentMethod
  alias Ysc.Subscriptions
  alias Ysc.Newsletter

  import Ecto.Query

  defp user_with_lifetime_membership(attrs) do
    user_fixture(attrs)
    |> Ecto.Changeset.change(
      lifetime_membership_awarded_at:
        DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update!()
  end

  defp user_with_family_subscription(attrs) do
    user = user_fixture(attrs)

    membership_plans = Application.get_env(:ysc, :membership_plans, [])
    family_plan = Enum.find(membership_plans, &(&1.id == :family))

    if family_plan do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_test_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Family Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: family_plan.stripe_price_id,
          stripe_product_id: "prod_test_#{System.unique_integer()}",
          stripe_id: "si_test_#{System.unique_integer()}",
          quantity: 1
        })

      Accounts.get_user!(user.id, [:subscriptions])
    else
      user
    end
  end

  defp user_with_single_subscription(attrs) do
    user = user_fixture(attrs)

    membership_plans = Application.get_env(:ysc, :membership_plans, [])
    single_plan = Enum.find(membership_plans, &(&1.id == :single))

    if single_plan do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_test_single_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Single Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: single_plan.stripe_price_id,
          stripe_product_id: "prod_test_single_#{System.unique_integer()}",
          stripe_id: "si_test_single_#{System.unique_integer()}",
          quantity: 1
        })

      Accounts.get_user!(user.id, [:subscriptions])
    else
      user
    end
  end

  defp insert_lapsed_subscription(user, attrs \\ %{}) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_lapsed_#{System.unique_integer()}",
        stripe_status: Map.get(attrs, :stripe_status, "canceled"),
        name: "Lapsed Membership",
        current_period_end:
          Map.get(attrs, :current_period_end, DateTime.add(now, -1, :second))
      })

    case Map.get(attrs, :inserted_at) do
      nil ->
        subscription

      inserted_at ->
        {1, _} =
          Repo.update_all(
            from(s in Ysc.Subscriptions.Subscription,
              where: s.id == ^subscription.id
            ),
            set: [inserted_at: inserted_at]
          )

        subscription
    end
  end

  defp primary_with_active_subscription_no_items(attrs) do
    user = user_fixture(attrs)

    {:ok, _subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_no_items_#{System.unique_integer()}",
        stripe_status: "active",
        name: "Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    Accounts.get_user!(user.id, [:subscriptions])
  end

  defp user_with_cancelled_subscription(attrs) do
    user = user_fixture(attrs)

    {:ok, _subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_cancelled_#{System.unique_integer()}",
        stripe_status: "cancelled",
        name: "Cancelled Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    user
  end

  defp user_with_expired_subscription(attrs) do
    user = user_fixture(attrs)

    {:ok, _subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_expired_#{System.unique_integer()}",
        stripe_status: "active",
        name: "Expired Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
      })

    user
  end

  defp backdate_subscription_start(user, days_offset) do
    [subscription] = Subscriptions.list_subscriptions(user)

    subscription
    |> Ysc.Subscriptions.Subscription.changeset(%{
      current_period_start:
        DateTime.add(DateTime.utc_now(), days_offset, :day)
        |> DateTime.truncate(:second)
    })
    |> Repo.update!()
  end

  defp user_with_past_ends_at_subscription(attrs) do
    user = user_fixture(attrs)

    {:ok, _subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_ended_#{System.unique_integer()}",
        stripe_status: "active",
        name: "Ended Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 30, :day),
        ends_at: DateTime.add(DateTime.utc_now(), -1, :day)
      })

    user
  end

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user_by_email(user.email)
    end

    test "normalizes Gmail addresses - finds user by email without dots" do
      %{id: id} = user_fixture(%{email: "johndoe@gmail.com"})
      assert %User{id: ^id} = Accounts.get_user_by_email("john.doe@gmail.com")

      assert %User{id: ^id} =
               Accounts.get_user_by_email("j.o.h.n.d.o.e@gmail.com")
    end

    test "normalizes Gmail addresses - finds user by email without plus-addressing" do
      %{id: id} = user_fixture(%{email: "testuser@gmail.com"})

      assert %User{id: ^id} =
               Accounts.get_user_by_email("testuser+tag@gmail.com")

      assert %User{id: ^id} =
               Accounts.get_user_by_email("testuser+work@gmail.com")
    end

    test "normalizes Gmail addresses - finds user with dots and plus-addressing variations" do
      %{id: id} = user_fixture(%{email: "johndoe@gmail.com"})

      assert %User{id: ^id} =
               Accounts.get_user_by_email("john.doe+test@gmail.com")

      assert %User{id: ^id} =
               Accounts.get_user_by_email("j.o.h.n.doe+work@gmail.com")
    end

    test "normalizes Googlemail addresses the same as Gmail" do
      %{id: id} = user_fixture(%{email: "johndoe@googlemail.com"})

      assert %User{id: ^id} =
               Accounts.get_user_by_email("john.doe@googlemail.com")

      assert %User{id: ^id} =
               Accounts.get_user_by_email("johndoe+test@googlemail.com")

      assert %User{id: ^id} = Accounts.get_user_by_email("johndoe@gmail.com")
    end

    test "finds Googlemail users stored in the database when lookup uses gmail.com" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      googlemail_email = "legacy.#{tag}@googlemail.com"
      gmail_email = "legacy#{tag}@gmail.com"

      legacy_gmail_user_fixture(%{email: googlemail_email})

      assert %User{email: ^googlemail_email} =
               Accounts.get_user_by_email(gmail_email)

      assert %User{email: ^googlemail_email} =
               Accounts.get_user_by_email("legacy.#{tag}+inbox@gmail.com")
    end

    test "does not apply Gmail normalization to other email providers" do
      user_fixture(%{email: "john.doe@example.com"})
      refute Accounts.get_user_by_email("johndoe@example.com")
    end

    test "finds Gmail users stored with dots in the database" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "user.#{tag}@gmail.com"
      canonical_email = "user#{tag}@gmail.com"

      legacy_gmail_user_fixture(%{email: dotted_email})

      assert %User{email: ^dotted_email} =
               Accounts.get_user_by_email(canonical_email)

      assert %User{email: ^dotted_email} =
               Accounts.get_user_by_email(dotted_email)
    end

    test "finds Gmail users stored with plus-tags in the database" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      plus_email = "plus#{tag}+old@gmail.com"
      canonical_email = "plus#{tag}@gmail.com"

      legacy_gmail_user_fixture(%{email: plus_email})

      assert %User{email: ^plus_email} =
               Accounts.get_user_by_email(canonical_email)

      assert %User{email: ^plus_email} =
               Accounts.get_user_by_email("plus.#{tag}+inbox@gmail.com")
    end

    test "gmail alias lookup does not match a different local part" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      stored_email = "keep.#{tag}@gmail.com"

      legacy_gmail_user_fixture(%{email: stored_email})
      other = user_fixture(%{email: "other#{tag}@gmail.com"})

      assert %User{email: ^stored_email} =
               Accounts.get_user_by_email("keep#{tag}@gmail.com")

      refute Accounts.get_user_by_email("keep#{tag}x@gmail.com")
      assert %User{id: id} = Accounts.get_user_by_email("other#{tag}@gmail.com")
      assert id == other.id
    end
  end

  describe "get_user_id_by_email/1" do
    test "returns nil when the email does not exist" do
      refute Accounts.get_user_id_by_email("unknown@example.com")
    end

    test "returns only the id for an exact mailbox match" do
      user = user_fixture(%{phone_number: "+14159098269"})

      {id, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_user_id_by_email(user.email) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert id == user.id
      assert password_cols == 0
    end

    test "matches Gmail aliases and legacy dotted rows without loading the row" do
      %{id: id} = user_fixture(%{email: "idlookup@gmail.com"})
      assert Accounts.get_user_id_by_email("id.lookup+tag@gmail.com") == id

      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "idlook.#{tag}@gmail.com"
      legacy = legacy_gmail_user_fixture(%{email: dotted_email})

      {found_id, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_user_id_by_email("idlook#{tag}@gmail.com") end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert found_id == legacy.id
      assert password_cols == 0
    end

    test "exact-id and gmail-alias-id queries omit fat user columns" do
      {exact_sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          User.ci_query_explain_user_id_by_email_query()
        )

      {alias_sql, _} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          User.ci_query_explain_user_id_by_gmail_alias_query()
        )

      refute exact_sql =~ "hashed_password"
      refute exact_sql =~ "board_bio"
      assert exact_sql =~ ~s("id")

      refute alias_sql =~ "hashed_password"
      refute alias_sql =~ "board_bio"
      assert alias_sql =~ ~s("id")
    end
  end

  describe "ci_query_explain_gmail_alias_query/0" do
    test "returns a valid Ecto query" do
      assert %Ecto.Query{} = User.ci_query_explain_gmail_alias_query()
    end

    test "user id lookups are exposed" do
      assert %Ecto.Query{} = User.ci_query_explain_user_id_by_email_query()

      assert %Ecto.Query{} =
               User.ci_query_explain_user_id_by_gmail_alias_query()
    end
  end

  describe "ci_query_explain membership YTD query builders" do
    test "ci_query_explain_membership_joins_ytd_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_membership_joins_ytd_query()
    end

    test "ci_query_explain_membership_losses_ytd_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_membership_losses_ytd_query()
    end

    test "ci_query_explain_membership_renewals_ytd_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_membership_renewals_ytd_query()
    end

    test "ci_query_explain_list_household_guest_picker_users_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_list_household_guest_picker_users_query()
    end

    test "ci_query_explain_list_household_dashboard_users_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_list_household_dashboard_users_query()
    end

    test "ci_query_explain_list_family_tab_household_users_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_list_family_tab_household_users_query()
    end

    test "ci_query_explain_list_family_management_household_users_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_list_family_management_household_users_query()
    end

    test "ci_query_explain_list_family_management_sub_accounts_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_list_family_management_sub_accounts_query()
    end

    test "ci_query_explain_lock_sub_account_for_remove_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_lock_sub_account_for_remove_query()
    end

    test "ci_query_explain_household_board_member_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_household_board_member_query()
    end

    test "ci_query_explain_household_user_ids_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_household_user_ids_query()
    end

    test "ci_query_explain_user_notification_profile_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_user_notification_profile_query()
    end

    test "ci_query_explain_lock_invitee_for_family_link_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_lock_invitee_for_family_link_query()
    end
  end

  describe "get_user_by_phone_number/1" do
    test "returns nil for unknown phone number" do
      refute Accounts.get_user_by_phone_number("+15550000000")
      refute Accounts.get_user_by_phone_number("unknown")
    end

    test "returns user when phone number matches exactly (E.164)" do
      %{id: id} = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("+14159098268")
    end

    test "returns user when phone number is US format with dashes" do
      %{id: id} = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("415-909-8268")
    end

    test "returns user when phone number is US format without country code" do
      %{id: id} = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("4159098268")
    end

    test "returns user when phone number has spaces (US)" do
      %{id: id} = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("415 909 8268")
    end

    test "returns user for Nordic number stored as E.164 (Swedish)" do
      %{id: id} = user_fixture(%{phone_number: "+46701234567"})
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("+46701234567")
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("070-123 45 67")
    end

    test "returns user when exact DB match fails but a normalized variant matches (Finnish)" do
      %{id: id} = user_fixture(%{phone_number: "+358401234567"})

      # Covers find_user_by_normalized_phone/1 success path (accounts.ex ~75-85).
      assert %User{id: ^id} = Accounts.get_user_by_phone_number("040 123 4567")
    end
  end

  describe "passkey lifecycle" do
    test "get_user_passkeys returns empty list for user with no passkeys",
         %{} do
      user = user_fixture(%{phone_number: "+14159098268"})
      assert Accounts.get_user_passkeys(user) == []
    end

    test "create_user_passkey adds a passkey and get_user_passkeys returns it",
         %{} do
      user = user_fixture(%{phone_number: "+14159098268"})

      attrs = %{
        external_id: "cred-id-1",
        public_key: <<1, 2, 3>>,
        nickname: "Device 1"
      }

      assert {:ok, %UserPasskey{} = passkey} =
               Accounts.create_user_passkey(user, attrs)

      assert passkey.user_id == user.id
      assert passkey.external_id == "cred-id-1"
      assert passkey.sign_count == 0

      passkeys = Accounts.get_user_passkeys(user)
      assert length(passkeys) == 1
      assert hd(passkeys).id == passkey.id
    end

    test "update_passkey_sign_count updates sign_count and last_used_at", %{} do
      user = user_fixture(%{phone_number: "+14159098269"})

      {:ok, passkey} =
        Accounts.create_user_passkey(user, %{
          external_id: "cred-id-2",
          public_key: <<4, 5, 6>>
        })

      assert {:ok, updated} = Accounts.update_passkey_sign_count(passkey, 3)
      assert updated.sign_count == 3
      assert updated.last_used_at != nil
    end

    test "delete_user_passkey removes the passkey", %{} do
      user = user_fixture(%{phone_number: "+14159098270"})

      {:ok, passkey} =
        Accounts.create_user_passkey(user, %{
          external_id: "cred-id-3",
          public_key: <<7, 8, 9>>
        })

      assert {:ok, _} = Accounts.delete_user_passkey(passkey)
      assert Accounts.get_user_passkeys(user) == []
    end

    test "get_user_passkeys uses preloaded passkeys when association is loaded",
         %{} do
      user = user_fixture(%{phone_number: "+14159098274"})

      {:ok, passkey} =
        Accounts.create_user_passkey(user, %{
          external_id: "cred-preload-path",
          public_key: <<1>>
        })

      loaded = Accounts.get_user!(user.id, [:passkeys])
      assert Ecto.assoc_loaded?(loaded.passkeys)

      keys = Accounts.get_user_passkeys(loaded)
      assert length(keys) == 1
      assert hd(keys).id == passkey.id
    end

    test "should_show_passkey_prompt? is true when user has no passkeys and never dismissed",
         %{} do
      user = user_fixture(%{phone_number: "+14159098271"})
      assert user.passkey_prompt_dismissed_at == nil
      assert Accounts.should_show_passkey_prompt?(user) == true
    end

    test "should_show_passkey_prompt? is false when user has passkeys", %{} do
      user = user_fixture(%{phone_number: "+14159098272"})

      Accounts.create_user_passkey(user, %{
        external_id: "cred-id-4",
        public_key: <<0>>
      })

      assert Accounts.should_show_passkey_prompt?(user) == false
    end

    test "dismiss_passkey_prompt sets passkey_prompt_dismissed_at and should_show_passkey_prompt? is false",
         %{} do
      user = user_fixture(%{phone_number: "+14159098273"})
      assert Accounts.should_show_passkey_prompt?(user) == true

      assert {:ok, updated} = Accounts.dismiss_passkey_prompt(user)
      assert updated.passkey_prompt_dismissed_at != nil
      assert Accounts.should_show_passkey_prompt?(updated) == false
    end

    test "get_user_passkey_by_external_id returns passkey", %{} do
      user = user_fixture(%{phone_number: "+14159098274"})

      {:ok, passkey} =
        Accounts.create_user_passkey(user, %{
          external_id: "cred-unique-99",
          public_key: <<10>>
        })

      found = Accounts.get_user_passkey_by_external_id("cred-unique-99")
      assert found != nil
      assert found.id == passkey.id
    end
  end

  describe "verification codes" do
    test "generate_email_verification_code returns 6-digit string", %{} do
      code = Accounts.generate_email_verification_code()
      assert is_binary(code)
      assert String.length(code) == 6
      assert code =~ ~r/^\d{6}$/
    end

    test "store and get_email_verification_code roundtrip", %{} do
      user = user_fixture(%{phone_number: "+14159098280"})
      Accounts.store_email_verification_code(user, "123456", 600)
      assert Accounts.get_email_verification_code(user) == "123456"
    end

    test "get_email_verification_code returns nil when no code is stored",
         %{} do
      user = user_fixture(%{phone_number: unique_user_phone()})
      assert Accounts.get_email_verification_code(user) == nil
    end

    test "verify_email_verification_code returns ok when code matches", %{} do
      user = user_fixture(%{phone_number: "+14159098281"})
      Accounts.store_email_verification_code(user, "654321", 600)

      assert Accounts.verify_email_verification_code(user, "654321") ==
               {:ok, :verified}
    end

    test "verify_email_verification_code returns invalid_code when code does not match",
         %{} do
      user = user_fixture(%{phone_number: "+14159098282"})
      Accounts.store_email_verification_code(user, "111111", 600)

      assert Accounts.verify_email_verification_code(user, "999999") ==
               {:error, :invalid_code}
    end

    test "verify_email_verification_code accepts 000000 in dev/test", %{} do
      user = user_fixture(%{phone_number: "+14159098283"})
      # No code stored; in dev/test "000000" is accepted as bypass
      assert Accounts.verify_email_verification_code(user, "000000") ==
               {:ok, :verified}
    end

    test "remove_email_verification_code clears code", %{} do
      user = user_fixture(%{phone_number: "+14159098284"})
      Accounts.store_email_verification_code(user, "222222", 600)
      assert Accounts.get_email_verification_code(user) == "222222"
      Accounts.remove_email_verification_code(user)
      assert Accounts.get_email_verification_code(user) == nil
    end

    test "generate_and_store_email_verification_code returns stored code",
         %{} do
      user = user_fixture(%{phone_number: "+14159098285"})
      code = Accounts.generate_and_store_email_verification_code(user, 600)
      assert String.length(code) == 6
      assert Accounts.get_email_verification_code(user) == code
    end

    test "store and verify_phone_verification_code roundtrip", %{} do
      user = user_fixture(%{phone_number: "+14159098288"})
      Accounts.store_phone_verification_code(user, "555555", 600)

      assert Accounts.verify_phone_verification_code(user, "555555") ==
               {:ok, :verified}
    end

    test "verify_phone_verification_code accepts 000000 in dev/test", %{} do
      user = user_fixture(%{phone_number: "+14159098289"})

      assert Accounts.verify_phone_verification_code(user, "000000") ==
               {:ok, :verified}
    end

    test "generate_and_store_phone_verification_code stores and returns code",
         %{} do
      user = user_fixture(%{phone_number: "+14159098290"})
      code = Accounts.generate_and_store_phone_verification_code(user, 600)
      assert String.length(code) == 6

      assert Accounts.verify_phone_verification_code(user, code) ==
               {:ok, :verified}
    end
  end

  describe "family account" do
    test "get_family_group returns only user when no family", %{} do
      user = user_fixture(%{phone_number: "+14159098291"})
      group = Accounts.get_family_group(user)
      assert length(group) == 1
      assert hd(group).id == user.id
    end

    test "primary_user? and sub_account?", %{} do
      primary = user_fixture(%{phone_number: "+14159098292"})
      assert Accounts.primary_user?(primary) == true
      assert Accounts.sub_account?(primary) == false

      sub = user_fixture(%{phone_number: "+14159098293"})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      assert Accounts.primary_user?(sub) == false
      assert Accounts.sub_account?(sub) == true
    end

    test "get_family_group returns primary and sub_accounts", %{} do
      primary = user_fixture(%{phone_number: "+14159098294"})
      sub = user_fixture(%{phone_number: "+14159098295"})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      group = Accounts.get_family_group(primary)
      assert length(group) == 2
      ids = Enum.map(group, & &1.id)
      assert primary.id in ids
      assert sub.id in ids

      assert Accounts.get_primary_user(sub).id == primary.id
      sub_accounts = Accounts.get_sub_accounts(primary)
      assert length(sub_accounts) == 1
      assert hd(sub_accounts).id == sub.id
    end

    test "list_household_guest_picker_users slims name and email fields only",
         %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098301",
          first_name: "Primary",
          last_name: "Guest"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "guest picker must not load this bio"
        })
        |> Repo.update!()

      sub =
        user_fixture(%{
          phone_number: "+14159098302",
          first_name: "Sub",
          last_name: "Guest"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {members, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_household_guest_picker_users(primary) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      ids = Enum.map(members, & &1.id)
      assert primary.id in ids
      assert sub.id in ids
      assert Enum.all?(members, &is_nil(&1.hashed_password))
      assert Enum.all?(members, &is_nil(&1.board_bio))
      assert Enum.any?(members, &(&1.email == primary.email))
      assert password_cols == 0
    end

    test "list_household_dashboard_users slims name, relationship, and avatar",
         %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098360",
          first_name: "Dana",
          last_name: "Dashboard"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "dashboard must not load this bio",
          board_position: :treasurer
        })
        |> Repo.update!()

      sub =
        user_fixture(%{
          phone_number: "+14159098361",
          first_name: "Sam",
          last_name: "Dashboard"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{family_relationship: "spouse"})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_household_dashboard_users(primary) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      {_members, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_household_dashboard_users(sub) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      by_id = Map.new(loaded, &{&1.id, &1})

      assert password_cols == 0
      assert bio_cols == 0
      assert map_size(by_id) == 2
      assert by_id[primary.id].first_name == "Dana"
      assert by_id[primary.id].board_position == :treasurer
      assert by_id[sub.id].family_relationship == :spouse
      assert Enum.all?(loaded, &is_nil(&1.hashed_password))
      assert Enum.all?(loaded, &is_nil(&1.board_bio))
      assert Enum.all?(loaded, &Ecto.assoc_loaded?(&1.current_avatar))
    end

    test "list_family_tab_household_users slims contact, state, and avatar",
         %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098370",
          first_name: "Fran",
          last_name: "Tab"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "family tab must not load this bio",
          board_position: :treasurer,
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      sub =
        user_fixture(%{
          phone_number: "+14159098371",
          first_name: "Kid",
          last_name: "Tab"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{family_relationship: "child"})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_family_tab_household_users(primary) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      {_members, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_family_tab_household_users(sub) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      by_id = Map.new(loaded, &{&1.id, &1})

      assert password_cols == 0
      assert bio_cols == 0
      assert map_size(by_id) == 2
      assert by_id[primary.id].first_name == "Fran"
      assert by_id[primary.id].email == primary.email
      assert by_id[primary.id].phone_number == primary.phone_number
      assert by_id[primary.id].board_position == :treasurer
      assert by_id[primary.id].lifetime_membership_awarded_at
      assert by_id[sub.id].family_relationship == :child
      assert by_id[sub.id].email == sub.email
      assert Enum.all?(loaded, &is_nil(&1.hashed_password))
      assert Enum.all?(loaded, &is_nil(&1.board_bio))
      assert Enum.all?(loaded, &Ecto.assoc_loaded?(&1.current_avatar))
    end

    test "list_family_management_household_users slims name, email, and board position",
         %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098380",
          first_name: "Pat",
          last_name: "Host"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "family management must not load this bio",
          board_position: :treasurer
        })
        |> Repo.update!()

      sub =
        user_fixture(%{
          phone_number: "+14159098381",
          first_name: "Kid",
          last_name: "Host"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{family_relationship: "child"})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_family_management_household_users(sub) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      {_members, avatar_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_family_management_household_users(primary) end,
          pattern: ~r/FROM "avatars"/i,
          caller_pids: [self()]
        )

      by_id = Map.new(loaded, &{&1.id, &1})

      assert password_cols == 0
      assert avatar_cols == 0
      assert map_size(by_id) == 2
      assert by_id[primary.id].first_name == "Pat"
      assert by_id[primary.id].email == primary.email
      assert by_id[primary.id].board_position == :treasurer
      assert by_id[sub.id].family_relationship == :child
      assert by_id[sub.id].email == sub.email
      assert Enum.all?(loaded, &is_nil(&1.hashed_password))
      assert Enum.all?(loaded, &is_nil(&1.board_bio))
    end

    test "list_family_management_sub_accounts omits the primary holder", %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098382",
          first_name: "Sam",
          last_name: "Primary"
        })

      sub =
        user_fixture(%{
          phone_number: "+14159098383",
          first_name: "Lee",
          last_name: "Linked"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{
          family_relationship: "spouse",
          board_bio: "sub-account list must not load this bio"
        })
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_family_management_sub_accounts(primary) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert Enum.map(loaded, & &1.id) == [sub.id]
      assert hd(loaded).email == sub.email
      assert hd(loaded).family_relationship == :spouse
      assert is_nil(hd(loaded).hashed_password)
      assert is_nil(hd(loaded).board_bio)
    end

    test "household_board_member slims board identity without password hashes",
         %{} do
      primary =
        user_fixture(%{
          phone_number: "+14159098362",
          first_name: "Bo",
          last_name: "Ard"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "board member must not load this bio"
        })
        |> Repo.update!()

      sub =
        user_fixture(%{
          phone_number: "+14159098363",
          first_name: "Kid",
          last_name: "Ard"
        })

      sub =
        sub
        |> Ecto.Changeset.change(%{board_position: :vice_president})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      {member, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.household_board_member(primary) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert member.id == sub.id
      assert member.first_name == "Kid"
      assert member.board_position == :vice_president
      assert is_nil(member.hashed_password)
      assert is_nil(member.board_bio)
      assert is_nil(Accounts.household_board_member(user_fixture()))
    end

    test "get_active_board_member slims contact fields without password hashes",
         %{} do
      treasurer =
        user_fixture(%{
          phone_number: "+14159098370",
          first_name: "Tess",
          last_name: "Treasurer"
        })
        |> Ecto.Changeset.change(%{
          board_position: :treasurer,
          board_bio: "treasurer must not load this bio"
        })
        |> Repo.update!()

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_active_board_member(:treasurer) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert loaded.id == treasurer.id
      assert loaded.first_name == "Tess"
      assert loaded.email == treasurer.email
      assert is_nil(loaded.hashed_password)
      assert is_nil(loaded.board_bio)

      treasurer
      |> Ecto.Changeset.change(%{state: :suspended})
      |> Repo.update!()

      assert is_nil(Accounts.get_active_board_member(:treasurer))
    end

    test "get_family_group_user_ids returns all family user ids", %{} do
      primary = user_fixture(%{phone_number: "+14159098296"})
      sub = user_fixture(%{phone_number: "+14159098297"})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      ids = Accounts.get_family_group_user_ids(primary)
      assert length(ids) == 2
      assert primary.id in ids
      assert sub.id in ids

      {from_sub, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_family_group_user_ids(sub) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert Enum.sort(from_sub) == Enum.sort(ids)
      assert password_cols == 0
    end

    test "remove_sub_account clears primary_user_id", %{} do
      primary = user_fixture(%{phone_number: "+14159098298"})
      sub = user_fixture(%{phone_number: "+14159098299"})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary.id)
        |> Repo.update!()

      assert {:ok, updated} = Accounts.remove_sub_account(sub, primary)
      assert updated.primary_user_id == nil

      group = Accounts.get_family_group(primary)
      assert length(group) == 1
      assert hd(group).id == primary.id
    end

    test "remove_sub_account syncs board volunteer billing for primary household" do
      primary = user_fixture(%{phone_number: "+14159098350"})
      sub = user_fixture(%{phone_number: "+14159098351"})

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update!()

      {:ok, sub} = Accounts.assign_board_position(sub, :secretary)

      assert Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      primary = Repo.preload(primary, :sub_accounts)

      assert {:ok, _} = Accounts.remove_sub_account(sub, primary)

      refute Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      assert_receive {:board_volunteer_sync, primary_id}
                     when primary_id == primary.id
    end

    test "remove_sub_account does not sync board billing when nobody is on the board" do
      primary = user_fixture(%{phone_number: "+14159098360"})
      sub = user_fixture(%{phone_number: "+14159098361"})

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update!()

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      assert {:ok, _} = Accounts.remove_sub_account(sub, primary)
      refute_receive {:board_volunteer_sync, _}
    end

    test "remove_sub_account returns error when sub does not belong to primary",
         %{} do
      primary1 = user_fixture(%{phone_number: "+14159098300"})
      primary2 = user_fixture(%{phone_number: "+14159098301"})
      sub = user_fixture(%{phone_number: "+14159098302"})

      sub =
        sub
        |> Ecto.Changeset.change(%{})
        |> Ecto.Changeset.put_change(:primary_user_id, primary1.id)
        |> Repo.update!()

      assert {:error, :unauthorized} =
               Accounts.remove_sub_account(sub, primary2)
    end

    test "remove_sub_account refuses stale slim primary_user_id after re-link" do
      primary_a = user_fixture(%{phone_number: "+14159098370"})
      primary_b = user_fixture(%{phone_number: "+14159098371"})
      sub = user_fixture(%{phone_number: "+14159098372"})

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary_a.id,
          family_relationship: "child"
        })
        |> Repo.update!()

      # Member family-management (#1919) and admin family tab (#1900) pass a
      # slim household row from page load. Simulate that stale struct after the
      # member has already been linked to another household.
      stale_slim = %User{
        id: sub.id,
        primary_user_id: primary_a.id,
        family_relationship: "child",
        board_position: nil,
        first_name: sub.first_name,
        last_name: sub.last_name,
        email: sub.email
      }

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary_b.id,
          family_relationship: "spouse"
        })
        |> Repo.update!()

      assert {:error, :unauthorized} =
               Accounts.remove_sub_account(stale_slim, primary_a)

      refreshed = Accounts.get_user!(sub.id)
      assert refreshed.primary_user_id == primary_b.id
      assert refreshed.family_relationship in [:spouse, "spouse"]
    end

    test "remove_sub_account uses locked board_position for grace, not stale slim nil" do
      primary = user_fixture(%{phone_number: "+14159098373"})
      sub = user_fixture(%{phone_number: "+14159098374"})

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update!()

      {:ok, sub} = Accounts.assign_board_position(sub, :secretary)

      # Stale slim from page load before the board assignment.
      stale_slim = %User{
        id: sub.id,
        primary_user_id: primary.id,
        family_relationship: "child",
        board_position: nil,
        first_name: sub.first_name,
        last_name: sub.last_name,
        email: sub.email
      }

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      assert {:ok, _} = Accounts.remove_sub_account(stale_slim, primary)

      refute Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      primary_id = primary.id
      assert_receive {:board_volunteer_sync, ^primary_id}
    end

    @tag process_caches: true
    test "remove_sub_account busts cached profile so membership access is revoked" do
      Cachex.clear(:ysc_cache)

      primary = user_with_lifetime_membership(%{phone_number: "+14159098303"})
      sub = user_fixture(%{phone_number: "+14159098304"})

      sub =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update!()

      UserProfileCache.get_user!(sub.id, [])
      UserProfileCache.get_user!(primary.id, [:sub_accounts])

      cached_sub = Accounts.get_user!(sub.id, [])
      assert Accounts.has_active_membership?(cached_sub)

      assert {:ok, _} = Accounts.remove_sub_account(sub, primary)

      refreshed_sub = Accounts.get_user!(sub.id, [])
      assert is_nil(refreshed_sub.primary_user_id)
      refute Accounts.has_active_membership?(refreshed_sub)

      refreshed_primary = Accounts.get_user!(primary.id, [:sub_accounts])
      assert refreshed_primary.sub_accounts == []
    end
  end

  describe "get_user/2" do
    test "returns user by id" do
      user = user_fixture(%{phone_number: "+14159098268"})
      found = Accounts.get_user(user.id)
      assert found.id == user.id
    end

    test "returns nil for non-existent id" do
      refute Accounts.get_user(Ecto.ULID.generate())
    end

    test "preloads associations when specified" do
      user = user_fixture(%{phone_number: "+14159098268"})
      found = Accounts.get_user(user.id, [:subscriptions])
      assert Ecto.assoc_loaded?(found.subscriptions)
    end
  end

  describe "get_user_notification_profile/1" do
    test "returns notification columns without password hashes" do
      user =
        user_fixture(%{phone_number: "+14159098268"})
        |> Ecto.Changeset.change(%{
          board_bio: "must not load this bio",
          account_notifications_sms: true,
          event_notifications_sms: false,
          event_notifications: false
        })
        |> Repo.update!()

      {found, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_user_notification_profile(user.id) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert found.id == user.id
      assert found.email == user.email
      assert found.phone_number == user.phone_number
      assert found.account_notifications_sms == true
      assert found.event_notifications_sms == false
      assert found.event_notifications == false
      assert found.state == user.state
      assert is_nil(found.hashed_password)
      assert is_nil(found.board_bio)
      assert password_cols == 0
    end

    test "returns nil for a missing user" do
      refute Accounts.get_user_notification_profile(Ecto.ULID.generate())
    end

    test "returns nil for nil" do
      refute Accounts.get_user_notification_profile(nil)
    end
  end

  describe "get_user_email_identity/1" do
    test "returns greeting and membership-gate columns without password hashes" do
      awarded_at = DateTime.truncate(DateTime.utc_now(), :second)

      user =
        user_fixture()
        |> Ecto.Changeset.change(%{
          board_bio: "must not load this bio",
          lifetime_membership_awarded_at: awarded_at
        })
        |> Repo.update!()

      {found, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_user_email_identity(user.id) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert found.id == user.id
      assert found.email == user.email
      assert found.first_name == user.first_name
      assert found.lifetime_membership_awarded_at == awarded_at

      assert found.post_migration_onboarding_completed_at ==
               user.post_migration_onboarding_completed_at

      assert is_nil(found.primary_user_id)
      assert is_nil(found.hashed_password)
      assert is_nil(found.board_bio)
      assert password_cols == 0
    end

    test "returns nil for a missing user" do
      refute Accounts.get_user_email_identity(Ecto.ULID.generate())
    end

    test "returns nil for nil" do
      refute Accounts.get_user_email_identity(nil)
    end
  end

  describe "get_user_from_stripe_id/1" do
    test "returns user by stripe_id" do
      user = user_fixture(%{phone_number: "+14159098268"})

      user =
        user
        |> Ecto.Changeset.change(stripe_id: "cus_test123")
        |> Repo.update!()

      found = Accounts.get_user_from_stripe_id("cus_test123")
      assert found.id == user.id
    end

    test "returns nil for non-existent stripe_id" do
      refute Accounts.get_user_from_stripe_id("cus_nonexistent")
    end
  end

  describe "search_users/2" do
    test "searches users by name" do
      user =
        user_fixture(%{
          first_name: "John",
          last_name: "Doe",
          phone_number: "+14159098268"
        })

      results = Accounts.search_users("John")
      assert Enum.any?(results, &(&1.id == user.id))
    end

    test "searches users by email" do
      user =
        user_fixture(%{
          email: "john.doe@example.com",
          phone_number: "+14159098268"
        })

      results = Accounts.search_users("john.doe@example.com")
      assert Enum.any?(results, &(&1.id == user.id))
    end

    test "respects limit option" do
      for i <- 1..15 do
        # Generate valid phone numbers (US format: +1XXXXXXXXXX, 11 digits total)
        phone_suffix = String.pad_leading(Integer.to_string(i), 2, "0")

        user_fixture(%{
          first_name: "John#{i}",
          phone_number: "+141590982#{phone_suffix}"
        })
      end

      results = Accounts.search_users("John", limit: 10)
      assert length(results) <= 10
    end

    test "treats LIKE wildcards in the query literally" do
      user =
        user_fixture(%{
          first_name: "Wild",
          last_name: "Card",
          phone_number: "+14159098268"
        })

      assert Accounts.search_users("%%") == []
      assert Accounts.search_users("W_ld") == []
      refute Enum.any?(Accounts.search_users("%d"), &(&1.id == user.id))
      assert Enum.any?(Accounts.search_users("Wild"), &(&1.id == user.id))
    end

    test "select: option omits hashed_password and skips the avatar preload" do
      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{
          first_name: "SlimSearch#{unique}",
          last_name: "Member",
          phone_number: "+14159098268"
        })

      {results, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Accounts.search_users("SlimSearch#{unique}",
              select: [:id, :email, :first_name, :last_name]
            )
          end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert [%{id: id, first_name: "SlimSearch" <> _}] = results
      assert id == user.id
      assert is_nil(hd(results).hashed_password)
      assert password_cols == 0

      {_results, avatar_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Accounts.search_users("SlimSearch#{unique}",
              select: [:id, :email, :first_name, :last_name]
            )
          end,
          pattern: ~r/FROM "avatars"/i,
          caller_pids: [self()]
        )

      assert avatar_cols == 0
    end
  end

  describe "search_users_for_family_link/1" do
    test "omits hashed_password and skips the avatar preload" do
      unique = System.unique_integer([:positive])

      user =
        user_fixture(%{
          first_name: "FamilyLink#{unique}",
          last_name: "Member",
          phone_number: "+14159098268",
          board_bio: "family-link typeahead must not load this bio"
        })
        |> Ecto.Changeset.change(%{board_position: :treasurer})
        |> Repo.update!()

      {results, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Accounts.search_users_for_family_link("FamilyLink#{unique}")
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      found = Enum.find(results, &(&1.id == user.id))
      assert found
      assert found.first_name == user.first_name
      assert found.email == user.email
      assert found.board_position == :treasurer
      assert is_nil(found.primary_user_id)
      assert is_nil(found.hashed_password)
      assert is_nil(found.board_bio)
      assert password_cols == 0

      {_results, avatar_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Accounts.search_users_for_family_link("FamilyLink#{unique}")
          end,
          pattern: ~r/FROM "avatars"/i,
          caller_pids: [self()]
        )

      assert avatar_cols == 0
    end

    test "admin_link_user_to_family accepts a slim search result" do
      unique = System.unique_integer([:positive])

      primary =
        user_fixture(%{
          first_name: "FamilyHost#{unique}",
          phone_number: "+14159098269"
        })
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      member =
        user_fixture(%{
          first_name: "FamilyGuest#{unique}",
          last_name: "Member",
          phone_number: "+14159098270"
        })

      [found] = Accounts.search_users_for_family_link("FamilyGuest#{unique}")
      assert found.id == member.id
      assert is_nil(found.hashed_password)

      assert {:ok, linked} =
               Accounts.admin_link_user_to_family(primary, found,
                 relationship: :child
               )

      assert linked.primary_user_id == primary.id
      assert Accounts.get_user!(member.id).primary_user_id == primary.id
    end

    test "slim search result still rejects an already-linked user" do
      unique = System.unique_integer([:positive])

      primary =
        user_fixture(%{
          first_name: "FamilyRejectHost#{unique}",
          phone_number: "+14159098271"
        })
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      other_primary =
        user_fixture(%{
          first_name: "FamilyOtherHost#{unique}",
          phone_number: "+14159098272"
        })
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      member =
        user_fixture(%{
          first_name: "FamilyAlready#{unique}",
          last_name: "Linked",
          phone_number: "+14159098273"
        })

      assert {:ok, member} =
               Accounts.admin_link_user_to_family(other_primary, member,
                 relationship: :child
               )

      [found] = Accounts.search_users_for_family_link("FamilyAlready#{unique}")
      assert found.id == member.id
      assert found.primary_user_id == other_primary.id
      assert is_nil(found.hashed_password)

      assert {:error, :already_linked_to_family} =
               Accounts.admin_link_user_to_family(primary, found,
                 relationship: :child
               )
    end

    test "stale slim search result cannot steal a user already linked elsewhere" do
      unique = System.unique_integer([:positive])

      primary =
        user_fixture(%{
          first_name: "FamilyStealHost#{unique}",
          phone_number: "+14159098274"
        })
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      other_primary =
        user_fixture(%{
          first_name: "FamilyStealOther#{unique}",
          phone_number: "+14159098275"
        })
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      member =
        user_fixture(%{
          first_name: "FamilySteal#{unique}",
          last_name: "Member",
          phone_number: "+14159098276"
        })

      [found] = Accounts.search_users_for_family_link("FamilySteal#{unique}")
      assert found.id == member.id
      assert is_nil(found.primary_user_id)

      assert {:ok, _} =
               Accounts.admin_link_user_to_family(other_primary, member,
                 relationship: :child
               )

      assert {:error, :already_linked_to_family} =
               Accounts.admin_link_user_to_family(primary, found,
                 relationship: :child
               )

      assert Accounts.get_user!(member.id).primary_user_id == other_primary.id
    end
  end

  describe "list_event_notification_recipients/0" do
    test "returns opted-in active users without loading hashed_password" do
      opted_in =
        user_fixture(%{
          first_name: "NotifyIn",
          phone_number: "+14159098701"
        })

      {:ok, _} =
        Accounts.update_notification_preferences(opted_in, %{
          event_notifications: true
        })

      opted_out =
        user_fixture(%{
          first_name: "NotifyOut",
          phone_number: "+14159098702"
        })

      {:ok, _} =
        Accounts.update_notification_preferences(opted_out, %{
          event_notifications: false
        })

      pending =
        user_fixture(%{
          first_name: "NotifyPending",
          state: :pending_approval,
          phone_number: "+14159098703"
        })

      recipients = Accounts.list_event_notification_recipients()
      ids = MapSet.new(recipients, & &1.id)

      assert MapSet.member?(ids, opted_in.id)
      refute MapSet.member?(ids, opted_out.id)
      refute MapSet.member?(ids, pending.id)

      recipient = Enum.find(recipients, &(&1.id == opted_in.id))
      assert recipient.email == opted_in.email
      assert recipient.first_name == opted_in.first_name
      assert is_nil(recipient.hashed_password)
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email_and_password(
               "unknown@example.com",
               "hello world!"
             )
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture(%{phone_number: "+14159098268"})
      refute Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid" do
      %{id: id} = user = user_fixture(%{phone_number: "+14159098268"})

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(
                 user.email,
                 valid_user_password()
               )
    end

    test "returns legacy dotted Gmail users when login uses canonical or alias form" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "login.#{tag}@gmail.com"
      canonical_email = "login#{tag}@gmail.com"

      %{id: id, email: ^dotted_email} =
        legacy_gmail_user_fixture(%{email: dotted_email})

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(
                 canonical_email,
                 valid_user_password()
               )

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(
                 "login.#{tag}+inbox@gmail.com",
                 valid_user_password()
               )
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!(Ecto.ULID.generate())
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture(%{phone_number: "+14159098268"})
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "has_active_membership?/1" do
    test "returns false for user without membership" do
      user = user_fixture(%{phone_number: "+14159098268"})
      refute Accounts.has_active_membership?(user)
    end

    test "returns true for user with lifetime membership" do
      user = user_fixture(%{phone_number: "+14159098268"})

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()
        |> Repo.reload!()

      assert Accounts.has_active_membership?(user)
    end
  end

  describe "has_lifetime_membership?/1" do
    test "returns true when lifetime_membership_awarded_at is set" do
      user = user_fixture(%{phone_number: "+14159098268"})

      user =
        user
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()
        |> Repo.reload!()

      assert Accounts.has_lifetime_membership?(user)
    end

    test "returns false when lifetime_membership_awarded_at is nil" do
      user = user_fixture(%{phone_number: "+14159098268"})
      refute Accounts.has_lifetime_membership?(user)
    end
  end

  describe "list_paginated_users/2" do
    test "admin search treats % and _ literally in name prefix patterns" do
      user_fixture(%{
        first_name: "Pct",
        last_name: "Literal",
        phone_number: unique_user_phone()
      })

      params = %{page: 1, page_size: 10}

      for term <- ["%", "_", "P_t", "% Literal"] do
        assert {:ok, {users, _meta}} =
                 Accounts.list_paginated_users(params, term)

        assert users == [], "expected no matches for #{inspect(term)}"
      end

      assert {:ok, {[_ | _], _meta}} =
               Accounts.list_paginated_users(params, "Pct")
    end

    test "returns paginated users" do
      _user1 = user_fixture(%{phone_number: "+14159098268"})
      _user2 = user_fixture(%{phone_number: "+14159098269"})

      params = %{page: 1, page_size: 10}
      assert {:ok, {users, meta}} = Accounts.list_paginated_users(params)

      assert is_list(users)
      assert meta.current_page == 1
      assert meta.page_size == 10
    end

    test "slims registration forms without long-text application answers" do
      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          first_name: "Slimform",
          last_name: "Applicant"
        })

      completed = DateTime.utc_now() |> DateTime.truncate(:second)

      signup_application_fixture(user, %{
        completed: completed,
        hear_about_the_club: "must not load this answer",
        link_to_scandinavia: "must not load this essay"
      })

      {users, essay_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            {:ok, {users, _meta}} =
              Accounts.list_paginated_users(
                %{page: 1, page_size: 50},
                "Slimform"
              )

            users
          end,
          pattern:
            ~r/hear_about_the_club|link_to_scandinavia|lived_in_scandinavia/i,
          caller_pids: [self()]
        )

      found = Enum.find(users, &(&1.id == user.id))
      assert found
      assert found.registration_form.completed == completed
      assert is_nil(found.registration_form.hear_about_the_club)
      assert is_nil(found.registration_form.link_to_scandinavia)
      assert Ecto.assoc_loaded?(found.current_avatar)
      assert essay_cols == 0
    end

    test "filters by search term" do
      user = user_fixture(%{first_name: "John", phone_number: "+14159098268"})
      _other = user_fixture(%{first_name: "Jane", phone_number: "+14159098269"})

      params = %{page: 1, page_size: 10}

      assert {:ok, {users, _meta}} =
               Accounts.list_paginated_users(params, "John")

      assert Enum.any?(users, &(&1.id == user.id))
    end

    test "empty search term delegates to list_paginated_users/1" do
      _user = user_fixture(%{phone_number: "+14159098271"})
      params = %{page: 1, page_size: 10}

      assert {:ok, {users_a, meta_a}} = Accounts.list_paginated_users(params)

      assert {:ok, {users_b, meta_b}} =
               Accounts.list_paginated_users(params, "")

      assert length(users_a) == length(users_b)
      assert meta_a.total_count == meta_b.total_count
    end

    test "multi-column order_by with membership_type restores sort metadata at original index" do
      _user = user_fixture(%{phone_number: "+14159098268"})

      # membership_type is at index 1 — after last_name.
      params = %{
        "page" => "1",
        "page_size" => "10",
        "order_by" => ["last_name", "membership_type"],
        "order_directions" => ["asc", "desc"]
      }

      assert {:ok, {_users, meta}} = Accounts.list_paginated_users(params)

      # membership_type must be restored at index 1, preserving last_name at 0.
      assert meta.flop.order_by == [:last_name, :membership_type]
      assert meta.flop.order_directions == [:asc, :desc]
    end

    test "multi-column order_by respects the requested column precedence, not extraction order" do
      # first_name is a real, native-sortable column; application_date is a
      # computed field pulled out of the query before Flop sees it. Regression
      # test for a bug where the computed field's raw SQL sort always won
      # precedence over native fields, regardless of where it appeared in
      # order_by — so a `first_name` sort silently did nothing whenever it was
      # combined with `application_date` (or any other extracted field).
      amy =
        user_fixture(%{phone_number: unique_user_phone(), first_name: "Amy"})

      signup_application_fixture(amy, %{
        completed:
          DateTime.add(DateTime.utc_now(), -10, :day)
          |> DateTime.truncate(:second)
      })

      zoe =
        user_fixture(%{phone_number: unique_user_phone(), first_name: "Zoe"})

      signup_application_fixture(zoe, %{
        completed:
          DateTime.add(DateTime.utc_now(), -1, :day)
          |> DateTime.truncate(:second)
      })

      params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["first_name", "application_date"],
        "order_directions" => ["asc", "desc"]
      }

      assert {:ok, {users, meta}} = Accounts.list_paginated_users(params)

      assert meta.flop.order_by == [:first_name, :application_date]
      assert meta.flop.order_directions == [:asc, :desc]

      ids = Enum.map(users, & &1.id)

      # first_name asc must dominate even though application_date (desc)
      # would put Zoe (newer application) ahead of Amy (older application).
      assert Enum.find_index(ids, &(&1 == amy.id)) <
               Enum.find_index(ids, &(&1 == zoe.id))
    end

    test "membership_type sort-only restores metadata at index 0 ahead of Flop defaults" do
      _user = user_fixture(%{phone_number: "+14159098270"})

      params = %{
        "page" => "1",
        "page_size" => "10",
        "order_by" => ["membership_type"],
        "order_directions" => ["asc"]
      }

      assert {:ok, {_users, meta}} = Accounts.list_paginated_users(params)

      # membership_type is applied directly (no Flop default order tacked
      # on) since it's the only field the caller asked for.
      assert meta.flop.order_by == [:membership_type]
      assert meta.flop.order_directions == [:asc]
    end

    test "list_paginated_users/1 returns error for invalid Flop params" do
      assert {:error, %Flop.Meta{errors: errors}} =
               Accounts.list_paginated_users(%{"limit" => "not_a_number"})

      assert Keyword.has_key?(errors, :limit)
    end

    test "list_paginated_users/1 returns a Flop validation error for an unknown order_by field" do
      # Unrecognized fields must still surface a proper Flop validation error
      # instead of being silently dropped from the sort.
      params = %{
        "page" => "1",
        "page_size" => "10",
        "order_by" => ["not_a_real_field"],
        "order_directions" => ["asc"]
      }

      assert {:error, %Flop.Meta{}} = Accounts.list_paginated_users(params)
    end

    test "list_paginated_users/1 defaults a missing direction to asc when order_directions is shorter than order_by" do
      params = %{
        "page" => "1",
        "page_size" => "10",
        "order_by" => ["first_name", "last_name"],
        "order_directions" => ["desc"]
      }

      assert {:ok, {_users, meta}} = Accounts.list_paginated_users(params)

      assert meta.flop.order_by == [:first_name, :last_name]
      assert meta.flop.order_directions == [:desc, :asc]
    end

    test "list_paginated_users/2 with nil search_term delegates to list_paginated_users/1" do
      _user = user_fixture(%{phone_number: "+14159098273"})
      params = %{page: 1, page_size: 10}

      assert {:ok, {users_a, meta_a}} = Accounts.list_paginated_users(params)

      assert {:ok, {users_b, meta_b}} =
               Accounts.list_paginated_users(params, nil)

      assert length(users_a) == length(users_b)
      assert meta_a.total_count == meta_b.total_count
    end
  end

  describe "list_paginated_users/1,2 application_date sort" do
    test "defaults to application_date desc when no explicit sort is given" do
      older = user_fixture(%{phone_number: unique_user_phone()})

      signup_application_fixture(older, %{
        completed:
          DateTime.add(DateTime.utc_now(), -10, :day)
          |> DateTime.truncate(:second)
      })

      newer = user_fixture(%{phone_number: unique_user_phone()})

      signup_application_fixture(newer, %{
        completed:
          DateTime.add(DateTime.utc_now(), -1, :day)
          |> DateTime.truncate(:second)
      })

      params = %{"page" => "1", "page_size" => "50"}

      assert {:ok, {users, meta}} = Accounts.list_paginated_users(params)

      # application_date is applied directly (no Flop default order tacked
      # on) since it's the only field being sorted on.
      assert meta.flop.order_by == [:application_date]
      assert meta.flop.order_directions == [:desc]

      ids = Enum.map(users, & &1.id)

      assert Enum.find_index(ids, &(&1 == newer.id)) <
               Enum.find_index(ids, &(&1 == older.id))
    end

    test "defaults to application_date desc for atom-keyed params (no key-mixing crash)" do
      _user = user_fixture(%{phone_number: unique_user_phone()})

      assert {:ok, {_users, meta}} =
               Accounts.list_paginated_users(%{page: 1, page_size: 10})

      assert List.first(meta.flop.order_by) == :application_date
      assert List.first(meta.flop.order_directions) == :desc
    end

    test "explicit application_date asc sort orders oldest first and restores meta" do
      older = user_fixture(%{phone_number: unique_user_phone()})

      signup_application_fixture(older, %{
        completed:
          DateTime.add(DateTime.utc_now(), -10, :day)
          |> DateTime.truncate(:second)
      })

      newer = user_fixture(%{phone_number: unique_user_phone()})

      signup_application_fixture(newer, %{
        completed:
          DateTime.add(DateTime.utc_now(), -1, :day)
          |> DateTime.truncate(:second)
      })

      params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["application_date"],
        "order_directions" => ["asc"]
      }

      assert {:ok, {users, meta}} = Accounts.list_paginated_users(params)

      assert meta.flop.order_by == [:application_date]
      assert meta.flop.order_directions == [:asc]

      ids = Enum.map(users, & &1.id)

      assert Enum.find_index(ids, &(&1 == older.id)) <
               Enum.find_index(ids, &(&1 == newer.id))
    end

    test "falls back to reviewed_at, then inserted_at, when completed is missing" do
      no_application = user_fixture(%{phone_number: unique_user_phone()})

      reviewed_only = user_fixture(%{phone_number: unique_user_phone()})

      app =
        signup_application_fixture(reviewed_only, %{
          reviewed_at:
            DateTime.add(DateTime.utc_now(), -5, :day)
            |> DateTime.truncate(:second)
        })

      # `completed` has a DB-level `default: fragment("now()")` (see
      # priv/repo/migrations/20240202172537_add_signup_application.exs), and
      # Ecto omits nil struct fields from INSERT - so inserting with
      # `completed: nil` doesn't actually persist NULL (Postgres' default
      # fires instead). Force it to NULL via an explicit UPDATE instead.
      app
      |> Ecto.Changeset.change(completed: nil)
      |> Repo.update!()

      params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["application_date"],
        "order_directions" => ["desc"]
      }

      assert {:ok, {users, _meta}} = Accounts.list_paginated_users(params)

      ids = Enum.map(users, & &1.id)
      assert no_application.id in ids
      assert reviewed_only.id in ids

      # no_application falls back to inserted_at (just now) - newer than
      # reviewed_only's reviewed_at fallback (5 days ago) - so it sorts first.
      assert Enum.find_index(ids, &(&1 == no_application.id)) <
               Enum.find_index(ids, &(&1 == reviewed_only.id))
    end

    test "search results rank by relevance, not application_date, when no explicit sort is given" do
      user =
        user_fixture(%{
          first_name: "Searchrank",
          last_name: "User",
          phone_number: unique_user_phone()
        })

      params = %{"page" => "1", "page_size" => "10"}

      assert {:ok, {users, _meta}} =
               Accounts.list_paginated_users(params, "Searchrank")

      assert Enum.any?(users, &(&1.id == user.id))
    end
  end

  describe "update_user_profile/2" do
    test "updates user profile" do
      user = user_fixture(%{phone_number: "+14159098268"})
      attrs = %{first_name: "Updated Name"}

      assert {:ok, updated} = Accounts.update_user_profile(user, attrs)
      assert updated.first_name == "Updated Name"
    end
  end

  describe "update_notification_preferences/2" do
    test "updates notification preferences (newsletter state lives in newsletter_subscribers)" do
      user = user_fixture(%{phone_number: "+14159098268"})

      attrs = %{
        "newsletter_notifications" => "false",
        "account_notifications" => "true",
        "event_notifications" => "true",
        "event_notifications_sms" => "false",
        "account_notifications_sms" => "false"
      }

      assert {:ok, updated} =
               Accounts.update_notification_preferences(user, attrs)

      # Newsletter preference is synced to newsletter_subscribers by the LiveView; here we only assert update succeeds
      assert updated.id == user.id
    end
  end

  describe "disable_event_notifications/1" do
    test "disables event notifications for a matching user" do
      user = user_fixture(%{phone_number: "+14159098268"})
      assert user.event_notifications == true

      assert {:ok, updated} = Accounts.disable_event_notifications(user.email)
      assert updated.event_notifications == false
      assert Accounts.get_user_by_email(user.email).event_notifications == false
    end

    test "returns :not_found when no user matches the email" do
      assert {:ok, :not_found} =
               Accounts.disable_event_notifications("nobody@example.com")
    end

    test "returns :already_disabled when preference is already off" do
      user = user_fixture(%{phone_number: "+14159098268"})

      {:ok, user} =
        Accounts.update_notification_preferences(user, %{
          "event_notifications" => "false"
        })

      assert {:ok, :already_disabled} =
               Accounts.disable_event_notifications(user.email)
    end
  end

  describe "update_billing_address/2" do
    test "updates billing address" do
      user = user_fixture(%{phone_number: "+14159098268"})

      attrs = %{
        "address" => "123 New St",
        "city" => "San Francisco",
        "postal_code" => "94105",
        "country" => "US"
      }

      assert {:ok, _updated} = Accounts.update_billing_address(user, attrs)
    end
  end

  describe "get_billing_address/1" do
    test "returns billing address for user" do
      user = user_fixture(%{phone_number: "+14159098268"})
      address = Accounts.get_billing_address(user)
      # May be nil if no address set
      assert is_nil(address) || is_struct(address, Ysc.Accounts.Address)
    end
  end

  describe "register_user/1" do
    test "requires email, first_name and last_name to be set" do
      {:error, changeset} = Accounts.register_user(%{})

      assert %{
               email: ["can't be blank"],
               first_name: ["can't be blank"],
               last_name: ["can't be blank"]
             } = errors_on(changeset)
    end

    test "validates email when given" do
      {:error, changeset} = Accounts.register_user(%{email: "not valid"})

      assert %{
               email: ["must have the @ sign and no spaces"],
               first_name: ["can't be blank"],
               last_name: ["can't be blank"]
             } = errors_on(changeset)
    end

    test "validates maximum values for email for security" do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.register_user(%{email: too_long, password: too_long})

      assert "should be at most 160 character(s)" in errors_on(changeset).email
      refute Map.has_key?(errors_on(changeset), :password)
    end

    test "validates email uniqueness" do
      %{email: email} = user_fixture(%{phone_number: "+14159098268"})

      {:error, changeset} =
        Accounts.register_user(%{
          email: email,
          phone_number: "+14159098260",
          first_name: "John",
          last_name: "Doe",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email

      # Now try with the upper cased email too, to check that email case is ignored.
      {:error, changeset} =
        Accounts.register_user(%{
          email: String.upcase(email),
          phone_number: "+14159098260",
          first_name: "John",
          last_name: "Doe",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "prevents duplicate Gmail signups with dots in email" do
      user_fixture(%{email: "johndoe@gmail.com", phone_number: "+14159098268"})

      {:error, changeset} =
        Accounts.register_user(%{
          email: "john.doe@gmail.com",
          phone_number: "+14159098260",
          first_name: "John",
          last_name: "Doe",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "prevents duplicate Gmail signups with plus-addressing" do
      user_fixture(%{email: "testuser@gmail.com", phone_number: "+14159098268"})

      {:error, changeset} =
        Accounts.register_user(%{
          email: "testuser+tag@gmail.com",
          phone_number: "+14159098260",
          first_name: "Test",
          last_name: "User",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "prevents duplicate Gmail signups with dots and plus-addressing combined" do
      user_fixture(%{email: "johndoe@gmail.com", phone_number: "+14159098268"})

      {:error, changeset} =
        Accounts.register_user(%{
          email: "john.doe+test@gmail.com",
          phone_number: "+14159098260",
          first_name: "John",
          last_name: "Doe",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "rejects signup that would shadow a legacy dotted Gmail address" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "legacy.#{tag}@gmail.com"
      canonical_email = "legacy#{tag}@gmail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: dotted_email,
        first_name: "Legacy",
        last_name: "Member",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      {:error, changeset} =
        Accounts.register_user(%{
          email: canonical_email,
          phone_number: unique_user_phone(),
          first_name: "Attacker",
          last_name: "Shadow",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email

      assert %User{email: ^dotted_email} =
               Accounts.get_user_by_email(canonical_email)
    end

    test "rejects signup that would shadow a legacy plus-tagged Gmail address" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      plus_email = "plus#{tag}+old@gmail.com"
      canonical_email = "plus#{tag}@gmail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: plus_email,
        first_name: "Legacy",
        last_name: "Plus",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      {:error, changeset} =
        Accounts.register_user(%{
          email: canonical_email,
          phone_number: unique_user_phone(),
          first_name: "Attacker",
          last_name: "Shadow",
          password: "valid password"
        })

      assert "has already been taken" in errors_on(changeset).email
    end

    test "normalizes Gmail email when registering new user" do
      {:ok, user} =
        Accounts.register_user(
          valid_user_attributes(%{
            email: "john.doe+test@gmail.com",
            phone_number: "+14159098268"
          })
        )

      assert user.email == "johndoe@gmail.com"
    end

    test "does not apply Gmail normalization to non-Gmail addresses" do
      {:ok, user} =
        Accounts.register_user(
          valid_user_attributes(%{
            email: "john.doe+test@example.com",
            phone_number: "+14159098268"
          })
        )

      assert user.email == "john.doe+test@example.com"
    end

    test "does not persist a client-supplied password (Finding 85)" do
      email = unique_user_email()

      {:ok, user} =
        Accounts.register_user(
          valid_user_attributes(%{
            email: email,
            phone_number: "+14159098268",
            password: "attacker-chosen-password"
          })
        )

      assert user.email == email
      assert is_nil(user.hashed_password)
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)

      refute Accounts.get_user_by_email_and_password(
               email,
               "attacker-chosen-password"
             )
    end
  end

  describe "change_user_registration/2" do
    test "returns a changeset" do
      assert %Ecto.Changeset{} =
               changeset = Accounts.change_user_registration(%User{})

      assert changeset.required == [:email, :first_name, :last_name]
    end

    test "allows fields to be set" do
      email = unique_user_email()
      password = valid_user_password()

      changeset =
        Accounts.change_user_registration(
          %User{},
          valid_user_attributes(%{
            email: email,
            password: password,
            phone_number: "+14159098268"
          })
        )

      assert changeset.valid?
      assert get_change(changeset, :email) == email
      assert get_change(changeset, :password) == password
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "change_user_email/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_email(%User{})
      assert changeset.required == [:email]
    end
  end

  describe "apply_user_email/3" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "requires email to change", %{user: user} do
      {:error, changeset} =
        Accounts.apply_user_email(user, valid_user_password(), %{})

      assert %{email: ["did not change"]} = errors_on(changeset)
    end

    test "validates email", %{user: user} do
      {:error, changeset} =
        Accounts.apply_user_email(user, valid_user_password(), %{
          email: "not valid"
        })

      assert %{email: ["must have the @ sign and no spaces"]} =
               errors_on(changeset)
    end

    test "validates maximum value for email for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.apply_user_email(user, valid_user_password(), %{
          email: too_long
        })

      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness", %{user: user} do
      %{email: email} = user_fixture(%{phone_number: "+14159098265"})
      password = valid_user_password()

      {:error, changeset} =
        Accounts.apply_user_email(user, password, %{email: email})

      assert "has already been taken" in errors_on(changeset).email
    end

    test "validates current password", %{user: user} do
      {:error, changeset} =
        Accounts.apply_user_email(user, "invalid", %{email: unique_user_email()})

      assert %{current_password: ["is not valid"]} = errors_on(changeset)
    end

    test "applies the email without persisting it", %{user: user} do
      email = unique_user_email()

      {:ok, user} =
        Accounts.apply_user_email(user, valid_user_password(), %{email: email})

      assert user.email == email
      assert Accounts.get_user!(user.id).email != email
    end
  end

  describe "deliver_user_update_email_instructions/3" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(
            user,
            "current@example.com",
            url
          )
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)

      assert user_token =
               Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))

      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "change:current@example.com"
    end
  end

  describe "update_user_email/2" do
    setup do
      user = user_fixture(%{phone_number: "+14159098268"})
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(
            %{user | email: email},
            user.email,
            url
          )
        end)

      %{user: user, token: token, email: email}
    end

    test "updates the email with a valid token", %{
      user: user,
      token: token,
      email: email
    } do
      assert {:ok, updated_user, ^email} =
               Accounts.update_user_email(user, token)

      assert updated_user.email != user.email
      assert updated_user.email == email
      assert updated_user.confirmed_at
      assert updated_user.confirmed_at != user.confirmed_at
      changed_user = Repo.get!(User, user.id)
      assert changed_user.email == email
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email with invalid token", %{user: user} do
      assert Accounts.update_user_email(user, "oops") == :error
      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if user email changed", %{
      user: user,
      token: token
    } do
      assert Accounts.update_user_email(
               %{user | email: "current@example.com"},
               token
             ) == :error

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if token expired", %{user: user, token: token} do
      {1, nil} =
        Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Accounts.update_user_email(user, token) == :error
      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "change_user_password/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} =
               changeset = Accounts.change_user_password(%User{})

      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Accounts.change_user_password(%User{}, %{
          "password" => "new valid password"
        })

      assert changeset.valid?
      assert get_change(changeset, :password) == "new valid password"
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "update_user_password/3" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 12 character(s)"],
               password_confirmation: [
                 "Passwords don't match. Please enter the same password in both fields."
               ]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: too_long
        })

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "validates current password", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, "invalid", %{
          password: valid_user_password()
        })

      assert %{current_password: ["is not valid"]} = errors_on(changeset)
    end

    test "updates the password", %{user: user} do
      {:ok, user} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: "new valid password"
        })

      assert is_nil(user.password)

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "new valid password"
             )
    end

    test "sets password_set_at", %{user: user} do
      assert is_nil(user.password_set_at)

      {:ok, updated} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: "new valid password"
        })

      assert %DateTime{} = updated.password_set_at
      assert Repo.reload!(user).password_set_at == updated.password_set_at
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Accounts.generate_user_session_token(user)

      {:ok, _} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: "new valid password"
        })

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "disconnects LiveViews for the given user", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      {:ok, _} =
        Accounts.update_user_password(user, valid_user_password(), %{
          password: "new valid password"
        })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }
    end
  end

  describe "replace_user_password/2" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "updates the password without the current password", %{user: user} do
      {:ok, updated} =
        Accounts.replace_user_password(user, %{password: "new valid password"})

      assert is_nil(updated.password)

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "new valid password"
             )
    end

    test "sets password_set_at", %{user: user} do
      assert is_nil(user.password_set_at)

      {:ok, updated} =
        Accounts.replace_user_password(user, %{password: "new valid password"})

      assert %DateTime{} = updated.password_set_at
      assert Repo.reload!(user).password_set_at == updated.password_set_at
    end

    test "deletes all tokens and disconnects LiveViews", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      {:ok, _} =
        Accounts.replace_user_password(user, %{password: "new valid password"})

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture(%{phone_number: "+14159098267"}).id,
          context: "session"
        })
      end
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture(%{phone_number: "+14159098268"})
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} =
        Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "delete_user_session_token/1" do
    test "deletes the token" do
      user = user_fixture(%{phone_number: "+14159098268"})
      token = Accounts.generate_user_session_token(user)
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "generate_user_mobile_token/1" do
    test "generates a hashed token distinct from the raw value" do
      user = user_fixture(%{role: :admin, phone_number: "+14159098268"})
      token = Accounts.generate_user_mobile_token(user)

      assert user_token = Repo.get_by(UserToken, context: "mobile_session")
      assert user_token.user_id == user.id
      refute user_token.token == token
    end
  end

  describe "get_user_by_mobile_token/1" do
    setup do
      user = user_fixture(%{role: :volunteer, phone_number: "+14159098268"})
      token = Accounts.generate_user_mobile_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert mobile_user = Accounts.get_user_by_mobile_token(token)
      assert mobile_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_mobile_token("not-a-real-token")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} =
        Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      refute Accounts.get_user_by_mobile_token(token)
    end

    test "does not return user once the token has been deleted", %{token: token} do
      assert Accounts.delete_user_mobile_token(token) == :ok
      refute Accounts.get_user_by_mobile_token(token)
    end

    test "revokes mobile tokens when the account is blocked, including after reactivation",
         %{user: user, token: token} do
      admin = user_fixture(%{role: :admin})

      assert Accounts.get_user_by_mobile_token(token)

      assert {:ok, suspended} =
               Accounts.update_user(user, %{state: :suspended}, admin)

      assert suspended.state == :suspended
      refute Accounts.get_user_by_mobile_token(token)

      assert {:ok, reactivated} =
               Accounts.update_user(suspended, %{state: :active}, admin)

      assert reactivated.state == :active
      refute Accounts.get_user_by_mobile_token(token)
    end
  end

  describe "generate_mobile_redirect_token/2 and verify_and_consume_mobile_redirect_token/2" do
    setup do
      verifier = "a" |> String.duplicate(64)
      challenge = :crypto.hash(:sha256, verifier) |> Base.encode16(case: :lower)
      %{verifier: verifier, challenge: challenge}
    end

    test "round-trips to the same user and is single-use", %{
      verifier: verifier,
      challenge: challenge
    } do
      user = user_fixture(%{phone_number: "+14159098268"})
      code = Accounts.generate_mobile_redirect_token(user, challenge)

      assert user_token = Repo.get_by(UserToken, context: "mobile_redirect")
      assert user_token.user_id == user.id
      assert user_token.code_challenge == challenge
      refute user_token.token == code

      assert {:ok, verified_user} =
               Accounts.verify_and_consume_mobile_redirect_token(code, verifier)

      assert verified_user.id == user.id

      # Consumed — a second exchange of the same code must fail.
      assert Accounts.verify_and_consume_mobile_redirect_token(code, verifier) ==
               {:error, :invalid_or_expired}
    end

    test "rejects an unknown code", %{verifier: verifier} do
      assert Accounts.verify_and_consume_mobile_redirect_token(
               "not-a-real-code",
               verifier
             ) ==
               {:error, :invalid_or_expired}
    end

    test "rejects an expired code", %{verifier: verifier, challenge: challenge} do
      user = user_fixture(%{phone_number: "+14159098268"})
      code = Accounts.generate_mobile_redirect_token(user, challenge)

      {1, nil} =
        Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Accounts.verify_and_consume_mobile_redirect_token(code, verifier) ==
               {:error, :invalid_or_expired}
    end

    test "rejects a code_verifier that doesn't hash to the stored challenge, without consuming the code",
         %{verifier: verifier, challenge: challenge} do
      user = user_fixture(%{phone_number: "+14159098268"})
      code = Accounts.generate_mobile_redirect_token(user, challenge)

      assert Accounts.verify_and_consume_mobile_redirect_token(
               code,
               "wrong-verifier"
             ) ==
               {:error, :invalid_or_expired}

      # Not consumed by the failed attempt — the legitimate app can still
      # exchange it with the right verifier (see the doc comment on
      # Ysc.Accounts.verify_and_consume_mobile_redirect_token/2 for why).
      assert {:ok, verified_user} =
               Accounts.verify_and_consume_mobile_redirect_token(code, verifier)

      assert verified_user.id == user.id
    end
  end

  describe "deliver_user_reset_password_instructions/2" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "finds legacy dotted Gmail users when reset is requested with an alias",
         %{
           user: _default_user
         } do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "reset.#{tag}@gmail.com"
      canonical_email = "reset#{tag}@gmail.com"

      %{id: id, email: ^dotted_email} =
        legacy_gmail_user_fixture(%{email: dotted_email})

      assert %User{id: ^id} = Accounts.get_user_by_email(canonical_email)

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(
            Accounts.get_user_by_email(canonical_email),
            url
          )
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)

      assert user_token =
               Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))

      assert user_token.user_id == id
      assert user_token.sent_to == dotted_email
      assert user_token.context == "reset_password"
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(user, url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)

      assert user_token =
               Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))

      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "reset_password"
    end
  end

  describe "get_user_by_reset_password_token/1" do
    setup do
      user = user_fixture(%{phone_number: "+14159098268"})

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(user, url)
        end)

      %{user: user, token: token}
    end

    test "returns the user with valid token", %{user: %{id: id}, token: token} do
      assert %User{id: ^id} = Accounts.get_user_by_reset_password_token(token)
      assert Repo.get_by(UserToken, user_id: id)
    end

    test "does not return the user with invalid token", %{user: user} do
      refute Accounts.get_user_by_reset_password_token("oops")
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not return the user if token expired", %{
      user: user,
      token: token
    } do
      {1, nil} =
        Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      refute Accounts.get_user_by_reset_password_token(token)
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "reset_user_password/2" do
    setup do
      %{user: user_fixture(%{phone_number: "+14159098268"})}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Accounts.reset_user_password(user, %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 12 character(s)"],
               password_confirmation: [
                 "Passwords don't match. Please enter the same password in both fields."
               ]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.reset_user_password(user, %{password: too_long})

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "updates the password", %{user: user} do
      {:ok, updated_user} =
        Accounts.reset_user_password(user, %{password: "new valid password"})

      assert is_nil(updated_user.password)

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "new valid password"
             )
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Accounts.generate_user_session_token(user)

      {:ok, _} =
        Accounts.reset_user_password(user, %{password: "new valid password"})

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "disconnects LiveViews for the given user", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      {:ok, _} =
        Accounts.reset_user_password(user, %{password: "new valid password"})

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }
    end

    test "sets password_set_at on the user", %{user: user} do
      {:ok, updated_user} =
        Accounts.reset_user_password(user, %{password: "new valid password"})

      assert %DateTime{} = updated_user.password_set_at
    end

    test "sets password_set_at when user previously had no password (oauth user)",
         %{} do
      user = oauth_user_fixture()
      assert is_nil(user.password_set_at)

      {:ok, updated_user} =
        Accounts.reset_user_password(user, %{password: "new valid password"})

      assert %DateTime{} = updated_user.password_set_at
    end

    test "updates password_set_at even when already set", %{user: user} do
      # Backdate password_set_at to the past so any new DateTime.utc_now() is
      # guaranteed to be strictly greater without sleeping
      original_set_at = DateTime.add(DateTime.utc_now(), -60, :second)

      {:ok, user_with_password_set} =
        user
        |> Ysc.Accounts.User.password_set_changeset(%{
          password_set_at: original_set_at
        })
        |> Ysc.Repo.update()

      assert %DateTime{} = user_with_password_set.password_set_at

      {:ok, updated_user} =
        Accounts.reset_user_password(user_with_password_set, %{
          password: "another new valid password"
        })

      assert %DateTime{} = updated_user.password_set_at

      assert DateTime.compare(updated_user.password_set_at, original_set_at) ==
               :gt
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end

  describe "SignupApplication validation" do
    alias Ysc.Accounts.SignupApplication

    test "requires agreed_to_bylaws to be true" do
      changeset =
        SignupApplication.application_changeset(%SignupApplication{}, %{
          membership_type: :single,
          membership_eligibility: ["born_in_scandinavia"],
          birth_date: ~D[1990-01-01],
          address: "123 Main St",
          city: "San Francisco",
          country: "US",
          postal_code: "94105",
          place_of_birth: "SE",
          citizenship: "SE",
          most_connected_nordic_country: "SE",
          agreed_to_bylaws: false
        })

      refute changeset.valid?

      assert %{
               agreed_to_bylaws: [
                 "Please check the box to confirm you agree to the bylaws"
               ],
               link_to_scandinavia: [
                 "Please answer at least one question about your connection to Scandinavia"
               ],
               lived_in_scandinavia: [
                 "Please answer at least one question about your connection to Scandinavia"
               ],
               spoken_languages: [
                 "Please answer at least one question about your connection to Scandinavia"
               ]
             } =
               errors_on(changeset)
    end

    test "accepts agreed_to_bylaws when true" do
      changeset =
        SignupApplication.application_changeset(%SignupApplication{}, %{
          membership_type: :single,
          membership_eligibility: ["born_in_scandinavia"],
          birth_date: ~D[1990-01-01],
          address: "123 Main St",
          city: "San Francisco",
          country: "US",
          postal_code: "94105",
          place_of_birth: "SE",
          citizenship: "SE",
          most_connected_nordic_country: "SE",
          link_to_scandinavia: "Born in Stockholm",
          agreed_to_bylaws: true
        })

      assert changeset.valid?
    end
  end

  describe "board position history" do
    test "assign_board_position sets user board_position and creates an open history record" do
      user = user_fixture()
      assert user.board_position == nil

      assert {:ok, updated_user} =
               Accounts.assign_board_position(user, :president)

      assert updated_user.board_position == :president

      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 1
      [record] = history
      assert record.user_id == user.id
      assert record.position == :president
      assert record.ended_on == nil
      assert record.started_on == Ysc.ReportingPeriods.today()
    end

    test "assign_board_position syncs board volunteer billing for the household" do
      user = user_fixture()

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      assert {:ok, updated_user} =
               Accounts.assign_board_position(user, :president)

      assert updated_user.board_position == :president

      user_id = user.id
      assert_receive {:board_volunteer_sync, ^user_id}
    end

    test "assign_board_position when user already has a position closes old record and opens new one" do
      user = user_fixture()
      {:ok, user} = Accounts.assign_board_position(user, :president)
      today = Ysc.ReportingPeriods.today()

      assert {:ok, updated_user} =
               Accounts.assign_board_position(user, :treasurer)

      assert updated_user.board_position == :treasurer

      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 2

      open = Enum.find(history, &is_nil(&1.ended_on))
      closed = Enum.find(history, &(&1.ended_on == today))
      assert open.position == :treasurer
      assert open.started_on == today
      assert closed.position == :president
      assert closed.ended_on == today
    end

    test "remove_board_position clears user board_position and closes open history record" do
      user = user_fixture()
      {:ok, user} = Accounts.assign_board_position(user, :secretary)

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          board_bio: "Bio text cleared when leaving board."
        })
        |> Repo.update()

      today = Ysc.ReportingPeriods.today()

      assert {:ok, updated_user} = Accounts.remove_board_position(user)
      assert updated_user.board_position == nil
      assert updated_user.board_bio == nil

      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 1
      [record] = history
      assert record.position == :secretary
      assert record.ended_on == today
    end

    test "remove_board_position syncs board volunteer billing with off-board grace" do
      user = user_fixture()
      {:ok, user} = Accounts.assign_board_position(user, :secretary)

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      assert {:ok, updated_user} = Accounts.remove_board_position(user)
      assert updated_user.board_position == nil

      user_id = user.id
      assert_receive {:board_volunteer_sync, ^user_id}
    end

    test "remove_board_position when user has no position is a no-op for history and clears user" do
      user = user_fixture()
      assert user.board_position == nil

      assert {:ok, updated_user} = Accounts.remove_board_position(user)
      assert updated_user.board_position == nil

      assert Accounts.list_board_position_history(updated_user) == []
    end

    test "list_board_position_history returns all records for user" do
      user = user_fixture()
      {:ok, user} = Accounts.assign_board_position(user, :president)
      {:ok, user} = Accounts.assign_board_position(user, :vice_president)
      {:ok, _user} = Accounts.assign_board_position(user, :treasurer)

      history = Accounts.list_board_position_history(user)
      assert length(history) == 3
      positions = Enum.map(history, & &1.position)
      assert :treasurer in positions
      assert :vice_president in positions
      assert :president in positions
      open = Enum.filter(history, &is_nil(&1.ended_on))
      assert length(open) == 1
      assert hd(open).position == :treasurer
    end

    test "update_user with board_position param records history" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture()

      assert {:ok, updated_user} =
               Accounts.update_user(
                 user,
                 %{"board_position" => "president"},
                 admin
               )

      assert updated_user.board_position == :president
      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 1
      assert hd(history).position == :president
      assert hd(history).ended_on == nil
    end

    test "update_user with board_position changed from one to another records two history entries" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture()

      {:ok, user} =
        Accounts.update_user(user, %{"board_position" => "president"}, admin)

      assert {:ok, updated_user} =
               Accounts.update_user(
                 user,
                 %{"board_position" => "treasurer"},
                 admin
               )

      assert updated_user.board_position == :treasurer
      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 2
      open = Enum.find(history, &is_nil(&1.ended_on))

      closed =
        Enum.find(history, &(&1.ended_on == Ysc.ReportingPeriods.today()))

      assert open.position == :treasurer
      assert closed.position == :president
    end

    test "update_user with board_position cleared records history with ended_on" do
      admin = user_fixture(%{role: :admin})
      user = user_fixture()

      {:ok, user} =
        Accounts.update_user(user, %{"board_position" => "secretary"}, admin)

      assert {:ok, updated_user} =
               Accounts.update_user(user, %{"board_position" => ""}, admin)

      assert updated_user.board_position == nil
      history = Accounts.list_board_position_history(updated_user)
      assert length(history) == 1
      assert hd(history).position == :secretary
      assert hd(history).ended_on == Ysc.ReportingPeriods.today()
    end
  end

  describe "user_has_password_in_db?/1" do
    test "returns true when user has a hashed password stored" do
      user = user_fixture(%{phone_number: "+14159098300"})
      assert Accounts.user_has_password_in_db?(user)
      assert Accounts.user_has_password_in_db?(user.id)
    end

    test "returns false for OAuth user without password" do
      user = oauth_user_fixture(%{phone_number: "+14159098301"})
      refute Accounts.user_has_password_in_db?(user)
    end
  end

  describe "get_user_by_email_for_passkey/1" do
    test "returns nil when email is unknown" do
      refute Accounts.get_user_by_email_for_passkey(
               "nope-#{System.unique_integer()}@example.com"
             )
    end

    test "returns user with passkeys preloaded" do
      user = user_fixture(%{phone_number: "+14159098302"})

      {:ok, _} =
        Accounts.create_user_passkey(user, %{
          external_id: "pk-email-test",
          public_key: <<1>>
        })

      found = Accounts.get_user_by_email_for_passkey(user.email)
      assert found.id == user.id
      assert Ecto.assoc_loaded?(found.passkeys)
      assert length(found.passkeys) == 1
    end
  end

  describe "should_show_passkey_prompt?/1 dismissal cooldown" do
    test "returns true when prompt was dismissed more than 30 days ago and user has no passkeys" do
      user = user_fixture(%{phone_number: "+14159098303"})
      assert {:ok, user} = Accounts.dismiss_passkey_prompt(user)

      old =
        user
        |> Ecto.Changeset.change(%{
          passkey_prompt_dismissed_at:
            DateTime.utc_now()
            |> DateTime.add(-31, :day)
            |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      assert Accounts.should_show_passkey_prompt?(old) == true
    end
  end

  describe "list_bod_members/0" do
    test "returns board members with ordering fields" do
      u1 = user_fixture(%{phone_number: "+14159098304", last_name: "Alpha"})
      u2 = user_fixture(%{phone_number: "+14159098305", last_name: "Beta"})
      {:ok, _} = Accounts.assign_board_position(u1, :president)
      {:ok, _} = Accounts.assign_board_position(u2, :secretary)

      bod = Accounts.list_bod_members()
      emails = Enum.map(bod, & &1.email)
      assert u1.email in emails
      assert u2.email in emails
      assert Enum.all?(bod, &Map.has_key?(&1, :board_position))
    end
  end

  describe "get_pending_approval_users/0" do
    test "returns users in pending_approval state with registration_form preloaded" do
      pending =
        oauth_user_fixture(%{
          phone_number: "+14159098306",
          state: :pending_approval
        })

      users = Accounts.get_pending_approval_users()
      assert Enum.any?(users, &(&1.id == pending.id))
      assert Enum.all?(users, &(&1.state == :pending_approval))
    end
  end

  describe "list_pending_approval_users/1 and count_pending_approval_users/0" do
    test "limit returns oldest pending users first" do
      older =
        oauth_user_fixture(%{
          phone_number: "+14159098320",
          state: :pending_approval,
          inserted_at: ~U[2026-01-01 12:00:00Z]
        })

      newer =
        oauth_user_fixture(%{
          phone_number: "+14159098321",
          state: :pending_approval,
          inserted_at: ~U[2026-06-01 12:00:00Z]
        })

      preview = Accounts.list_pending_approval_users(limit: 1)
      assert length(preview) == 1
      assert hd(preview).id == older.id
      refute Enum.any?(preview, &(&1.id == newer.id))
    end

    test "count reflects all pending users regardless of list limit" do
      _pending1 =
        oauth_user_fixture(%{
          phone_number: "+14159098322",
          state: :pending_approval
        })

      _pending2 =
        oauth_user_fixture(%{
          phone_number: "+14159098323",
          state: :pending_approval
        })

      assert Accounts.count_pending_approval_users() >= 2
      assert length(Accounts.list_pending_approval_users(limit: 1)) == 1
    end

    test "preview returns limited users with the full pending count" do
      older =
        oauth_user_fixture(%{
          phone_number: "+14159098324",
          state: :pending_approval,
          inserted_at: ~U[2026-01-01 12:00:00Z]
        })

      _newer =
        oauth_user_fixture(%{
          phone_number: "+14159098325",
          state: :pending_approval,
          inserted_at: ~U[2026-06-01 12:00:00Z]
        })

      {preview, count} = Accounts.pending_approval_preview(limit: 1)
      assert length(preview) == 1
      assert hd(preview).id == older.id
      assert count >= 2
    end

    test "preview is empty with a zero count when nobody is pending" do
      Repo.update_all(from(u in User, where: u.state == :pending_approval),
        set: [state: :active]
      )

      assert Accounts.pending_approval_preview(limit: 3) == {[], 0}
    end

    test "ci_query_explain_pending_approval_preview_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Accounts.ci_query_explain_pending_approval_preview_query()
    end

    test "slims pending users, avatars, and registration forms" do
      pending =
        oauth_user_fixture(%{
          phone_number: unique_user_phone(),
          first_name: "Pend",
          last_name: "Ing",
          state: :pending_approval
        })
        |> Ecto.Changeset.change(%{
          board_bio: "pending list must not load this bio"
        })
        |> Repo.update!()

      signup_application_fixture(pending, %{
        membership_type: "family",
        hear_about_the_club: "must not load this answer",
        link_to_scandinavia: "must not load this essay",
        completed: DateTime.utc_now() |> DateTime.truncate(:second)
      })

      {preview, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.list_pending_approval_users(limit: 10) end,
          pattern:
            ~r/hashed_password|board_bio|hear_about_the_club|link_to_scandinavia/i,
          caller_pids: [self()]
        )

      found = Enum.find(preview, &(&1.id == pending.id))
      assert found
      assert found.first_name == "Pend"
      assert found.registration_form.membership_type == :family
      assert found.registration_form.completed
      assert is_nil(found.hashed_password)
      assert is_nil(found.board_bio)
      assert is_nil(found.registration_form.hear_about_the_club)
      assert Ecto.assoc_loaded?(found.current_avatar)
      assert password_cols == 0
    end
  end

  describe "revoke_user_session_by_id/2" do
    test "revokes session when encoded id matches a session token" do
      user = user_fixture(%{phone_number: "+14159098307"})
      token = Accounts.generate_user_session_token(user)
      encoded = Base.encode64(token)
      assert Accounts.revoke_user_session_by_id(user, encoded) == :ok
      refute Accounts.get_user_by_session_token(token)
    end

    test "returns error for invalid base64" do
      user = user_fixture(%{phone_number: "+14159098308"})
      assert Accounts.revoke_user_session_by_id(user, "@@@") == :error
    end
  end

  describe "drop_unconfirmed_password/1" do
    test "clears hashed_password when neither it nor the email was confirmed" do
      user = user_fixture(%{phone_number: "+14159098319"})
      assert is_binary(user.hashed_password)
      assert is_nil(user.password_set_at)

      assert {:ok, updated} = Accounts.drop_unconfirmed_password(user)
      assert is_nil(updated.hashed_password)
    end

    test "keeps hashed_password when the email is already verified" do
      user = user_fixture()
      {:ok, user} = Accounts.mark_email_verified(user)
      assert is_nil(user.password_set_at)

      assert {:ok, updated} = Accounts.drop_unconfirmed_password(user)
      assert is_binary(updated.hashed_password)
      assert Repo.reload!(user).hashed_password == user.hashed_password
    end

    test "keeps hashed_password when password_set_at is set" do
      user = user_fixture(%{phone_number: "+14159098320"})
      {:ok, user} = Accounts.mark_password_set(user)

      assert {:ok, updated} = Accounts.drop_unconfirmed_password(user)
      assert is_binary(updated.hashed_password)
    end
  end

  describe "mark_email_verified/1, mark_phone_verified/1, mark_password_set/1" do
    test "sets verification and password timestamps" do
      user = user_fixture(%{phone_number: "+14159098309"})

      assert {:ok, u1} = Accounts.mark_email_verified(user)
      assert u1.email_verified_at

      assert {:ok, u2} = Accounts.mark_phone_verified(u1)
      assert u2.phone_verified_at

      assert {:ok, u3} = Accounts.mark_password_set(u2)
      assert u3.password_set_at
    end

    test "mark_phone_verified/1 enables SMS notifications for WP-migrated users whose matching email notifications are already on" do
      user = oauth_user_fixture(%{phone_number: "+14159098317"})

      {:ok, migrated_user} =
        user
        |> Ecto.Changeset.change(post_migration_onboarding_completed_at: nil)
        |> Repo.update()

      assert Accounts.wp_migrated?(migrated_user)
      assert migrated_user.account_notifications
      assert migrated_user.event_notifications
      refute migrated_user.account_notifications_sms
      refute migrated_user.event_notifications_sms

      assert {:ok, verified_user} = Accounts.mark_phone_verified(migrated_user)
      assert verified_user.phone_verified_at
      assert verified_user.account_notifications_sms
      assert verified_user.event_notifications_sms
    end

    test "mark_phone_verified/1 leaves SMS notifications off for WP-migrated users whose matching email notifications are off" do
      user = oauth_user_fixture(%{phone_number: "+14159098318"})

      {:ok, migrated_user} =
        user
        |> Ecto.Changeset.change(
          post_migration_onboarding_completed_at: nil,
          account_notifications: false,
          event_notifications: false
        )
        |> Repo.update()

      assert {:ok, verified_user} = Accounts.mark_phone_verified(migrated_user)
      refute verified_user.account_notifications_sms
      refute verified_user.event_notifications_sms
    end

    test "mark_phone_verified/1 does not override an explicit SMS opt-out for non-migrated users" do
      user = user_fixture(%{phone_number: "+14159098319"})
      refute Accounts.wp_migrated?(user)

      {:ok, user} =
        user
        |> Ecto.Changeset.change(
          account_notifications_sms: false,
          event_notifications_sms: false
        )
        |> Repo.update()

      assert {:ok, verified_user} = Accounts.mark_phone_verified(user)
      refute verified_user.account_notifications_sms
      refute verified_user.event_notifications_sms
    end
  end

  describe "post-migration onboarding" do
    test "needs_post_migration_onboarding? and complete_post_migration_onboarding/1" do
      user = oauth_user_fixture(%{phone_number: "+14159098310"})

      {:ok, user} =
        user
        |> Ecto.Changeset.change(%{
          post_migration_onboarding_completed_at: nil,
          email_verified_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update()

      assert Accounts.needs_post_migration_onboarding?(user)

      assert {:ok, done} = Accounts.complete_post_migration_onboarding(user)
      assert done.post_migration_onboarding_completed_at
      refute Accounts.needs_post_migration_onboarding?(done)
    end

    test "wp_migrated?/1" do
      native_user = oauth_user_fixture(%{phone_number: "+14159098313"})
      assert native_user.post_migration_onboarding_completed_at
      refute Accounts.wp_migrated?(native_user)

      {:ok, migrated_user} =
        native_user
        |> Ecto.Changeset.change(post_migration_onboarding_completed_at: nil)
        |> Repo.update()

      assert Accounts.wp_migrated?(migrated_user)
    end
  end

  describe "user notes" do
    test "create_user_note, list_user_notes, and list_user_notes_by_category" do
      admin = user_fixture(%{phone_number: "+14159098311", role: :admin})
      subject = user_fixture(%{phone_number: "+14159098312"})

      assert {:ok, note} =
               Accounts.create_user_note(
                 subject,
                 %{
                   "note" => "Reviewed application",
                   "category" => "general"
                 },
                 admin
               )

      assert note.user_id == subject.id

      notes = Accounts.list_user_notes(subject.id)
      assert length(notes) == 1
      assert hd(notes).id == note.id

      author = hd(notes).created_by
      assert author.id == admin.id
      assert author.first_name == admin.first_name
      assert author.last_name == admin.last_name
      assert author.email == admin.email
      assert is_nil(author.hashed_password)

      assert {:ok, _} =
               Accounts.create_user_note(
                 subject,
                 %{"note" => "Rejected", "category" => "rejection"},
                 admin
               )

      all_notes = Accounts.list_user_notes(subject.id)
      assert length(all_notes) == 2

      rejection_only =
        Accounts.list_user_notes_by_category(subject.id, :rejection)

      assert length(rejection_only) == 1
      assert hd(rejection_only).category == :rejection
    end
  end

  describe "get_signup_application_submission_date/1" do
    test "returns submit date and timezone from signup application" do
      user = user_fixture(%{phone_number: "+14159098313"})

      %{completed: completed} =
        signup_application_fixture(user, %{
          browser_timezone: "America/Los_Angeles"
        })

      assert %{submit_date: ^completed, timezone: "America/Los_Angeles"} =
               Accounts.get_signup_application_submission_date(user.id)
    end

    test "returns nil when user has no signup application" do
      user = user_fixture(%{phone_number: "+14159098314"})
      refute Accounts.get_signup_application_submission_date(user.id)
    end
  end

  describe "leave_family_membership/1" do
    test "clears primary link for a sub-account" do
      primary = user_fixture(%{phone_number: "+14159098315"})
      sub = user_fixture(%{phone_number: "+14159098316"})

      {:ok, sub} =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update()

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, left} = Accounts.leave_family_membership(sub)
        assert is_nil(left.primary_user_id)
        assert is_nil(left.family_relationship)

        job =
          Repo.one!(
            from(j in Oban.Job,
              where:
                j.args["idempotency_key"] ==
                  ^"family_member_removed_#{sub.id}_#{primary.id}"
            )
          )

        assert job.args["params"]["membership_url"] =~ "/users/membership"
        assert job.args["text_body"] =~ "/users/membership"
        assert job.args["text_body"] =~ "get your own membership anytime"
      end)
    end

    test "returns error when user is not a sub-account" do
      primary = user_fixture(%{phone_number: "+14159098317"})

      assert Accounts.leave_family_membership(primary) ==
               {:error, :not_sub_account}
    end

    test "leaves without email when primary user is missing" do
      primary = user_fixture(%{phone_number: "+14159098318"})
      sub = user_fixture(%{phone_number: "+14159098319"})

      {:ok, sub} =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update()

      orphaned = %{sub | primary_user_id: Ecto.ULID.generate()}

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, left} = Accounts.leave_family_membership(orphaned)
        assert is_nil(left.primary_user_id)
        assert is_nil(left.family_relationship)

        assert Repo.aggregate(
                 from(j in Oban.Job,
                   where: j.args["template"] == "family_member_removed"
                 ),
                 :count
               ) == 0
      end)
    end

    test "leave_family_membership syncs board volunteer billing for primary household" do
      primary = user_fixture(%{phone_number: "+14159098702"})
      sub = user_fixture(%{phone_number: "+14159098703"})

      {:ok, sub} =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update()

      {:ok, sub} = Accounts.assign_board_position(sub, :treasurer)

      assert Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      assert {:ok, _} = Accounts.leave_family_membership(sub)

      refute Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      primary_id = primary.id
      assert_receive {:board_volunteer_sync, ^primary_id}
    end

    @tag process_caches: true
    test "leave_family_membership busts cached profile so membership access is revoked" do
      Cachex.clear(:ysc_cache)

      primary = user_with_lifetime_membership(%{phone_number: "+14159098318"})
      sub = user_fixture(%{phone_number: "+14159098319"})

      {:ok, sub} =
        sub
        |> Ecto.Changeset.change(%{
          primary_user_id: primary.id,
          family_relationship: "child"
        })
        |> Repo.update()

      UserProfileCache.get_user!(sub.id, [])

      cached_sub = Accounts.get_user!(sub.id, [])
      assert Accounts.has_active_membership?(cached_sub)

      assert {:ok, left} = Accounts.leave_family_membership(sub)
      assert is_nil(left.primary_user_id)

      refreshed_sub = Accounts.get_user!(sub.id, [])
      assert is_nil(refreshed_sub.primary_user_id)
      refute Accounts.has_active_membership?(refreshed_sub)
    end
  end

  describe "list_memberships/1 and get_membership_stats/0" do
    test "list_memberships returns a list" do
      assert is_list(Accounts.list_memberships())
    end

    test "list_memberships accepts type and pagination options" do
      assert is_list(
               Accounts.list_memberships(type: :family, limit: 3, offset: 0)
             )
    end

    test "get_membership_stats returns counts by category" do
      stats = Accounts.get_membership_stats()

      assert %{
               total: _,
               single: _,
               family: _,
               lifetime: _
             } = stats
    end

    test "load_admin_memberships_page returns stats matching get_membership_stats" do
      {stats, memberships} = Accounts.load_admin_memberships_page(limit: 500)
      list_stats = Accounts.get_membership_stats()

      assert stats == list_stats
      assert is_list(memberships)
      assert length(memberships) <= min(stats.total, 500)

      {stats_family, family_rows} =
        Accounts.load_admin_memberships_page(type: :family, limit: 500)

      assert stats_family == stats
      assert Enum.all?(family_rows, &(&1.type == :family))
      refute Enum.any?(family_rows, &(&1.type == :lifetime))
    end

    test "list_memberships applies SQL limit before loading membership rows" do
      for idx <- 1..30 do
        user_with_lifetime_membership(%{
          phone_number: unique_user_phone(),
          last_name:
            "SqlLimit#{String.pad_leading(Integer.to_string(idx), 2, "0")}"
        })
      end

      assert length(Accounts.list_memberships(limit: 5)) == 5
      assert length(Accounts.list_memberships(limit: 5, offset: 5)) == 5
    end

    test "get_membership_stats uses COUNT queries without subscription preloads" do
      for _ <- 1..10 do
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})
      end

      subscription_preload_pattern = ~r/FROM "subscriptions".*user_id.*ANY/i

      {_stats, subscription_preload_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_membership_stats() end,
          pattern: subscription_preload_pattern,
          caller_pids: [self()]
        )

      assert subscription_preload_count == 0
    end

    test "list_memberships type :single excludes lifetime primaries" do
      lifetime_primary =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      single_primary =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      single_only = Accounts.list_memberships(type: :single, limit: 500)

      assert Enum.any?(single_only, fn m ->
               m.primary_user.id == single_primary.id
             end)

      refute Enum.any?(single_only, fn m ->
               m.primary_user.id == lifetime_primary.id
             end)
    end

    test "get_membership_stats reports zero family when family plan is unconfigured" do
      plans = Application.get_env(:ysc, :membership_plans)

      family_primary =
        user_with_family_subscription(%{phone_number: unique_user_phone()})

      try do
        Application.put_env(
          :ysc,
          :membership_plans,
          Enum.reject(plans, &(&1.id == :family))
        )

        stats = Accounts.get_membership_stats()
        assert stats.family == 0
        assert stats.single == stats.total - stats.lifetime

        assert Accounts.list_memberships(type: :family, limit: 500) == []

        assert Enum.any?(
                 Accounts.list_memberships(type: :single, limit: 500),
                 fn m ->
                   m.primary_user.id == family_primary.id
                 end
               )
      after
        Application.put_env(:ysc, :membership_plans, plans)
      end
    end

    test "get_application_statistics uses a single users query" do
      {_stats, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.get_application_statistics() end,
          pattern: ~r/FROM "users"/i,
          caller_pids: [self()]
        )

      assert query_count == 1
    end

    test "get_application_statistics counts a newly inserted user in this month and year" do
      # `inserted_at` is `:utc_datetime` (second precision). Use a `now` after
      # both the snapshot and the insert so the new row is inside `[..., now)`.
      now = DateTime.utc_now() |> DateTime.add(5, :second)

      {month_before, year_before, _, _, _, _} =
        Accounts.get_application_statistics(now)

      user_fixture(%{phone_number: unique_user_phone()})

      {month_after, year_after, _, _, _, _} =
        Accounts.get_application_statistics(now)

      assert month_after == month_before + 1
      assert year_after == year_before + 1
    end

    test "get_application_statistics attributes last-month users separately" do
      now = DateTime.utc_now() |> DateTime.add(5, :second)

      month_start = Ysc.ReportingPeriods.start_of_month(now)

      last_month_at =
        month_start
        |> Timex.shift(days: -2)
        |> DateTime.truncate(:second)

      {month_before, _, last_before, _, _, _} =
        Accounts.get_application_statistics(now)

      user = user_fixture(%{phone_number: unique_user_phone()})

      Repo.update_all(from(u in User, where: u.id == ^user.id),
        set: [inserted_at: last_month_at, updated_at: last_month_at]
      )

      {month_after, _, last_after, _, _, _} =
        Accounts.get_application_statistics(now)

      assert month_after == month_before
      assert last_after == last_before + 1
    end

    test "get_application_statistics computes month and year percent changes" do
      now = DateTime.utc_now() |> DateTime.add(5, :second)

      month_start = Ysc.ReportingPeriods.start_of_month(now)

      last_month_at =
        month_start
        |> Timex.shift(days: -2)
        |> DateTime.truncate(:second)

      last_year_month_at =
        now
        |> Ysc.ReportingPeriods.start_of_month(-12)
        |> DateTime.add(2, :day)
        |> DateTime.truncate(:second)

      {_, _, last_month_before, last_year_before, _, _} =
        Accounts.get_application_statistics(now)

      last_month_user = user_fixture(%{phone_number: unique_user_phone()})
      last_year_user = user_fixture(%{phone_number: unique_user_phone()})
      user_fixture(%{phone_number: unique_user_phone()})

      Repo.update_all(from(u in User, where: u.id == ^last_month_user.id),
        set: [inserted_at: last_month_at, updated_at: last_month_at]
      )

      Repo.update_all(from(u in User, where: u.id == ^last_year_user.id),
        set: [inserted_at: last_year_month_at, updated_at: last_year_month_at]
      )

      {this_month, this_year, last_month, last_year_month, month_change,
       year_change} = Accounts.get_application_statistics(now)

      assert last_month == last_month_before + 1
      assert last_year_month == last_year_before + 1
      assert month_change == round((this_month - last_month) / last_month * 100)

      assert year_change ==
               round((this_year - last_year_month) / last_year_month * 100)
    end

    test "get_application_statistics reports 0 percent change when prior windows are empty" do
      now = ~U[2099-06-15 12:00:00Z]

      {this_month, this_year, last_month, last_year_month, month_change,
       year_change} = Accounts.get_application_statistics(now)

      assert this_month == 0
      assert this_year == 0
      assert last_month == 0
      assert last_year_month == 0
      assert month_change == 0
      assert year_change == 0
    end

    test "get_membership_joins_ytd_comparison returns comparable YTD join stats" do
      cmp = Accounts.get_membership_joins_ytd_comparison()

      assert %{
               current_ytd_joins: a,
               prior_ytd_joins: b,
               current_ytd_losses: losses,
               prior_ytd_losses: prior_losses,
               current_ytd_net_new: net,
               prior_ytd_net_new: prior_net,
               prior_year_label: y,
               joins_ytd_change_percent: pct
             } = cmp

      assert a >= 0 and b >= 0
      assert losses >= 0 and prior_losses >= 0
      assert net == a - losses
      assert prior_net == b - prior_losses
      assert y != ""
      assert pct == nil or is_integer(pct)
    end

    test "get_membership_joins_ytd_comparison excludes subscriptions that never converted" do
      before = Accounts.get_membership_joins_ytd_comparison().current_ytd_joins

      user = user_fixture(%{phone_number: unique_user_phone()})

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_incomplete_#{System.unique_integer()}",
          stripe_status: "incomplete_expired",
          name: "Abandoned checkout"
        })

      after_count =
        Accounts.get_membership_joins_ytd_comparison().current_ytd_joins

      assert after_count == before
    end

    test "get_membership_joins_ytd_comparison labels the prior year without an off-by-one" do
      current_year = DateTime.utc_now().year

      assert Accounts.get_membership_joins_ytd_comparison().prior_year_label ==
               Integer.to_string(current_year - 1)
    end

    test "get_membership_joins_ytd_comparison counts a renewal separately from a net-new join" do
      before = Accounts.get_membership_joins_ytd_comparison()

      returning_member =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      [subscription] = Subscriptions.list_subscriptions(returning_member)

      # Simulate a member who first joined last year and whose subscription
      # just renewed into a new period this year: the row itself is old
      # (inserted_at backdated), but current_period_start just advanced.
      subscription
      |> Ysc.Subscriptions.Subscription.changeset(%{
        current_period_start:
          DateTime.utc_now()
          |> DateTime.add(-1, :day)
          |> DateTime.truncate(:second)
      })
      |> Repo.update!()

      Repo.update_all(
        from(s in Ysc.Subscriptions.Subscription,
          where: s.id == ^subscription.id
        ),
        set: [
          inserted_at:
            DateTime.utc_now()
            |> Timex.shift(years: -1)
            |> DateTime.truncate(:second)
        ]
      )

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.renewals_ytd == before.renewals_ytd + 1
      assert after_stats.current_ytd_joins == before.current_ytd_joins
    end

    test "get_membership_joins_ytd_comparison dates joins by Stripe start_date, not row insertion" do
      before = Accounts.get_membership_joins_ytd_comparison()

      imported_member =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      signup_application_fixture(imported_member, %{review_outcome: "approved"})

      [subscription] = Subscriptions.list_subscriptions(imported_member)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # A long-standing member whose row was only just inserted by a bulk
      # Stripe import: Stripe says they started years ago, and their annual
      # period rolled over this year.
      Repo.update_all(
        from(s in Ysc.Subscriptions.Subscription,
          where: s.id == ^subscription.id
        ),
        set: [
          start_date: Timex.shift(now, years: -5),
          current_period_start: DateTime.add(now, -1, :day),
          inserted_at: DateTime.add(now, -2, :second)
        ]
      )

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.current_ytd_joins == before.current_ytd_joins
      assert after_stats.renewals_ytd == before.renewals_ytd + 1
    end

    test "get_membership_joins_ytd_comparison only counts joins with an approved application" do
      before = Accounts.get_membership_joins_ytd_comparison()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      no_application = user_fixture(%{phone_number: unique_user_phone()})
      not_approved = user_fixture(%{phone_number: unique_user_phone()})
      approved = user_fixture(%{phone_number: unique_user_phone()})

      signup_application_fixture(not_approved, %{review_outcome: nil})
      signup_application_fixture(approved, %{review_outcome: "approved"})

      for user <- [no_application, not_approved, approved] do
        {:ok, _subscription} =
          Subscriptions.create_subscription(%{
            user_id: user.id,
            stripe_id: "sub_gate_#{System.unique_integer()}",
            stripe_status: "active",
            name: "Single Membership",
            start_date: DateTime.add(now, -1, :minute),
            current_period_end: DateTime.add(now, 365, :day)
          })
      end

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.current_ytd_joins == before.current_ytd_joins + 1
    end

    test "get_membership_joins_ytd_comparison subtracts a same-year join-and-lapse from net new" do
      before = Accounts.get_membership_joins_ytd_comparison()

      user = user_fixture(%{phone_number: unique_user_phone()})
      signup_application_fixture(user, %{review_outcome: "approved"})

      # `inserted_at` must be strictly before the comparison's `now` so the
      # first-subscription join lands in `[year_start, now)`.
      insert_lapsed_subscription(user, %{
        inserted_at:
          DateTime.utc_now()
          |> DateTime.add(-2, :second)
          |> DateTime.truncate(:second)
      })

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      # Gross joins still count the first paid subscription this year, but
      # the same-year lapse is subtracted so "net new" does not inflate.
      assert after_stats.current_ytd_joins == before.current_ytd_joins + 1
      assert after_stats.current_ytd_losses == before.current_ytd_losses + 1
      assert after_stats.current_ytd_net_new == before.current_ytd_net_new
    end

    test "get_membership_joins_ytd_comparison counts a prior-year member who lapsed this year as a loss" do
      before = Accounts.get_membership_joins_ytd_comparison()

      user = user_fixture(%{phone_number: unique_user_phone()})

      insert_lapsed_subscription(user, %{
        inserted_at:
          DateTime.utc_now()
          |> Timex.shift(years: -1)
          |> DateTime.truncate(:second)
      })

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.current_ytd_joins == before.current_ytd_joins
      assert after_stats.current_ytd_losses == before.current_ytd_losses + 1
      assert after_stats.current_ytd_net_new == before.current_ytd_net_new - 1
    end

    test "get_membership_joins_ytd_comparison counts unpaid and cancelled spellings as losses" do
      before = Accounts.get_membership_joins_ytd_comparison()

      unpaid = user_fixture(%{phone_number: unique_user_phone()})
      cancelled = user_fixture(%{phone_number: unique_user_phone()})

      insert_lapsed_subscription(unpaid, %{stripe_status: "unpaid"})
      insert_lapsed_subscription(cancelled, %{stripe_status: "cancelled"})

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.current_ytd_losses == before.current_ytd_losses + 2
    end

    test "get_membership_joins_ytd_comparison ignores lapses outside the YTD window and incomplete checkouts" do
      before = Accounts.get_membership_joins_ytd_comparison()
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      last_year_at = Timex.shift(now, years: -1)

      last_year =
        user_fixture(%{phone_number: unique_user_phone()})

      still_covered =
        user_fixture(%{phone_number: unique_user_phone()})

      no_period_end =
        user_fixture(%{phone_number: unique_user_phone()})

      incomplete =
        user_fixture(%{phone_number: unique_user_phone()})

      # First-subscription `inserted_at` counts as a YTD join. Backdate it so
      # this test only covers losses/incomplete checkouts — otherwise the
      # exclusive `< now` join window flakes when inserts cross a second.
      insert_lapsed_subscription(last_year, %{
        current_period_end: last_year_at,
        inserted_at: last_year_at
      })

      insert_lapsed_subscription(still_covered, %{
        current_period_end: DateTime.add(now, 30, :day),
        inserted_at: last_year_at
      })

      insert_lapsed_subscription(no_period_end, %{
        current_period_end: nil,
        inserted_at: last_year_at
      })

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: incomplete.id,
          stripe_id: "sub_incomplete_loss_#{System.unique_integer()}",
          stripe_status: "incomplete_expired",
          name: "Abandoned checkout",
          current_period_end: DateTime.add(now, -1, :second)
        })

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      assert after_stats.current_ytd_losses == before.current_ytd_losses
      assert after_stats.current_ytd_joins == before.current_ytd_joins
      assert after_stats.current_ytd_net_new == before.current_ytd_net_new
    end

    test "get_membership_joins_ytd_comparison counts a lifetime award and first subscription as one join" do
      before = Accounts.get_membership_joins_ytd_comparison().current_ytd_joins

      joined_at =
        DateTime.utc_now()
        |> DateTime.add(-2, :second)
        |> DateTime.truncate(:second)

      user =
        user_fixture(%{phone_number: unique_user_phone()})
        |> Ecto.Changeset.change(lifetime_membership_awarded_at: joined_at)
        |> Repo.update!()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_lifetime_join_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Lifetime billed once",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      {1, _} =
        Repo.update_all(
          from(s in Ysc.Subscriptions.Subscription,
            where: s.id == ^subscription.id
          ),
          set: [inserted_at: joined_at]
        )

      after_count =
        Accounts.get_membership_joins_ytd_comparison().current_ytd_joins

      assert after_count == before + 1
    end

    test "get_membership_joins_ytd_comparison counts distinct primaries and ignores family sub-accounts" do
      before = Accounts.get_membership_joins_ytd_comparison()

      primary = user_fixture(%{phone_number: unique_user_phone()})
      insert_lapsed_subscription(primary)
      insert_lapsed_subscription(primary)

      family_primary =
        user_with_family_subscription(%{phone_number: unique_user_phone()})

      sub_account =
        user_fixture(%{phone_number: unique_user_phone()})
        |> Ecto.Changeset.change(%{primary_user_id: family_primary.id})
        |> Repo.update!()

      insert_lapsed_subscription(sub_account)

      after_stats = Accounts.get_membership_joins_ytd_comparison()

      # Two lapsed rows on one primary count once; a family sub-account lapse
      # is not a primary-user loss.
      assert after_stats.current_ytd_losses == before.current_ytd_losses + 1
    end

    test "get_membership_stats reports family sub-accounts separately from primary members" do
      family_primary =
        user_with_family_subscription(%{phone_number: unique_user_phone()})

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      before = Accounts.get_membership_stats()

      if family_plan do
        user_fixture(%{phone_number: unique_user_phone()})
        |> Ecto.Changeset.change(%{primary_user_id: family_primary.id})
        |> Repo.update!()

        stats = Accounts.get_membership_stats()

        assert stats.total == before.total
        assert stats.primary_members == stats.total
        assert stats.family_sub_accounts == before.family_sub_accounts + 1
      end
    end

    test "get_membership_stats and list_memberships include lifetime and family primaries" do
      lifetime_primary =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      family_primary =
        user_with_family_subscription(%{phone_number: unique_user_phone()})

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      stats = Accounts.get_membership_stats()
      assert stats.lifetime >= 1
      if family_plan, do: assert(stats.family >= 1)

      memberships = Accounts.list_memberships(limit: 500)

      assert Enum.any?(memberships, fn m ->
               m.primary_user.id == lifetime_primary.id and m.type == :lifetime
             end)

      if family_plan do
        assert Enum.any?(memberships, fn m ->
                 m.primary_user.id == family_primary.id and m.type == :family
               end)

        family_only = Accounts.list_memberships(type: :family, limit: 500)

        assert Enum.any?(family_only, fn m ->
                 m.primary_user.id == family_primary.id
               end)

        refute Enum.any?(family_only, fn m ->
                 m.primary_user.id == lifetime_primary.id
               end)
      end
    end

    test "list_memberships classifies active subscription without items as single type" do
      primary =
        primary_with_active_subscription_no_items(%{
          phone_number: unique_user_phone()
        })

      assert Enum.any?(Accounts.list_memberships(limit: 500), fn m ->
               m.primary_user.id == primary.id and m.type == :single
             end)
    end

    test "list_paginated_memberships/3 defaults to subscription_start desc, newest first" do
      old_member =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      backdate_subscription_start(old_member, -60)

      new_member =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      backdate_subscription_start(new_member, -1)

      params = %{"page" => "1", "page_size" => "50"}

      assert {:ok, {memberships, meta}} =
               Accounts.list_paginated_memberships(params)

      assert meta.flop.order_by == [
               :subscription_start,
               :first_name,
               :last_name
             ]

      assert meta.flop.order_directions == [:desc, :asc, :asc]

      ids = Enum.map(memberships, & &1.primary_user.id)

      assert Enum.find_index(ids, &(&1 == new_member.id)) <
               Enum.find_index(ids, &(&1 == old_member.id))
    end

    test "list_paginated_memberships/3 subscription_start sort uses the latest active period when a user has multiple subscriptions" do
      recent_renewal =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      [older_sub] = Subscriptions.list_subscriptions(recent_renewal)

      older_sub
      |> Ysc.Subscriptions.Subscription.changeset(%{
        current_period_start:
          DateTime.add(DateTime.utc_now(), -90, :day)
          |> DateTime.truncate(:second)
      })
      |> Repo.update!()

      {:ok, _renewal_sub} =
        Subscriptions.create_subscription(%{
          user_id: recent_renewal.id,
          stripe_id: "sub_renewal_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Single Membership",
          current_period_start:
            DateTime.add(DateTime.utc_now(), -2, :day)
            |> DateTime.truncate(:second),
          current_period_end: DateTime.add(DateTime.utc_now(), 363, :day)
        })

      older_only =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      backdate_subscription_start(older_only, -30)

      params = %{"page" => "1", "page_size" => "50"}

      assert {:ok, {memberships, _meta}} =
               Accounts.list_paginated_memberships(params)

      ids = Enum.map(memberships, & &1.primary_user.id)

      assert Enum.find_index(ids, &(&1 == recent_renewal.id)) <
               Enum.find_index(ids, &(&1 == older_only.id))
    end

    test "list_paginated_memberships/3 sorts lifetime members (no subscription) last regardless of direction" do
      lifetime =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      subscribed =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      backdate_subscription_start(subscribed, -1)

      desc_params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["subscription_start"],
        "order_directions" => ["desc"]
      }

      assert {:ok, {desc_memberships, _}} =
               Accounts.list_paginated_memberships(desc_params)

      desc_ids = Enum.map(desc_memberships, & &1.primary_user.id)

      assert Enum.find_index(desc_ids, &(&1 == subscribed.id)) <
               Enum.find_index(desc_ids, &(&1 == lifetime.id))

      asc_params = put_in(desc_params, ["order_directions"], ["asc"])

      assert {:ok, {asc_memberships, _}} =
               Accounts.list_paginated_memberships(asc_params)

      asc_ids = Enum.map(asc_memberships, & &1.primary_user.id)

      assert Enum.find_index(asc_ids, &(&1 == subscribed.id)) <
               Enum.find_index(asc_ids, &(&1 == lifetime.id))
    end

    test "list_paginated_memberships/3 search matches by name" do
      target =
        user_with_single_subscription(%{
          first_name: "Membersearch",
          last_name: "Target",
          phone_number: unique_user_phone()
        })

      _other =
        user_with_single_subscription(%{
          first_name: "Other",
          last_name: "Person",
          phone_number: unique_user_phone()
        })

      params = %{"page" => "1", "page_size" => "50"}

      assert {:ok, {memberships, _meta}} =
               Accounts.list_paginated_memberships(params, "Membersearch")

      ids = Enum.map(memberships, & &1.primary_user.id)
      assert target.id in ids
      refute Enum.any?(memberships, &(&1.primary_user.first_name == "Other"))
    end

    test "list_paginated_memberships/3 respects the :type option, same as list_memberships/1" do
      lifetime =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      params = %{"page" => "1", "page_size" => "50"}

      assert {:ok, {memberships, _meta}} =
               Accounts.list_paginated_memberships(params, nil, type: :lifetime)

      assert Enum.all?(memberships, &(&1.type == :lifetime))
      assert Enum.any?(memberships, &(&1.primary_user.id == lifetime.id))
    end

    test "list_paginated_memberships/3 sorts by application_date when explicitly requested" do
      older =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      signup_application_fixture(older, %{
        completed:
          DateTime.add(DateTime.utc_now(), -20, :day)
          |> DateTime.truncate(:second)
      })

      newer =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      signup_application_fixture(newer, %{
        completed:
          DateTime.add(DateTime.utc_now(), -1, :day)
          |> DateTime.truncate(:second)
      })

      params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["application_date"],
        "order_directions" => ["desc"]
      }

      assert {:ok, {memberships, meta}} =
               Accounts.list_paginated_memberships(params)

      assert :application_date in meta.flop.order_by

      ids = Enum.map(memberships, & &1.primary_user.id)

      assert Enum.find_index(ids, &(&1 == newer.id)) <
               Enum.find_index(ids, &(&1 == older.id))
    end

    test "list_memberships and get_membership_stats exclude primaries with only inactive subscriptions" do
      cancelled =
        user_with_cancelled_subscription(%{phone_number: unique_user_phone()})

      expired_period =
        user_with_expired_subscription(%{phone_number: unique_user_phone()})

      ended =
        user_with_past_ends_at_subscription(%{
          phone_number: unique_user_phone()
        })

      active =
        user_with_single_subscription(%{phone_number: unique_user_phone()})

      memberships = Accounts.list_memberships(limit: 500)

      refute Enum.any?(memberships, fn m ->
               m.primary_user.id == cancelled.id
             end)

      refute Enum.any?(memberships, fn m ->
               m.primary_user.id == expired_period.id
             end)

      refute Enum.any?(memberships, fn m -> m.primary_user.id == ended.id end)

      refute Accounts.has_active_membership?(cancelled)
      refute Accounts.has_active_membership?(expired_period)
      refute Accounts.has_active_membership?(ended)

      membership_plans = Application.get_env(:ysc, :membership_plans, [])

      if membership_plans != [] do
        assert Enum.any?(memberships, fn m -> m.primary_user.id == active.id end)
      end
    end
  end

  describe "coverage: search state, sessions, family branches" do
    test "search_users/2 with state: :pending_approval finds pending users only" do
      pending =
        oauth_user_fixture(%{
          phone_number: "+14159098401",
          first_name: "ZetaPendingSearch",
          state: :pending_approval
        })

      refute Enum.any?(
               Accounts.search_users("ZetaPendingSearch"),
               &(&1.id == pending.id)
             )

      assert Enum.any?(
               Accounts.search_users("ZetaPendingSearch",
                 state: :pending_approval
               ),
               &(&1.id == pending.id)
             )
    end

    test "revoke_user_session_by_id/2 returns error when token belongs to another user" do
      user_a = user_fixture(%{phone_number: "+14159098402"})
      user_b = user_fixture(%{phone_number: "+14159098403"})
      token = Accounts.generate_user_session_token(user_a)
      encoded = Base.encode64(token)

      assert Accounts.revoke_user_session_by_id(user_b, encoded) == :error
      assert Accounts.get_user_by_session_token(token).id == user_a.id
    end

    test "has_active_membership?/1 is true for sub-account when primary has lifetime membership" do
      primary =
        oauth_user_fixture(%{phone_number: "+14159098404"})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      sub =
        oauth_user_fixture(%{phone_number: "+14159098405"})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      assert Accounts.has_active_membership?(sub)
    end

    test "has_active_membership?/1 is true for sub-account when primary has family subscription" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if family_plan do
        primary =
          user_with_family_subscription(%{phone_number: unique_user_phone()})

        sub =
          user_fixture(%{phone_number: unique_user_phone()})
          |> Ecto.Changeset.change(%{primary_user_id: primary.id})
          |> Repo.update!()

        assert Accounts.has_active_membership?(sub)
      end
    end

    test "has_active_membership?/1 is false for sub-account when primary only has single subscription" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      if single_plan do
        primary =
          user_with_single_subscription(%{phone_number: unique_user_phone()})

        sub =
          user_fixture(%{phone_number: unique_user_phone()})
          |> Ecto.Changeset.change(%{primary_user_id: primary.id})
          |> Repo.update!()

        # Family→Single leftover: dependents may still be linked, but must not
        # inherit unpaid membership from a Single plan.
        refute Accounts.has_active_membership?(sub)
        refute Accounts.family_membership_host?(primary)
      end
    end

    test "get_primary_user/1 returns nil for a primary account" do
      primary = user_fixture(%{phone_number: "+14159098406"})
      assert Accounts.get_primary_user(primary) == nil
    end

    test "get_sub_accounts/1 queries DB when sub_accounts association is not loaded" do
      primary = user_fixture(%{phone_number: "+14159098407"})

      sub =
        oauth_user_fixture(%{phone_number: "+14159098408"})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      primary_fresh = Repo.get!(User, primary.id)
      refute Ecto.assoc_loaded?(primary_fresh.sub_accounts)

      ids = Enum.map(Accounts.get_sub_accounts(primary_fresh), & &1.id)
      assert sub.id in ids
    end

    test "admin_link_user_to_family/3 returns cannot_link_self" do
      primary = user_fixture(%{phone_number: "+14159098409"})
      other = user_fixture(%{phone_number: "+14159098410"})

      assert {:error, :cannot_link_self} =
               Accounts.admin_link_user_to_family(primary, primary)

      assert {:error, :cannot_link_self} =
               Accounts.admin_link_user_to_family(other, other)
    end

    test "admin_link_user_to_family/3 returns not_primary_user when first user is a sub-account" do
      primary = user_fixture(%{phone_number: "+14159098411"})

      sub =
        oauth_user_fixture(%{phone_number: "+14159098412"})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      victim = user_fixture(%{phone_number: "+14159098413"})

      assert {:error, :not_primary_user} =
               Accounts.admin_link_user_to_family(sub, victim)
    end

    test "admin_link_user_to_family/3 returns already_linked_to_family when target is a sub-account" do
      primary = user_fixture(%{phone_number: "+14159098414"})

      already_sub =
        oauth_user_fixture(%{phone_number: "+14159098415"})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      other_primary = user_fixture(%{phone_number: "+14159098416"})

      assert {:error, :already_linked_to_family} =
               Accounts.admin_link_user_to_family(other_primary, already_sub)
    end

    test "admin_link_user_to_family/3 returns has_dependent_family_members when target has sub-accounts" do
      primary = user_with_lifetime_membership(%{phone_number: "+14159098417"})
      holder = user_with_lifetime_membership(%{phone_number: "+14159098418"})

      _dependent =
        oauth_user_fixture(%{phone_number: "+14159098419"})
        |> Ecto.Changeset.change(%{primary_user_id: holder.id})
        |> Repo.update!()

      assert {:error, :has_dependent_family_members} =
               Accounts.admin_link_user_to_family(primary, holder)

      assert is_nil(Repo.get!(User, holder.id).primary_user_id)
    end

    test "admin_link_user_to_family/3 returns primary_must_have_family_or_lifetime when primary has no membership" do
      primary = user_fixture(%{phone_number: "+14159098500"})
      victim = user_fixture(%{phone_number: "+14159098501"})

      assert {:error, :primary_must_have_family_or_lifetime} =
               Accounts.admin_link_user_to_family(primary, victim)
    end

    test "admin_link_user_to_family/3 links child when primary has lifetime membership" do
      primary = user_with_lifetime_membership(%{phone_number: "+14159098502"})
      victim = user_fixture(%{phone_number: "+14159098503"})

      assert {:ok, linked} = Accounts.admin_link_user_to_family(primary, victim)
      assert linked.primary_user_id == primary.id
      assert linked.family_relationship == :child
    end

    test "admin_link_user_to_family/3 syncs board volunteer billing when linking a board member" do
      primary = user_with_lifetime_membership(%{phone_number: "+14159098700"})
      victim = user_fixture(%{phone_number: "+14159098701"})

      {:ok, victim} = Accounts.assign_board_position(victim, :secretary)

      refute Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      Application.put_env(:ysc, :board_volunteer_billing_sync_recorder, self())

      on_exit(fn ->
        Application.delete_env(:ysc, :board_volunteer_billing_sync_recorder)
      end)

      primary = Repo.preload(primary, :sub_accounts)

      assert {:ok, linked} = Accounts.admin_link_user_to_family(primary, victim)
      assert linked.primary_user_id == primary.id

      assert Ysc.Subscriptions.BoardVolunteerBilling.household_on_board?(
               primary
             )

      primary_id = primary.id
      assert_receive {:board_volunteer_sync, ^primary_id}
    end

    test "admin_link_user_to_family/3 links child when primary has family subscription" do
      primary = user_with_family_subscription(%{phone_number: "+14159098504"})
      victim = user_fixture(%{phone_number: "+14159098505"})

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if family_plan do
        assert {:ok, linked} =
                 Accounts.admin_link_user_to_family(primary, victim)

        assert linked.primary_user_id == primary.id
      else
        assert {:error, :primary_must_have_family_or_lifetime} =
                 Accounts.admin_link_user_to_family(primary, victim)
      end
    end

    test "admin_link_user_to_family/3 links child when primary's subscriptions association is not preloaded" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      user = user_fixture(%{phone_number: "+14159098510"})

      if family_plan do
        {:ok, subscription} =
          Subscriptions.create_subscription(%{
            user_id: user.id,
            stripe_id: "sub_test_unpreloaded_#{System.unique_integer()}",
            stripe_status: "active",
            name: "Family Membership",
            current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
          })

        {:ok, _item} =
          Subscriptions.create_subscription_item(%{
            subscription_id: subscription.id,
            stripe_price_id: family_plan.stripe_price_id,
            stripe_product_id:
              "prod_test_unpreloaded_#{System.unique_integer()}",
            stripe_id: "si_test_unpreloaded_#{System.unique_integer()}",
            quantity: 1
          })

        # Refetch without preloading :subscriptions, so has_family_or_lifetime_membership?/1
        # takes the %Ecto.Association.NotLoaded{} branch and queries fresh via
        # Subscriptions.list_subscriptions/1.
        primary = Accounts.get_user!(user.id)
        assert match?(%Ecto.Association.NotLoaded{}, primary.subscriptions)

        victim = user_fixture(%{phone_number: "+14159098511"})

        assert {:ok, linked} =
                 Accounts.admin_link_user_to_family(primary, victim)

        assert linked.primary_user_id == primary.id
      end
    end

    test "admin_link_user_to_family/3 returns primary_must_have_family_or_lifetime when primary has only a single-plan subscription" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if single_plan && family_plan do
        primary =
          user_with_single_subscription(%{phone_number: "+14159098512"})

        victim = user_fixture(%{phone_number: "+14159098513"})

        assert {:error, :primary_must_have_family_or_lifetime} =
                 Accounts.admin_link_user_to_family(primary, victim)
      end
    end

    test "admin_link_user_to_family/3 returns max_spouses_reached when a spouse already exists" do
      primary = user_with_lifetime_membership(%{phone_number: "+14159098506"})
      s1 = user_fixture(%{phone_number: "+14159098507"})
      s2 = user_fixture(%{phone_number: "+14159098508"})

      assert {:ok, _} =
               Accounts.admin_link_user_to_family(primary, s1,
                 relationship: :spouse
               )

      assert {:error, :max_spouses_reached} =
               Accounts.admin_link_user_to_family(primary, s2,
                 relationship: :spouse
               )
    end

    test "admin_link_user_to_family/3 returns max_sub_accounts_reached when primary has 10 children" do
      primary = user_with_lifetime_membership(%{phone_number: "+14159098509"})

      for i <- 1..10 do
        %User{}
        |> User.sub_account_registration_changeset(
          %{
            email: "sub#{i}_#{System.unique_integer()}@example.com",
            password: "password123456",
            first_name: "Sub",
            last_name: "User#{i}",
            phone_number:
              "+1415555#{String.pad_leading(Integer.to_string(4000 + i), 4, "0")}",
            date_of_birth: ~D[1990-01-01]
          },
          primary.id,
          hash_password: true,
          validate_email: true
        )
        |> Repo.insert!()
      end

      eleventh = user_fixture(%{phone_number: "+14159098620"})

      assert {:error, :max_sub_accounts_reached} =
               Accounts.admin_link_user_to_family(primary, eleventh)
    end

    test "search_users matches full name via first_name || last_name fragment" do
      user =
        user_fixture(%{
          first_name: "Bjorn",
          last_name: "Ironside",
          phone_number: "+14159098510"
        })

      assert Enum.any?(
               Accounts.search_users("Bjorn Ironside"),
               &(&1.id == user.id)
             )
    end

    test "update_newsletter_on_email_change unsubscribes old and subscribes new when old was subscribed" do
      user = user_fixture(%{phone_number: "+14159098511"})
      old_email = user.email
      new_email = unique_user_email()

      assert {:ok, _} =
               Newsletter.subscribe(old_email,
                 user_id: user.id,
                 first_name: user.first_name,
                 last_name: user.last_name,
                 source: "test",
                 metadata: %{}
               )

      assert Accounts.update_newsletter_on_email_change(
               user,
               old_email,
               new_email
             ) == :ok

      refute Newsletter.get_subscriber_by_email(old_email).subscribed
      subscriber = Newsletter.get_subscriber_by_email(new_email)
      assert subscriber.subscribed
      assert subscriber.user_id == user.id
    end

    test "update_newsletter_on_email_change skips new subscribe when old was not subscribed" do
      user = user_fixture(%{phone_number: "+14159098512"})
      old_email = user.email
      new_email = unique_user_email()

      # register_user subscribes the email; unsubscribe so was_subscribed is false
      assert {:ok, _} = Newsletter.unsubscribe(old_email)

      assert Accounts.update_newsletter_on_email_change(
               user,
               old_email,
               new_email
             ) == :ok

      refute match?(
               %{subscribed: true},
               Newsletter.get_subscriber_by_email(new_email)
             )
    end

    test "set_user_initial_password/2 sets password for user without current password" do
      user = oauth_user_fixture(%{phone_number: "+14159098513"})

      assert {:ok, updated} =
               Accounts.set_user_initial_password(user, %{
                 "password" => "new valid password",
                 "password_confirmation" => "new valid password"
               })

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "new valid password"
             ).id ==
               updated.id
    end
  end

  describe "change_notification_preferences, change_billing_address, and auth delegates" do
    test "change_notification_preferences/2 returns a changeset" do
      user = user_fixture(%{phone_number: "+14159098600"})

      cs = Accounts.change_notification_preferences(user, %{})

      assert %Ecto.Changeset{} = cs
      assert cs.data.id == user.id
    end

    test "change_billing_address/2 merges user_id for address changeset" do
      user = user_fixture(%{phone_number: "+14159098601"})

      cs =
        Accounts.change_billing_address(user, %{
          "address" => "1 Test Way",
          "city" => "SF"
        })

      assert Ecto.Changeset.get_field(cs, :user_id) == user.id
    end

    test "get_billing_address/1 returns persisted address after update_billing_address/2" do
      user = user_fixture(%{phone_number: "+14159098602"})

      assert {:ok, _} =
               Accounts.update_billing_address(user, %{
                 "address" => "99 Billing Rd",
                 "city" => "Oakland",
                 "postal_code" => "94607",
                 "country" => "US"
               })

      user = Accounts.get_user!(user.id, [:billing_address])
      addr = Accounts.get_billing_address(user)
      assert addr != nil
      assert addr.address == "99 Billing Rd"
    end

    test "get_user_auth_history/2 delegates to AuthService and returns a list" do
      user = user_fixture(%{phone_number: "+14159098603"})
      assert [] = Accounts.get_user_auth_history(user, 10)
    end

    test "get_last_successful_login_datetime/1 returns nil when user has no login events" do
      user = user_fixture(%{phone_number: "+14159098604"})
      assert Accounts.get_last_successful_login_datetime(user) == nil
    end

    test "get_last_session_timeframe/1 returns nil when there is no session history" do
      user = user_fixture(%{phone_number: "+14159098605"})
      assert Accounts.get_last_session_timeframe(user) == nil
    end

    test "can_send_family_invite?/1 is false without family or lifetime membership" do
      user = user_fixture(%{phone_number: "+14159098606"})
      refute Accounts.can_send_family_invite?(user)
    end

    test "can_send_family_invite?/1 is true for primary user with lifetime membership" do
      user = user_with_lifetime_membership(%{phone_number: "+14159098607"})
      assert Accounts.can_send_family_invite?(user)
    end

    test "update_user_phone_and_sms/2 updates phone number" do
      user = user_fixture(%{phone_number: "+14159098608"})

      assert {:ok, updated} =
               Accounts.update_user_phone_and_sms(user, %{
                 "phone_number" => "+14155559876"
               })

      assert updated.phone_number == "+14155559876"
    end

    test "update_user_phone_and_sms/2 ignores email and profile fields" do
      user =
        user_fixture(%{
          phone_number: "+14159098608",
          first_name: "Ada",
          last_name: "Lovelace"
        })

      original_email = user.email

      assert {:ok, updated} =
               Accounts.update_user_phone_and_sms(user, %{
                 "phone_number" => "+14155559876",
                 "email" => "should-not-apply@example.com",
                 "first_name" => "Eve",
                 "last_name" => "Dropper",
                 "date_of_birth" => "2001-02-03"
               })

      assert updated.phone_number == "+14155559876"
      assert updated.email == original_email
      assert updated.first_name == "Ada"
      assert updated.last_name == "Lovelace"
      assert updated.date_of_birth == user.date_of_birth
    end
  end

  describe "authorization and signup application access" do
    test "update_user/3 returns unauthorized when member updates another user" do
      member = user_fixture(%{phone_number: unique_user_phone()})
      other = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, :unauthorized} =
               Accounts.update_user(other, %{"first_name" => "X"}, member)
    end

    test "update_user_with_address/3 returns unauthorized when member updates another user" do
      member = user_fixture(%{phone_number: unique_user_phone()})
      other = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, :unauthorized} =
               Accounts.update_user_with_address(
                 other,
                 %{"first_name" => "Y"},
                 member
               )
    end

    test "get_signup_application_from_user_id!/3 returns application for admin" do
      subject = user_fixture(%{phone_number: unique_user_phone()})
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      _app = signup_application_fixture(subject)

      assert %Ysc.Accounts.SignupApplication{} =
               Accounts.get_signup_application_from_user_id!(
                 subject.id,
                 admin,
                 []
               )
    end

    test "get_signup_application_from_user_id!/3 preloads requested associations" do
      subject = user_fixture(%{phone_number: unique_user_phone()})
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      _app = signup_application_fixture(subject)

      app =
        Accounts.get_signup_application_from_user_id!(subject.id, admin, [
          :user
        ])

      assert app.user_id == subject.id
      assert Ecto.assoc_loaded?(app.user)
      assert app.user.id == subject.id
    end

    test "get_signup_application_from_user_id!/3 returns error when member requests another user's application" do
      subject = user_fixture(%{phone_number: unique_user_phone()})
      member = user_fixture(%{phone_number: unique_user_phone()})
      _app = signup_application_fixture(subject)

      assert {:error, :unauthorized} =
               Accounts.get_signup_application_from_user_id!(
                 subject.id,
                 member,
                 []
               )
    end

    test "get_signup_application_from_user_id!/3 slims reviewer without password hashes" do
      subject = user_fixture(%{phone_number: unique_user_phone()})

      reviewer =
        user_fixture(%{
          role: :admin,
          phone_number: unique_user_phone(),
          first_name: "Rene",
          last_name: "Viewer"
        })
        |> Ecto.Changeset.change(%{
          board_bio: "reviewer must not load this bio"
        })
        |> Repo.update!()

      signup_application_fixture(subject, %{
        reviewed_by_user_id: reviewer.id,
        reviewed_at: DateTime.utc_now() |> DateTime.truncate(:second),
        review_outcome: "approved"
      })

      {app, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Accounts.get_signup_application_from_user_id!(
              subject.id,
              reviewer,
              reviewed_by: :current_avatar
            )
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert password_cols == 0
      assert app.reviewed_by.id == reviewer.id
      assert app.reviewed_by.email == reviewer.email
      assert app.reviewed_by.first_name == "Rene"
      assert is_nil(app.reviewed_by.hashed_password)
      assert is_nil(app.reviewed_by.board_bio)
      assert Ecto.assoc_loaded?(app.reviewed_by.current_avatar)
    end
  end

  describe "deliver_application_submitted_notification/1" do
    test "inserts EmailNotifier job for application_submitted template", %{} do
      user = user_fixture(%{phone_number: unique_user_phone()})

      assert %Oban.Job{args: args} =
               Accounts.deliver_application_submitted_notification(user)

      assert args["template"] == "application_submitted"
      assert args["recipient"] == user.email
    end
  end

  describe "create_user_note/3 validation" do
    test "returns error when note is empty", %{} do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      subject = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.create_user_note(
                 subject,
                 %{"note" => "", "category" => "general"},
                 admin
               )

      refute cs.valid?
    end
  end

  describe "first password and first passkey" do
    setup do
      user =
        user_fixture()
        |> Ecto.Changeset.change(hashed_password: nil, password_set_at: nil)
        |> Repo.update!()

      {:ok, user: user}
    end

    defp passkey_attrs do
      %{external_id: :crypto.strong_rand_bytes(16), public_key: <<1, 2, 3>>}
    end

    test "only_if_unset keeps a password saved in the meantime", %{user: user} do
      first = %{"password" => "the first password"}
      second = %{"password" => "the second password"}

      # `user` still says there is no password, as in a second open tab.
      assert {:ok, _} =
               Accounts.set_user_initial_password(user, first,
                 only_if_unset: true
               )

      assert {:error, :password_already_set} =
               Accounts.set_user_initial_password(user, second,
                 only_if_unset: true
               )

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "the first password"
             )
    end

    test "create_first_user_passkey/2 allows only one", %{user: user} do
      assert {:ok, _} =
               Accounts.create_first_user_passkey(user, passkey_attrs())

      assert {:error, :has_password_or_passkey} =
               Accounts.create_first_user_passkey(user, passkey_attrs())

      assert [_only_one] = Accounts.get_user_passkeys(user)
    end

    test "create_first_user_passkey/2 refuses an account with a password" do
      user = user_fixture()

      assert {:error, :has_password_or_passkey} =
               Accounts.create_first_user_passkey(user, passkey_attrs())
    end

    test "create_first_user_passkey/2 returns invalid changesets", %{user: user} do
      assert {:error, %Ecto.Changeset{}} =
               Accounts.create_first_user_passkey(user, %{})
    end

    test "an email-code login token dies with the address it was sent to", %{
      user: user
    } do
      token = Accounts.generate_email_code_login_token(user)
      {:ok, _} = Accounts.update_verified_email(user, unique_user_email())

      assert {:error, :invalid_or_expired} =
               Accounts.verify_and_consume_email_code_login_token(token)
    end
  end

  describe "set_user_initial_password/2 errors" do
    test "returns changeset error for password too short", %{} do
      user = oauth_user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.set_user_initial_password(user, %{
                 "password" => "short",
                 "password_confirmation" => "short"
               })

      assert cs.errors[:password]
    end
  end

  describe "list_paginated_users/1 membership filter" do
    test "filters to lifetime members when membership_type filter is lifetime" do
      phone = unique_user_phone()
      _lifetime = user_with_lifetime_membership(%{phone_number: phone})

      params = %{
        "page" => "1",
        "page_size" => "50",
        "filters" => %{
          "0" => %{"field" => "membership_type", "value" => "lifetime"}
        }
      }

      assert {:ok, {users, _meta}} = Accounts.list_paginated_users(params)

      assert Enum.any?(users, fn u ->
               not is_nil(u.lifetime_membership_awarded_at)
             end)
    end

    test "filters to single-plan members when membership_type filter is single" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      if single_plan do
        single_user =
          user_with_single_subscription(%{phone_number: unique_user_phone()})

        params = %{
          "page" => "1",
          "page_size" => "50",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "single"}
          }
        }

        assert {:ok, {users, _meta}} = Accounts.list_paginated_users(params)

        assert Enum.any?(users, &(&1.id == single_user.id))
      end
    end

    test "does not include upgraded user in single filter when they now have family membership" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if single_plan && family_plan do
        user = user_fixture(%{phone_number: unique_user_phone()})

        # Create one subscription with a single item (as if the user signed up for single)
        # AND a family item (as if they upgraded but the old item was not cleaned up).
        # This simulates the stale-item scenario after a plan upgrade.
        {:ok, subscription} =
          Subscriptions.create_subscription(%{
            user_id: user.id,
            stripe_id: "sub_upgrade_test_#{System.unique_integer()}",
            stripe_status: "active",
            name: "Membership",
            current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
          })

        {:ok, _single_item} =
          Subscriptions.create_subscription_item(%{
            subscription_id: subscription.id,
            stripe_price_id: single_plan.stripe_price_id,
            stripe_product_id: "prod_single_stale",
            stripe_id: "si_stale_single_#{System.unique_integer()}",
            quantity: 1
          })

        {:ok, _family_item} =
          Subscriptions.create_subscription_item(%{
            subscription_id: subscription.id,
            stripe_price_id: family_plan.stripe_price_id,
            stripe_product_id: "prod_family_new",
            stripe_id: "si_new_family_#{System.unique_integer()}",
            quantity: 1
          })

        single_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "single"}
          }
        }

        family_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "family"}
          }
        }

        assert {:ok, {single_users, _}} =
                 Accounts.list_paginated_users(single_params)

        assert {:ok, {family_users, _}} =
                 Accounts.list_paginated_users(family_params)

        refute Enum.any?(single_users, &(&1.id == user.id)),
               "User with both single and family items should NOT appear in single filter"

        assert Enum.any?(family_users, &(&1.id == user.id)),
               "User with both single and family items SHOULD appear in family filter"
      end
    end

    test "user appears in single filter after downgrade from family executes (single item only)" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if single_plan && family_plan do
        user = user_fixture(%{phone_number: unique_user_phone()})

        # After the scheduled downgrade executes, the webhook calls
        # update_subscription_items which inserts the new single item and
        # deletes the old family item. The DB ends up with only the single item.
        {:ok, subscription} =
          Subscriptions.create_subscription(%{
            user_id: user.id,
            stripe_id: "sub_downgrade_done_#{System.unique_integer()}",
            stripe_status: "active",
            name: "Membership",
            current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
          })

        {:ok, _single_item} =
          Subscriptions.create_subscription_item(%{
            subscription_id: subscription.id,
            stripe_price_id: single_plan.stripe_price_id,
            stripe_product_id: "prod_single_new",
            stripe_id: "si_single_new_#{System.unique_integer()}",
            quantity: 1
          })

        single_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "single"}
          }
        }

        family_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "family"}
          }
        }

        assert {:ok, {single_users, _}} =
                 Accounts.list_paginated_users(single_params)

        assert {:ok, {family_users, _}} =
                 Accounts.list_paginated_users(family_params)

        assert Enum.any?(single_users, &(&1.id == user.id)),
               "User after completed downgrade SHOULD appear in single filter"

        refute Enum.any?(family_users, &(&1.id == user.id)),
               "User after completed downgrade should NOT appear in family filter"
      end
    end

    test "user still appears in family filter while downgrade is only scheduled (family item still active)" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if single_plan && family_plan do
        # The downgrade is scheduled for next renewal, but the subscription
        # still has the family item — user keeps family access until then.
        user =
          user_with_family_subscription(%{phone_number: unique_user_phone()})

        single_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "single"}
          }
        }

        family_params = %{
          "page" => "1",
          "page_size" => "100",
          "filters" => %{
            "0" => %{"field" => "membership_type", "value" => "family"}
          }
        }

        assert {:ok, {single_users, _}} =
                 Accounts.list_paginated_users(single_params)

        assert {:ok, {family_users, _}} =
                 Accounts.list_paginated_users(family_params)

        refute Enum.any?(single_users, &(&1.id == user.id)),
               "User with pending downgrade should NOT appear in single filter yet"

        assert Enum.any?(family_users, &(&1.id == user.id)),
               "User with pending downgrade SHOULD still appear in family filter"
      end
    end

    test "membership_type filter accepts a list of types (OR)" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      lifetime_user =
        user_with_lifetime_membership(%{phone_number: unique_user_phone()})

      family_user =
        user_with_family_subscription(%{phone_number: unique_user_phone()})

      params = %{
        "page" => "1",
        "page_size" => "100",
        "filters" => %{
          "0" => %{
            "field" => "membership_type",
            "value" => ["lifetime", "family"]
          }
        }
      }

      assert {:ok, {users, _meta}} = Accounts.list_paginated_users(params)

      assert Enum.any?(users, &(&1.id == lifetime_user.id))

      if family_plan do
        assert Enum.any?(users, &(&1.id == family_user.id))
      end
    end
  end

  describe "list_paginated_users/2 sub-account primary_user preload" do
    test "preloads primary user and subscriptions for sub-accounts when primary has family membership" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))

      if family_plan do
        primary =
          user_with_family_subscription(%{
            phone_number: unique_user_phone(),
            first_name: "PrimarySubPreload"
          })

        sub =
          user_fixture(%{
            phone_number: unique_user_phone(),
            first_name: "SubPreloadSearch"
          })
          |> Ecto.Changeset.change(%{primary_user_id: primary.id})
          |> Repo.update!()

        params = %{page: 1, page_size: 50}

        assert {:ok, {users, _meta}} =
                 Accounts.list_paginated_users(params, "SubPreloadSearch")

        found = Enum.find(users, &(&1.id == sub.id))
        assert found != nil
        assert %User{} = found.primary_user
        assert found.primary_user.id == primary.id
        assert Ecto.assoc_loaded?(found.primary_user.subscriptions)
        assert is_nil(found.primary_user.hashed_password)
      end
    end
  end

  describe "has_active_membership?/1 subscriptions not loaded" do
    test "loads subscriptions when struct has NotLoaded subscriptions" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_cov_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      assert {:ok, _} =
               Subscriptions.create_subscription_item(%{
                 subscription_id: subscription.id,
                 stripe_price_id: "price_test_cov",
                 stripe_product_id: "prod_test_cov",
                 stripe_id: "si_cov_#{System.unique_integer()}",
                 quantity: 1
               })

      fresh = Repo.get!(User, user.id)
      assert match?(%Ecto.Association.NotLoaded{}, fresh.subscriptions)
      assert Accounts.has_active_membership?(fresh)
    end

    test "does not re-select the users row when subscriptions are NotLoaded" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_noload_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      assert {:ok, _} =
               Subscriptions.create_subscription_item(%{
                 subscription_id: subscription.id,
                 stripe_price_id: "price_test_noload",
                 stripe_product_id: "prod_test_noload",
                 stripe_id: "si_noload_#{System.unique_integer()}",
                 quantity: 1
               })

      fresh = Repo.get!(User, user.id)
      assert match?(%Ecto.Association.NotLoaded{}, fresh.subscriptions)

      {active?, users_selects} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.has_active_membership?(fresh) end,
          pattern: ~r/FROM "users"/i,
          caller_pids: [self()]
        )

      {_active?, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Accounts.has_active_membership?(fresh) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert active?
      assert users_selects == 0
      assert password_cols == 0
    end
  end

  describe "update_default_payment_method/2" do
    test "sets the given payment method as the user's default" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      pm_a =
        %PaymentMethod{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_default_a_#{System.unique_integer([:positive])}",
          provider_customer_id:
            "cus_default_#{System.unique_integer([:positive])}",
          provider_type: "card",
          type: :card,
          last_four: "4242",
          exp_month: 12,
          exp_year: 2030,
          display_brand: "visa",
          is_default: true
        }
        |> Repo.insert!()

      pm_b =
        %PaymentMethod{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_default_b_#{System.unique_integer([:positive])}",
          provider_customer_id:
            "cus_default_#{System.unique_integer([:positive])}",
          provider_type: "card",
          type: :card,
          last_four: "0005",
          exp_month: 11,
          exp_year: 2031,
          display_brand: "mastercard",
          is_default: false
        }
        |> Repo.insert!()

      assert pm_a.is_default
      refute pm_b.is_default

      assert {:ok, _} = Accounts.update_default_payment_method(user, pm_b.id)

      pm_a = Repo.get!(PaymentMethod, pm_a.id)
      pm_b = Repo.get!(PaymentMethod, pm_b.id)
      refute pm_a.is_default
      assert pm_b.is_default
    end

    test "pushes the new default to the Stripe customer so future charges use it" do
      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          stripe_id: "cus_accounts_push"
        })

      pm =
        %PaymentMethod{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_accounts_push_#{System.unique_integer([:positive])}",
          provider_customer_id: "cus_accounts_push",
          provider_type: "card",
          type: :card,
          last_four: "1234",
          exp_month: 9,
          exp_year: 2032,
          display_brand: "visa",
          is_default: false
        }
        |> Repo.insert!()

      expect(Stripe.CustomerMock, :update, fn "cus_accounts_push",
                                              params,
                                              _opts ->
        assert params.invoice_settings.default_payment_method == pm.provider_id
        {:ok, %Stripe.Customer{id: "cus_accounts_push"}}
      end)

      assert {:ok, _} = Accounts.update_default_payment_method(user, pm.id)
    end

    test "rejects a payment method owned by a different user without changing defaults" do
      owner = user_fixture(%{phone_number: unique_user_phone()})
      caller = user_fixture(%{phone_number: unique_user_phone()})

      foreign_pm =
        %PaymentMethod{
          user_id: owner.id,
          provider: :stripe,
          provider_id: "pm_foreign_#{System.unique_integer([:positive])}",
          provider_customer_id:
            "cus_foreign_#{System.unique_integer([:positive])}",
          provider_type: "card",
          type: :card,
          last_four: "9999",
          exp_month: 1,
          exp_year: 2035,
          display_brand: "visa",
          is_default: true
        }
        |> Repo.insert!()

      caller_pm =
        %PaymentMethod{
          user_id: caller.id,
          provider: :stripe,
          provider_id: "pm_caller_#{System.unique_integer([:positive])}",
          provider_customer_id:
            "cus_caller_#{System.unique_integer([:positive])}",
          provider_type: "card",
          type: :card,
          last_four: "1111",
          exp_month: 2,
          exp_year: 2035,
          display_brand: "visa",
          is_default: true
        }
        |> Repo.insert!()

      assert {:error, :payment_method_not_owned_by_user} =
               Accounts.update_default_payment_method(caller, foreign_pm.id)

      assert Repo.get!(PaymentMethod, foreign_pm.id).is_default
      assert Repo.get!(PaymentMethod, caller_pm.id).is_default
    end
  end

  describe "record_application_outcome/4" do
    test "approves pending application and activates user" do
      applicant =
        oauth_user_fixture(%{
          phone_number: unique_user_phone(),
          state: :pending_approval
        })

      application = signup_application_fixture(applicant)
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      assert {:ok, _} =
               Accounts.record_application_outcome(
                 :approved,
                 applicant,
                 application,
                 admin
               )

      assert Repo.get!(User, applicant.id).state == :active

      reviewed =
        Repo.get!(Ysc.Accounts.SignupApplication, application.id)

      assert reviewed.review_outcome == :approved
      assert reviewed.reviewed_by_user_id == admin.id
    end

    test "rejects pending application" do
      applicant =
        oauth_user_fixture(%{
          phone_number: unique_user_phone(),
          state: :pending_approval
        })

      application = signup_application_fixture(applicant)
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      assert :ok =
               Accounts.record_application_outcome(
                 :rejected,
                 applicant,
                 application,
                 admin
               )

      assert Repo.get!(User, applicant.id).state == :rejected

      reviewed =
        Repo.get!(Ysc.Accounts.SignupApplication, application.id)

      assert reviewed.review_outcome == :rejected
    end
  end

  describe "list_paginated_users/2 multi-word fuzzy search" do
    test "finds users by two-word full name (John Doe)" do
      user =
        user_fixture(%{
          first_name: "John",
          last_name: "Doe",
          phone_number: unique_user_phone()
        })

      _other =
        user_fixture(%{
          first_name: "Jane",
          last_name: "Doe",
          phone_number: unique_user_phone()
        })

      params = %{page: 1, page_size: 20}

      assert {:ok, {users, _meta}} =
               Accounts.list_paginated_users(params, "John Doe")

      assert Enum.any?(users, &(&1.id == user.id))
    end
  end

  describe "register_user/1 with signup application (birth_date and billing address)" do
    test "persists date of birth from signup application and creates billing address" do
      email = unique_user_email()
      phone = unique_user_phone()

      attrs =
        valid_user_attributes(%{
          email: email,
          phone_number: phone,
          registration_form: %{
            membership_type: "single",
            membership_eligibility: ["born_in_scandinavia"],
            occupation: "Developer",
            birth_date: ~D[1991-06-15],
            address: "456 Nordic Ln",
            country: "USA",
            city: "Seattle",
            postal_code: "98101",
            place_of_birth: "Bergen",
            citizenship: "Norwegian",
            most_connected_nordic_country: "Norway",
            link_to_scandinavia: "Grandparents from Norway",
            agreed_to_bylaws: true,
            completed: DateTime.utc_now()
          }
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Repo.get!(User, user.id)

      assert user.date_of_birth == ~D[1991-06-15]

      assert %Ysc.Accounts.Address{} =
               address = Accounts.get_billing_address(user)

      assert address.address == "456 Nordic Ln"
      assert address.city == "Seattle"
    end
  end

  describe "has_active_membership?/1 sub-account without primary" do
    test "returns false when primary user cannot be loaded" do
      missing_primary_id = Ecto.ULID.generate()

      user = %User{
        id: Ecto.ULID.generate(),
        primary_user_id: missing_primary_id,
        primary_user: %Ecto.Association.NotLoaded{}
      }

      refute Accounts.has_active_membership?(user)
    end
  end

  describe "coverage — get_user_by_phone_number normalization edge cases" do
    test "returns nil when no user matches after normalization variants" do
      assert Accounts.get_user_by_phone_number("+999999999999999") == nil
    end
  end

  describe "coverage — register_user billing address from signup" do
    test "continues registration when billing address insert fails (city too long for Address schema)" do
      email = unique_user_email()
      long_city = String.duplicate("C", 101)

      attrs =
        valid_user_attributes(%{
          email: email,
          phone_number: unique_user_phone(),
          registration_form: %{
            membership_type: "single",
            membership_eligibility: ["born_in_scandinavia"],
            occupation: "Developer",
            birth_date: ~D[1991-06-15],
            address: "456 Nordic Ln",
            country: "USA",
            city: long_city,
            postal_code: "98101",
            place_of_birth: "Bergen",
            citizenship: "Norwegian",
            most_connected_nordic_country: "Norway",
            link_to_scandinavia: "Grandparents from Norway",
            agreed_to_bylaws: true,
            completed: DateTime.utc_now()
          }
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      assert user.email == email
      assert Accounts.get_billing_address(user) == nil
    end
  end

  describe "coverage — has_active_membership? unexpected subscription assoc shape" do
    test "returns false when subscriptions is not loaded and not a list" do
      user = %User{
        id: Ecto.ULID.generate(),
        subscriptions: %{},
        lifetime_membership_awarded_at: nil
      }

      refute Accounts.has_active_membership?(user)
    end
  end

  describe "update_user/3 and update_user_with_address/3 validation errors" do
    test "returns changeset error when admin submits empty first_name" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      user = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.update_user(user, %{"first_name" => ""}, admin)

      assert cs.errors[:first_name]
    end

    test "returns changeset error when admin submits phone_number over max length" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      user = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.update_user_with_address(
                 user,
                 %{
                   "first_name" => user.first_name,
                   "last_name" => user.last_name,
                   "phone_number" => String.duplicate("1", 30)
                 },
                 admin
               )

      assert cs.errors[:phone_number]
    end
  end

  describe "soft-delete stop-comms side effects" do
    test "transitioning to deleted unsubscribes newsletter, disables prefs, and revokes sessions" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          state: :active,
          event_notifications: true,
          event_notifications_sms: true,
          account_notifications_sms: true
        })

      Newsletter.sync_user_preference(user, newsletter_subscribed: true)
      _token = Accounts.generate_user_session_token(user)

      assert {:ok, updated} =
               Accounts.update_user(user, %{"state" => "deleted"}, admin)

      assert updated.state == :deleted
      refute updated.event_notifications
      refute updated.event_notifications_sms
      refute updated.account_notifications_sms
      refute Accounts.receives_outbound_comms?(updated)

      sub = Newsletter.get_subscriber_by_email(user.email)
      assert sub != nil
      refute sub.subscribed

      refute Repo.get_by(UserToken, user_id: user.id, context: "session")
    end

    test "update_user_with_address transitioning to deleted also stops comms" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          state: :active,
          event_notifications: true
        })

      Newsletter.sync_user_preference(user, newsletter_subscribed: true)

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 user,
                 %{
                   "first_name" => user.first_name,
                   "last_name" => user.last_name,
                   "state" => "deleted",
                   "billing_address" => %{
                     "address" => "",
                     "city" => "",
                     "region" => "",
                     "postal_code" => "",
                     "country" => ""
                   }
                 },
                 admin
               )

      assert updated.state == :deleted
      refute updated.event_notifications
      refute Newsletter.get_subscriber_by_email(user.email).subscribed
    end

    test "update_user_with_address logs a UserEvent when state changes" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          state: :pending_approval
        })

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 user,
                 %{
                   "first_name" => user.first_name,
                   "last_name" => user.last_name,
                   "state" => "active",
                   "billing_address" => %{
                     "address" => "",
                     "city" => "",
                     "region" => "",
                     "postal_code" => "",
                     "country" => ""
                   }
                 },
                 admin
               )

      assert updated.state == :active

      event = Repo.get_by(UserEvent, user_id: user.id, type: :state_update)
      assert event.from == "pending_approval"
      assert event.to == "active"
      assert event.updated_by_user_id == admin.id
    end

    test "update_user_with_address does not log a UserEvent when state is unchanged" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      user = user_fixture(%{phone_number: unique_user_phone(), state: :active})

      assert {:ok, _updated} =
               Accounts.update_user_with_address(
                 user,
                 %{"first_name" => "Updated", "last_name" => user.last_name},
                 admin
               )

      refute Repo.get_by(UserEvent, user_id: user.id, type: :state_update)
    end

    test "update_user_with_address_and_rejection_override_note logs a UserEvent when reactivating a rejected user" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          state: :rejected
        })

      assert {:ok, updated} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 user,
                 %{
                   "first_name" => user.first_name,
                   "last_name" => user.last_name,
                   "state" => "active",
                   "billing_address" => %{
                     "address" => "",
                     "city" => "",
                     "region" => "",
                     "postal_code" => "",
                     "country" => ""
                   }
                 },
                 "Reactivated on appeal",
                 admin
               )

      assert updated.state == :active

      event = Repo.get_by(UserEvent, user_id: user.id, type: :state_update)
      assert event.from == "rejected"
      assert event.to == "active"
    end

    test "receives_outbound_comms?/1 is false only for deleted users" do
      refute Accounts.receives_outbound_comms?(%User{state: :deleted})
      refute Accounts.receives_outbound_comms?(%{state: :deleted})
      assert Accounts.receives_outbound_comms?(%User{state: :active})
      assert Accounts.receives_outbound_comms?(%User{state: :suspended})
      assert Accounts.receives_outbound_comms?(%{event_notifications: false})
    end

    test "saving already-deleted user does not fail when newsletter is absent" do
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})

      user =
        user_fixture(%{
          phone_number: unique_user_phone(),
          state: :deleted
        })

      assert {:ok, %User{state: :deleted}} =
               Accounts.update_user(
                 user,
                 %{"first_name" => "StillDeleted"},
                 admin
               )
    end
  end

  describe "update_user_profile/2 validation" do
    test "returns error when first_name is empty" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.update_user_profile(user, %{
                 first_name: "",
                 last_name: "Doe"
               })

      assert cs.errors[:first_name]
    end
  end

  describe "update_billing_address/2 validation" do
    test "returns error when city exceeds max length" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      assert {:error, %Ecto.Changeset{} = cs} =
               Accounts.update_billing_address(user, %{
                 "address" => "123 St",
                 "city" => String.duplicate("Y", 101),
                 "postal_code" => "94105",
                 "country" => "US"
               })

      assert cs.errors[:city]
    end
  end

  describe "get_user_by_session_token/1 membership cache" do
    test "skips subscription preload when membership cache has a value", %{} do
      user = user_fixture(%{phone_number: unique_user_phone()})
      token = Accounts.generate_user_session_token(user)

      assert {:ok, true} =
               Cachex.put(:ysc_cache, "membership:#{user.id}:active", :cached)

      on_exit(fn -> Cachex.del(:ysc_cache, "membership:#{user.id}:active") end)

      loaded = Accounts.get_user_by_session_token(token)
      assert loaded.id == user.id
      assert match?(%Ecto.Association.NotLoaded{}, loaded.subscriptions)
    end
  end

  describe "get_primary_user/1 with preloaded association" do
    test "returns primary struct when primary_user is already loaded", %{} do
      primary = user_fixture(%{phone_number: unique_user_phone()})

      sub =
        user_fixture(%{phone_number: unique_user_phone()})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      sub = Repo.preload(sub, :primary_user)
      assert %User{id: id} = Accounts.get_primary_user(sub)
      assert id == primary.id
    end
  end

  describe "send_email_verification_code/4 and send_phone_verification_code/4" do
    test "uses target email and resend suffix in idempotency key for email",
         %{} do
      user = user_fixture(%{phone_number: unique_user_phone()})
      other_email = unique_user_email()

      Oban.Testing.with_testing_mode(:manual, fn ->
        Accounts.send_email_verification_code(
          user,
          "123456",
          "retry1",
          other_email
        )

        assert_enqueued(
          worker: YscWeb.Workers.EmailNotifier,
          args: %{
            "recipient" => other_email,
            "idempotency_key" => "account_setup_verification_#{user.id}_retry1",
            "template" => "account_setup_verification"
          }
        )
      end)
    end

    test "uses to_phone and resend suffix for SMS verification", %{} do
      user = user_fixture(%{phone_number: unique_user_phone()})

      Oban.Testing.with_testing_mode(:manual, fn ->
        Accounts.send_phone_verification_code(
          user,
          "999999",
          "sms2",
          "+12065550001"
        )

        assert_enqueued(
          worker: YscWeb.Workers.SmsNotifier,
          args: %{
            "phone_number" => "12065550001",
            "idempotency_key" => "phone_verification_#{user.id}_sms2",
            "template" => "phone_verification"
          }
        )
      end)
    end
  end

  describe "list_paginated_users/1 membership filter none" do
    test "filters to users without active subscription when membership_type is none" do
      phone = unique_user_phone()
      _no_sub = user_fixture(%{phone_number: phone})

      params = %{
        "page" => "1",
        "page_size" => "50",
        "filters" => %{
          "0" => %{"field" => "membership_type", "value" => "none"}
        }
      }

      assert {:ok, {users, _meta}} = Accounts.list_paginated_users(params)

      assert Enum.all?(users, fn u ->
               is_nil(u.lifetime_membership_awarded_at) and
                 (u.subscriptions == [] or
                    not Enum.any?(u.subscriptions, &Ysc.Subscriptions.valid?/1))
             end)
    end
  end

  describe "list_paginated_users/2 multi-word search with explicit sort" do
    test "uses fuzzy multi-word query without rank when order_by is explicit" do
      user =
        user_fixture(%{
          first_name: "Alice",
          last_name: "Wonderland",
          phone_number: unique_user_phone()
        })

      params = %{
        "page" => "1",
        "page_size" => "20",
        "order_by" => ["last_name"],
        "order_directions" => ["asc"]
      }

      assert {:ok, {users, _meta}} =
               Accounts.list_paginated_users(params, "Alice Wonderland")

      assert Enum.any?(users, &(&1.id == user.id))
    end

    test "search path respects multi-column sort precedence for native + computed fields" do
      amy =
        user_fixture(%{
          first_name: "SortAmy",
          last_name: "Searchable",
          phone_number: unique_user_phone()
        })

      signup_application_fixture(amy, %{
        completed:
          DateTime.add(DateTime.utc_now(), -10, :day)
          |> DateTime.truncate(:second)
      })

      zoe =
        user_fixture(%{
          first_name: "SortZoe",
          last_name: "Searchable",
          phone_number: unique_user_phone()
        })

      signup_application_fixture(zoe, %{
        completed:
          DateTime.add(DateTime.utc_now(), -1, :day)
          |> DateTime.truncate(:second)
      })

      params = %{
        "page" => "1",
        "page_size" => "50",
        "order_by" => ["first_name", "application_date"],
        "order_directions" => ["asc", "desc"]
      }

      assert {:ok, {users, meta}} =
               Accounts.list_paginated_users(params, "Searchable")

      assert meta.flop.order_by == [:first_name, :application_date]
      assert meta.flop.order_directions == [:asc, :desc]

      ids = Enum.map(users, & &1.id)

      assert Enum.find_index(ids, &(&1 == amy.id)) <
               Enum.find_index(ids, &(&1 == zoe.id))
    end
  end

  describe "coverage — get_user_by_phone_number/1 and update_newsletter_on_email_change/3" do
    test "matches via normalize_phone_number_variants when lookup omits country code (E.164 first variant)" do
      phone = unique_user_phone()
      %{id: id} = user_fixture(%{phone_number: phone})
      national = String.slice(phone, 2..-1//1)

      assert %User{id: ^id} = Accounts.get_user_by_phone_number(national)
    end

    test "update_newsletter_on_email_change: old email with no subscriber row is treated as not subscribed" do
      user = user_fixture(%{phone_number: unique_user_phone()})

      old_email =
        "never-subscribed-#{System.unique_integer([:positive])}@example.com"

      new_email = unique_user_email()

      assert Accounts.update_newsletter_on_email_change(
               user,
               old_email,
               new_email
             ) == :ok

      refute Newsletter.get_subscriber_by_email(old_email)
    end
  end

  describe "create_billing_address_from_signup/1" do
    test "returns {:ok, nil} when signup application is missing required address fields" do
      email = unique_user_email()

      attrs =
        valid_user_attributes(%{
          email: email,
          phone_number: unique_user_phone(),
          registration_form: %{
            membership_type: "single",
            membership_eligibility: ["born_in_scandinavia"],
            occupation: "Developer",
            birth_date: ~D[1991-06-15],
            address: "456 Nordic Ln",
            country: "USA",
            city: "Seattle",
            postal_code: "98101",
            place_of_birth: "Bergen",
            citizenship: "Norwegian",
            most_connected_nordic_country: "Norway",
            link_to_scandinavia: "Grandparents from Norway",
            agreed_to_bylaws: true,
            completed: DateTime.utc_now()
          }
        })

      assert {:ok, user} = Accounts.register_user(attrs)

      user = Accounts.get_user!(user.id, [:registration_form, :billing_address])

      if addr = user.billing_address do
        Repo.delete!(addr)
      end

      # DB enforces NOT NULL on city; simulate incomplete data the function still handles.
      form = %{user.registration_form | city: nil}
      user = %{user | registration_form: form}

      assert Accounts.create_billing_address_from_signup(user) == {:ok, nil}
    end

    test "loads registration_form when association was not preloaded" do
      email = unique_user_email()

      attrs =
        valid_user_attributes(%{
          email: email,
          phone_number: unique_user_phone(),
          registration_form: %{
            membership_type: "single",
            membership_eligibility: ["born_in_scandinavia"],
            occupation: "Developer",
            birth_date: ~D[1991-06-15],
            address: "789 Nordic Ln",
            country: "USA",
            city: "Seattle",
            postal_code: "98101",
            place_of_birth: "Bergen",
            citizenship: "Norwegian",
            most_connected_nordic_country: "Norway",
            link_to_scandinavia: "Grandparents from Norway",
            agreed_to_bylaws: true,
            completed: DateTime.utc_now()
          }
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      assert %Ysc.Accounts.Address{} = Accounts.get_billing_address(user)

      user = Repo.get!(User, user.id)
      refute Ecto.assoc_loaded?(user.registration_form)

      assert {:ok, %Ysc.Accounts.Address{}} =
               Accounts.create_billing_address_from_signup(user)
    end

    test "returns {:ok, nil} when registration_form is nil after preload" do
      user = oauth_user_fixture(%{phone_number: unique_user_phone()})
      user = Accounts.get_user!(user.id, [:registration_form])
      assert user.registration_form == nil
      assert Accounts.create_billing_address_from_signup(user) == {:ok, nil}
    end

    test "preloads and returns {:ok, nil} when user has no signup application (association not loaded)" do
      user = oauth_user_fixture(%{phone_number: unique_user_phone()})
      user = Repo.get!(User, user.id)
      refute Ecto.assoc_loaded?(user.registration_form)
      assert Accounts.create_billing_address_from_signup(user) == {:ok, nil}
    end
  end

  describe "format_board_position/1" do
    test "formats atom board positions" do
      assert Accounts.format_board_position(:vice_president) == "Vice President"

      assert Accounts.format_board_position(:clear_lake_cabin_master) ==
               "Clear Lake Cabin Master"
    end

    test "formats string board positions stored on published posts" do
      assert Accounts.format_board_position("vice_president") ==
               "Vice President"

      assert Accounts.format_board_position("member_outreach") ==
               "Member Outreach & Events"
    end

    test "title-cases unknown board position strings" do
      assert Accounts.format_board_position("zz_unknown_role") ==
               "Zz_unknown_role"
    end

    test "returns empty string for nil" do
      assert Accounts.format_board_position(nil) == ""
    end
  end

  describe "get_user_passkey/1" do
    test "returns the passkey by id, or nil" do
      user = Ysc.AccountsFixtures.user_fixture(%{phone_number: "+14159098270"})

      {:ok, passkey} =
        Accounts.create_user_passkey(user, %{
          external_id: "cred-lookup-1",
          public_key: <<1, 2, 3>>
        })

      assert %{id: id, user_id: user_id} = Accounts.get_user_passkey(passkey.id)
      assert id == passkey.id
      assert user_id == user.id
      assert Accounts.get_user_passkey(Ecto.ULID.generate()) == nil
    end
  end

  describe "preload_subscriptions/1" do
    test "loads the user's subscriptions" do
      user = Ysc.AccountsFixtures.user_fixture()

      {:ok, sub} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_preload_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.utc_now() |> DateTime.add(30, :day)
        })

      bare = Repo.get!(Ysc.Accounts.User, user.id)
      refute Ecto.assoc_loaded?(bare.subscriptions)

      loaded = Accounts.preload_subscriptions(bare)

      assert [%{id: id}] = loaded.subscriptions
      assert id == sub.id
    end
  end

  describe "save_migrated_membership_plan/2" do
    alias Ysc.Accounts.{Address, SignupApplication}

    defp fresh_user(attrs \\ %{}) do
      user = Ysc.AccountsFixtures.user_fixture()

      user =
        user
        |> Ecto.Changeset.change(
          Map.merge(
            %{date_of_birth: ~D[1985-03-04], most_connected_country: "Sweden"},
            attrs
          )
        )
        |> Repo.update!()

      Accounts.get_user!(user.id)
    end

    test "creates the signup application from the profile when there is none" do
      user = fresh_user()

      Repo.insert!(%Address{
        user_id: user.id,
        address: "1 Fjord Road",
        city: "Oakland",
        region: "CA",
        postal_code: "94601",
        country: "US"
      })

      user = Accounts.get_user!(user.id)

      assert {:ok, %SignupApplication{} = app} =
               Accounts.save_migrated_membership_plan(user, :family)

      assert app.user_id == user.id
      assert app.membership_type == :family
      assert app.birth_date == ~D[1985-03-04]
      assert app.address == "1 Fjord Road"
      assert app.city == "Oakland"
      assert app.postal_code == "94601"
      assert app.most_connected_nordic_country == "Sweden"
    end

    test "still creates one when the user has no address or country" do
      user = fresh_user(%{most_connected_country: nil})

      assert {:ok, %SignupApplication{} = app} =
               Accounts.save_migrated_membership_plan(user, :single)

      assert app.membership_type == :single
      assert app.address == nil
      assert app.most_connected_nordic_country == nil
    end

    test "refuses to create an empty stub without a birth date" do
      user = fresh_user(%{date_of_birth: nil})

      assert {:error, :missing_birth_date} =
               Accounts.save_migrated_membership_plan(user, :single)

      refute Repo.get_by(SignupApplication, user_id: user.id)
    end

    test "updates the membership type of an existing application" do
      user = fresh_user()

      {:ok, _} = Accounts.save_migrated_membership_plan(user, :single)
      user = Accounts.get_user!(user.id)

      assert {:ok, %SignupApplication{} = app} =
               Accounts.save_migrated_membership_plan(user, :family)

      assert app.membership_type == :family

      assert Repo.aggregate(
               from(a in SignupApplication, where: a.user_id == ^user.id),
               :count
             ) == 1
    end
  end
end
