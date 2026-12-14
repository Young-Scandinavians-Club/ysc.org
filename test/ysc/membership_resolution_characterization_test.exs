defmodule Ysc.MembershipResolutionCharacterizationTest do
  @moduledoc """
  Characterization tests for "who counts as an active member?".

  The answer is computed in several places that are supposed to agree:

    * `Ysc.Accounts.has_active_membership?/1`
    * `Ysc.Accounts.MembershipCache.get_active_membership/1`
    * `Ysc.Accounts.MembershipCache.get_membership_plan_type/1`
    * `YscWeb.UserAuth.get_active_membership/1` and
      `YscWeb.UserAuth.get_user_membership_plan_type/1` (thin delegates)
    * the `Ysc.Events.Ticket.changeset/3` "active membership required" check

  The booking validator and the Tahoe / Clear Lake LiveViews also hold private
  copies of `get_membership_type/1`; those are private and are covered through
  `test/ysc/bookings/booking_validator_test.exs`.

  These tests assert that the entry points agree. Where they intentionally
  differ (a valid subscription with an unconfigured price id is active but has
  no plan type), the expectation is tagged `KNOWN DIVERGENCE` below.
  """
  use Ysc.DataCase, async: false

  alias Ysc.Accounts
  alias Ysc.Accounts.MembershipCache
  alias Ysc.Events.Ticket
  alias Ysc.Repo
  alias Ysc.Subscriptions
  alias Ysc.Subscriptions.Subscription

  import Ysc.AccountsFixtures

  @ticket_error "active membership required to purchase tickets"

  setup do
    MembershipCache.invalidate_all()
    Ysc.Ledgers.ensure_basic_accounts()

    organizer = user_fixture()

    {:ok, event} =
      Ysc.Events.create_event(%{
        title: "Membership characterization event",
        description: "Test",
        state: :published,
        organizer_id: organizer.id,
        start_date:
          DateTime.utc_now()
          |> DateTime.add(30, :day)
          |> DateTime.truncate(:second),
        end_date:
          DateTime.utc_now()
          |> DateTime.add(31, :day)
          |> DateTime.truncate(:second),
        max_attendees: 100,
        published_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    {:ok, tier} =
      Ysc.Events.create_ticket_tier(%{
        name: "GA",
        type: :paid,
        price: Money.new(25, :USD),
        quantity: 50,
        event_id: event.id
      })

    %{event: event, tier: tier}
  end

  # ---------------------------------------------------------------------------
  # Fixtures
  # ---------------------------------------------------------------------------

  defp plan_price_id(plan_id) do
    :ysc
    |> Application.get_env(:membership_plans, [])
    |> Enum.find(&(&1.id == plan_id))
    |> Map.fetch!(:stripe_price_id)
  end

  defp lifetime!(user) do
    user
    |> Ecto.Changeset.change(
      lifetime_membership_awarded_at:
        DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update!()
  end

  # `plan` is a configured plan id (:single | :family) or :unknown_price for a
  # price id that is not in `:membership_plans`.
  defp subscribe!(user, plan, opts \\ []) do
    status = Keyword.get(opts, :status, "active")
    days = Keyword.get(opts, :period_end_in_days, 365)

    price_id =
      case plan do
        :unknown_price -> "price_unknown_#{System.unique_integer([:positive])}"
        plan_id -> plan_price_id(plan_id)
      end

    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        stripe_id: "sub_char_#{System.unique_integer([:positive])}",
        stripe_status: status,
        name: "Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), days, :day)
      })

    {:ok, _item} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: price_id,
        stripe_product_id: "prod_char_#{System.unique_integer([:positive])}",
        stripe_id: "si_char_#{System.unique_integer([:positive])}",
        quantity: 1
      })

    user
  end

  defp link_sub_account!(primary) do
    user_fixture()
    |> Ecto.Changeset.change(primary_user_id: primary.id)
    |> Repo.update!()
  end

  # Always hand entry points a freshly loaded user with nothing preloaded, which
  # is the shape the `NotLoaded` branches in each implementation handle.
  defp fresh(user), do: Accounts.get_user!(user.id)

  # ---------------------------------------------------------------------------
  # Entry points, normalized to comparable values
  # ---------------------------------------------------------------------------

  defp observe(user, %{event: event, tier: tier}) do
    MembershipCache.invalidate_all()

    cache_membership = MembershipCache.get_active_membership(fresh(user))

    %{
      accounts_active?: Accounts.has_active_membership?(fresh(user)),
      cache_plan: normalize(cache_membership),
      cache_plan_type: MembershipCache.get_membership_plan_type(fresh(user)),
      user_auth_plan_type:
        YscWeb.UserAuth.get_user_membership_plan_type(fresh(user)),
      user_auth_active_plan:
        normalize(YscWeb.UserAuth.get_active_membership(fresh(user))),
      ticket_allows?: ticket_allows?(user, event, tier)
    }
  end

  defp normalize(nil), do: nil
  defp normalize(%{type: :lifetime}), do: :lifetime

  defp normalize(%Subscription{} = subscription) do
    case YscWeb.UserAuth.get_membership_plan_type(subscription) do
      nil -> :unknown_plan
      plan_id -> plan_id
    end
  end

  defp ticket_allows?(user, event, tier),
    do: membership_check_passes?(&Ticket.changeset/2, user, event, tier)

  # Same check through the door-sale changeset, which shares the membership
  # validation with the purchase changeset.
  defp door_sale_allows?(user, event, tier),
    do:
      membership_check_passes?(&Ticket.door_sale_changeset/2, user, event, tier)

  defp membership_check_passes?(changeset_fun, user, event, tier) do
    changeset =
      changeset_fun.(%Ticket{}, %{
        event_id: event.id,
        ticket_tier_id: tier.id,
        user_id: user.id,
        expires_at:
          DateTime.utc_now()
          |> DateTime.add(1, :day)
          |> DateTime.truncate(:second)
      })

    not Enum.any?(changeset.errors, fn
      {:user_id, {message, _opts}} -> message == @ticket_error
      _ -> false
    end)
  end

  # ---------------------------------------------------------------------------
  # Direct (non sub-account) users
  # ---------------------------------------------------------------------------

  describe "direct users" do
    test "no membership", ctx do
      user = user_fixture()

      assert observe(user, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end

    test "lifetime member", ctx do
      user = user_fixture() |> lifetime!()

      assert observe(user, ctx) == %{
               accounts_active?: true,
               cache_plan: :lifetime,
               cache_plan_type: :lifetime,
               user_auth_plan_type: :lifetime,
               user_auth_active_plan: :lifetime,
               ticket_allows?: true
             }
    end

    test "active Single subscription", ctx do
      user = user_fixture() |> subscribe!(:single)

      assert observe(user, ctx) == %{
               accounts_active?: true,
               cache_plan: :single,
               cache_plan_type: :single,
               user_auth_plan_type: :single,
               user_auth_active_plan: :single,
               ticket_allows?: true
             }
    end

    test "active Family subscription", ctx do
      user = user_fixture() |> subscribe!(:family)

      assert observe(user, ctx) == %{
               accounts_active?: true,
               cache_plan: :family,
               cache_plan_type: :family,
               user_auth_plan_type: :family,
               user_auth_active_plan: :family,
               ticket_allows?: true
             }
    end

    test "trialing Family subscription counts as active", ctx do
      user = user_fixture() |> subscribe!(:family, status: "trialing")

      assert observe(user, ctx) == %{
               accounts_active?: true,
               cache_plan: :family,
               cache_plan_type: :family,
               user_auth_plan_type: :family,
               user_auth_active_plan: :family,
               ticket_allows?: true
             }
    end

    test "Single subscription whose period has ended is not a member", ctx do
      user = user_fixture() |> subscribe!(:single, period_end_in_days: -1)

      assert observe(user, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end

    test "canceled and past_due subscriptions are not members", ctx do
      for status <- ["canceled", "past_due", "incomplete"] do
        user = user_fixture() |> subscribe!(:family, status: status)

        assert %{
                 accounts_active?: false,
                 cache_plan: nil,
                 ticket_allows?: false
               } = observe(user, ctx),
               "status #{status} should not grant membership"
      end
    end

    # KNOWN DIVERGENCE (between Accounts.has_active_membership?/1 and the plan
    # type): a valid subscription whose price id is not in
    # `:membership_plans` is "active" for Accounts and for tickets, but has no
    # plan type. Consumers that branch on plan type treat the user as plan-less.
    test "valid subscription with an unknown price id", ctx do
      user = user_fixture() |> subscribe!(:unknown_price)

      assert observe(user, ctx) == %{
               accounts_active?: true,
               cache_plan: :unknown_plan,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: :unknown_plan,
               ticket_allows?: true
             }
    end

    test "lifetime wins over an active Single subscription", ctx do
      user = user_fixture() |> subscribe!(:single) |> lifetime!()

      assert %{
               accounts_active?: true,
               cache_plan: :lifetime,
               cache_plan_type: :lifetime,
               ticket_allows?: true
             } = observe(user, ctx)
    end

    # Regression: `Ysc.Events.Ticket` used to rank multiple valid subscriptions
    # with `item.price.amount`, a field `SubscriptionItem` does not have, and
    # raised `KeyError`. It now ranks by configured plan amount like
    # MembershipCache does.
    test "with Single and Family both active the pricier plan wins", ctx do
      user = user_fixture() |> subscribe!(:single) |> subscribe!(:family)

      MembershipCache.invalidate_all()

      assert Accounts.has_active_membership?(fresh(user))

      assert normalize(MembershipCache.get_active_membership(fresh(user))) ==
               :family

      assert MembershipCache.get_membership_plan_type(fresh(user)) == :family

      assert ticket_allows?(user, ctx.event, ctx.tier)
    end
  end

  # ---------------------------------------------------------------------------
  # Sub-accounts (linked family members)
  # ---------------------------------------------------------------------------

  describe "sub-accounts" do
    test "of a lifetime primary inherit lifetime", ctx do
      sub = user_fixture() |> lifetime!() |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: true,
               cache_plan: :lifetime,
               cache_plan_type: :lifetime,
               user_auth_plan_type: :lifetime,
               user_auth_active_plan: :lifetime,
               ticket_allows?: true
             }
    end

    test "of an active Family primary inherit Family", ctx do
      sub = user_fixture() |> subscribe!(:family) |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: true,
               cache_plan: :family,
               cache_plan_type: :family,
               user_auth_plan_type: :family,
               user_auth_active_plan: :family,
               ticket_allows?: true
             }
    end

    # Regression: callers such as the Ticket changeset preload
    # `subscriptions` WITHOUT `subscription_items`. The Family check must still
    # see the plan, not treat the primary as non-Family.
    test "of a Family primary resolve Family when subscriptions are preloaded without items" do
      primary = user_fixture() |> subscribe!(:family)
      sub = link_sub_account!(primary)

      sub =
        Repo.preload(sub, [:subscriptions, primary_user: :subscriptions])

      assert {:subscription_items, %Ecto.Association.NotLoaded{}} =
               {:subscription_items,
                hd(sub.primary_user.subscriptions).subscription_items}

      MembershipCache.invalidate_all()

      assert normalize(MembershipCache.get_active_membership(sub)) == :family
    end

    test "of a primary with no membership get nothing", ctx do
      sub = user_fixture() |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end

    test "of an expired Family primary get nothing", ctx do
      sub =
        user_fixture()
        |> subscribe!(:family, period_end_in_days: -1)
        |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end

    # Security fix #1517: a Single-plan primary must not grant membership to
    # linked members. The Ticket changeset used to carry its own copy of the
    # resolution logic and missed this rule; it now uses MembershipCache, so
    # every entry point agrees.
    test "of a Single primary are refused by every entry point",
         ctx do
      sub = user_fixture() |> subscribe!(:single) |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end

    # Same as above, for a primary whose subscription has a price id that is
    # not a configured plan (so it is not a Family plan).
    test "of an unknown-plan primary are refused by every entry point",
         ctx do
      sub = user_fixture() |> subscribe!(:unknown_price) |> link_sub_account!()

      assert observe(sub, ctx) == %{
               accounts_active?: false,
               cache_plan: nil,
               cache_plan_type: nil,
               user_auth_plan_type: nil,
               user_auth_active_plan: nil,
               ticket_allows?: false
             }
    end
  end

  # ---------------------------------------------------------------------------
  # Cache freshness
  # ---------------------------------------------------------------------------

  describe "a sub-account's cached membership after its primary's changes" do
    test "follows the primary becoming active", %{event: event, tier: tier} do
      primary = user_fixture() |> subscribe!(:family, status: "past_due")
      sub = link_sub_account!(primary)

      # Cache a "no membership" answer for the sub-account.
      assert MembershipCache.get_active_membership(fresh(sub)) == nil
      refute ticket_allows?(sub, event, tier)
      refute door_sale_allows?(sub, event, tier)

      [subscription] = Subscriptions.list_subscriptions(primary)

      {:ok, _} =
        Subscriptions.update_subscription(subscription, %{
          stripe_status: "active"
        })

      assert %Subscription{} = MembershipCache.get_active_membership(fresh(sub))
      assert MembershipCache.get_membership_plan_type(fresh(sub)) == :family
      assert ticket_allows?(sub, event, tier)
      assert door_sale_allows?(sub, event, tier)
    end

    test "follows the primary losing membership", %{event: event, tier: tier} do
      primary = user_fixture() |> subscribe!(:family)
      sub = link_sub_account!(primary)

      assert %Subscription{} = MembershipCache.get_active_membership(fresh(sub))
      assert ticket_allows?(sub, event, tier)
      assert door_sale_allows?(sub, event, tier)

      [subscription] = Subscriptions.list_subscriptions(primary)

      {:ok, _} =
        Subscriptions.update_subscription(subscription, %{
          stripe_status: "canceled",
          ends_at: DateTime.add(DateTime.utc_now(), -1, :day)
        })

      assert MembershipCache.get_active_membership(fresh(sub)) == nil
      refute ticket_allows?(sub, event, tier)
      refute door_sale_allows?(sub, event, tier)
    end
  end

  # ---------------------------------------------------------------------------
  # Subscription predicates
  # ---------------------------------------------------------------------------

  describe "Subscriptions.valid?/1 vs active?/1" do
    test "agree for every status / period combination" do
      now = DateTime.utc_now()

      for status <- ["active", "trialing", "canceled", "past_due", nil],
          period_end <- [
            DateTime.add(now, 30, :day),
            DateTime.add(now, -1, :day),
            nil
          ],
          ends_at <- [
            nil,
            DateTime.add(now, 30, :day),
            DateTime.add(now, -1, :day)
          ] do
        subscription = %Subscription{
          stripe_status: status,
          current_period_end: period_end,
          ends_at: ends_at
        }

        assert Subscriptions.valid?(subscription) ==
                 Subscriptions.active?(subscription),
               "valid?/active? disagree for #{inspect({status, period_end, ends_at})}"
      end
    end

    test "active? requires a known future period end" do
      future = DateTime.add(DateTime.utc_now(), 30, :day)

      assert Subscriptions.active?(%Subscription{
               stripe_status: "active",
               current_period_end: future
             })

      refute Subscriptions.active?(%Subscription{
               stripe_status: "active",
               current_period_end: nil
             })
    end

    test "an ends_at in the past makes an otherwise active subscription inactive" do
      now = DateTime.utc_now()

      refute Subscriptions.active?(%Subscription{
               stripe_status: "active",
               current_period_end: DateTime.add(now, 30, :day),
               ends_at: DateTime.add(now, -1, :day)
             })
    end
  end
end
