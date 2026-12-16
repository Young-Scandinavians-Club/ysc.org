defmodule Ysc.SubscriptionsTest do
  @moduledoc """
  Tests for Ysc.Subscriptions context.
  """
  use Ysc.DataCase, async: true

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Ledgers
  alias Ysc.Newsletter
  alias Ysc.Repo
  alias Ysc.Subscriptions
  alias Ysc.Subscriptions.Subscription
  import Ysc.AccountsFixtures

  # Monotonic unique emails avoid rare collisions when many tests run async.
  defp user_fixture_unique(attrs \\ %{}) do
    email =
      Map.get_lazy(attrs, :email, fn ->
        "u#{:erlang.unique_integer([:positive, :monotonic])}@example.com"
      end)

    user_fixture(Map.put(attrs, :email, email))
  end

  setup do
    user = user_fixture_unique()
    %{user: user}
  end

  describe "subscriptions" do
    test "create_subscription/1 creates a subscription", %{user: user} do
      attrs = %{
        user_id: user.id,
        stripe_id: "sub_123",
        stripe_status: "active",
        name: "Membership",
        current_period_end: DateTime.utc_now() |> DateTime.add(30, :day)
      }

      assert {:ok, %Subscription{} = sub} =
               Subscriptions.create_subscription(attrs)

      assert sub.stripe_id == "sub_123"
      assert sub.stripe_status == "active"
    end

    test "create_subscription/1 returns error when required fields are missing",
         %{
           user: user
         } do
      assert {:error, %Ecto.Changeset{}} =
               Subscriptions.create_subscription(%{user_id: user.id})
    end

    test "active?/1 returns true for active/trialing with valid dates" do
      now = DateTime.utc_now()
      future_date = DateTime.add(now, 30, :day)
      past_date = DateTime.add(now, -1, :day)

      # Active subscription with future period end
      active_sub = %Subscription{
        stripe_status: "active",
        current_period_end: future_date,
        ends_at: nil
      }

      # Trialing subscription with future period end
      trialing_sub = %Subscription{
        stripe_status: "trialing",
        current_period_end: future_date,
        ends_at: nil
      }

      # Cancelled subscription
      cancelled_sub = %Subscription{stripe_status: "cancelled"}

      # Active subscription with expired period end
      expired_active = %Subscription{
        stripe_status: "active",
        current_period_end: past_date,
        ends_at: nil
      }

      # Active subscription with ends_at in the past
      ended_subscription = %Subscription{
        stripe_status: "active",
        current_period_end: future_date,
        ends_at: past_date
      }

      # Active subscription with nil current_period_end (defensive check)
      no_period_end = %Subscription{
        stripe_status: "active",
        current_period_end: nil,
        ends_at: nil
      }

      assert Subscriptions.active?(active_sub)
      assert Subscriptions.active?(trialing_sub)
      refute Subscriptions.active?(cancelled_sub)
      refute Subscriptions.active?(expired_active)
      refute Subscriptions.active?(ended_subscription)
      refute Subscriptions.active?(no_period_end)
    end

    test "cancelled?/1 checks status, ends_at, and current_period_end" do
      now = DateTime.utc_now()
      past_date = DateTime.add(now, -1, :day)
      future_date = DateTime.add(now, 1, :day)

      # Cancelled by status
      cancelled_status = %Subscription{stripe_status: "cancelled"}
      assert Subscriptions.cancelled?(cancelled_status)

      # Cancelled because ends_at is in the past
      ended_subscription = %Subscription{
        stripe_status: "active",
        ends_at: past_date,
        current_period_end: future_date
      }

      assert Subscriptions.cancelled?(ended_subscription)

      # Cancelled because current_period_end is in the past
      expired_subscription = %Subscription{
        stripe_status: "active",
        current_period_end: past_date,
        ends_at: nil
      }

      assert Subscriptions.cancelled?(expired_subscription)

      # Not cancelled - ends_at is in the future (scheduled cancellation)
      scheduled_cancellation = %Subscription{
        stripe_status: "active",
        ends_at: future_date,
        current_period_end: future_date
      }

      refute Subscriptions.cancelled?(scheduled_cancellation)

      # Not cancelled - active subscription
      active = %Subscription{
        stripe_status: "active",
        ends_at: nil,
        current_period_end: future_date
      }

      refute Subscriptions.cancelled?(active)

      # Nil subscription
      refute Subscriptions.cancelled?(nil)
    end

    test "valid?/1 checks expiration dates" do
      now = DateTime.utc_now()
      future_date = DateTime.add(now, 30, :day)
      past_date = DateTime.add(now, -1, :day)

      # Valid subscription
      valid_sub = %Subscription{
        stripe_status: "active",
        current_period_end: future_date,
        ends_at: nil
      }

      assert Subscriptions.valid?(valid_sub)

      # Invalid - expired period end
      expired_sub = %Subscription{
        stripe_status: "active",
        current_period_end: past_date,
        ends_at: nil
      }

      refute Subscriptions.valid?(expired_sub)

      # Invalid - ends_at in past
      ended_sub = %Subscription{
        stripe_status: "active",
        current_period_end: future_date,
        ends_at: past_date
      }

      refute Subscriptions.valid?(ended_sub)
    end

    test "list_subscriptions/1 returns subscriptions for user", %{user: user} do
      {:ok, sub1} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_1",
          stripe_status: "active",
          name: "Membership 1",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, sub2} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_2",
          stripe_status: "active",
          name: "Membership 2",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscriptions = Subscriptions.list_subscriptions(user)
      assert length(subscriptions) >= 2
      assert Enum.any?(subscriptions, &(&1.id == sub1.id))
      assert Enum.any?(subscriptions, &(&1.id == sub2.id))
    end

    test "has_any_subscription?/1 is true for expired rows and sub-accounts",
         %{
           user: user
         } do
      refute Subscriptions.has_any_subscription?(nil)
      refute Subscriptions.has_any_subscription?(user)

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_any_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), -2, :day)
        })

      assert Subscriptions.has_any_subscription?(user)

      sub_account =
        user_fixture_unique()
        |> Ecto.Changeset.change(primary_user_id: user.id)
        |> Repo.update!()

      assert Subscriptions.has_any_subscription?(sub_account)
    end

    test "returning_member?/1 counts paid and migrated rows, not abandoned checkouts",
         %{user: user} do
      refute Subscriptions.returning_member?(nil)
      refute Subscriptions.returning_member?(user)

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_incomplete_#{System.unique_integer([:positive])}",
          stripe_status: "incomplete",
          name: "Membership"
        })

      # Abandoned checkout (plan switched): canceled, never paid.
      {:ok, abandoned} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_abandoned_#{System.unique_integer([:positive])}",
          stripe_status: "cancelled",
          name: "Membership"
        })

      refute Subscriptions.returning_member?(user)

      # Canceled membership with a recorded payment.
      Ledgers.ensure_basic_accounts()

      {:ok, payment} =
        Ledgers.create_payment(%{
          user_id: user.id,
          external_provider: :stripe,
          external_payment_id: "in_rm_#{System.unique_integer([:positive])}",
          amount: Money.new(:USD, 45),
          status: :completed,
          payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: Ledgers.get_account_by_name("membership_revenue").id,
          payment_id: payment.id,
          related_entity_type: :membership,
          related_entity_id: abandoned.id,
          amount: payment.amount,
          debit_credit: :credit
        })

      assert Subscriptions.returning_member?(user)
    end

    test "returning_member?/1 counts migrated placeholders and sub-accounts",
         %{user: user} do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "canceled",
          name: "Membership Subscription",
          ends_at: DateTime.add(DateTime.utc_now(), -30, :day)
        })

      assert Subscriptions.returning_member?(user)

      sub_account =
        user_fixture_unique()
        |> Ecto.Changeset.change(primary_user_id: user.id)
        |> Repo.update!()

      assert Subscriptions.returning_member?(sub_account)
    end

    test "returning_member?/1 counts a canceled WP carry-over trial never paid in the ledger",
         %{user: user} do
      # Registration already links a subscriber row (source
      # "user_registration_linked"), so mark it as WP-migrated directly.
      {:ok, _} =
        Newsletter.subscribe(user.email,
          user_id: user.id,
          skip_email_validation: true
        )

      {:ok, _} =
        user.email
        |> Newsletter.get_subscriber_by_email()
        |> Ecto.Changeset.change(source: "wp_migration")
        |> Repo.update()

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_trial_#{System.unique_integer([:positive])}",
          stripe_status: "cancelled",
          name: "Membership Subscription",
          trial_ends_at: DateTime.add(DateTime.utc_now(), -60, :day)
        })

      assert Subscriptions.returning_member?(user)
    end

    test "returning_member?/1 ignores a canceled organic trial with no ledger entry",
         %{user: user} do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_organic_trial_#{System.unique_integer([:positive])}",
          stripe_status: "cancelled",
          name: "Membership Subscription",
          trial_ends_at: DateTime.add(DateTime.utc_now(), -60, :day)
        })

      refute Subscriptions.returning_member?(user)
    end

    test "returning_member?/1 counts live statuses and ignores incomplete_expired",
         %{user: user} do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_expired_#{System.unique_integer([:positive])}",
          stripe_status: "incomplete_expired",
          name: "Membership"
        })

      refute Subscriptions.returning_member?(user)

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_canceled_#{System.unique_integer([:positive])}",
          stripe_status: "canceled",
          name: "Membership"
        })

      refute Subscriptions.returning_member?(user)

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_past_due_#{System.unique_integer([:positive])}",
          stripe_status: "past_due",
          name: "Membership"
        })

      assert Subscriptions.returning_member?(user)
    end

    test "returning_member?/1 is true after a new active row, so callers must compute it before activation",
         %{user: user} do
      refute Subscriptions.returning_member?(user)

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_new_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert Subscriptions.returning_member?(user)
    end

    test "get_subscription/1 returns subscription by id", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_get",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      found = Subscriptions.get_subscription(subscription.id)
      assert found.id == subscription.id
    end

    test "get_subscription/1 returns nil for unknown id" do
      unknown_id = Ecto.ULID.generate()
      assert Subscriptions.get_subscription(unknown_id) == nil
    end

    test "get_subscription_by_stripe_id/1 returns subscription", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_stripe_123",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      found = Subscriptions.get_subscription_by_stripe_id("sub_stripe_123")
      assert found.id == subscription.id
    end

    test "get_subscription_by_stripe_id/1 returns nil when not found" do
      assert Subscriptions.get_subscription_by_stripe_id(
               "sub_does_not_exist_12345"
             ) ==
               nil
    end

    test "get_active_subscription/1 returns nil when user has no subscriptions" do
      user = user_fixture_unique()
      assert Subscriptions.get_active_subscription(user) == nil
    end

    test "get_active_subscription/1 returns the active subscription when present",
         %{user: user} do
      future = DateTime.add(DateTime.utc_now(), 30, :day)

      {:ok, sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_active_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: future,
          ends_at: nil
        })

      found = Subscriptions.get_active_subscription(user)
      assert found.id == sub.id
    end

    test "get_active_subscription/1 does not load subscription_items", %{
      user: user
    } do
      future = DateTime.add(DateTime.utc_now(), 30, :day)

      {:ok, sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_items_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: future
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: sub.id,
          stripe_id: "si_items_#{System.unique_integer([:positive])}",
          stripe_product_id: "prod_items",
          stripe_price_id: "price_items",
          quantity: 1
        })

      {found, item_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Subscriptions.get_active_subscription(user) end,
          pattern: ~r/FROM "subscription_items"/i,
          caller_pids: [self()]
        )

      assert found.id == sub.id
      assert item_queries == 0
      assert %Ecto.Association.NotLoaded{} = found.subscription_items
    end

    test "change_membership_plan/3 returns error for lifetime plan" do
      assert {:error, "Lifetime memberships cannot be changed"} =
               Subscriptions.change_membership_plan(
                 %{type: :lifetime},
                 "price_123",
                 :upgrade
               )
    end

    test "change_membership_plan/3 returns error when subscription is nil" do
      assert {:error, "No active subscription found"} =
               Subscriptions.change_membership_plan(nil, "price_123", :upgrade)
    end

    test "create_subscription/1 returns error when required fields missing" do
      assert {:error, changeset} = Subscriptions.create_subscription(%{})
      refute changeset.valid?
    end

    test "update_subscription/2 returns error when unique stripe_id violated",
         %{
           user: user
         } do
      {:ok, sub_a} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_unique_a_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "A",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, sub_b} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_unique_b_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "B",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:error, changeset} =
               Subscriptions.update_subscription(sub_b, %{
                 stripe_id: sub_a.stripe_id
               })

      refute changeset.valid?
    end

    test "update_subscription/2 updates subscription", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_update",
          stripe_status: "active",
          name: "Original",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:ok, updated} =
               Subscriptions.update_subscription(subscription, %{
                 name: "Updated"
               })

      assert updated.name == "Updated"
    end

    test "delete_subscription/1 deletes subscription", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_delete",
          stripe_status: "active",
          name: "To Delete",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:ok, _} = Subscriptions.delete_subscription(subscription)
      assert Subscriptions.get_subscription(subscription.id) == nil
    end

    test "create_subscription_item/1 creates subscription item", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_item",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      attrs = %{
        subscription_id: subscription.id,
        stripe_price_id: "price_123",
        stripe_product_id: "prod_123",
        stripe_id: "si_123",
        quantity: 1
      }

      assert {:ok, %Ysc.Subscriptions.SubscriptionItem{} = item} =
               Subscriptions.create_subscription_item(attrs)

      assert item.subscription_id == subscription.id
      assert item.stripe_price_id == "price_123"
    end

    test "update_subscription_item/2 updates subscription item", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_item_update",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: "price_123",
          stripe_product_id: "prod_123",
          stripe_id: "si_123",
          quantity: 1
        })

      assert {:ok, updated} =
               Subscriptions.update_subscription_item(item, %{quantity: 2})

      assert updated.quantity == 2
    end

    test "delete_subscription_item/1 deletes subscription item", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_item_delete",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: "price_123",
          stripe_product_id: "prod_123",
          stripe_id: "si_123",
          quantity: 1
        })

      assert {:ok, _} = Subscriptions.delete_subscription_item(item)
    end

    test "change_subscription/2 returns changeset", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_change",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      changeset = Subscriptions.change_subscription(subscription, %{})
      assert %Ecto.Changeset{} = changeset
    end

    test "change_subscription_item/2 returns changeset", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_item_change",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: "price_123",
          stripe_product_id: "prod_123",
          stripe_id: "si_123",
          quantity: 1
        })

      changeset = Subscriptions.change_subscription_item(item, %{})
      assert %Ecto.Changeset{} = changeset
    end

    test "scheduled_for_cancellation?/1 checks if subscription is scheduled", %{
      user: _user
    } do
      future_date = DateTime.add(DateTime.utc_now(), 30, :day)

      scheduled = %Subscription{
        stripe_status: "active",
        ends_at: future_date,
        current_period_end: future_date
      }

      not_scheduled = %Subscription{
        stripe_status: "active",
        ends_at: nil,
        current_period_end: future_date
      }

      assert Subscriptions.scheduled_for_cancellation?(scheduled)
      refute Subscriptions.scheduled_for_cancellation?(not_scheduled)
      refute Subscriptions.scheduled_for_cancellation?(nil)
    end

    test "get_active_subscription/1 returns active subscription", %{user: user} do
      {:ok, active_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_active",
          stripe_status: "active",
          name: "Active Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      found = Subscriptions.get_active_subscription(user)
      assert found.id == active_sub.id
    end
  end

  describe "create_subscription_paid_out_of_band/2" do
    test "returns {:error, :invalid_plan} for :lifetime plan" do
      user = user_fixture_unique()

      assert Subscriptions.create_subscription_paid_out_of_band(user, :lifetime) ==
               {:error, :invalid_plan}
    end

    test "returns {:error, :invalid_plan} for unknown plan id" do
      user = user_fixture_unique()

      assert Subscriptions.create_subscription_paid_out_of_band(
               user,
               :unknown_plan
             ) ==
               {:error, :invalid_plan}
    end

    test "returns {:error, :sub_accounts_cannot_create_subscriptions} for sub-account" do
      primary = user_fixture_unique()

      sub_account =
        %User{}
        |> User.sub_account_registration_changeset(
          %{
            email: unique_user_email(),
            password: valid_user_password(),
            first_name: "Sub",
            last_name: "User",
            phone_number: "+14159098268",
            date_of_birth: ~D[1990-01-01]
          },
          primary.id,
          hash_password: true,
          validate_email: true
        )
        |> Repo.insert!()

      assert Subscriptions.create_subscription_paid_out_of_band(
               sub_account,
               :single
             ) ==
               {:error, :sub_accounts_cannot_create_subscriptions}
    end

    test "returns {:error, :user_already_has_active_subscription} when user has active subscription" do
      user = user_fixture_unique()

      {:ok, _existing_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_existing_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Existing",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert Subscriptions.create_subscription_paid_out_of_band(user, :single) ==
               {:error, :user_already_has_active_subscription}
    end

    test "refuses cash create after a card membership was persisted in create_stripe_subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_cash_#{System.unique_integer()}"})

      price_id = "price_card_#{System.unique_integer([:positive])}"
      stripe_id = "sub_card_#{System.unique_integer([:positive])}"

      expect(Stripe.SubscriptionMock, :create, fn _params, _opts ->
        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: stripe_id,
           customer: user.stripe_id,
           status: "active",
           price_id: price_id,
           subscription_item_id: "si_card_#{System.unique_integer([:positive])}"
         )}
      end)

      assert {:ok, %Stripe.Subscription{}} =
               Subscriptions.create_stripe_subscription(user, %{
                 prices: [%{price: price_id, quantity: 1}]
               })

      callback = fn _user, _plan ->
        flunk("cash create must not mint a second Stripe subscription")
      end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert Subscriptions.create_subscription_paid_out_of_band(user, :single) ==
                 {:error, :user_already_has_active_subscription}
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "abandons an incomplete card checkout before recording cash membership" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_cash_inc_#{System.unique_integer()}"
        })

      incomplete_id = "sub_incomplete_#{System.unique_integer([:positive])}"
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      assert single_plan != nil

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: incomplete_id,
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      expect(Stripe.SubscriptionMock, :cancel, fn ^incomplete_id ->
        {:ok, %Stripe.Subscription{id: incomplete_id, status: "canceled"}}
      end)

      now_unix = System.system_time(:second)
      fake_stripe_sub = build_fake_stripe_subscription(single_plan, now_unix)
      callback = fn _user, _plan -> {:ok, fake_stripe_sub} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert {:ok, %Subscription{} = cash_sub} =
                 Subscriptions.create_subscription_paid_out_of_band(
                   user,
                   :single
                 )

        assert cash_sub.stripe_id == fake_stripe_sub.id
        assert cash_sub.stripe_status == "active"

        reloaded = Subscriptions.get_subscription(incomplete_sub.id)
        assert reloaded.stripe_status == "cancelled"
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "does not mint a cash Stripe subscription when cancelling the incomplete checkout fails" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_cash_cancel_fail_#{System.unique_integer()}"
        })

      incomplete_id = "sub_incomplete_#{System.unique_integer([:positive])}"

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: incomplete_id,
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      stripe_error = %Stripe.Error{
        source: :stripe,
        code: :rate_limit,
        message: "Too many requests",
        request_id: nil,
        extra: %{},
        user_message: nil
      }

      expect(Stripe.SubscriptionMock, :cancel, fn ^incomplete_id ->
        {:error, stripe_error}
      end)

      callback = fn _user, _plan ->
        flunk(
          "cash create must not mint a Stripe subscription while cancel fails"
        )
      end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert {:error, ^stripe_error} =
                 Subscriptions.create_subscription_paid_out_of_band(
                   user,
                   :single
                 )

        reloaded = Subscriptions.get_subscription(incomplete_sub.id)
        assert reloaded.stripe_status == "incomplete"
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "records cash membership when Stripe already deleted the incomplete checkout" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_cash_gone_#{System.unique_integer()}"
        })

      incomplete_id =
        "sub_incomplete_gone_#{System.unique_integer([:positive])}"

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      assert single_plan != nil

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: incomplete_id,
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      expect(Stripe.SubscriptionMock, :cancel, fn ^incomplete_id ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :resource_missing,
           message: "No such subscription",
           request_id: nil,
           extra: %{},
           user_message: nil
         }}
      end)

      now_unix = System.system_time(:second)
      fake_stripe_sub = build_fake_stripe_subscription(single_plan, now_unix)
      callback = fn _user, _plan -> {:ok, fake_stripe_sub} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert {:ok, %Subscription{} = cash_sub} =
                 Subscriptions.create_subscription_paid_out_of_band(
                   user,
                   :single
                 )

        assert cash_sub.stripe_id == fake_stripe_sub.id
        assert cash_sub.stripe_status == "active"

        reloaded = Subscriptions.get_subscription(incomplete_sub.id)
        assert reloaded.stripe_status == "cancelled"
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "creates subscription and returns {:ok, subscription} when callback returns fake Stripe subscription" do
      user = user_fixture_unique()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      assert single_plan != nil

      now_unix = System.system_time(:second)
      fake_stripe_sub = build_fake_stripe_subscription(single_plan, now_unix)

      callback = fn _user, _plan -> {:ok, fake_stripe_sub} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert {:ok, %Subscription{} = subscription} =
                 Subscriptions.create_subscription_paid_out_of_band(
                   user,
                   :single
                 )

        assert subscription.user_id == user.id
        assert subscription.stripe_id == fake_stripe_sub.id
        assert subscription.stripe_status == "active"
        assert subscription.name == "Membership Subscription"
        assert subscription.current_period_end != nil
        assert Ecto.assoc_loaded?(subscription.subscription_items)
        assert length(subscription.subscription_items) == 1

        assert hd(subscription.subscription_items).stripe_price_id ==
                 single_plan.stripe_price_id
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "creates family subscription when callback returns fake Stripe subscription for family plan" do
      user = user_fixture_unique()
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(membership_plans, &(&1.id == :family))
      assert family_plan != nil

      now_unix = System.system_time(:second)
      fake_stripe_sub = build_fake_stripe_subscription(family_plan, now_unix)

      callback = fn _user, _plan -> {:ok, fake_stripe_sub} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert {:ok, %Subscription{} = subscription} =
                 Subscriptions.create_subscription_paid_out_of_band(
                   user,
                   :family
                 )

        assert subscription.user_id == user.id
        assert subscription.stripe_status == "active"
        assert length(subscription.subscription_items) == 1

        assert hd(subscription.subscription_items).stripe_price_id ==
                 family_plan.stripe_price_id
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "returns callback error when callback returns {:error, reason}" do
      user = user_fixture_unique(%{stripe_id: "cus_test"})
      callback = fn _user, _plan -> {:error, :stripe_api_error} end

      try do
        Application.put_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback,
          callback
        )

        assert Subscriptions.create_subscription_paid_out_of_band(user, :single) ==
                 {:error, :stripe_api_error}
      after
        Application.delete_env(
          :ysc,
          :create_subscription_paid_out_of_band_stripe_callback
        )
      end
    end

    test "paid_out_of_band_stripe_create_params includes pause_collection for board member" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_board_#{System.unique_integer()}"
        })

      {:ok, user} = Accounts.assign_board_position(user, :treasurer)

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan)

      assert params.pause_collection == %{behavior: :void}
      assert params.cancel_at_period_end == false
      assert params.customer == user.stripe_id

      assert params.items == [
               %{price: single_plan.stripe_price_id, quantity: 1}
             ]
    end

    test "paid_out_of_band_stripe_create_params omits pause_collection when not on board" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_member_#{System.unique_integer()}"
        })

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan)

      refute Map.has_key?(params, :pause_collection)
    end

    test "paid_out_of_band_stripe_create_params records offline payment details in metadata" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_offline_#{System.unique_integer()}"
        })

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan,
          recorded_by_id: "01ARZ3NDEKTSV4RRFFQ69G5FAV",
          payment_method: :cash,
          note: "check #1234"
        )

      assert params.metadata.user_id == user.id
      assert params.metadata["offline_payment_method"] == "cash"

      assert params.metadata["offline_recorded_by_id"] ==
               "01ARZ3NDEKTSV4RRFFQ69G5FAV"

      assert params.metadata["offline_payment_note"] == "check #1234"
    end

    test "paid_out_of_band_stripe_create_params omits offline metadata keys when not given" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_plain_#{System.unique_integer()}"
        })

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan)

      assert params.metadata == %{user_id: user.id}
    end

    test "paid_out_of_band_stripe_create_params truncates long notes to 450 chars" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_note_#{System.unique_integer()}"
        })

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      note = String.duplicate("x", 500)

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan,
          note: note
        )

      assert String.length(params.metadata["offline_payment_note"]) == 450

      assert params.metadata["offline_payment_note"] ==
               String.slice(note, 0, 450)
    end

    test "paid_out_of_band_stripe_create_params omits empty-string offline keys" do
      user =
        user_fixture_unique(%{
          stripe_id: "cus_empty_#{System.unique_integer()}"
        })

      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))

      params =
        Subscriptions.paid_out_of_band_stripe_create_params(user, single_plan,
          payment_method: "",
          recorded_by_id: "",
          note: ""
        )

      assert params.metadata == %{user_id: user.id}
    end
  end

  describe "create_stripe_subscription/2" do
    test "returns {:error, :user_already_has_active_subscription} when user has active subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _existing_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_existing_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Existing Active Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "returns {:error, :user_already_has_active_subscription} when user has trialing subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _existing_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_trialing_#{System.unique_integer()}",
          stripe_status: "trialing",
          name: "Trialing Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day),
          trial_ends_at: DateTime.add(DateTime.utc_now(), 14, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "returns {:error, :user_already_has_active_subscription} when user has past_due subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _past_due_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_past_due_#{System.unique_integer()}",
          stripe_status: "past_due",
          name: "Past Due Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 15, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "returns {:error, :user_already_has_active_subscription} when user has incomplete subscription (checkout in progress)" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_incomplete_#{System.unique_integer()}",
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "retries an incomplete subscription's invoice when a new default payment method is supplied" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_#{System.unique_integer()}"

      {:ok, _incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      invoice_id = "in_retry_test"
      new_pm = "pm_new_working_card"

      expect(Stripe.SubscriptionMock, :update, fn ^stripe_sub_id, params ->
        assert params[:default_payment_method] == new_pm
        assert params[:expand] == ["latest_invoice"]

        {:ok,
         %Stripe.Subscription{
           id: stripe_sub_id,
           status: "incomplete",
           latest_invoice: %Stripe.Invoice{id: invoice_id}
         }}
      end)

      expect(Stripe.InvoiceMock, :pay, fn ^invoice_id, params ->
        assert params[:payment_method] == new_pm
        {:ok, %Stripe.Invoice{id: invoice_id, status: "paid"}}
      end)

      expect(Stripe.SubscriptionMock, :retrieve, fn ^stripe_sub_id ->
        {:ok,
         %Stripe.Subscription{
           id: stripe_sub_id,
           status: "active",
           latest_invoice: %Stripe.Invoice{id: invoice_id, status: "paid"}
         }}
      end)

      params = %{
        prices: [%{price: "price_123", quantity: 1}],
        default_payment_method: new_pm
      }

      assert {:ok, %Stripe.Subscription{id: ^stripe_sub_id, status: "active"}} =
               Subscriptions.create_stripe_subscription(user, params)
    end

    test "propagates the decline when retrying an incomplete subscription still fails" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_#{System.unique_integer()}"

      {:ok, _incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      invoice_id = "in_retry_declined"
      new_pm = "pm_still_declined"

      expect(Stripe.SubscriptionMock, :update, fn ^stripe_sub_id, _params ->
        {:ok,
         %Stripe.Subscription{
           id: stripe_sub_id,
           status: "incomplete",
           latest_invoice: %Stripe.Invoice{id: invoice_id}
         }}
      end)

      expect(Stripe.InvoiceMock, :pay, fn ^invoice_id, _params ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :card_declined,
           message: "Your card was declined.",
           request_id: nil,
           extra: %{},
           user_message: nil
         }}
      end)

      params = %{
        prices: [%{price: "price_123", quantity: 1}],
        default_payment_method: new_pm
      }

      assert {:error, %Stripe.Error{code: :card_declined}} =
               Subscriptions.create_stripe_subscription(user, params)
    end

    test "retries an incomplete subscription when the requested price still matches" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_same_#{System.unique_integer()}"
      price_id = "price_family_#{System.unique_integer([:positive])}"

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Family Checkout",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: incomplete_sub.id,
          stripe_price_id: price_id,
          stripe_product_id: "prod_family",
          stripe_id: "si_#{System.unique_integer([:positive])}",
          quantity: 1
        })

      invoice_id = "in_retry_same_plan"
      new_pm = "pm_working_card"

      expect(Stripe.SubscriptionMock, :update, fn ^stripe_sub_id, params ->
        assert params[:default_payment_method] == new_pm

        {:ok,
         %Stripe.Subscription{
           id: stripe_sub_id,
           status: "incomplete",
           latest_invoice: %Stripe.Invoice{id: invoice_id}
         }}
      end)

      expect(Stripe.InvoiceMock, :pay, fn ^invoice_id, params ->
        assert params[:payment_method] == new_pm
        {:ok, %Stripe.Invoice{id: invoice_id, status: "paid"}}
      end)

      expect(Stripe.SubscriptionMock, :retrieve, fn ^stripe_sub_id ->
        {:ok,
         %Stripe.Subscription{
           id: stripe_sub_id,
           status: "active",
           latest_invoice: %Stripe.Invoice{id: invoice_id, status: "paid"}
         }}
      end)

      expect(Stripe.SubscriptionMock, :cancel, 0, fn _id ->
        flunk("same-plan incomplete retry must not cancel the subscription")
      end)

      params = %{
        prices: [%{price: price_id, quantity: 1}],
        default_payment_method: new_pm
      }

      assert {:ok, %Stripe.Subscription{id: ^stripe_sub_id, status: "active"}} =
               Subscriptions.create_stripe_subscription(user, params)
    end

    test "cancels a mismatched incomplete subscription instead of charging the old plan" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_family_#{System.unique_integer()}"
      family_price = "price_family_#{System.unique_integer([:positive])}"
      single_price = "price_single_#{System.unique_integer([:positive])}"
      new_stripe_id = "sub_single_#{System.unique_integer([:positive])}"

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Family Checkout",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: incomplete_sub.id,
          stripe_price_id: family_price,
          stripe_product_id: "prod_family",
          stripe_id: "si_#{System.unique_integer([:positive])}",
          quantity: 1
        })

      expect(Stripe.InvoiceMock, :pay, 0, fn _invoice_id, _params ->
        flunk(
          "must not pay the incomplete Family invoice after a Single request"
        )
      end)

      expect(Stripe.SubscriptionMock, :cancel, fn ^stripe_sub_id ->
        {:ok, %Stripe.Subscription{id: stripe_sub_id, status: "canceled"}}
      end)

      expect(Stripe.SubscriptionMock, :create, fn params, _opts ->
        assert hd(params.items).price == single_price

        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: new_stripe_id,
           customer: user.stripe_id,
           status: "active"
         )}
      end)

      params = %{
        prices: [%{price: single_price, quantity: 1}],
        default_payment_method: "pm_working_card"
      }

      assert {:ok, %Stripe.Subscription{id: ^new_stripe_id}} =
               Subscriptions.create_stripe_subscription(user, params)

      reloaded = Subscriptions.get_subscription(incomplete_sub.id)
      assert reloaded.stripe_status == "cancelled"
    end

    test "does not mint a second Stripe subscription when cancelling the mismatched incomplete fails" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_stuck_#{System.unique_integer()}"
      family_price = "price_family_#{System.unique_integer([:positive])}"
      single_price = "price_single_#{System.unique_integer([:positive])}"

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Family Checkout",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: incomplete_sub.id,
          stripe_price_id: family_price,
          stripe_product_id: "prod_family",
          stripe_id: "si_#{System.unique_integer([:positive])}",
          quantity: 1
        })

      stripe_error = %Stripe.Error{
        source: :stripe,
        code: :rate_limit,
        message: "Too many requests",
        request_id: nil,
        extra: %{},
        user_message: nil
      }

      expect(Stripe.SubscriptionMock, :cancel, fn ^stripe_sub_id ->
        {:error, stripe_error}
      end)

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk(
          "must not create a second subscription while the incomplete one is still open"
        )
      end)

      params = %{
        prices: [%{price: single_price, quantity: 1}],
        default_payment_method: "pm_working_card"
      }

      assert {:error, ^stripe_error} =
               Subscriptions.create_stripe_subscription(user, params)

      reloaded = Subscriptions.get_subscription(incomplete_sub.id)
      assert reloaded.stripe_status == "incomplete"
    end

    test "creates the requested plan when Stripe already deleted the mismatched incomplete subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_sub_id = "sub_incomplete_gone_#{System.unique_integer()}"
      family_price = "price_family_#{System.unique_integer([:positive])}"
      single_price = "price_single_#{System.unique_integer([:positive])}"
      new_stripe_id = "sub_single_#{System.unique_integer([:positive])}"

      {:ok, incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: stripe_sub_id,
          stripe_status: "incomplete",
          name: "Incomplete Family Checkout",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _item} =
        Subscriptions.create_subscription_item(%{
          subscription_id: incomplete_sub.id,
          stripe_price_id: family_price,
          stripe_product_id: "prod_family",
          stripe_id: "si_#{System.unique_integer([:positive])}",
          quantity: 1
        })

      expect(Stripe.InvoiceMock, :pay, 0, fn _invoice_id, _params ->
        flunk(
          "must not pay the incomplete Family invoice after a Single request"
        )
      end)

      expect(Stripe.SubscriptionMock, :cancel, fn ^stripe_sub_id ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :resource_missing,
           message: "No such subscription",
           request_id: nil,
           extra: %{},
           user_message: nil
         }}
      end)

      expect(Stripe.SubscriptionMock, :create, fn params, _opts ->
        assert hd(params.items).price == single_price

        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: new_stripe_id,
           customer: user.stripe_id,
           status: "active"
         )}
      end)

      params = %{
        prices: [%{price: single_price, quantity: 1}],
        default_payment_method: "pm_working_card"
      }

      assert {:ok, %Stripe.Subscription{id: ^new_stripe_id}} =
               Subscriptions.create_stripe_subscription(user, params)

      reloaded = Subscriptions.get_subscription(incomplete_sub.id)
      assert reloaded.stripe_status == "cancelled"
    end

    test "prefers a hard-blocking subscription over an incomplete one" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _incomplete_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_incomplete_#{System.unique_integer()}",
          stripe_status: "incomplete",
          name: "Incomplete Checkout Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _active_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_active_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Active Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}],
        default_payment_method: "pm_should_not_retry"
      }

      # Must hard-block rather than retry the incomplete invoice while another
      # real subscription already exists (would risk double-billing).
      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "returns {:error, :user_already_has_active_subscription} for subscription still active with pause_collection (board volunteer)" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      # pause_collection keeps Stripe subscription status as active
      {:ok, _paused_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_paused_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Paused Board Volunteer Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "returns {:error, :user_already_has_active_subscription} when Stripe subscription status is paused" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _paused_status_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_status_paused_#{System.unique_integer()}",
          stripe_status: "paused",
          name: "Paused Status Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      assert Subscriptions.create_stripe_subscription(user, params) ==
               {:error, :user_already_has_active_subscription}
    end

    test "allows creating subscription when user only has WP migration placeholder subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      {:ok, _migrated_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "active",
          name: "Migrated Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      result = Subscriptions.create_stripe_subscription(user, params)

      refute result == {:error, :user_already_has_active_subscription}
    end

    test "allows creating subscription when user has no active subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      # Create a cancelled subscription (not active)
      {:ok, _cancelled_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_cancelled_#{System.unique_integer()}",
          stripe_status: "canceled",
          name: "Cancelled Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -30, :day)
        })

      # Mock Stripe API call
      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      # The function will try to call Stripe API, which will fail in test
      # We're just verifying it doesn't return the double subscription error
      result = Subscriptions.create_stripe_subscription(user, params)

      # Should not return the double subscription error
      refute result == {:error, :user_already_has_active_subscription}
    end

    test "passes a stable Stripe idempotency key when the caller omits one" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      price_id = "price_idem_#{System.unique_integer([:positive])}"
      expected_key = "membership_sub_#{user.id}_#{price_id}"

      expect(Stripe.SubscriptionMock, :create, fn _params, opts ->
        assert opts[:headers]["Idempotency-Key"] ==
                 Ysc.Stripe.Idempotency.key(expected_key)

        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: "sub_idem_#{System.unique_integer([:positive])}",
           customer: user.stripe_id,
           status: "active"
         )}
      end)

      assert {:ok, %Stripe.Subscription{}} =
               Subscriptions.create_stripe_subscription(user, %{
                 prices: [%{price: price_id, quantity: 1}]
               })
    end

    test "ignores a caller-provided idempotency key so app/web/onboarding replay" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      price_id = "price_idem_#{System.unique_integer([:positive])}"
      expected_key = "membership_sub_#{user.id}_#{price_id}"

      expect(Stripe.SubscriptionMock, :create, fn _params, opts ->
        assert opts[:headers]["Idempotency-Key"] ==
                 Ysc.Stripe.Idempotency.key(expected_key)

        refute opts[:headers]["Idempotency-Key"] ==
                 Ysc.Stripe.Idempotency.key(
                   "app_membership_#{user.id}_#{price_id}"
                 )

        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: "sub_idem_#{System.unique_integer([:positive])}",
           customer: user.stripe_id,
           status: "active"
         )}
      end)

      assert {:ok, %Stripe.Subscription{}} =
               Subscriptions.create_stripe_subscription(user, %{
                 prices: [%{price: price_id, quantity: 1}],
                 idempotency_key: "app_membership_#{user.id}_#{price_id}"
               })
    end

    test "persists a local row so a different-plan follow-up cannot mint a second Stripe subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      single_price = "price_single_#{System.unique_integer([:positive])}"
      family_price = "price_family_#{System.unique_integer([:positive])}"
      stripe_id = "sub_persist_#{System.unique_integer([:positive])}"

      expect(Stripe.SubscriptionMock, :create, fn params, _opts ->
        assert hd(params.items).price == single_price

        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: stripe_id,
           customer: user.stripe_id,
           status: "active",
           price_id: single_price,
           subscription_item_id:
             "si_persist_#{System.unique_integer([:positive])}"
         )}
      end)

      assert {:ok, %Stripe.Subscription{id: ^stripe_id}} =
               Subscriptions.create_stripe_subscription(user, %{
                 prices: [%{price: single_price, quantity: 1}]
               })

      assert %Subscription{stripe_id: ^stripe_id} =
               Subscriptions.get_subscription_by_stripe_id(stripe_id)

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk(
          "different-plan follow-up must not mint a second Stripe subscription"
        )
      end)

      assert Subscriptions.create_stripe_subscription(user, %{
               prices: [%{price: family_price, quantity: 1}]
             }) == {:error, :user_already_has_active_subscription}
    end

    test "still returns Stripe success when local persist fails after create" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      stripe_id = "sub_persist_fail_#{System.unique_integer([:positive])}"
      price_id = "price_#{System.unique_integer([:positive])}"

      expect(Stripe.SubscriptionMock, :create, fn _params, _opts ->
        {:ok,
         Ysc.Stripe.SubscriptionFixtures.subscription(
           id: stripe_id,
           customer: user.stripe_id,
           status: nil,
           price_id: price_id
         )}
      end)

      assert {:ok, %Stripe.Subscription{id: ^stripe_id}} =
               Subscriptions.create_stripe_subscription(user, %{
                 prices: [%{price: price_id, quantity: 1}]
               })

      assert Subscriptions.get_subscription_by_stripe_id(stripe_id) == nil
    end

    test "allows creating subscription when user has expired subscription" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      # Create an expired subscription (active status but period ended)
      {:ok, _expired_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_expired_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Expired Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      result = Subscriptions.create_stripe_subscription(user, params)

      # Should not return the double subscription error
      refute result == {:error, :user_already_has_active_subscription}
    end

    test "allows creating subscription when user has subscription with ends_at in the past" do
      user =
        user_fixture_unique(%{stripe_id: "cus_test_#{System.unique_integer()}"})

      # Create a subscription scheduled to end (cancelled)
      {:ok, _ending_sub} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_ending_#{System.unique_integer()}",
          stripe_status: "active",
          name: "Ending Subscription",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day),
          ends_at: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      params = %{
        prices: [%{price: "price_123", quantity: 1}]
      }

      result = Subscriptions.create_stripe_subscription(user, params)

      # Should not return the double subscription error
      refute result == {:error, :user_already_has_active_subscription}
    end
  end

  defp build_fake_stripe_subscription(plan, now_unix) do
    period_end = now_unix + 365 * 24 * 60 * 60

    Ysc.Stripe.SubscriptionFixtures.subscription(
      id: "sub_fake_#{System.unique_integer()}",
      status: "active",
      start_date: now_unix,
      current_period_start: now_unix,
      current_period_end: period_end,
      price_id: plan.stripe_price_id,
      product_id: "prod_fake",
      subscription_item_id: "si_fake_#{System.unique_integer()}"
    )
  end

  describe "change_membership_plan/3" do
    test "returns {:error, _} for lifetime membership" do
      # Lifetime membership is represented as a map, not Subscription struct
      subscription = %{type: :lifetime}
      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))

      assert Subscriptions.change_membership_plan(
               subscription,
               single_plan.stripe_price_id,
               :downgrade
             ) == {:error, "Lifetime memberships cannot be changed"}
    end

    test "returns {:error, _} for nil subscription" do
      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))

      assert Subscriptions.change_membership_plan(
               nil,
               single_plan.stripe_price_id,
               :upgrade
             ) == {:error, "No active subscription found"}
    end

    test "returns {:error, _} when downgrading with sub-accounts" do
      primary = user_fixture_unique()

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))

      sub_account =
        %User{}
        |> User.sub_account_registration_changeset(
          %{
            email: unique_user_email(),
            password: valid_user_password(),
            first_name: "Sub",
            last_name: "User",
            phone_number: "+14159098268",
            date_of_birth: ~D[1990-01-01]
          },
          primary.id,
          hash_password: true,
          validate_email: true
        )
        |> Repo.insert!()

      {:ok, _subscription} =
        Subscriptions.create_subscription(%{
          user_id: sub_account.id,
          stripe_id: "sub_sub_account",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      # Sub-account has family (primary's plan) - we need subscription for primary
      {:ok, primary_sub} =
        Subscriptions.create_subscription(%{
          user_id: primary.id,
          stripe_id: "sub_primary",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      primary_sub = Repo.preload(primary_sub, :user)

      assert {:error, msg} =
               Subscriptions.change_membership_plan(
                 primary_sub,
                 single_plan.stripe_price_id,
                 :downgrade
               )

      assert msg =~ "family members"
    end

    test "returns {:scheduled, subscription} for downgrade when callback returns scheduled" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_downgrade",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription = Repo.preload(subscription, :subscription_items)

      plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(plans, &(&1.id == :single))

      callback = fn sub, _price_id, :downgrade ->
        assert sub.id == subscription.id
        {:scheduled, sub}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        assert {:scheduled, returned_sub} =
                 Subscriptions.change_membership_plan(
                   subscription,
                   single_plan.stripe_price_id,
                   :downgrade
                 )

        assert returned_sub.id == subscription.id
        # Subscription unchanged - still on family until renewal
        assert returned_sub.stripe_id == subscription.stripe_id
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end

    test "returns {:ok, subscription} for upgrade when callback returns ok" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_upgrade",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription =
        subscription
        |> Repo.preload(:subscription_items)

      plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(plans, &(&1.id == :family))

      updated_subscription =
        subscription
        |> Ecto.Changeset.change(%{stripe_status: "active"})
        |> Ecto.Changeset.apply_changes()

      callback = fn sub, _price_id, :upgrade ->
        assert sub.id == subscription.id
        {:ok, updated_subscription}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        assert {:ok, returned_sub} =
                 Subscriptions.change_membership_plan(
                   subscription,
                   family_plan.stripe_price_id,
                   :upgrade
                 )

        assert returned_sub.id == subscription.id
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end

    test "returns {:ok, subscription} when cancelling scheduled downgrade (same plan) - callback releases" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_same_plan",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      subscription = Repo.preload(subscription, :subscription_items)
      plans = Application.get_env(:ysc, :membership_plans, [])
      family_plan = Enum.find(plans, &(&1.id == :family))

      callback = fn sub, _price_id, _direction ->
        # User selected same plan to cancel scheduled downgrade - releases schedule
        {:ok, sub}
      end

      try do
        Application.put_env(
          :ysc,
          :change_membership_plan_stripe_callback,
          callback
        )

        assert {:ok, returned_sub} =
                 Subscriptions.change_membership_plan(
                   subscription,
                   family_plan.stripe_price_id,
                   :downgrade
                 )

        assert returned_sub.id == subscription.id
      after
        Application.delete_env(:ysc, :change_membership_plan_stripe_callback)
      end
    end
  end

  describe "get_scheduled_downgrade_info/1" do
    test "returns nil for nil subscription" do
      assert Subscriptions.get_scheduled_downgrade_info(nil) == nil
    end

    test "returns nil when callback returns nil" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_no_schedule",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      callback = fn _sub -> nil end

      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          callback
        )

        assert Subscriptions.get_scheduled_downgrade_info(subscription) == nil
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
      end
    end

    test "returns scheduled downgrade info when callback returns it" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_scheduled",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      effective_date = DateTime.add(DateTime.utc_now(), 30, :day)

      callback = fn sub ->
        assert sub.id == subscription.id
        %{target_plan: :single, effective_date: effective_date}
      end

      try do
        Application.put_env(
          :ysc,
          :get_scheduled_downgrade_info_callback,
          callback
        )

        assert %{target_plan: :single, effective_date: ^effective_date} =
                 Subscriptions.get_scheduled_downgrade_info(subscription)
      after
        Application.delete_env(:ysc, :get_scheduled_downgrade_info_callback)
      end
    end
  end

  describe "cancel_scheduled_downgrade/1" do
    test "returns {:error, _} for nil subscription" do
      assert Subscriptions.cancel_scheduled_downgrade(nil) ==
               {:error, "No subscription to update"}
    end

    test "returns {:ok, subscription} when callback succeeds" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_cancel_test",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      callback = fn sub ->
        assert sub.id == subscription.id
        {:ok, sub}
      end

      try do
        Application.put_env(
          :ysc,
          :cancel_scheduled_downgrade_callback,
          callback
        )

        assert {:ok, ^subscription} =
                 Subscriptions.cancel_scheduled_downgrade(subscription)
      after
        Application.delete_env(:ysc, :cancel_scheduled_downgrade_callback)
      end
    end

    test "returns {:error, :no_scheduled_downgrade} when callback returns nil for schedule" do
      user = user_fixture_unique()

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_no_schedule",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      # Simulate Stripe returning no schedule (nil)
      callback = fn _sub -> {:error, :no_scheduled_downgrade} end

      try do
        Application.put_env(
          :ysc,
          :cancel_scheduled_downgrade_callback,
          callback
        )

        assert {:error, :no_scheduled_downgrade} =
                 Subscriptions.cancel_scheduled_downgrade(subscription)
      after
        Application.delete_env(:ysc, :cancel_scheduled_downgrade_callback)
      end
    end
  end

  describe "subscription_struct_from_stripe_subscription/2 and subscription_item_structs_from_stripe_items/2" do
    test "builds a valid subscription changeset from a Stripe subscription", %{
      user: user
    } do
      now = System.os_time(:second)
      period_end = now + 86_400

      stripe_sub =
        Ysc.Stripe.SubscriptionFixtures.subscription(
          id: "sub_struct_#{System.unique_integer([:positive])}",
          status: "active",
          start_date: now,
          current_period_start: now,
          current_period_end: period_end
        )

      cs =
        Subscriptions.subscription_struct_from_stripe_subscription(
          user,
          stripe_sub
        )

      assert cs.valid?
      assert Ecto.Changeset.get_field(cs, :stripe_id) == stripe_sub.id
      assert Ecto.Changeset.get_field(cs, :user_id) == user.id
    end

    test "maps Stripe subscription items to subscription item changesets", %{
      user: user
    } do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_items_map",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      stripe_items = [
        %{
          id: "si_1",
          price: %{id: "price_x", product: "prod_y"},
          quantity: 2
        }
      ]

      changesets =
        Subscriptions.subscription_item_structs_from_stripe_items(
          stripe_items,
          subscription
        )

      assert length(changesets) == 1
      cs = hd(changesets)
      assert Ecto.Changeset.get_field(cs, :stripe_id) == "si_1"
      assert Ecto.Changeset.get_field(cs, :stripe_price_id) == "price_x"
      assert Ecto.Changeset.get_field(cs, :quantity) == 2
    end
  end

  describe "create_subscription_from_stripe/2" do
    test "creates local subscription and items from a Stripe payload", %{
      user: user
    } do
      now = System.os_time(:second)
      period_end = now + 365 * 86_400

      stripe_sub =
        Ysc.Stripe.SubscriptionFixtures.subscription(
          id: "sub_from_stripe_#{System.unique_integer([:positive])}",
          status: "active",
          start_date: now,
          current_period_start: now,
          current_period_end: period_end,
          items: %Stripe.List{
            data: [
              %{
                id: "si_new_#{System.unique_integer([:positive])}",
                price: %{id: "price_from_stripe", product: "prod_from_stripe"},
                quantity: 1,
                current_period_start: now,
                current_period_end: period_end
              }
            ],
            has_more: false,
            object: "list",
            url: "/v1/subscription_items"
          }
        )

      assert {:ok, %Subscription{} = sub} =
               Subscriptions.create_subscription_from_stripe(user, stripe_sub)

      assert sub.stripe_id == stripe_sub.id
      assert sub.user_id == user.id
      items = Ysc.Repo.preload(sub, :subscription_items).subscription_items
      assert length(items) == 1
      assert hd(items).stripe_price_id == "price_from_stripe"
    end

    test "returns existing subscription when stripe_id already exists", %{
      user: user
    } do
      {:ok, existing} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_dup_check",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      stripe_sub =
        Ysc.Stripe.SubscriptionFixtures.subscription(
          id: "sub_dup_check",
          status: "active",
          start_date: System.os_time(:second),
          current_period_start: System.os_time(:second),
          current_period_end: System.os_time(:second) + 1000,
          items: %Stripe.List{
            data: [],
            has_more: false,
            object: "list",
            url: "/v1/items"
          }
        )

      assert {:ok, returned} =
               Subscriptions.create_subscription_from_stripe(user, stripe_sub)

      assert returned.id == existing.id
      assert returned.stripe_id == "sub_dup_check"
    end

    test "creates a local subscription with no items when Stripe items are missing",
         %{user: user} do
      now = System.os_time(:second)
      stripe_id = "sub_no_items_#{System.unique_integer([:positive])}"

      stripe_sub = %Stripe.Subscription{
        id: stripe_id,
        object: "subscription",
        status: "active",
        customer: user.stripe_id,
        start_date: now,
        items: nil
      }

      assert {:ok, %Subscription{} = sub} =
               Subscriptions.create_subscription_from_stripe(user, stripe_sub)

      assert sub.stripe_id == stripe_id
      assert sub.user_id == user.id
      assert sub.stripe_status == "active"

      items = Ysc.Repo.preload(sub, :subscription_items).subscription_items
      assert items == []
    end
  end

  describe "delete_migrated_placeholder_subscriptions/1" do
    test "removes only migrated_ placeholder rows and keeps real Stripe subscriptions",
         %{user: user} do
      {:ok, migrated} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "active",
          name: "Migrated Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, real} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_real_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Stripe Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert :ok = Subscriptions.delete_migrated_placeholder_subscriptions(user)

      refute Repo.get(Subscription, migrated.id)
      assert Repo.get!(Subscription, real.id).id == real.id
    end

    test "returns :ok when the user has no migrated placeholders", %{user: user} do
      {:ok, real} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_only_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Stripe Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert :ok = Subscriptions.delete_migrated_placeholder_subscriptions(user)
      assert Repo.get!(Subscription, real.id).id == real.id
    end
  end

  describe "adopt_stripe_subscription_replacing_migrated/2" do
    test "removes migrated placeholder only after the real subscription is stored",
         %{
           user: user
         } do
      {:ok, migrated} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "active",
          name: "Migrated Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      now = System.os_time(:second)
      period_end = now + 365 * 86_400

      stripe_sub =
        Ysc.Stripe.SubscriptionFixtures.subscription(
          id: "sub_adopt_#{System.unique_integer([:positive])}",
          status: "active",
          start_date: now,
          current_period_start: now,
          current_period_end: period_end,
          items: %Stripe.List{
            data: [
              %{
                id: "si_adopt_#{System.unique_integer([:positive])}",
                price: %{id: "price_adopt", product: "prod_adopt"},
                quantity: 1,
                current_period_start: now,
                current_period_end: period_end
              }
            ],
            has_more: false,
            object: "list",
            url: "/v1/subscription_items"
          }
        )

      assert {:ok, %Subscription{} = adopted} =
               Subscriptions.adopt_stripe_subscription_replacing_migrated(
                 user,
                 stripe_sub
               )

      assert adopted.stripe_id == stripe_sub.id
      refute Repo.get(Subscription, migrated.id)
      assert Accounts.has_active_membership?(user)
    end

    test "keeps migrated placeholder when local Stripe subscription insert fails",
         %{
           user: user
         } do
      {:ok, migrated} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "active",
          name: "Migrated Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      stripe_sub =
        Ysc.Stripe.SubscriptionFixtures.subscription(
          id: "sub_fail_#{System.unique_integer([:positive])}",
          status: nil,
          start_date: System.os_time(:second),
          current_period_start: System.os_time(:second),
          current_period_end: System.os_time(:second) + 1000,
          items: %Stripe.List{
            data: [],
            has_more: false,
            object: "list",
            url: "/v1/items"
          }
        )

      assert {:error, %Ecto.Changeset{}} =
               Subscriptions.adopt_stripe_subscription_replacing_migrated(
                 user,
                 stripe_sub
               )

      assert Repo.get!(Subscription, migrated.id).id == migrated.id
      assert Accounts.has_active_membership?(user)
    end
  end

  describe "mark_as_cancelled/1 and cancel/resume error variants" do
    test "mark_as_cancelled/1 sets stripe_status to cancelled", %{user: user} do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_mark_cancel",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:ok, updated} = Subscriptions.mark_as_cancelled(subscription)
      assert updated.stripe_status == "cancelled"
    end

    test "cancel/2 returns error for lifetime map" do
      assert {:error, msg} = Subscriptions.cancel(%{type: :lifetime}, [])
      assert msg =~ "Lifetime"
    end

    test "cancel/2 returns error for nil" do
      assert {:error, "No subscription to cancel"} =
               Subscriptions.cancel(nil, [])
    end

    test "resume/1 returns error for lifetime map" do
      assert {:error, msg} = Subscriptions.resume(%{type: :lifetime})
      assert msg =~ "Lifetime"
    end

    test "resume/1 returns error for nil" do
      assert {:error, "No subscription to resume"} = Subscriptions.resume(nil)
    end
  end

  describe "get_active_subscription/1 edge cases" do
    test "returns nil when user only has inactive subscriptions", %{user: user} do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_inactive_only",
          stripe_status: "canceled",
          name: "Old",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      refute Subscriptions.get_active_subscription(user)
    end

    test "returns nil when user has no subscriptions", %{user: user} do
      refute Subscriptions.get_active_subscription(user)
    end
  end

  describe "has_chargeable_stripe_subscription?/1" do
    test "is true for past_due Stripe subscriptions", %{user: user} do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_chargeable_pastdue",
          stripe_status: "past_due",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 5, :day)
        })

      assert Subscriptions.has_chargeable_stripe_subscription?(user)

      assert Subscriptions.list_chargeable_stripe_subscription_ids(user) ==
               ["sub_chargeable_pastdue"]
    end

    test "is false for canceled subscriptions and migrated placeholders", %{
      user: user
    } do
      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_canceled_chargeable",
          stripe_status: "canceled",
          name: "Old",
          current_period_end: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "migrated_#{user.id}",
          stripe_status: "active",
          name: "Imported",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      refute Subscriptions.has_chargeable_stripe_subscription?(user)
      assert Subscriptions.list_chargeable_stripe_subscription_ids(user) == []
    end
  end

  describe "scheduled_for_cancellation?/1 and get_scheduled_downgrade_info/1 for lifetime" do
    test "scheduled_for_cancellation? returns false for lifetime map" do
      refute Subscriptions.scheduled_for_cancellation?(%{type: :lifetime})
    end

    test "get_scheduled_downgrade_info returns nil for lifetime map" do
      assert Subscriptions.get_scheduled_downgrade_info(%{type: :lifetime}) ==
               nil
    end
  end

  describe "subscribe_membership_updates/1" do
    test "subscribes the process to the membership PubSub topic", %{user: user} do
      topic = "memberships:user:#{user.id}"
      :ok = Subscriptions.subscribe_membership_updates(user.id)
      assert Phoenix.PubSub.subscribe(Ysc.PubSub, topic) == :ok
      Phoenix.PubSub.broadcast(Ysc.PubSub, topic, :ping)
      assert_receive :ping
    end
  end

  describe "retry_failed_invoice/2" do
    test "returns error for non-binary invoice id" do
      user = user_fixture_unique(%{stripe_id: "cus_x"})

      assert Subscriptions.retry_failed_invoice(user, nil) ==
               {:error, :invalid_invoice_id}
    end
  end

  describe "status helpers and list isolation" do
    test "active?/1 returns false for non-active stripe_status" do
      future = DateTime.add(DateTime.utc_now(), 30, :day)

      refute Subscriptions.active?(%Subscription{
               stripe_status: "past_due",
               current_period_end: future,
               ends_at: nil
             })
    end

    test "cancelled?/1 returns false for default branch when period and ends_at are nil" do
      refute Subscriptions.cancelled?(%Subscription{
               stripe_status: "past_due",
               ends_at: nil,
               current_period_end: nil
             })
    end

    test "scheduled_for_cancellation?/1 is true for trialing with future ends_at" do
      future = DateTime.add(DateTime.utc_now(), 30, :day)

      assert Subscriptions.scheduled_for_cancellation?(%Subscription{
               stripe_status: "trialing",
               ends_at: future,
               current_period_end: future
             })
    end

    test "cancelled?/1 returns false when ends_at is nil and period_end is nil" do
      refute Subscriptions.cancelled?(%Subscription{
               stripe_status: "active",
               ends_at: nil,
               current_period_end: nil
             })
    end

    test "list_subscriptions/1 only returns subscriptions for the given user" do
      u1 = user_fixture_unique()
      u2 = user_fixture_unique()

      {:ok, sub1} =
        Subscriptions.create_subscription(%{
          user_id: u1.id,
          stripe_id: "sub_iso_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "A",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, _sub2} =
        Subscriptions.create_subscription(%{
          user_id: u2.id,
          stripe_id: "sub_iso_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "B",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      ids = Subscriptions.list_subscriptions(u1) |> Enum.map(& &1.id)
      assert sub1.id in ids

      refute Enum.any?(
               Subscriptions.list_subscriptions(u1),
               &(&1.user_id == u2.id)
             )
    end

    test "create_subscription_item/1 returns error when attrs are invalid", %{
      user: user
    } do
      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_item_bad_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      assert {:error, %Ecto.Changeset{}} =
               Subscriptions.create_subscription_item(%{
                 subscription_id: subscription.id
               })
    end
  end

  describe "count_renewals_due_within/1" do
    defp insert_subscription!(user, attrs) do
      {:ok, sub} =
        Subscriptions.create_subscription(
          Map.merge(
            %{
              user_id: user.id,
              stripe_id: "sub_renew_#{System.unique_integer([:positive])}",
              stripe_status: "active",
              name: "Membership",
              current_period_end: DateTime.utc_now() |> DateTime.add(10, :day)
            },
            attrs
          )
        )

      sub
    end

    test "counts a primary member renewing inside the window", %{user: user} do
      before = Subscriptions.count_renewals_due_within(30)
      insert_subscription!(user, %{})

      assert Subscriptions.count_renewals_due_within(30) == before + 1
    end

    test "counts a member once even with several qualifying subscriptions", %{
      user: user
    } do
      before = Subscriptions.count_renewals_due_within(30)
      insert_subscription!(user, %{})
      insert_subscription!(user, %{stripe_status: "trialing"})

      assert Subscriptions.count_renewals_due_within(30) == before + 1
    end

    test "ignores renewals outside the window and inactive statuses", %{
      user: user
    } do
      before = Subscriptions.count_renewals_due_within(30)

      insert_subscription!(user, %{
        current_period_end: DateTime.utc_now() |> DateTime.add(45, :day)
      })

      insert_subscription!(user, %{
        current_period_end: DateTime.utc_now() |> DateTime.add(-1, :day)
      })

      insert_subscription!(user, %{stripe_status: "canceled"})

      assert Subscriptions.count_renewals_due_within(30) == before
    end

    test "ignores sub-accounts, which carry their own subscription rows", %{
      user: user
    } do
      sub_account = user_fixture_unique()

      sub_account
      |> Ecto.Changeset.change(primary_user_id: user.id)
      |> Ysc.Repo.update!()

      before = Subscriptions.count_renewals_due_within(30)
      insert_subscription!(sub_account, %{})

      assert Subscriptions.count_renewals_due_within(30) == before
    end

    test "the window length is a parameter", %{user: user} do
      insert_subscription!(user, %{
        current_period_end: DateTime.utc_now() |> DateTime.add(20, :day)
      })

      assert Subscriptions.count_renewals_due_within(30) >
               Subscriptions.count_renewals_due_within(7)
    end
  end
end
