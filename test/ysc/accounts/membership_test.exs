defmodule Ysc.Accounts.MembershipTest do
  use Ysc.DataCase, async: true

  alias Ysc.Accounts
  alias Ysc.Accounts.Membership
  alias Ysc.Repo
  alias Ysc.Subscriptions
  alias Ysc.Subscriptions.Subscription

  import Ysc.AccountsFixtures

  defp subscribe!(user, price_id, opts \\ []) do
    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_mem_#{System.unique_integer([:positive])}",
        stripe_status: Keyword.get(opts, :status, "active"),
        name: "Membership",
        current_period_end:
          DateTime.add(
            DateTime.utc_now(),
            Keyword.get(opts, :period_end_in_days, 365),
            :day
          )
      })

    {:ok, _} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: price_id,
        stripe_product_id: "prod_mem_#{System.unique_integer([:positive])}",
        stripe_id: "si_mem_#{System.unique_integer([:positive])}",
        quantity: 1
      })

    subscription
  end

  defp price_id(plan_id), do: Membership.plans() |> plan(plan_id)

  defp plan(plans, plan_id),
    do: Enum.find(plans, &(&1.id == plan_id)).stripe_price_id

  describe "plans/0 and plan_for_price_id/1" do
    test "look plans up by Stripe price id" do
      assert %{id: :family} = Membership.plan_for_price_id(price_id(:family))
      assert Membership.plan_for_price_id("price_nope") == nil
    end
  end

  describe "active?/1" do
    test "nil and unknown shapes are inactive" do
      refute Membership.active?(nil)
      refute Membership.active?(%{})
    end

    test "lifetime is always active" do
      assert Membership.active?(%{type: :lifetime})
    end

    test "subscriptions are active only while valid" do
      future = DateTime.add(DateTime.utc_now(), 30, :day)
      past = DateTime.add(DateTime.utc_now(), -1, :day)

      assert Membership.active?(%Subscription{
               stripe_status: "active",
               current_period_end: future
             })

      refute Membership.active?(%Subscription{
               stripe_status: "active",
               current_period_end: past
             })
    end
  end

  describe "plan_type/1" do
    test "handles nil, lifetime and plan maps" do
      assert Membership.plan_type(nil) == nil
      assert Membership.plan_type(%{type: :lifetime}) == :lifetime
      assert Membership.plan_type(%{plan: %{id: :family}}) == :family
      assert Membership.plan_type(%{}) == nil
    end

    test "resolves a subscription through its configured price id" do
      user = user_fixture()
      single = subscribe!(user, price_id(:single))
      family = subscribe!(user, price_id(:family))

      assert Membership.plan_type(single) == :single
      assert Membership.plan_type(family) == :family
    end

    test "is nil for an unconfigured price id" do
      user = user_fixture()

      assert user |> subscribe!("price_unconfigured") |> Membership.plan_type() ==
               nil
    end
  end

  describe "renewal_date/1" do
    test "lifetime never renews; subscriptions renew at period end" do
      at = ~U[2030-01-01 00:00:00Z]

      assert Membership.renewal_date(nil) == nil
      assert Membership.renewal_date(%{type: :lifetime}) == nil

      assert Membership.renewal_date(%Subscription{current_period_end: at}) ==
               at

      assert Membership.renewal_date(%{renewal_date: at}) == at
      assert Membership.renewal_date(%{}) == nil
    end
  end

  describe "booking_type/1" do
    test ":none without any membership" do
      assert user_fixture() |> Membership.booking_type() == :none
    end

    test ":lifetime for lifetime members, even alongside a subscription" do
      user =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      subscribe!(user, price_id(:single))

      assert Membership.booking_type(user) == :lifetime
    end

    test "the plan id of a valid subscription" do
      single = user_fixture()
      subscribe!(single, price_id(:single))
      family = user_fixture()
      subscribe!(family, price_id(:family))

      assert Membership.booking_type(single) == :single
      assert Membership.booking_type(family) == :family
    end

    test "works with subscriptions already preloaded on the user" do
      user = user_fixture()
      subscribe!(user, price_id(:family))

      assert user
             |> Repo.preload(:subscriptions)
             |> Membership.booking_type() == :family
    end

    test ":none for expired, canceled or unconfigured-plan subscriptions" do
      expired = user_fixture()
      subscribe!(expired, price_id(:family), period_end_in_days: -1)
      canceled = user_fixture()
      subscribe!(canceled, price_id(:family), status: "canceled")
      unconfigured = user_fixture()
      subscribe!(unconfigured, "price_unconfigured")

      assert Membership.booking_type(expired) == :none
      assert Membership.booking_type(canceled) == :none
      assert Membership.booking_type(unconfigured) == :none
    end

    test "does not inherit from a primary user (callers pass the primary)" do
      primary = user_fixture()
      subscribe!(primary, price_id(:family))

      sub =
        user_fixture()
        |> Ecto.Changeset.change(primary_user_id: primary.id)
        |> Repo.update!()

      assert Accounts.sub_account?(sub)
      assert Membership.booking_type(sub) == :none
      assert Membership.booking_type(primary) == :family
    end
  end
end
