defmodule Ysc.TicketsTest do
  @moduledoc """
  Tests for Ysc.Tickets context module.
  """
  use Ysc.DataCase, async: true

  import Ecto.Query
  alias Ysc.Agendas
  alias Ysc.Events
  alias Ysc.Events.Ticket
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  alias Ysc.LedgersFixtures
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.TicketsFixtures

  @sold_count_agg ~r/LEFT OUTER JOIN ["']?tickets["']?.*GROUP BY/is
  @owned_member_only_count ~r/member_only["']? = TRUE/i

  defp user_fixture_unique(attrs \\ %{}) do
    email =
      Map.get_lazy(attrs, :email, fn ->
        "tu#{:erlang.unique_integer([:positive, :monotonic])}@example.com"
      end)

    user_fixture(Map.put(attrs, :email, email))
  end

  defp tickets_setup do
    Ysc.Ledgers.ensure_basic_accounts()
    user = user_fixture_unique()

    user =
      user
      |> Ecto.Changeset.change(
        lifetime_membership_awarded_at:
          DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Ysc.Repo.update!()

    organizer = user_fixture_unique()

    {:ok, event} =
      Ysc.Events.create_event(%{
        title: "Test Event",
        description: "A test event",
        state: :published,
        organizer_id: organizer.id,
        start_date:
          DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), 30, :day),
        max_attendees: 100,
        published_at: DateTime.truncate(DateTime.utc_now(), :second)
      })

    {:ok, tier1} =
      Ysc.Events.create_ticket_tier(%{
        name: "General Admission",
        type: :paid,
        price: Money.new(50, :USD),
        quantity: 50,
        event_id: event.id
      })

    {:ok, tier2} =
      Ysc.Events.create_ticket_tier(%{
        name: "VIP",
        type: :paid,
        price: Money.new(100, :USD),
        quantity: 20,
        event_id: event.id
      })

    %{user: user, event: event, tier1: tier1, tier2: tier2}
  end

  defp tickets_for_order(order_id) do
    from(t in Ticket, where: t.ticket_order_id == ^order_id, order_by: t.id)
    |> Repo.all()
  end

  describe "create_ticket_order/3" do
    setup do
      tickets_setup()
    end

    test "creates a ticket order with valid selections", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      ticket_selections = %{tier1.id => 2}

      assert {:ok, %TicketOrder{} = order} =
               Tickets.create_ticket_order(user.id, event.id, ticket_selections)

      assert order.user_id == user.id
      assert order.event_id == event.id
      # Status defaults to :pending, but may expire if expires_at is in the past
      # Reload to get current status (may be :expired if timeout worker ran)
      reloaded_order = Ysc.Repo.reload!(order) |> Ysc.Repo.preload(:tickets)
      assert reloaded_order.status in [:pending, :expired]
      assert length(reloaded_order.tickets) == 2
    end

    test "returns error when user doesn't have active membership", %{
      event: event,
      tier1: tier1
    } do
      # Create user without membership
      user = user_fixture_unique()
      ticket_selections = %{tier1.id => 1}

      assert {:error, :membership_required} =
               Tickets.create_ticket_order(user.id, event.id, ticket_selections)
    end

    test "returns error when event capacity exceeded", %{
      event: event
    } do
      # Use a small-capacity tier so we only need a few tickets (avoids reference_id collisions)
      {:ok, small_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Limited Tier",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 3,
          event_id: event.id
        })

      # Fill up the tier to capacity (one pending order per member)
      Enum.each(1..3, fn _i ->
        user =
          user_fixture_unique()
          |> Ecto.Changeset.change(
            lifetime_membership_awarded_at:
              DateTime.truncate(DateTime.utc_now(), :second)
          )
          |> Ysc.Repo.update!()

        {:ok, _order} =
          Tickets.create_ticket_order(user.id, event.id, %{small_tier.id => 1})
      end)

      fourth_user =
        user_fixture_unique()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()

      # Try to create one more order (will fail with tier validation error)
      assert {:error, :tier_validation_failed} =
               Tickets.create_ticket_order(fourth_user.id, event.id, %{
                 small_tier.id => 1
               })
    end

    test "supersedes a safe pending checkout when starting a new order", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:ok, first_order} =
               Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:ok, second_order} =
               Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      assert second_order.id != first_order.id
      assert Ysc.Repo.get!(TicketOrder, first_order.id).status == :cancelled

      assert Ysc.Repo.get!(TicketOrder, second_order.id).status in [
               :pending,
               :expired
             ]
    end

    test "returns error when event is cancelled", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:ok, cancelled_event} =
               Ysc.Events.update_event(event, %{state: :cancelled})

      assert {:error, :event_cancelled} =
               Tickets.create_ticket_order(user.id, cancelled_event.id, %{
                 tier1.id => 1
               })
    end

    test "returns error when ticket tier id is unknown", %{
      user: user,
      event: event
    } do
      unknown_tier_id = Ecto.ULID.generate()

      assert {:error, :tier_validation_failed} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 unknown_tier_id => 1
               })
    end

    test "returns error when quantity is zero", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:error, :tier_validation_failed} =
               Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 0})
    end

    test "refuses an admission quantity above the checkout cap", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 tier1.id => Tickets.max_checkout_quantity_per_tier() + 1
               })

      assert from(t in Ticket, where: t.ticket_tier_id == ^tier1.id)
             |> Repo.all() == []
    end

    test "does not count donation cents toward the admission cap", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, donation} =
        Ysc.Events.create_ticket_tier(%{
          name: "Support Finding 102",
          type: :donation,
          price: nil,
          quantity: nil,
          event_id: event.id
        })

      assert {:ok, order} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 tier1.id => 1,
                 donation.id => 50_000
               })

      tickets = tickets_for_order(order.id)
      assert length(tickets) == 2
      assert Enum.count(tickets, &(&1.ticket_tier_id == donation.id)) == 1
    end

    test "refuses a combined admission quantity above the checkout order cap",
         %{
           user: user,
           event: event,
           tier1: tier1,
           tier2: tier2
         } do
      {:ok, tier3} =
        Ysc.Events.create_ticket_tier(%{
          name: "Student Finding 102 combined",
          type: :paid,
          price: Money.new(15, :USD),
          quantity: 50,
          event_id: event.id
        })

      # 20 + 20 + 20 = 60, each under the per-tier cap of 25.
      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 tier1.id => 20,
                 tier2.id => 20,
                 tier3.id => 20
               })

      assert from(t in Ticket,
               where: t.ticket_tier_id in [^tier1.id, ^tier2.id, ^tier3.id]
             )
             |> Repo.all() == []
    end

    test "a forged unknown tier id with a huge quantity is capped before tier lookup fails",
         %{
           user: user,
           event: event
         } do
      unknown_tier_id = Ecto.ULID.generate()

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 unknown_tier_id => 100_000
               })
    end
  end

  describe "validate_checkout_quantities/2" do
    defp paid_tier(id), do: %Ysc.Events.TicketTier{id: id, type: :paid}
    defp donation_tier(id), do: %Ysc.Events.TicketTier{id: id, type: :donation}

    test "allows empty selections" do
      assert Tickets.validate_checkout_quantities(%{}, []) == :ok
    end

    test "allows a per-tier quantity at the cap" do
      tier = paid_tier("tier-at-cap")
      cap = Tickets.max_checkout_quantity_per_tier()

      assert Tickets.validate_checkout_quantities(%{tier.id => cap}, [tier]) ==
               :ok
    end

    test "refuses a per-tier quantity above the cap" do
      tier = paid_tier("tier-over-cap")

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.validate_checkout_quantities(
                 %{tier.id => Tickets.max_checkout_quantity_per_tier() + 1},
                 [tier]
               )
    end

    test "treats an unknown tier id as admission so a forged id cannot skip the cap" do
      known = paid_tier("known-paid")
      forged = Ecto.ULID.generate()

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.validate_checkout_quantities(
                 %{forged => Tickets.max_checkout_quantity_per_tier() + 1},
                 [known]
               )
    end

    test "treats a missing tier as admission even when the quantity looks like donation cents" do
      known = paid_tier("known-paid")
      forged = Ecto.ULID.generate()

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.validate_checkout_quantities(%{forged => 100_000}, [
                 known
               ])
    end

    test "refuses a combined admission quantity above the order cap" do
      general = paid_tier("general")
      vip = paid_tier("vip")
      student = paid_tier("student")

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.validate_checkout_quantities(
                 %{general.id => 20, vip.id => 20, student.id => 20},
                 [general, vip, student]
               )
    end

    test "allows a combined admission quantity at the order cap" do
      general = paid_tier("general")
      vip = paid_tier("vip")

      assert Tickets.validate_checkout_quantities(
               %{general.id => 25, vip.id => 25},
               [general, vip]
             ) == :ok
    end

    test "does not count donation cents toward the combined admission cap" do
      paid = paid_tier("paid")
      donation = donation_tier("donation")

      assert Tickets.validate_checkout_quantities(
               %{paid.id => 25, donation.id => 50_000},
               [paid, donation]
             ) == :ok
    end

    test "refuses a non-integer quantity" do
      tier = paid_tier("tier-string-qty")

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.validate_checkout_quantities(%{tier.id => "26"}, [tier])
    end
  end

  describe "create_ticket_order/3 member-only tiers" do
    setup do
      ctx = tickets_setup()

      {:ok, member_tier_a} =
        Ysc.Events.create_ticket_tier(%{
          name: "Members A",
          type: :paid,
          price: Money.new(20, :USD),
          quantity: 50,
          member_only: true,
          event_id: ctx.event.id
        })

      {:ok, member_tier_b} =
        Ysc.Events.create_ticket_tier(%{
          name: "Members B",
          type: :paid,
          price: Money.new(30, :USD),
          quantity: 50,
          member_only: true,
          event_id: ctx.event.id
        })

      Map.merge(ctx, %{
        member_tier_a: member_tier_a,
        member_tier_b: member_tier_b
      })
    end

    defp give_single_membership(user), do: give_plan_membership(user, :single)

    defp give_plan_membership(user, plan_id) do
      plans = Application.fetch_env!(:ysc, :membership_plans)
      plan = Enum.find(plans, &(&1.id == plan_id))

      {:ok, subscription} =
        Ysc.Subscriptions.create_subscription(%{
          user_id: user.id,
          stripe_id: "sub_#{plan_id}_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Membership",
          current_period_start: DateTime.truncate(DateTime.utc_now(), :second),
          current_period_end:
            DateTime.utc_now()
            |> DateTime.add(30, :day)
            |> DateTime.truncate(:second)
        })

      {:ok, _} =
        Ysc.Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_id: "si_#{plan_id}_#{System.unique_integer([:positive])}",
          stripe_product_id: "prod_#{plan_id}",
          stripe_price_id: plan.stripe_price_id,
          quantity: 1
        })

      Ysc.Accounts.MembershipCache.invalidate_user(user.id)
      user
    end

    defp insert_ticket!(%{user: user, event: event, tier: tier, status: status}) do
      expires_at =
        DateTime.utc_now()
        |> DateTime.add(1, :day)
        |> DateTime.truncate(:second)

      %Ticket{
        id: Ecto.ULID.generate(),
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: tier.id,
        status: status,
        expires_at: expires_at
      }
      |> Repo.insert!()
    end

    test "lifetime member can buy several member-only tickets across tiers", %{
      user: user,
      event: event,
      member_tier_a: a,
      member_tier_b: b
    } do
      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 a.id => 2,
                 b.id => 1
               })
    end

    test "single member may buy exactly one member-only ticket", %{
      event: event,
      member_tier_a: a
    } do
      user = give_single_membership(user_fixture_unique())

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{a.id => 1})
    end

    test "single member cannot buy two member-only tickets in one order", %{
      event: event,
      member_tier_a: a,
      member_tier_b: b
    } do
      user = give_single_membership(user_fixture_unique())

      assert {:error, :member_only_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 a.id => 1,
                 b.id => 1
               })
    end

    test "single member cannot buy a second member-only ticket in a later order",
         %{event: event, member_tier_a: a, member_tier_b: b} do
      user = give_single_membership(user_fixture_unique())

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{a.id => 1})

      # Confirm the first ticket so it counts as owned.
      order
      |> Ysc.Repo.preload(:tickets)
      |> Map.fetch!(:tickets)
      |> Enum.each(fn ticket ->
        ticket
        |> Ecto.Changeset.change(status: :confirmed)
        |> Ysc.Repo.update!()
      end)

      assert {:error, :member_only_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{b.id => 1})
    end

    test "single member can still buy from regular tiers freely", %{
      event: event,
      tier1: tier1
    } do
      user = give_single_membership(user_fixture_unique())

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3})
    end

    test "regular-tier checkout does not aggregate sold counts for member-only rules",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, _order}, sold_agg_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
          end,
          pattern: @sold_count_agg,
          caller_pids: [self()]
        )

      assert sold_agg_count == 0
    end

    test "regular-tier checkout skips the owned member-only COUNT", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {{:ok, _order}, owned_count_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
          end,
          pattern: @owned_member_only_count,
          caller_pids: [self()]
        )

      assert owned_count_queries == 0
    end

    @user_pk ~r/FROM "users" AS u0 WHERE \(u0\."id" = \$/
    @member_only_attrs ~r/FROM "ticket_tiers" AS t0 WHERE \(t0\."id" = ANY/

    test "create_ticket_order skips the user lookup for a preloaded lifetime member",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, _order}, user_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3},
              user: user,
              tiers: [tier1]
            )
          end,
          pattern: @user_pk,
          caller_pids: [self()]
        )

      assert user_lookups == 0
    end

    test "create_ticket_order looks up the buyer once when inserting several tickets",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, order}, user_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3})
          end,
          pattern: @user_pk,
          caller_pids: [self()]
        )

      assert length(tickets_for_order(order.id)) == 3
      assert user_lookups == 1
    end

    test "create_ticket_order skips the member-only attribute query when tiers are passed",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, _order}, attr_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1},
              user: user,
              tiers: [tier1]
            )
          end,
          pattern: @member_only_attrs,
          caller_pids: [self()]
        )

      assert attr_lookups == 0
    end

    @event_pk ~r/FROM "events" AS e0 WHERE \(e0\."id" = \$/
    @booking_tiers ~r/FROM "ticket_tiers".*FOR UPDATE/is

    test "create_ticket_order skips the event SELECT when it is passed, still locks tiers",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, _order}, event_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1},
              user: user,
              event: event,
              tiers: [tier1]
            )
          end,
          pattern: @event_pk,
          caller_pids: [self()]
        )

      {_, tier_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1},
              user: user,
              event: event,
              tiers: [tier1]
            )
          end,
          pattern: @booking_tiers,
          caller_pids: [self()]
        )

      assert event_lookups == 0
      # Booking still FOR UPDATE-locks the selected tiers even when passed in.
      assert tier_lookups == 1
    end

    test "create_ticket_order looks up the event once when inserting several tickets",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {{:ok, order}, event_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3})
          end,
          pattern: @event_pk,
          caller_pids: [self()]
        )

      assert length(tickets_for_order(order.id)) == 3
      assert event_lookups == 1
    end

    test "lifetime member-only checkout skips the owned-ticket COUNT", %{
      user: user,
      event: event,
      member_tier_a: a
    } do
      {{:ok, _order}, owned_count_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{a.id => 2})
          end,
          pattern: @owned_member_only_count,
          caller_pids: [self()]
        )

      assert owned_count_queries == 0
    end

    test "single member-only checkout counts already-owned member-only tickets",
         %{
           event: event,
           member_tier_a: a
         } do
      user = give_single_membership(user_fixture_unique())

      {{:ok, _order}, owned_count_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.create_ticket_order(user.id, event.id, %{a.id => 1})
          end,
          pattern: @owned_member_only_count,
          caller_pids: [self()]
        )

      assert owned_count_queries == 1
    end

    test "family member can buy several member-only tickets across tiers", %{
      event: event,
      member_tier_a: a,
      member_tier_b: b
    } do
      user = give_plan_membership(user_fixture_unique(), :family)

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 a.id => 2,
                 b.id => 1
               })
    end

    test "pending member-only tickets do not consume the single-member limit",
         %{event: event, member_tier_a: a, member_tier_b: b} do
      user = give_single_membership(user_fixture_unique())

      insert_ticket!(%{
        user: user,
        event: event,
        tier: a,
        status: :pending
      })

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{b.id => 1})
    end

    test "cancelled member-only tickets do not consume the single-member limit",
         %{event: event, member_tier_a: a, member_tier_b: b} do
      user = give_single_membership(user_fixture_unique())

      insert_ticket!(%{
        user: user,
        event: event,
        tier: a,
        status: :cancelled
      })

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{b.id => 1})
    end

    test "bypass_guards does not skip the single-member member-only limit", %{
      event: event,
      member_tier_a: a
    } do
      user = give_single_membership(user_fixture_unique())

      past =
        DateTime.utc_now()
        |> DateTime.add(-2, :day)
        |> DateTime.truncate(:second)

      {:ok, _} = Events.update_event(event, %{start_date: past})

      assert {:error, :member_only_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{a.id => 2},
                 bypass_guards: true
               )
    end

    test "bypass_guards still requires membership after the event has started",
         %{
           event: event,
           member_tier_a: a
         } do
      guest = user_fixture_unique()

      past =
        DateTime.utc_now()
        |> DateTime.add(-2, :day)
        |> DateTime.truncate(:second)

      {:ok, _} = Events.update_event(event, %{start_date: past})

      assert {:error, :membership_required} =
               Tickets.create_ticket_order(guest.id, event.id, %{a.id => 1},
                 bypass_guards: true
               )
    end

    # #1207 passes the already-loaded member and selected tiers from the
    # door-sale API so checkout can skip those SELECTs. Membership and
    # member-only limits still have to run against those structs — otherwise
    # a stale or mismatched preload would silently bypass the guards.
    test "preloaded guest still requires membership on the door-sale path", %{
      event: event,
      member_tier_a: a
    } do
      guest = user_fixture_unique()

      assert {:error, :membership_required} =
               Tickets.create_ticket_order(guest.id, event.id, %{a.id => 1},
                 bypass_guards: true,
                 user: guest,
                 tiers: [a]
               )
    end

    test "mismatched preloaded user does not borrow another member's membership",
         %{
           user: member,
           event: event,
           member_tier_a: a
         } do
      guest = user_fixture_unique()

      assert {:error, :membership_required} =
               Tickets.create_ticket_order(guest.id, event.id, %{a.id => 1},
                 bypass_guards: true,
                 user: member,
                 tiers: [a]
               )
    end

    test "preloaded member-only tiers still enforce the single-member limit", %{
      event: event,
      member_tier_a: a
    } do
      user = give_single_membership(user_fixture_unique())

      assert {:error, :member_only_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{a.id => 2},
                 bypass_guards: true,
                 user: user,
                 tiers: [a]
               )
    end

    test "incomplete preloaded tiers still load member-only attrs from the database",
         %{
           event: event,
           member_tier_a: a,
           tier1: regular
         } do
      user = give_single_membership(user_fixture_unique())

      assert {:error, :member_only_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{a.id => 2},
                 bypass_guards: true,
                 user: user,
                 tiers: [regular]
               )
    end
  end

  describe "get_ticket_order/1" do
    setup do
      tickets_setup()
    end

    test "returns ticket order with preloaded associations", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_ticket_order(order.id)
      assert found.id == order.id
      assert Ecto.assoc_loaded?(found.user)
      assert Ecto.assoc_loaded?(found.event)
    end

    test "returns nil for non-existent order" do
      assert Tickets.get_ticket_order(Ecto.ULID.generate()) == nil
    end
  end

  describe "get_ticket_order_for_checkout/1" do
    setup do
      tickets_setup()
    end

    test "returns order with checkout preloads only", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_ticket_order_for_checkout(order.id)
      assert found.id == order.id
      assert Ecto.assoc_loaded?(found.user)
      refute Ecto.assoc_loaded?(found.event)
      assert Ecto.assoc_loaded?(found.tickets)
      assert Enum.all?(found.tickets, &Ecto.assoc_loaded?(&1.ticket_tier))
    end

    test "get_user_ticket_order_for_checkout scopes to user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert Tickets.get_user_ticket_order_for_checkout(user.id, order.id).id ==
               order.id

      assert Tickets.get_user_ticket_order_for_checkout(
               Ecto.ULID.generate(),
               order.id
             ) == nil
    end

    test "omits purchaser secrets, grant notes, and unused tier columns", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, tier1} =
        Events.update_ticket_tier(tier1, %{
          description: "toast copy checkout must not load",
          attendee_questions: [
            %{"label" => "Dietary restrictions", "type" => "text"}
          ]
        })

      user
      |> Ecto.Changeset.change(%{board_bio: "board bio checkout must not load"})
      |> Repo.update!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes checkout must not load",
        cancellation_reason: "cancel copy checkout must not load"
      })
      |> Repo.update!()

      {_found, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_for_checkout(order.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_found, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_for_checkout(order.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      {_found, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_for_checkout(order.id) end,
          pattern: ~r/admin_grant_notes|cancellation_reason/i,
          caller_pids: [self()]
        )

      found = Tickets.get_user_ticket_order_for_checkout(user.id, order.id)
      ticket = hd(found.tickets)

      assert password_cols == 0
      assert bio_cols == 0
      assert notes_cols == 0
      assert found.user.email == user.email
      assert found.user.hashed_password == nil
      assert found.user.board_bio == nil
      assert found.admin_grant_notes == nil
      assert found.cancellation_reason == nil
      assert found.payment_intent_id == order.payment_intent_id
      assert ticket.ticket_tier.name == tier1.name
      assert ticket.ticket_tier.price == tier1.price
      assert ticket.ticket_tier.description == nil

      assert Enum.map(ticket.ticket_tier.attendee_questions, & &1.label) == [
               "Dietary restrictions"
             ]
    end
  end

  describe "sync_pending_order_pricing/1" do
    setup do
      tickets_setup()
    end

    test "reloads with checkout preloads only when associations are missing", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      bare_order = %TicketOrder{
        id: order.id,
        user_id: user.id,
        event_id: event.id,
        status: :pending,
        total_amount: order.total_amount,
        discount_amount: order.discount_amount
      }

      assert {:ok, synced} = Tickets.sync_pending_order_pricing(bare_order)
      assert synced.id == order.id
      assert Ecto.assoc_loaded?(synced.user)
      refute Ecto.assoc_loaded?(synced.event)
      assert Ecto.assoc_loaded?(synced.tickets)
      assert Enum.all?(synced.tickets, &Ecto.assoc_loaded?(&1.ticket_tier))
    end

    @ticket_order_pk ~r/FROM "ticket_orders" AS t0 WHERE \(t0\."id" = \$/
    @estimate_tiers ~r/FROM "ticket_tiers"/

    test "create_ticket_order returns tickets, tiers, and user already loaded",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      assert Ecto.assoc_loaded?(order.user)
      assert order.user.id == user.id
      assert Ecto.assoc_loaded?(order.tickets)
      assert length(order.tickets) == 2

      assert Enum.all?(order.tickets, fn ticket ->
               Ecto.assoc_loaded?(ticket.ticket_tier) and
                 ticket.ticket_tier.id == tier1.id
             end)
    end

    test "sync after create_ticket_order skips the checkout order reload", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      {{:ok, synced}, order_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.sync_pending_order_pricing(order) end,
          pattern: @ticket_order_pk,
          caller_pids: [self()]
        )

      {_, tier_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.sync_pending_order_pricing(order) end,
          pattern: @estimate_tiers,
          caller_pids: [self()]
        )

      assert synced.id == order.id
      assert order_lookups == 0

      # Always re-read current tier prices so a later admin price change is applied.
      assert tier_lookups == 1
    end
  end

  describe "get_ticket_order_by_reference/1" do
    setup do
      tickets_setup()
    end

    test "returns ticket order by reference_id", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_ticket_order_by_reference(order.reference_id)
      assert found.id == order.id
    end

    test "returns nil for non-existent reference" do
      assert Tickets.get_ticket_order_by_reference("INVALID-REF") == nil
    end
  end

  describe "list_user_ticket_orders/1" do
    setup do
      tickets_setup()
    end

    test "returns empty list when user has no orders" do
      user = user_fixture_unique()
      assert Tickets.list_user_ticket_orders(user.id) == []
    end

    test "returns ticket orders for user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order1} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, _order2} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      orders = Tickets.list_user_ticket_orders(user.id)
      assert length(orders) >= 2
      assert Enum.any?(orders, &(&1.id == order1.id))
    end
  end

  describe "list_user_upcoming_ticket_orders/1" do
    setup do
      tickets_setup()
    end

    test "returns empty when all orders are for past events", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, _order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      past_date =
        DateTime.utc_now()
        |> DateTime.add(-7, :day)
        |> DateTime.truncate(:second)

      {1, _} =
        Ysc.Repo.update_all(
          from(e in Ysc.Events.Event, where: e.id == ^event.id),
          set: [start_date: past_date]
        )

      assert Tickets.list_user_upcoming_ticket_orders(user.id) == []
    end

    test "keeps an order for an event happening today, drops yesterday's", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      today = DateTime.now!("America/Los_Angeles") |> DateTime.to_date()
      midnight = fn date -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC") end

      set_event_days = fn start_date ->
        {1, _} =
          Ysc.Repo.update_all(
            from(e in Ysc.Events.Event, where: e.id == ^event.id),
            set: [start_date: midnight.(start_date), end_date: nil]
          )
      end

      # Pacific calendar days are stored as midnight UTC, so today's event has
      # a start_date that is already in the past.
      set_event_days.(today)

      assert Enum.any?(
               Tickets.list_user_upcoming_ticket_orders(user.id),
               &(&1.id == order.id)
             )

      set_event_days.(Date.add(today, -1))
      assert Tickets.list_user_upcoming_ticket_orders(user.id) == []
    end

    test "returns pending orders for future events", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>event body html</p>",
        rendered_details: "<p>event body html</p>"
      })
      |> Repo.update!()

      upcoming = Tickets.list_user_upcoming_ticket_orders(user.id)
      loaded = Enum.find(upcoming, &(&1.id == order.id))
      assert loaded
      assert loaded.event.title == event.title
      assert loaded.event.description == event.description
      assert loaded.event.raw_details == nil
      assert loaded.event.rendered_details == nil
    end

    test "omits grant notes, Stripe payment-intent ids, and tier description",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      tier1
      |> Ecto.Changeset.change(%{
        description: "toast copy the member ticket list must not load"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes the member ticket list must not load",
        cancellation_reason: "cancel copy the member ticket list must not load",
        payment_intent_id: "pi_member_ticket_list_secret"
      })
      |> Repo.update!()

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_upcoming_ticket_orders(user.id) end,
          pattern: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
          caller_pids: [self()]
        )

      {_loaded, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_upcoming_ticket_orders(user.id) end,
          pattern:
            ~r/ticket_tiers.*description|t1\.\"description\"|tt0\.\"description\"/i,
          caller_pids: [self()]
        )

      {_loaded, event_subquery} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_upcoming_ticket_orders(user.id) end,
          pattern: ~r/IN \(SELECT/i,
          caller_pids: [self()]
        )

      [loaded] = Tickets.list_user_upcoming_ticket_orders(user.id)
      ticket = hd(loaded.tickets)

      assert notes_cols == 0
      assert description_cols == 0
      assert event_subquery == 0
      assert loaded.id == order.id
      assert loaded.reference_id == order.reference_id
      assert loaded.admin_grant_notes == nil
      assert loaded.payment_intent_id == nil
      assert ticket.ticket_tier.name == tier1.name
      assert ticket.ticket_tier.price == tier1.price
      assert ticket.ticket_tier.description == nil
    end

    test "respects limit option", %{user: user} do
      for i <- 1..3 do
        {:ok, event} =
          Ysc.Events.create_event(%{
            title: "Future Event #{i}",
            description: "Test",
            start_date: DateTime.add(DateTime.utc_now(), 7 + i, :day),
            end_date: DateTime.add(DateTime.utc_now(), 8 + i, :day),
            state: :published,
            ticket_sales_start: DateTime.utc_now(),
            ticket_sales_end: DateTime.add(DateTime.utc_now(), 6 + i, :day),
            location_name: "Test",
            max_attendees: 100,
            organizer_id: user.id
          })

        {:ok, tier} =
          Ysc.Events.create_ticket_tier(%{
            name: "General #{i}",
            type: :paid,
            price: Money.new(50, :USD),
            quantity: 50,
            event_id: event.id
          })

        {:ok, _order} =
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
      end

      assert length(Tickets.list_user_upcoming_ticket_orders(user.id, limit: 2)) ==
               2
    end
  end

  describe "list_user_past_memory_gallery_ticket_orders/1" do
    setup do
      tickets_setup()
    end

    test "returns completed orders for past events, not pending or upcoming", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, pending} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, completed} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      now = DateTime.truncate(DateTime.utc_now(), :second)

      completed
      |> Ecto.Changeset.change(%{status: :completed, completed_at: now})
      |> Repo.update!()

      past_date = DateTime.add(now, -7, :day)

      {1, _} =
        from(e in Ysc.Events.Event, where: e.id == ^event.id)
        |> Repo.update_all(set: [start_date: past_date, end_date: nil])

      gallery = Tickets.list_user_past_memory_gallery_ticket_orders(user.id)

      assert Enum.map(gallery, & &1.id) == [completed.id]
      refute Enum.any?(gallery, &(&1.id == pending.id))
      assert Tickets.list_user_upcoming_ticket_orders(user.id) == []
    end

    test "slims order and event columns and skips tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      now = DateTime.truncate(DateTime.utc_now(), :second)

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>gallery must not load event body</p>",
        rendered_details: "<p>gallery must not load event body</p>",
        description: "gallery must not load description",
        address: "123 Toast St"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        status: :completed,
        completed_at: now,
        admin_grant_notes: "grant notes the memory gallery must not load",
        cancellation_reason: "cancel copy the memory gallery must not load",
        payment_intent_id: "pi_memory_gallery_secret"
      })
      |> Repo.update!()

      past_date = DateTime.add(now, -7, :day)

      {1, _} =
        from(e in Ysc.Events.Event, where: e.id == ^event.id)
        |> Repo.update_all(set: [start_date: past_date, end_date: nil])

      {_loaded, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.list_user_past_memory_gallery_ticket_orders(user.id)
          end,
          patterns: [
            notes: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
            event_html: ~r/raw_details|rendered_details/i,
            tickets: ~r/FROM ["']tickets["']/i,
            event_subquery: ~r/IN \(SELECT/i
          ],
          caller_pids: [self()]
        )

      [loaded] = Tickets.list_user_past_memory_gallery_ticket_orders(user.id)

      assert counts.notes == 0
      assert counts.event_html == 0
      assert counts.tickets == 0
      assert counts.event_subquery == 0
      assert loaded.id == order.id
      assert loaded.reference_id == order.reference_id
      assert loaded.admin_grant_notes == nil
      assert loaded.payment_intent_id == nil
      assert loaded.event.title == event.title
      assert loaded.event.location_name == event.location_name
      assert loaded.event.start_date
      assert loaded.event.description == nil
      assert loaded.event.raw_details == nil
      assert loaded.event.rendered_details == nil
      refute Ecto.assoc_loaded?(loaded.tickets)
    end

    test "respects limit option", %{user: user} do
      now = DateTime.truncate(DateTime.utc_now(), :second)
      past_date = DateTime.add(now, -7, :day)

      for i <- 1..3 do
        {:ok, event} =
          Ysc.Events.create_event(%{
            title: "Past Event #{i}",
            description: "Test",
            start_date: DateTime.add(now, 7 + i, :day),
            end_date: DateTime.add(now, 8 + i, :day),
            state: :published,
            ticket_sales_start: now,
            ticket_sales_end: DateTime.add(now, 6 + i, :day),
            location_name: "Test",
            max_attendees: 100,
            organizer_id: user.id
          })

        {:ok, tier} =
          Ysc.Events.create_ticket_tier(%{
            name: "General #{i}",
            type: :paid,
            price: Money.new(50, :USD),
            quantity: 50,
            event_id: event.id
          })

        {:ok, order} =
          Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})

        order
        |> Ecto.Changeset.change(%{status: :completed, completed_at: now})
        |> Repo.update!()

        {1, _} =
          from(e in Ysc.Events.Event, where: e.id == ^event.id)
          |> Repo.update_all(
            set: [
              start_date: DateTime.add(past_date, -i, :day),
              end_date: nil
            ]
          )
      end

      assert length(
               Tickets.list_user_past_memory_gallery_ticket_orders(user.id,
                 limit: 2
               )
             ) == 2
    end
  end

  describe "list_user_ticket_orders_paginated/2" do
    setup do
      tickets_setup()
    end

    test "returns paginated ticket orders", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, _order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      params = %{page: 1, page_size: 10}

      assert {:ok, {orders, meta}} =
               Tickets.list_user_ticket_orders_paginated(user.id, params)

      assert is_list(orders)
      assert Map.has_key?(meta, :total_count)
    end

    test "slims event/ticket columns and skips payment and ticket tiers", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>admin order list should not load this</p>",
        rendered_details: "<p>admin order list should not load this</p>"
      })
      |> Ysc.Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes the admin order list must not load",
        cancellation_reason: "cancel copy the admin order list must not load",
        payment_intent_id: "pi_admin_order_list_secret"
      })
      |> Ysc.Repo.update!()

      params = %{page: 1, page_size: 10}

      {_result, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_ticket_orders_paginated(user.id, params) end,
          pattern: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
          caller_pids: [self()]
        )

      {_result, payment_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_ticket_orders_paginated(user.id, params) end,
          pattern: ~r/FROM ["']?payments["']?/i,
          caller_pids: [self()]
        )

      {_result, tier_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_ticket_orders_paginated(user.id, params) end,
          pattern: ~r/FROM ["']?ticket_tiers["']?/i,
          caller_pids: [self()]
        )

      {_result, event_html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_ticket_orders_paginated(user.id, params) end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      assert {:ok, {orders, _meta}} =
               Tickets.list_user_ticket_orders_paginated(user.id, params)

      loaded = Enum.find(orders, &(&1.id == order.id))

      assert notes_cols == 0
      assert payment_queries == 0
      assert tier_queries == 0
      assert event_html_cols == 0
      assert loaded
      assert loaded.reference_id == order.reference_id
      assert loaded.total_amount == order.total_amount
      assert loaded.status == order.status
      assert loaded.admin_grant_notes == nil
      assert loaded.payment_intent_id == nil
      refute Ecto.assoc_loaded?(loaded.payment)
      assert length(loaded.tickets) == 1
      refute Ecto.assoc_loaded?(hd(loaded.tickets).ticket_tier)
      assert loaded.event.title == event.title
      assert loaded.event.start_date
      assert loaded.event.raw_details == nil
      assert loaded.event.rendered_details == nil
    end
  end

  describe "list_user_tickets_for_event/2" do
    setup do
      tickets_setup()
    end

    test "returns tickets for user and event", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, _order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      # Tickets are created with :pending status, but list_user_tickets_for_event
      # only returns :confirmed tickets. We need to confirm the tickets first.
      # For this test, we'll just verify the function works (returns empty list for pending tickets)
      tickets = Tickets.list_user_tickets_for_event(user.id, event.id)
      # Tickets are pending, so they won't be in the confirmed list
      assert is_list(tickets)

      # If we want to test with confirmed tickets, we'd need to complete the order first
      # For now, just verify the function doesn't crash
    end

    test "preloads event title and address for the QR page without event body HTML",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      from(t in Ticket, where: t.ticket_order_id == ^order.id)
      |> Repo.update_all(set: [status: :confirmed])

      event
      |> Ecto.Changeset.change(%{
        address: "123 Cabin Rd",
        raw_details: "<p>event body html</p>",
        rendered_details: "<p>event body html</p>"
      })
      |> Repo.update!()

      [ticket] = Tickets.list_user_tickets_for_event(user.id, event.id)

      assert ticket.event.title == event.title
      assert ticket.event.address == "123 Cabin Rd"
      assert ticket.event.start_date == event.start_date
      assert ticket.event.raw_details == nil
      assert ticket.event.rendered_details == nil
    end

    test "omits tier description and order Stripe payment-intent ids", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      from(t in Ticket, where: t.ticket_order_id == ^order.id)
      |> Repo.update_all(set: [status: :confirmed])

      tier1
      |> Ecto.Changeset.change(%{
        description: "toast copy the QR ticket list must not load"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        payment_intent_id: "pi_qr_ticket_list_secret",
        admin_grant_notes: "grant notes the QR ticket list must not load"
      })
      |> Repo.update!()

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_tickets_for_event(user.id, event.id) end,
          pattern: ~r/admin_grant_notes|payment_intent_id/i,
          caller_pids: [self()]
        )

      [ticket] = Tickets.list_user_tickets_for_event(user.id, event.id)

      assert notes_cols == 0
      assert ticket.ticket_tier.name == tier1.name
      assert ticket.ticket_tier.description == nil
      assert ticket.ticket_order.reference_id == order.reference_id
      assert ticket.ticket_order.payment_intent_id == nil
    end
  end

  describe "list_user_event_tickets_for_page/2" do
    setup do
      tickets_setup()
    end

    test "returns confirmed tickets plus cancelled siblings in one tickets query",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      [first, second] = tickets_for_order(order.id)

      first |> Ecto.Changeset.change(status: :confirmed) |> Repo.update!()
      second |> Ecto.Changeset.change(status: :cancelled) |> Repo.update!()

      tier1
      |> Ecto.Changeset.change(%{
        description: "toast copy the event page must not load"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        payment_intent_id: "pi_event_page_ticket_secret",
        admin_grant_notes: "grant notes the event page must not load"
      })
      |> Repo.update!()

      {{confirmed, by_order}, ticket_queries} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_event_tickets_for_page(user.id, event.id) end,
          pattern: ~r/FROM "tickets"/i,
          caller_pids: [self()]
        )

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_user_event_tickets_for_page(user.id, event.id) end,
          pattern: ~r/admin_grant_notes|payment_intent_id/i,
          caller_pids: [self()]
        )

      assert ticket_queries == 1
      assert notes_cols == 0
      assert Enum.map(confirmed, & &1.id) == [first.id]

      siblings = Map.fetch!(by_order, order.id)

      assert Enum.sort(Enum.map(siblings, & &1.id)) ==
               Enum.sort([first.id, second.id])

      assert Enum.any?(siblings, &(&1.status == :cancelled))

      loaded = hd(confirmed)
      assert loaded.ticket_tier.name == tier1.name
      assert loaded.ticket_tier.description == nil
      assert loaded.ticket_order.reference_id == order.reference_id
      assert loaded.ticket_order.payment_intent_id == nil
    end

    test "returns empty when the user has no confirmed tickets for the event",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, _order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert Tickets.list_user_event_tickets_for_page(user.id, event.id) ==
               {[], %{}}
    end
  end

  describe "event_at_capacity?/1" do
    setup do
      tickets_setup()
    end

    test "returns false when max_attendees is nil", %{event: event} do
      event = %{event | max_attendees: nil}
      refute Tickets.event_at_capacity?(event)
    end

    test "returns false when under capacity", %{event: event} do
      event = %{event | max_attendees: 100}
      refute Tickets.event_at_capacity?(event)
    end
  end

  describe "count_confirmed_tickets_for_event/1" do
    setup do
      tickets_setup()
    end

    test "returns count of confirmed tickets", %{event: event} do
      count = Tickets.count_confirmed_tickets_for_event(event.id)
      assert is_integer(count)
      assert count >= 0
    end
  end

  describe "count_pending_tickets_for_event/1" do
    setup do
      tickets_setup()
    end

    test "returns count of pending tickets", %{event: event} do
      count = Tickets.count_pending_tickets_for_event(event.id)
      assert is_integer(count)
      assert count >= 0
    end
  end

  describe "get_order_expiration_time/0" do
    test "returns expiration datetime about 5 minutes from now" do
      now = DateTime.utc_now()
      expiration_time = Tickets.get_order_expiration_time()

      assert %DateTime{} = expiration_time

      hold_seconds = DateTime.diff(expiration_time, now, :second)
      assert hold_seconds in 240..330
    end
  end

  describe "get_pending_checkout_statistics/0" do
    test "returns statistics about pending checkouts" do
      stats = Tickets.get_pending_checkout_statistics()
      assert is_map(stats)
      assert Map.has_key?(stats, :total_pending_sessions)
      assert Map.has_key?(stats, :total_pending_tickets)
      assert Map.has_key?(stats, :by_event)
      assert Map.has_key?(stats, :by_user)
      assert Map.has_key?(stats, :generated_at)
    end
  end

  describe "get_ticket_order_by_payment_id/1" do
    setup do
      tickets_setup()
    end

    test "returns ticket order by payment ID", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      ticket_selections = %{tier1.id => 1}

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, ticket_selections)

      # Create a payment and link it
      {:ok, {payment, _transaction, _entries}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: Money.new(50, :USD),
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_test_123",
          stripe_fee: Money.new(160, :USD),
          description: "Test payment",
          property: nil,
          payment_method_id: nil
        })

      order
      |> TicketOrder.status_changeset(%{payment_id: payment.id})
      |> Ysc.Repo.update!()

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>toast body that refund modal must not load</p>",
        rendered_details: "<p>toast body that refund modal must not load</p>"
      })
      |> Ysc.Repo.update!()

      {_found, html_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_by_payment_id(payment.id) end,
          pattern: ~r/raw_details|rendered_details/i,
          caller_pids: [self()]
        )

      {_found, hash_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_by_payment_id(payment.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      found = Tickets.get_ticket_order_by_payment_id(payment.id)
      assert found.id == order.id
      assert html_cols == 0
      assert hash_cols == 0
      refute Ecto.assoc_loaded?(found.user)
      refute Ecto.assoc_loaded?(found.event)
      assert found.tickets != []
      ticket = hd(found.tickets)
      assert ticket.ticket_tier.name == "General Admission"
      assert ticket.ticket_tier.type == :paid
      assert ticket.ticket_tier.description == nil
    end
  end

  describe "update_payment_intent/2" do
    setup do
      tickets_setup()
    end

    test "updates payment intent on ticket order", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      ticket_selections = %{tier1.id => 1}

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, ticket_selections)

      assert {:ok, updated} =
               Tickets.update_payment_intent(order, "pi_updated_123")

      assert updated.payment_intent_id == "pi_updated_123"
    end

    test "does not attach a PaymentIntent after the order is cancelled", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:ok, cancelled} =
               Tickets.cancel_ticket_order(order, "started a new checkout")

      assert {:error, :order_not_pending} =
               Tickets.update_payment_intent(cancelled, "pi_stale_#{order.id}")

      reloaded = Tickets.get_ticket_order(order.id)
      assert reloaded.status == :cancelled
      assert is_nil(reloaded.payment_intent_id)
    end

    test "does not attach a PaymentIntent after the order is expired", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:ok, expired} = Tickets.expire_ticket_order(order)
      assert expired.status == :expired

      assert {:error, :order_not_pending} =
               Tickets.update_payment_intent(expired, "pi_expired_#{order.id}")

      reloaded = Tickets.get_ticket_order(order.id)
      assert reloaded.status == :expired
      assert is_nil(reloaded.payment_intent_id)
    end
  end

  describe "calculate_event_and_donation_amounts/1" do
    setup do
      tickets_setup()
    end

    test "calculates event and donation amounts", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      ticket_selections = %{tier1.id => 1}

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, ticket_selections)

      # Preload tickets association
      order = Tickets.get_ticket_order(order.id)

      result = Tickets.calculate_event_and_donation_amounts(order)

      # Function returns a tuple {gross_event_amount, donation_amount, discount_amount}
      assert is_tuple(result)
      assert tuple_size(result) == 3
      {gross_event_amount, donation_amount, discount_amount} = result
      assert is_struct(gross_event_amount, Money)
      assert is_struct(donation_amount, Money)
      assert is_struct(discount_amount, Money)
    end
  end

  describe "expire_timed_out_orders/0" do
    setup do
      tickets_setup()
    end

    test "expires orders older than timeout period", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      ticket_selections = %{tier1.id => 1}

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, ticket_selections)

      expired_at =
        DateTime.utc_now()
        |> DateTime.add(-60, :second)
        |> DateTime.truncate(:second)

      Ysc.Repo.update_all(
        from(to in TicketOrder, where: to.id == ^order.id),
        set: [expires_at: expired_at]
      )

      # Run expiration
      expired_count = Tickets.expire_timed_out_orders()
      assert expired_count >= 1

      # Verify order is expired
      updated_order = Ysc.Repo.reload!(order)
      assert updated_order.status == :expired
    end
  end

  describe "get_user_ticket_order/2 and get_user_ticket_order_by_*" do
    setup do
      tickets_setup()
    end

    test "get_user_ticket_order returns order for owner", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_user_ticket_order(user.id, order.id)
      assert found.id == order.id
      assert Ecto.assoc_loaded?(found.tickets)
    end

    test "get_user_ticket_order returns nil for another user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      other = user_fixture_unique()
      refute Tickets.get_user_ticket_order(other.id, order.id)
    end

    test "get_user_ticket_order_event_id returns event_id for owner only", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert Tickets.get_user_ticket_order_event_id(user.id, order.id) ==
               event.id

      refute Tickets.get_user_ticket_order_event_id(
               user_fixture_unique().id,
               order.id
             )
    end

    test "get_user_ticket_order_by_reference scopes to user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      other = user_fixture_unique()

      refute Tickets.get_user_ticket_order_by_reference(
               other.id,
               order.reference_id
             )

      found =
        Tickets.get_user_ticket_order_by_reference(user.id, order.reference_id)

      assert found.id == order.id
    end

    test "get_user_ticket_order_by_payment_id scopes to user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: Money.new(50, :USD),
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_scope_test",
          stripe_fee: Money.new(160, :USD),
          description: "Test",
          property: nil,
          payment_method_id: nil
        })

      order
      |> TicketOrder.status_changeset(%{payment_id: payment.id})
      |> Ysc.Repo.update!()

      other = user_fixture_unique()
      refute Tickets.get_user_ticket_order_by_payment_id(other.id, payment.id)

      found = Tickets.get_user_ticket_order_by_payment_id(user.id, payment.id)
      assert found.id == order.id
    end
  end

  describe "get_user_ticket_order_for_confirmation/2 (#624)" do
    setup do
      tickets_setup()
    end

    test "returns order for owner with confirmation preloads", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_user_ticket_order_for_confirmation(user.id, order.id)

      assert found.id == order.id
      refute Ecto.assoc_loaded?(found.user)
      assert Ecto.assoc_loaded?(found.event)
      assert Ecto.assoc_loaded?(found.event.cover_image)
      assert Ecto.assoc_loaded?(found.payment)
      assert Ecto.assoc_loaded?(found.tickets)

      assert Enum.all?(found.tickets, fn ticket ->
               Ecto.assoc_loaded?(ticket.ticket_tier) and
                 Ecto.assoc_loaded?(ticket.registration)
             end)
    end

    test "returns nil for another user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      refute Tickets.get_user_ticket_order_for_confirmation(
               user_fixture_unique().id,
               order.id
             )
    end

    test "omits event agenda preloads unlike get_user_ticket_order/2", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, _agenda} = Agendas.create_agenda(event, %{title: "Day 1"})

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      full = Tickets.get_user_ticket_order(user.id, order.id)
      assert Ecto.assoc_loaded?(full.event.agendas)

      confirmation =
        Tickets.get_user_ticket_order_for_confirmation(user.id, order.id)

      refute Ecto.assoc_loaded?(confirmation.event.agendas)
    end

    test "omits event HTML, purchaser secrets, and unused payment/image columns",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, _tier1} =
        Events.update_ticket_tier(tier1, %{
          description: "toast copy confirmation must not load",
          attendee_questions: [
            %{"label" => "Dietary restrictions", "type" => "text"}
          ]
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>event body html</p>",
        rendered_details: "<p>event body html</p>"
      })
      |> Repo.update!()

      user
      |> Ecto.Changeset.change(%{
        board_bio: "board bio confirmation must not load"
      })
      |> Repo.update!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      {:ok, _} =
        Events.create_ticket_details([
          %{
            ticket_id: ticket.id,
            first_name: "Ada",
            last_name: "Lovelace",
            email: "ada@example.com",
            answers: %{
              "abc" => %{
                "label" => "Dietary restrictions",
                "type" => "text",
                "position" => 0,
                "value" => "Vegan"
              }
            }
          }
        ])

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes confirmation must not load",
        cancellation_reason: "cancel copy confirmation must not load"
      })
      |> Repo.update!()

      {_found, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Tickets.get_user_ticket_order_for_confirmation(user.id, order.id)
          end,
          pattern:
            ~r/hashed_password|board_bio|raw_details|rendered_details|upload_data|quickbooks_response|admin_grant_notes|cancellation_reason/i,
          caller_pids: [self()]
        )

      found = Tickets.get_user_ticket_order_for_confirmation(user.id, order.id)
      loaded_ticket = hd(found.tickets)

      assert fat_cols == 0
      refute Ecto.assoc_loaded?(found.user)
      assert found.event.title == event.title
      assert found.event.raw_details == nil
      assert found.event.rendered_details == nil
      assert found.admin_grant_notes == nil
      assert loaded_ticket.ticket_tier.description == nil
      assert loaded_ticket.registration.first_name == "Ada"
      assert loaded_ticket.registration.email == "ada@example.com"

      assert loaded_ticket.registration.answers["abc"]["value"] == "Vegan"
    end
  end

  describe "get_user_ticket_order_for_qr/2" do
    setup do
      tickets_setup()
    end

    test "returns the owner's order with QR preloads", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      found = Tickets.get_user_ticket_order_for_qr(user.id, order.id)

      assert found.id == order.id
      assert found.reference_id == order.reference_id
      refute Ecto.assoc_loaded?(found.user)
      refute Ecto.assoc_loaded?(found.payment)
      assert Ecto.assoc_loaded?(found.event)
      refute Ecto.assoc_loaded?(found.event.agendas)
      assert Ecto.assoc_loaded?(found.tickets)

      assert Enum.all?(found.tickets, fn ticket ->
               Ecto.assoc_loaded?(ticket.ticket_tier) and
                 Ecto.assoc_loaded?(ticket.registration)
             end)
    end

    test "returns nil for another user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      refute Tickets.get_user_ticket_order_for_qr(
               user_fixture_unique().id,
               order.id
             )
    end

    test "omits event HTML, purchaser secrets, and unused tier columns", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, _tier1} =
        Events.update_ticket_tier(tier1, %{
          description: "toast copy QR must not load"
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>event body html</p>",
        rendered_details: "<p>event body html</p>"
      })
      |> Repo.update!()

      user
      |> Ecto.Changeset.change(%{
        board_bio: "board bio QR must not load"
      })
      |> Repo.update!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      {:ok, _} =
        Events.create_ticket_details([
          %{
            ticket_id: ticket.id,
            first_name: "Ada",
            last_name: "Lovelace",
            email: "ada@example.com"
          }
        ])

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes QR must not load",
        cancellation_reason: "cancel copy QR must not load"
      })
      |> Repo.update!()

      {_found, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_user_ticket_order_for_qr(user.id, order.id) end,
          pattern:
            ~r/hashed_password|board_bio|raw_details|rendered_details|admin_grant_notes|cancellation_reason/i,
          caller_pids: [self()]
        )

      found = Tickets.get_user_ticket_order_for_qr(user.id, order.id)
      loaded_ticket = hd(found.tickets)

      assert fat_cols == 0
      refute Ecto.assoc_loaded?(found.user)
      assert found.event.title == event.title
      assert found.event.raw_details == nil
      assert found.event.rendered_details == nil
      assert found.admin_grant_notes == nil
      assert loaded_ticket.ticket_tier.name == "General Admission"
      assert loaded_ticket.ticket_tier.description == nil
      assert loaded_ticket.registration.first_name == "Ada"
      assert loaded_ticket.registration.last_name == "Lovelace"
      assert loaded_ticket.registration.email == nil
    end
  end

  describe "get_ticket_order_for_email/1" do
    setup do
      tickets_setup()
    end

    test "returns order with email preloads", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, _agenda} = Agendas.create_agenda(event, %{title: "Day 1"})

      found = Tickets.get_ticket_order_for_email(order.id)

      assert found.id == order.id
      assert Ecto.assoc_loaded?(found.user)
      assert Ecto.assoc_loaded?(found.event)
      assert Ecto.assoc_loaded?(found.event.agendas)
      assert Ecto.assoc_loaded?(found.payment)
      assert Ecto.assoc_loaded?(found.tickets)

      assert Enum.all?(found.event.agendas, fn agenda ->
               Ecto.assoc_loaded?(agenda.agenda_items)
             end)

      assert Enum.all?(found.tickets, &Ecto.assoc_loaded?(&1.ticket_tier))
      assert hd(found.event.agendas).title == "Day 1"
    end

    test "returns nil for a missing order" do
      assert Tickets.get_ticket_order_for_email(Ecto.ULID.generate()) == nil
    end

    test "omits event HTML, purchaser secrets, QuickBooks JSON, and unused columns",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, _tier1} =
        Events.update_ticket_tier(tier1, %{
          description: "toast copy email must not load"
        })

      event
      |> Ecto.Changeset.change(%{
        raw_details: "<p>event body html</p>",
        rendered_details: "<p>event body html</p>"
      })
      |> Ysc.Repo.update!()

      user
      |> Ecto.Changeset.change(%{
        board_bio: "board bio email must not load"
      })
      |> Ysc.Repo.update!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: order.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_email_slim_test",
          stripe_fee: Money.new(160, :USD),
          description: "Email slim order",
          property: nil,
          payment_method_id: nil
        })

      payment
      |> Ecto.Changeset.change(%{quickbooks_response: %{"Id" => "123"}})
      |> Ysc.Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        payment_id: payment.id,
        admin_grant_notes: "grant notes email must not load",
        cancellation_reason: "cancel copy email must not load"
      })
      |> Ysc.Repo.update!()

      {_found, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.get_ticket_order_for_email(order.id) end,
          pattern:
            ~r/hashed_password|board_bio|raw_details|rendered_details|quickbooks_response|admin_grant_notes|cancellation_reason/i,
          caller_pids: [self()]
        )

      found = Tickets.get_ticket_order_for_email(order.id)
      loaded_ticket = hd(found.tickets)

      assert fat_cols == 0
      assert found.user.email == user.email
      assert found.user.hashed_password == nil
      assert found.user.board_bio == nil
      assert found.event.title == event.title
      assert found.event.raw_details == nil
      assert found.event.rendered_details == nil
      assert found.admin_grant_notes == nil
      assert found.cancellation_reason == nil
      assert found.payment.reference_id == payment.reference_id
      assert found.payment.quickbooks_response == nil
      assert loaded_ticket.ticket_tier.name == tier1.name
      assert loaded_ticket.ticket_tier.description == nil
    end
  end

  describe "complete_ticket_order/2 and cancel_ticket_order/2" do
    setup do
      tickets_setup()
    end

    test "complete_ticket_order marks order completed with payment_id", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: order.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_complete_test",
          stripe_fee: Money.new(160, :USD),
          description: "Complete order",
          property: nil,
          payment_method_id: nil
        })

      assert {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)
      assert completed.status == :completed
      assert completed.payment_id == payment.id
      assert completed.completed_at != nil
    end

    test "cancel_ticket_order cancels order and tickets", %{
      user: user,
      event: event,
      tier2: tier2
    } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, order} =
          Tickets.create_ticket_order(user.id, event.id, %{tier2.id => 2})

        assert {:ok, cancelled} =
                 Tickets.cancel_ticket_order(order, "changed mind")

        assert cancelled.status == :cancelled

        tickets =
          Ysc.Repo.all(
            from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
          )

        assert Enum.all?(tickets, &(&1.status == :cancelled))
      end)
    end

    test "cancel_ticket_order does not cancel completed orders by default", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: order.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_no_cancel_completed",
          stripe_fee: Money.new(160, :USD),
          description: "Complete order",
          property: nil,
          payment_method_id: nil
        })

      assert {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

      from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
      |> Ysc.Repo.update_all(set: [status: :confirmed])

      assert {:ok, returned} =
               Tickets.cancel_ticket_order(completed, "User cancelled checkout")

      assert returned.status == :completed

      tickets =
        Ysc.Repo.all(
          from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
        )

      assert Enum.all?(tickets, &(&1.status == :confirmed))
    end

    test "cancel_ticket_order can void completed orders after refund", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: order.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id: "pi_refund_cancel",
          stripe_fee: Money.new(160, :USD),
          description: "Complete order",
          property: nil,
          payment_method_id: nil
        })

      assert {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

      from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
      |> Ysc.Repo.update_all(set: [status: :confirmed])

      assert {:ok, cancelled} =
               Tickets.cancel_ticket_order(
                 completed,
                 "Refund processed - tickets released",
                 from_statuses: [:completed]
               )

      assert cancelled.status == :cancelled

      tickets =
        Ysc.Repo.all(
          from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
        )

      assert Enum.all?(tickets, &(&1.status == :cancelled))
    end
  end

  describe "validate_booking_capacity/2" do
    setup do
      tickets_setup()
    end

    test "returns :ok for valid selections", %{event: event, tier1: tier1} do
      assert :ok ==
               Tickets.validate_booking_capacity(event.id, %{tier1.id => 1})
    end

    test "returns {:error, :tier_capacity_exceeded} when tier qty too high", %{
      event: event,
      tier1: tier1
    } do
      assert {:error, :tier_capacity_exceeded} ==
               Tickets.validate_booking_capacity(event.id, %{tier1.id => 10_000})
    end

    test "allows donation-only selections when event is at max_attendees", %{
      event: event,
      tier1: tier1,
      user: user
    } do
      {:ok, donation_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Support",
          type: :donation,
          price: nil,
          quantity: 50,
          event_id: event.id
        })

      for _i <- 1..event.max_attendees do
        %Ysc.Events.Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: tier1.id,
          status: :confirmed,
          expires_at:
            DateTime.add(
              DateTime.utc_now() |> DateTime.truncate(:second),
              1,
              :day
            )
        }
        |> Ysc.Repo.insert!()
      end

      assert Tickets.event_at_capacity?(event)

      assert :ok ==
               Tickets.validate_booking_capacity(event.id, %{
                 donation_tier.id => 1
               })
    end
  end

  describe "list_user_ticket_orders_paginated/2 errors" do
    setup do
      tickets_setup()
    end

    test "returns error tuple for invalid Flop params", %{user: user} do
      assert {:error, _} =
               Tickets.list_user_ticket_orders_paginated(user.id, %{
                 page: "not_a_number"
               })
    end
  end

  describe "expire_* checkout session helpers" do
    setup do
      tickets_setup()
    end

    test "expire_user, expire_event, and expire_all process pending sessions",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order_a} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      future_a = DateTime.add(DateTime.utc_now(), 60, :minute)

      {1, _} =
        Ysc.Repo.update_all(
          from(to in TicketOrder, where: to.id == ^order_a.id),
          set: [status: :pending, expires_at: future_a]
        )

      order_a = Ysc.Repo.reload!(order_a)
      assert order_a.status == :pending

      assert {:ok, 1} = Tickets.expire_user_pending_checkout_sessions(user.id)
      assert Ysc.Repo.reload!(order_a).status == :expired

      {:ok, order_b} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      future_b = DateTime.add(DateTime.utc_now(), 60, :minute)

      {1, _} =
        Ysc.Repo.update_all(
          from(to in TicketOrder, where: to.id == ^order_b.id),
          set: [status: :pending, expires_at: future_b]
        )

      assert {:ok, 1} = Tickets.expire_event_pending_checkout_sessions(event.id)
      assert Ysc.Repo.reload!(order_b).status == :expired

      {:ok, order_c} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      future_c = DateTime.add(DateTime.utc_now(), 60, :minute)

      {1, _} =
        Ysc.Repo.update_all(
          from(to in TicketOrder, where: to.id == ^order_c.id),
          set: [status: :pending, expires_at: future_c]
        )

      assert {:ok, count} = Tickets.expire_all_pending_checkout_sessions()
      assert count >= 1
      assert Ysc.Repo.reload!(order_c).status == :expired
    end
  end

  describe "expire_ticket_order/1" do
    setup do
      tickets_setup()
    end

    test "expires a pending order and updates tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:ok, expired} = Tickets.expire_ticket_order(order)
      assert expired.status == :expired
    end

    test "does not expire an already completed order", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      now = DateTime.utc_now()

      {1, _} =
        from(to in Ysc.Tickets.TicketOrder, where: to.id == ^order.id)
        |> Repo.update_all(
          set: [status: :completed, completed_at: now, updated_at: now]
        )

      stale_pending = %{order | status: :pending}

      assert {:ok, returned} = Tickets.expire_ticket_order(stale_pending)
      assert returned.status == :completed
    end
  end

  describe "calculate_refund_amount/2" do
    setup do
      tickets_setup()
    end

    test "returns the paid tier price without cancelling tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      assert {:ok, amount} =
               Tickets.calculate_refund_amount(order, [ticket.id])

      assert Money.equal?(amount, Money.new(50, :USD))
      assert Repo.get!(Ticket, ticket.id).status == :pending
      assert Tickets.get_ticket_order(order.id).status == :pending
    end

    test "sums prices for selected tickets across tiers", %{
      user: user,
      event: event,
      tier1: tier1,
      tier2: tier2
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{
          tier1.id => 1,
          tier2.id => 1
        })

      ticket_ids = order.id |> tickets_for_order() |> Enum.map(& &1.id)

      assert {:ok, amount} = Tickets.calculate_refund_amount(order, ticket_ids)
      assert Money.equal?(amount, Money.new(150, :USD))

      statuses =
        order.id
        |> tickets_for_order()
        |> Enum.map(& &1.status)
        |> Enum.uniq()

      assert statuses == [:pending]
    end

    test "returns error when no matching tickets to refund", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:error, :no_valid_tickets} ==
               Tickets.calculate_refund_amount(order, [Ecto.ULID.generate()])
    end

    test "subtracts per-ticket discount from the paid tier price", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      ticket
      |> Ecto.Changeset.change(discount_amount: Money.new(20, :USD))
      |> Repo.update!()

      assert {:ok, amount} =
               Tickets.calculate_refund_amount(order, [ticket.id])

      assert Money.equal?(amount, Money.new(30, :USD))
    end

    test "refunds donation remainder, not the full mixed-order total", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, donation_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Support",
          type: :donation,
          price: nil,
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{
          tier1.id => 1,
          # $10.00 donation
          donation_tier.id => 1_000
        })

      tickets =
        order.id
        |> tickets_for_order()
        |> Repo.preload(:ticket_tier)

      donation_ticket =
        Enum.find(tickets, &(&1.ticket_tier.type == :donation))

      paid_ticket = Enum.find(tickets, &(&1.ticket_tier.type == :paid))

      assert {:ok, donation_refund} =
               Tickets.calculate_refund_amount(order, [donation_ticket.id])

      assert Money.equal?(donation_refund, Money.new(10, :USD))

      assert {:ok, paid_refund} =
               Tickets.calculate_refund_amount(order, [paid_ticket.id])

      assert Money.equal?(paid_refund, Money.new(50, :USD))
    end

    test "keeps original donation share after a sibling donation is cancelled",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, donation_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Support",
          type: :donation,
          price: nil,
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{
          tier1.id => 1,
          donation_tier.id => 1_000
        })

      [original_donation] =
        order.id
        |> tickets_for_order()
        |> Repo.preload(:ticket_tier)
        |> Enum.filter(&(&1.ticket_tier.type == :donation))

      extra_donation =
        %Ticket{
          id: Ecto.ULID.generate(),
          event_id: event.id,
          user_id: user.id,
          ticket_tier_id: donation_tier.id,
          ticket_order_id: order.id,
          status: :cancelled,
          expires_at: DateTime.truncate(DateTime.utc_now(), :second)
        }
        |> Repo.insert!()

      # Two donation tickets share the $10 remainder → $5 each, even though
      # the sibling is already cancelled. Splitting only across remaining
      # donations would refund the full $10 again.
      assert {:ok, amount} =
               Tickets.calculate_refund_amount(order, [original_donation.id])

      assert Money.equal?(amount, Money.new(:USD, "5.00"))
      assert Repo.get!(Ticket, extra_donation.id).status == :cancelled
    end

    test "returns zero for free tickets", %{
      user: user,
      event: event
    } do
      {:ok, free_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Comp",
          type: :free,
          price: Money.new(0, :USD),
          quantity: 50,
          event_id: event.id
        })

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{free_tier.id => 1})

      [ticket] = tickets_for_order(order.id)

      assert {:ok, amount} =
               Tickets.calculate_refund_amount(order, [ticket.id])

      assert Money.zero?(amount)
    end
  end

  describe "refund_tickets/3" do
    setup do
      tickets_setup()
    end

    test "returns error when no matching tickets to refund", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:error, :no_valid_tickets} ==
               Tickets.refund_tickets(order, [Ecto.ULID.generate()], "test")
    end

    test "cancels selected tickets and the order when none remain", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      assert {:ok, refund_info} =
               Tickets.refund_tickets(order, [ticket.id], "admin refund")

      assert Money.equal?(refund_info.refund_amount, Money.new(50, :USD))
      assert Repo.get!(Ticket, ticket.id).status == :cancelled
      assert Tickets.get_ticket_order(order.id).status == :cancelled
    end

    test "leaves the order open when other tickets remain", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      [first | [second]] = tickets_for_order(order.id)

      assert {:ok, refund_info} =
               Tickets.refund_tickets(order, [first.id], "partial")

      assert Money.equal?(refund_info.refund_amount, Money.new(50, :USD))
      assert Repo.get!(Ticket, first.id).status == :cancelled
      assert Repo.get!(Ticket, second.id).status == :pending
      assert Tickets.get_ticket_order(order.id).status == :pending
    end

    test "cancels tickets after the event has started", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      event
      |> Ecto.Changeset.change(%{
        start_date:
          DateTime.utc_now()
          |> DateTime.add(-2, :day)
          |> DateTime.truncate(:second),
        end_date:
          DateTime.utc_now()
          |> DateTime.add(-1, :day)
          |> DateTime.truncate(:second)
      })
      |> Repo.update!()

      assert Ysc.Events.EventDateTime.in_past?(
               Repo.get!(Ysc.Events.Event, event.id)
             )

      assert {:ok, refund_info} =
               Tickets.refund_tickets(order, [ticket.id], "event cancelled")

      assert Repo.get!(Ticket, ticket.id).status == :cancelled
      assert Tickets.get_ticket_order(order.id).status == :cancelled
      assert Money.equal?(refund_info.refund_amount, Money.new(50, :USD))
    end

    test "cancels tickets after the purchaser's membership lapses", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      user
      |> Ecto.Changeset.change(lifetime_membership_awarded_at: nil)
      |> Repo.update!()

      assert {:ok, _refund_info} =
               Tickets.refund_tickets(order, [ticket.id], "event cancelled")

      assert Repo.get!(Ticket, ticket.id).status == :cancelled
      assert Tickets.get_ticket_order(order.id).status == :cancelled
    end

    test "cancels many tickets with one UPDATE", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 8})

      tickets = tickets_for_order(order.id)
      ticket_ids = Enum.map(tickets, & &1.id)

      {{:ok, refund_info}, update_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.refund_tickets(order, ticket_ids, "batch") end,
          pattern: ~r/UPDATE "tickets"/i,
          caller_pids: [self()]
        )

      assert length(refund_info.refunded_tickets) == 8
      assert update_count == 1
      assert Enum.all?(tickets_for_order(order.id), &(&1.status == :cancelled))
      assert Tickets.get_ticket_order(order.id).status == :cancelled
      assert Money.equal?(refund_info.refund_amount, Money.new(400, :USD))
    end

    test "partial refund of many tickets still uses one ticket UPDATE", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 6})

      tickets = tickets_for_order(order.id)
      refund_ids = tickets |> Enum.take(4) |> Enum.map(& &1.id)
      keep_ids = tickets |> Enum.drop(4) |> Enum.map(& &1.id)

      {{:ok, refund_info}, update_count} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.refund_tickets(order, refund_ids, "partial batch") end,
          pattern: ~r/UPDATE "tickets"/i,
          caller_pids: [self()]
        )

      assert length(refund_info.refunded_tickets) == 4
      assert update_count == 1
      assert Tickets.get_ticket_order(order.id).status == :pending

      cancelled =
        tickets_for_order(order.id) |> Enum.filter(&(&1.status == :cancelled))

      pending =
        tickets_for_order(order.id) |> Enum.filter(&(&1.status == :pending))

      assert MapSet.new(Enum.map(cancelled, & &1.id)) == MapSet.new(refund_ids)
      assert MapSet.new(Enum.map(pending, & &1.id)) == MapSet.new(keep_ids)
    end

    test "refunds only still-refundable tickets from a mixed id list", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      [first, second] = tickets_for_order(order.id)

      first
      |> Ticket.status_changeset(%{status: :expired})
      |> Repo.update!()

      assert {:ok, refund_info} =
               Tickets.refund_tickets(
                 order,
                 [first.id, second.id],
                 "mixed"
               )

      assert Enum.map(refund_info.refunded_tickets, & &1.id) == [second.id]
      assert Repo.get!(Ticket, first.id).status == :expired
      assert Repo.get!(Ticket, second.id).status == :cancelled
      # Expired leftovers are not refundable, so cancelling the last live
      # ticket closes the order.
      assert Tickets.get_ticket_order(order.id).status == :cancelled
    end

    test "concurrent cancel of a subset does not roll back sibling cancels", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      # Stripe-first callers may already have refunded [first, second] when a
      # overlapping refund cancels `first` between fetch and update_all. The
      # #1727 count-mismatch rollback undid `second`'s cancel and left it live.
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3})

      [first, second, third] = tickets_for_order(order.id)

      Process.put(:ysc_refund_tickets_after_fetch, fn tickets ->
        overlapping =
          Enum.find(tickets, &(&1.id == first.id)) || List.first(tickets)

        overlapping
        |> Ticket.status_changeset(%{status: :cancelled})
        |> Repo.update!()
      end)

      try do
        assert {:ok, refund_info} =
                 Tickets.refund_tickets(
                   order,
                   [first.id, second.id],
                   "overlap"
                 )

        assert Repo.get!(Ticket, first.id).status == :cancelled
        assert Repo.get!(Ticket, second.id).status == :cancelled
        assert Repo.get!(Ticket, third.id).status == :pending
        assert Tickets.get_ticket_order(order.id).status == :pending
        assert Enum.map(refund_info.refunded_tickets, & &1.id) == [second.id]
        assert Money.equal?(refund_info.refund_amount, Money.new(100, :USD))
      after
        Process.delete(:ysc_refund_tickets_after_fetch)
      end
    end

    test "concurrent cancel of last remaining tickets still closes the order",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      # Same Stripe-first overlap as above, but these are the last live
      # tickets. remaining_tickets == 0 must still cancel the order; a
      # count-mismatch rollback would leave both tickets and the order live
      # after money had already moved.
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      [first, second] = tickets_for_order(order.id)

      Process.put(:ysc_refund_tickets_after_fetch, fn tickets ->
        overlapping =
          Enum.find(tickets, &(&1.id == first.id)) || List.first(tickets)

        overlapping
        |> Ticket.status_changeset(%{status: :cancelled})
        |> Repo.update!()
      end)

      try do
        assert {:ok, refund_info} =
                 Tickets.refund_tickets(
                   order,
                   [first.id, second.id],
                   "overlap last"
                 )

        assert Repo.get!(Ticket, first.id).status == :cancelled
        assert Repo.get!(Ticket, second.id).status == :cancelled
        assert Tickets.get_ticket_order(order.id).status == :cancelled
        assert Enum.map(refund_info.refunded_tickets, & &1.id) == [second.id]
      after
        Process.delete(:ysc_refund_tickets_after_fetch)
      end
    end

    test "concurrent cancel of every requested ticket still succeeds", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      # Both refunded ids race to cancelled before update_all. A count of 0
      # must not roll the transaction back: that would un-cancel them (same
      # txn as the test hook) and leave them check-inable after Stripe
      # already refunded their shares.
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 3})

      [first, second, third] = tickets_for_order(order.id)

      Process.put(:ysc_refund_tickets_after_fetch, fn tickets ->
        Enum.each(tickets, fn ticket ->
          ticket
          |> Ticket.status_changeset(%{status: :cancelled})
          |> Repo.update!()
        end)
      end)

      try do
        assert {:ok, refund_info} =
                 Tickets.refund_tickets(
                   order,
                   [first.id, second.id],
                   "all raced"
                 )

        assert refund_info.refunded_tickets == []
        assert Repo.get!(Ticket, first.id).status == :cancelled
        assert Repo.get!(Ticket, second.id).status == :cancelled
        assert Repo.get!(Ticket, third.id).status == :pending
        assert Tickets.get_ticket_order(order.id).status == :pending
      after
        Process.delete(:ysc_refund_tickets_after_fetch)
      end
    end
  end

  describe "reassign_ticket/2" do
    setup do
      tickets_setup()
    end

    test "reassigns the ticket to a different user", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)
      new_user = user_fixture_unique()

      assert {:ok, updated_ticket} =
               Tickets.reassign_ticket(ticket, new_user.id)

      assert updated_ticket.user_id == new_user.id
      assert Repo.get!(Ticket, ticket.id).user_id == new_user.id
    end

    test "requires a user_id", %{user: user, event: event, tier1: tier1} do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)

      assert {:error, changeset} = Tickets.reassign_ticket(ticket, nil)
      assert %{user_id: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "list_tickets_for_admin/1" do
    setup do
      tickets_setup()
    end

    test "returns tickets for the event preloading tier, user, order, and registration",
         %{user: user, event: event, tier1: tier1} do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)
      ticket |> Ecto.Changeset.change(status: :confirmed) |> Repo.update!()

      {:ok, _registration} =
        Events.create_registration(%{
          "ticket_id" => ticket.id,
          "first_name" => "Ada",
          "last_name" => "Lovelace",
          "email" => "ada@example.com"
        })

      tier1
      |> Ecto.Changeset.change(%{
        description: "toast copy the admin ticket list must not load"
      })
      |> Repo.update!()

      order
      |> Ecto.Changeset.change(%{
        admin_grant_notes: "grant notes the admin ticket list must not load",
        cancellation_reason: "cancel copy the admin ticket list must not load",
        payment_intent_id: "pi_admin_ticket_list_secret"
      })
      |> Repo.update!()

      {_loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_tickets_for_admin(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_loaded, bio_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_tickets_for_admin(event.id) end,
          pattern: ~r/board_bio/i,
          caller_pids: [self()]
        )

      {_loaded, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_tickets_for_admin(event.id) end,
          pattern: ~r/ticket_tiers.*description|t0\.\"description\"/i,
          caller_pids: [self()]
        )

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_tickets_for_admin(event.id) end,
          pattern: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
          caller_pids: [self()]
        )

      assert [loaded] = Tickets.list_tickets_for_admin(event.id)
      assert password_cols == 0
      assert bio_cols == 0
      assert description_cols == 0
      assert notes_cols == 0
      assert loaded.id == ticket.id
      assert loaded.ticket_tier.id == tier1.id
      assert loaded.ticket_tier.name == tier1.name
      assert loaded.ticket_tier.description == nil
      assert loaded.user.id == user.id
      assert loaded.user.email == user.email
      assert loaded.user.hashed_password == nil
      assert loaded.ticket_order.id == order.id
      assert loaded.ticket_order.reference_id == order.reference_id
      assert loaded.ticket_order.admin_grant_notes == nil
      assert loaded.ticket_order.payment_intent_id == nil
      assert loaded.registration.first_name == "Ada"
      refute Ecto.assoc_loaded?(loaded.ticket_order.payment)
    end

    test "excludes tickets from other events", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [ticket] = tickets_for_order(order.id)
      ticket |> Ecto.Changeset.change(status: :confirmed) |> Repo.update!()

      %{event: other_event, tier1: other_tier} = tickets_setup()

      {:ok, other_order} =
        Tickets.create_ticket_order(user.id, other_event.id, %{
          other_tier.id => 1
        })

      [other_ticket] = tickets_for_order(other_order.id)

      other_ticket
      |> Ecto.Changeset.change(status: :confirmed)
      |> Repo.update!()

      assert length(Tickets.list_tickets_for_admin(event.id)) == 1
    end

    test "excludes pending, cancelled, and expired tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      [pending] = tickets_for_order(order.id)
      assert pending.status == :pending

      assert Tickets.list_tickets_for_admin(event.id) == []

      pending
      |> Ecto.Changeset.change(status: :confirmed)
      |> Repo.update!()

      assert [%{id: id}] = Tickets.list_tickets_for_admin(event.id)
      assert id == pending.id

      pending
      |> Ecto.Changeset.change(status: :cancelled)
      |> Repo.update!()

      assert Tickets.list_tickets_for_admin(event.id) == []
    end

    test "includes guest buyer fields on the slim order struct", %{
      event: event
    } do
      {:ok, public_tier} =
        Events.create_ticket_tier(%{
          name: "Public GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id,
          sale_audience: :public
        })

      now = DateTime.truncate(DateTime.utc_now(), :second)

      order =
        %TicketOrder{}
        |> TicketOrder.guest_create_changeset(%{
          guest_email: "  Guest.Buyer@Example.com ",
          guest_first_name: "Gus",
          guest_last_name: "Buyer",
          event_id: event.id,
          total_amount: Money.new(25, :USD),
          expires_at: DateTime.add(now, 300)
        })
        |> Repo.insert!()
        |> Ecto.Changeset.change(%{status: :completed, completed_at: now})
        |> Repo.update!()

      %Ticket{
        event_id: event.id,
        ticket_tier_id: public_tier.id,
        ticket_order_id: order.id,
        user_id: nil,
        status: :confirmed,
        expires_at: DateTime.add(now, 1, :day)
      }
      |> Repo.insert!()

      assert [loaded] = Tickets.list_tickets_for_admin(event.id)
      assert loaded.user_id == nil
      assert loaded.ticket_order.user_id == nil
      assert loaded.ticket_order.guest_email == "guest.buyer@example.com"
      assert loaded.ticket_order.guest_first_name == "Gus"
      assert loaded.ticket_order.guest_last_name == "Buyer"

      assert %{
               email: "guest.buyer@example.com",
               first_name: "Gus",
               last_name: "Buyer"
             } = TicketOrder.display_user(loaded.ticket_order)
    end
  end

  describe "list_orders_for_event_refund/1" do
    setup do
      tickets_setup()
    end

    test "returns completed orders with slim user, ticket, and tier columns",
         %{
           user: user,
           event: event,
           tier1: tier1
         } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: order.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id:
            "pi_event_refund_list_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(160, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      {:ok, completed} = Tickets.complete_ticket_order(order, payment.id)

      [ticket] = tickets_for_order(completed.id)
      ticket |> Ecto.Changeset.change(status: :confirmed) |> Repo.update!()

      tier1
      |> Ecto.Changeset.change(%{
        description: "toast copy the cancellation refund list must not load"
      })
      |> Repo.update!()

      completed
      |> Ecto.Changeset.change(%{
        admin_grant_notes:
          "grant notes the cancellation refund list must not load",
        cancellation_reason:
          "cancel copy the cancellation refund list must not load",
        payment_intent_id: "pi_event_refund_list_secret"
      })
      |> Repo.update!()

      {_loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_orders_for_event_refund(event.id) end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      {_loaded, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_orders_for_event_refund(event.id) end,
          pattern: ~r/ticket_tiers.*description|t0\.\"description\"/i,
          caller_pids: [self()]
        )

      {_loaded, notes_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_orders_for_event_refund(event.id) end,
          pattern: ~r/admin_grant_notes|cancellation_reason|payment_intent_id/i,
          caller_pids: [self()]
        )

      assert [loaded] = Tickets.list_orders_for_event_refund(event.id)
      assert password_cols == 0
      assert description_cols == 0
      assert notes_cols == 0
      assert loaded.id == completed.id
      assert loaded.reference_id == completed.reference_id
      assert loaded.payment_id == payment.id
      assert loaded.admin_grant_notes == nil
      assert loaded.payment_intent_id == nil
      assert loaded.user.id == user.id
      assert loaded.user.email == user.email
      assert loaded.user.hashed_password == nil
      assert [loaded_ticket] = loaded.tickets
      assert loaded_ticket.id == ticket.id
      assert loaded_ticket.status == :confirmed
      assert loaded_ticket.ticket_tier.id == tier1.id
      assert loaded_ticket.ticket_tier.type == :paid
      assert loaded_ticket.ticket_tier.description == nil
      refute Ecto.assoc_loaded?(loaded.payment)

      assert {:ok, from_db} =
               Tickets.calculate_refund_amount(completed, [ticket.id])

      assert {:ok, from_loaded} =
               Tickets.refund_amount_from_loaded_tickets(loaded, [ticket.id])

      assert Money.equal?(from_db, from_loaded)
      assert Money.equal?(from_loaded, Money.new(50, :USD))
    end

    test "includes cancelled orders and excludes pending ones", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, completed_source} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      {:ok, {payment, _tx, _en}} =
        Ysc.Ledgers.process_payment(%{
          user_id: user.id,
          amount: completed_source.total_amount,
          entity_type: :event,
          entity_id: event.id,
          external_payment_id:
            "pi_event_refund_cancelled_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(160, :USD),
          description: "Event tickets",
          property: nil,
          payment_method_id: nil
        })

      {:ok, completed} =
        Tickets.complete_ticket_order(completed_source, payment.id)

      [ticket] = tickets_for_order(completed.id)

      {:ok, _refund_info} =
        Tickets.refund_tickets(completed, [ticket.id], "test cancel")

      other_user =
        user_fixture_unique()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      {:ok, pending} =
        Tickets.create_ticket_order(other_user.id, event.id, %{tier1.id => 1})

      ids =
        event.id
        |> Tickets.list_orders_for_event_refund()
        |> Enum.map(& &1.id)

      assert completed.id in ids
      refute pending.id in ids
    end

    test "includes guest buyer fields so the cancellation modal can name them",
         %{event: event} do
      {:ok, public_tier} =
        Events.create_ticket_tier(%{
          name: "Public GA",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 50,
          event_id: event.id,
          sale_audience: :public
        })

      now = DateTime.truncate(DateTime.utc_now(), :second)

      order =
        %TicketOrder{}
        |> TicketOrder.guest_create_changeset(%{
          guest_email: "guest.buyer@example.com",
          guest_first_name: "Gus",
          guest_last_name: "Buyer",
          event_id: event.id,
          total_amount: Money.new(25, :USD),
          expires_at: DateTime.add(now, 300)
        })
        |> Repo.insert!()
        |> Ecto.Changeset.change(%{status: :completed, completed_at: now})
        |> Repo.update!()

      %Ticket{
        event_id: event.id,
        ticket_tier_id: public_tier.id,
        ticket_order_id: order.id,
        user_id: nil,
        status: :confirmed,
        expires_at: DateTime.add(now, 1, :day)
      }
      |> Repo.insert!()

      assert [loaded] = Tickets.list_orders_for_event_refund(event.id)
      assert loaded.user_id == nil
      assert loaded.guest_email == "guest.buyer@example.com"
      assert loaded.guest_first_name == "Gus"
      assert loaded.guest_last_name == "Buyer"
      assert loaded.user == nil

      assert %{email: "guest.buyer@example.com", first_name: "Gus"} =
               TicketOrder.display_user(loaded)
    end
  end

  describe "get_payment_for_order/1" do
    setup do
      tickets_setup()
    end

    test "returns nil when the order has no payment_id", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert Tickets.get_payment_for_order(order) == nil
    end
  end

  describe "refund_via_stripe/3" do
    test "skips Stripe for a zero amount" do
      assert {:ok, {:skipped_zero_amount, nil, nil}} =
               Tickets.refund_via_stripe(
                 %Ysc.Ledgers.Payment{},
                 Money.new(0, :USD),
                 "test"
               )
    end

    test "returns :no_stripe_payment when the payment has no Stripe payment id" do
      payment = %Ysc.Ledgers.Payment{
        id: Ecto.ULID.generate(),
        external_payment_id: nil,
        external_provider: :stripe
      }

      assert {:error, :no_stripe_payment} ==
               Tickets.refund_via_stripe(payment, Money.new(50, :USD), "test")
    end

    test "issues a Stripe refund and records it in the ledger" do
      payment = LedgersFixtures.payment_fixture()

      assert {:ok, {%Ysc.Ledgers.Refund{}, _transaction, _entries}} =
               Tickets.refund_via_stripe(payment, Money.new(50, :USD), "test")
    end

    test "records a sub-cent refund amount rounded to cents, matching Stripe" do
      payment = LedgersFixtures.payment_fixture()

      assert {:ok, {refund, _transaction, _entries}} =
               Tickets.refund_via_stripe(
                 payment,
                 Money.new(:USD, Decimal.new("19.004")),
                 "sub-cent"
               )

      assert Money.equal?(refund.amount, Money.new(19, :USD))
    end

    test "issues a second same-amount refund for different tickets instead of reusing the first Stripe refund" do
      payment = LedgersFixtures.payment_fixture()
      first_ticket_id = Ecto.ULID.generate()
      second_ticket_id = Ecto.ULID.generate()
      amount = Money.new(50, :USD)

      assert {:ok, {first_refund, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "first ticket",
                 ticket_ids: [first_ticket_id]
               )

      assert {:ok, {second_refund, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "second ticket",
                 ticket_ids: [second_ticket_id]
               )

      assert first_refund.id != second_refund.id
      assert first_refund.external_refund_id != second_refund.external_refund_id
      assert Money.equal?(first_refund.amount, amount)
      assert Money.equal?(second_refund.amount, amount)
    end

    test "retries of the same tickets reuse the original Stripe refund" do
      payment = LedgersFixtures.payment_fixture()
      ticket_id = Ecto.ULID.generate()
      amount = Money.new(50, :USD)

      assert {:ok, {first_refund, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "retry",
                 ticket_ids: [ticket_id]
               )

      assert {:ok, {retried, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "retry",
                 ticket_ids: [ticket_id]
               )

      assert retried.id == first_refund.id
      assert retried.external_refund_id == first_refund.external_refund_id
    end

    test "sequential amount-only refunds of the same amount each create a Stripe refund" do
      payment = LedgersFixtures.payment_fixture()
      amount = Money.new(50, :USD)

      assert {:ok, {first_refund, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "partial 1")

      assert {:ok, {second_refund, _, _}} =
               Tickets.refund_via_stripe(payment, amount, "partial 2")

      assert first_refund.id != second_refund.id
      assert first_refund.external_refund_id != second_refund.external_refund_id
    end
  end

  describe "PubSub subscribe helpers" do
    test "subscribe/0, subscribe/1, and subscribe_event/1 register listeners" do
      uid = Ecto.ULID.generate()
      eid = Ecto.ULID.generate()

      assert :ok == Tickets.subscribe()
      assert :ok == Tickets.subscribe(uid)
      assert :ok == Tickets.subscribe_event(eid)
    end
  end

  describe "event_at_capacity?/1 map variant" do
    setup do
      tickets_setup()
    end

    test "uses id from map for capacity check", %{event: event} do
      map = %{id: event.id, max_attendees: 10_000}
      refute Tickets.event_at_capacity?(map)
    end
  end

  describe "sync_pending_order_pricing/1 (#610)" do
    setup do
      tickets_setup()
    end

    test "persists recalculated total when tier price increases", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
        end)

      assert Money.equal?(order.total_amount, Money.new(50, :USD))

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier1, %{price: Money.new(75, :USD)})

      assert {:ok, synced} = Tickets.sync_pending_order_pricing(order)
      assert Money.equal?(synced.total_amount, Money.new(75, :USD))

      reloaded = Tickets.get_ticket_order(order.id)
      assert Money.equal?(reloaded.total_amount, Money.new(75, :USD))
    end

    test "returns unchanged order when pricing is already current", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
        end)

      assert {:ok, synced} = Tickets.sync_pending_order_pricing(order)
      assert synced.id == order.id
      assert Money.equal?(synced.total_amount, order.total_amount)
    end

    test "passes through completed orders without modifying pricing", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
        end)

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      completed =
        order
        |> Ecto.Changeset.change(status: :completed, completed_at: now)
        |> Repo.update!()

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier1, %{price: Money.new(99, :USD)})

      assert {:ok, synced} = Tickets.sync_pending_order_pricing(completed)
      assert Money.equal?(synced.total_amount, Money.new(50, :USD))
    end

    test "recalculates pricing for expired orders from expired tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})
        end)

      assert {:ok, expired} = Tickets.expire_ticket_order(order)
      assert expired.status == :expired

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier1, %{price: Money.new(80, :USD)})

      assert {:ok, synced} = Tickets.sync_pending_order_pricing(expired)
      assert Money.equal?(synced.total_amount, Money.new(80, :USD))
    end
  end

  describe "pending order complimentary recalculation (#604)" do
    setup do
      tickets_setup()
    end

    test "ticket_selections_from_order/1 maps paid tiers to quantities", %{
      user: user,
      event: event,
      tier1: tier1,
      tier2: tier2
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{
          tier1.id => 2,
          tier2.id => 1
        })

      order = Tickets.get_ticket_order(order.id)

      assert Tickets.ticket_selections_from_order(order) == %{
               tier1.id => 2,
               tier2.id => 1
             }
    end

    test "ticket_selections_from_order/1 ignores non-pending tickets", %{
      user: user,
      event: event,
      tier1: tier1
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 2})

      [ticket | rest] =
        from(t in Ticket, where: t.ticket_order_id == ^order.id)
        |> Repo.all()

      ticket
      |> Ecto.Changeset.change(status: :confirmed)
      |> Repo.update!()

      order = Tickets.get_ticket_order(order.id)

      assert Tickets.ticket_selections_from_order(order) == %{
               tier1.id => length(rest)
             }
    end

    test "pending_order_still_complimentary?/1 is true for a free tier order",
         %{
           user: user,
           event: event
         } do
      {:ok, free_tier} =
        Events.create_ticket_tier(%{
          name: "Complimentary",
          type: :free,
          price: Money.new(0, :USD),
          quantity: 20,
          event_id: event.id
        })

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: free_tier,
          status: :pending
        })

      order = Tickets.get_ticket_order(order.id)

      assert Tickets.pending_order_still_complimentary?(order)
    end

    test "pending_order_still_complimentary?/1 stays true for a 100%-off reservation order",
         %{user: user, event: event, tier1: tier1} do
      %Ysc.Events.TicketReservation{}
      |> Ysc.Events.TicketReservation.changeset(%{
        ticket_tier_id: tier1.id,
        user_id: user.id,
        quantity: 1,
        created_by_id: user.id,
        discount_percentage: Decimal.new(100),
        status: "active"
      })
      |> Repo.insert!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      order = Tickets.get_ticket_order(order.id)

      assert Money.zero?(order.total_amount)
      # Reservation is fulfilled by now; repricing must still treat it as free.
      assert Tickets.pending_order_still_complimentary?(order)

      assert {:ok, total, discount} =
               Tickets.recalculate_pending_order_pricing(order)

      assert Money.zero?(total)
      assert Money.equal?(discount, tier1.price)
    end

    test "pending_order_still_complimentary?/1 is false for a partial reservation discount",
         %{user: user, event: event, tier1: tier1} do
      %Ysc.Events.TicketReservation{}
      |> Ysc.Events.TicketReservation.changeset(%{
        ticket_tier_id: tier1.id,
        user_id: user.id,
        quantity: 1,
        created_by_id: user.id,
        discount_percentage: Decimal.new(50),
        status: "active"
      })
      |> Repo.insert!()

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      order = Tickets.get_ticket_order(order.id)

      {:ok, expected_total} = Money.sub(tier1.price, Money.new(25, :USD))
      assert Money.equal?(order.total_amount, expected_total)
      refute Tickets.pending_order_still_complimentary?(order)

      assert {:ok, total, discount} =
               Tickets.recalculate_pending_order_pricing(order)

      assert Money.equal?(total, expected_total)
      assert Money.equal?(discount, Money.new(25, :USD))
    end

    test "recalculate_pending_order_total/1 reflects current tier price after stale zero total",
         %{
           user: user,
           event: event
         } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Complimentary GA",
          type: :free,
          price: Money.new(0, :USD),
          quantity: 50,
          event_id: event.id
        })

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })

      order = Tickets.get_ticket_order(order.id)
      assert Money.zero?(order.total_amount)

      {:ok, _tier} =
        Events.update_ticket_tier(tier, %{
          type: :paid,
          price: Money.new(50, :USD)
        })

      assert {:ok, recalculated} =
               Tickets.recalculate_pending_order_total(order)

      assert Money.equal?(recalculated, Money.new(50, :USD))
      refute Tickets.pending_order_still_complimentary?(order)
    end

    test "process_free_ticket_order/1 rejects stale complimentary total after tier becomes paid",
         %{
           user: user,
           event: event
         } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Complimentary GA",
          type: :free,
          price: Money.new(0, :USD),
          quantity: 50,
          event_id: event.id
        })

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })

      {:ok, _tier} =
        Events.update_ticket_tier(tier, %{
          type: :paid,
          price: Money.new(50, :USD)
        })

      order = Tickets.get_ticket_order(order.id)

      assert {:error, :payment_required} =
               Tickets.process_free_ticket_order(order)
    end

    test "process_free_ticket_order/1 cancels an attached PaymentIntent before completing after the tier becomes free",
         %{user: user, event: event, tier1: tier1} do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      payment_intent_id = "pi_free_complete_cancel_#{order.id}"

      assert {:ok, order} =
               Tickets.update_payment_intent(order, payment_intent_id)

      refute Money.zero?(order.total_amount)

      {:ok, _tier} =
        Events.update_ticket_tier(tier1, %{
          type: :free,
          price: Money.new(0, :USD)
        })

      order = Tickets.get_ticket_order(order.id)
      assert Tickets.pending_order_still_complimentary?(order)

      assert {:ok, completed} = Tickets.process_free_ticket_order(order)
      assert completed.status == :completed
      assert is_nil(completed.payment_id)
      assert completed.payment_intent_id == payment_intent_id
      assert Enum.all?(completed.tickets, &(&1.status == :confirmed))
    end
  end

  describe "grant_admin_tickets/4" do
    setup do
      tickets_setup()
      |> Map.put(:admin, user_fixture_unique())
    end

    test "creates a completed order with confirmed tickets", %{
      admin: admin,
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:ok, order} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 event.id,
                 %{tier1.id => 2},
                 admin_grant_notes: "WP order #99"
               )

      order = Tickets.get_ticket_order(order.id)
      assert order.status == :completed
      assert order.granted_by_id == admin.id
      assert order.admin_grant_notes == "WP order #99"
      assert Money.zero?(order.total_amount)
      assert length(order.tickets) == 2
      assert Enum.all?(order.tickets, &(&1.status == :confirmed))

      summary = Events.get_ticket_purchase_summary(event.id)
      purchase = Enum.find(summary, &(&1.user_id == user.id))
      assert purchase.ticket_count == 2
    end

    test "enforces capacity unless skip_capacity is true", %{
      admin: admin,
      user: user,
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Limited",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 1,
          event_id: event.id
        })

      assert {:ok, _order} =
               Tickets.grant_admin_tickets(admin.id, user.id, event.id, %{
                 tier.id => 1
               })

      assert {:error, :tier_validation_failed} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 event.id,
                 %{tier.id => 1}
               )

      other = user_fixture_unique()

      assert {:ok, _order} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 other.id,
                 event.id,
                 %{tier.id => 1},
                 skip_capacity: true
               )
    end

    test "skip_capacity alone does not bypass publish or past-event checks", %{
      admin: admin,
      user: user,
      event: event,
      tier1: tier1
    } do
      past = DateTime.add(DateTime.utc_now(), -2, :day)

      {:ok, event} =
        Events.update_event(event, %{
          start_date: past
        })

      assert {:error, :event_in_past} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 event.id,
                 %{tier1.id => 1},
                 skip_capacity: true
               )

      {:ok, future_event} =
        Events.update_event(event, %{
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            ),
          state: :draft
        })

      assert {:error, :event_not_available} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 future_event.id,
                 %{tier1.id => 1},
                 skip_capacity: true
               )
    end

    test "skip_sale_guards allows legacy migration grants on past events", %{
      admin: admin,
      user: user,
      event: event,
      tier1: tier1
    } do
      past = DateTime.add(DateTime.utc_now(), -2, :day)

      {:ok, event} =
        Events.update_event(event, %{
          start_date: past
        })

      assert {:ok, order} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 event.id,
                 %{tier1.id => 1},
                 skip_capacity: true,
                 skip_sale_guards: true
               )

      order = Tickets.get_ticket_order(order.id)
      assert order.status == :completed
      assert length(order.tickets) == 1
    end

    test "grants tickets without requiring active membership", %{
      admin: admin,
      event: event,
      tier1: tier1
    } do
      member = user_fixture_unique()

      assert {:ok, order} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 member.id,
                 event.id,
                 %{tier1.id => 1}
               )

      order = Tickets.get_ticket_order(order.id)
      assert hd(order.tickets).user_id == member.id
    end

    test "auto-creates registration details when tier requires registration", %{
      admin: admin,
      user: user,
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Registered GA",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: 10,
          requires_registration: true,
          event_id: event.id
        })

      assert {:ok, order} =
               Tickets.grant_admin_tickets(admin.id, user.id, event.id, %{
                 tier.id => 1
               })

      ticket = hd(order.tickets)
      detail = Events.get_ticket_detail_for_ticket(ticket.id)

      assert detail.first_name == user.first_name
      assert detail.last_name == user.last_name
      assert detail.email == user.email
    end

    test "rejects registration tiers when member profile is incomplete", %{
      admin: admin,
      event: event
    } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Registered GA",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: 10,
          requires_registration: true,
          event_id: event.id
        })

      member = user_fixture_unique()

      member
      |> Ecto.Changeset.change(%{first_name: nil, last_name: nil})
      |> Ysc.Repo.update!()

      assert {:error, :incomplete_member_profile} =
               Tickets.grant_admin_tickets(admin.id, member.id, event.id, %{
                 tier.id => 1
               })
    end

    test "fulfills active reservations on granted tiers so checkout cannot double-book",
         %{
           admin: admin,
           user: user,
           event: event
         } do
      organizer = user_fixture_unique()

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Single Seat",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: 1,
          event_id: event.id
        })

      {:ok, reservation} =
        Events.create_ticket_reservation(%{
          ticket_tier_id: tier.id,
          user_id: user.id,
          quantity: 1,
          created_by_id: organizer.id,
          status: "active"
        })

      assert {:ok, grant_order} =
               Tickets.grant_admin_tickets(admin.id, user.id, event.id, %{
                 tier.id => 1
               })

      reservation = Ysc.Repo.reload!(reservation)
      assert reservation.status == "fulfilled"
      assert reservation.ticket_order_id == grant_order.id

      grant_order = Tickets.get_ticket_order(grant_order.id)
      assert length(grant_order.tickets) == 1
      assert hd(grant_order.tickets).status == :confirmed

      assert {:error, :tier_validation_failed} =
               Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
    end

    test "cancels pending checkout orders for the recipient before granting", %{
      admin: admin,
      user: user,
      event: event,
      tier1: tier1
    } do
      assert {:ok, pending_order} =
               Tickets.create_ticket_order(user.id, event.id, %{tier1.id => 1})

      assert {:ok, grant_order} =
               Tickets.grant_admin_tickets(admin.id, user.id, event.id, %{
                 tier1.id => 1
               })

      pending_order = Tickets.get_ticket_order(pending_order.id)
      assert pending_order.status == :cancelled

      assert pending_order.cancellation_reason ==
               "Superseded by admin ticket grant"

      assert Enum.all?(pending_order.tickets, &(&1.status == :cancelled))

      grant_order = Tickets.get_ticket_order(grant_order.id)
      assert grant_order.status == :completed
      assert length(grant_order.tickets) == 1
      assert hd(grant_order.tickets).status == :confirmed
    end

    test "skip_email prevents confirmation email scheduling", %{
      admin: admin,
      user: user,
      event: event,
      tier1: tier1
    } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, _order} =
                 Tickets.grant_admin_tickets(
                   admin.id,
                   user.id,
                   event.id,
                   %{tier1.id => 1},
                   skip_email: true
                 )

        refute_enqueued(worker: YscWeb.Workers.EmailNotifier)
      end)
    end

    test "rejects donation tiers", %{
      admin: admin,
      user: user,
      tier1: tier1
    } do
      {:ok, donation_tier} =
        Events.create_ticket_tier(%{
          name: "Donation",
          type: :donation,
          price: Money.new(0, :USD),
          quantity: nil,
          event_id: tier1.event_id
        })

      assert {:error, :donation_tier_not_grantable} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 tier1.event_id,
                 %{donation_tier.id => 1}
               )
    end

    test "grants tickets for an event that also links out to Partiful", %{
      admin: admin,
      user: user
    } do
      partiful_event =
        event_fixture(%{partiful_link: "https://partiful.com/e/test"})

      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "General Admission",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: partiful_event.id
        })

      assert {:ok, order} =
               Tickets.grant_admin_tickets(
                 admin.id,
                 user.id,
                 partiful_event.id,
                 %{tier.id => 1}
               )

      assert order.event_id == partiful_event.id
      assert length(order.tickets) == 1
    end
  end

  describe "maybe_refund_unfulfilled_ticket_payment/3" do
    setup do
      stub_stripe_mock_retrieve_for_test_refunds()
    end

    test "refunds captured payments when fulfillment rejects stale amount" do
      order = ticket_order_fixture(%{status: :pending})

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_unfulfilled_ticket_#{System.unique_integer([:positive])}",
        status: "succeeded",
        amount: 3000,
        latest_charge: "ch_test_unfulfilled_ticket"
      }

      assert {:ok, %Stripe.Refund{id: refund_id}} =
               Tickets.maybe_refund_unfulfilled_ticket_payment(
                 order,
                 payment_intent,
                 :amount_mismatch
               )

      assert refund_id == "re_test_unfulfilled_ticket_#{payment_intent.id}"

      released = Tickets.get_ticket_order(order.id)
      assert released.status == :cancelled
      assert released.cancellation_reason == "Payment amount mismatch"
      assert Enum.all?(released.tickets, &(&1.status == :cancelled))

      assert {:ok, %Stripe.Refund{id: ^refund_id}} =
               Tickets.maybe_refund_unfulfilled_ticket_payment(
                 order,
                 payment_intent,
                 :amount_mismatch
               )
    end

    test "refunds captured payments when stripe_client leaked to StripeMock" do
      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      order = ticket_order_fixture(%{status: :pending})

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_unfulfilled_ticket_mock_#{System.unique_integer([:positive])}",
        status: "succeeded",
        amount: 3000,
        latest_charge: "ch_test_unfulfilled_ticket_mock"
      }

      assert {:ok, %Stripe.Refund{id: refund_id}} =
               Tickets.maybe_refund_unfulfilled_ticket_payment(
                 order,
                 payment_intent,
                 :amount_mismatch
               )

      assert refund_id == "re_test_unfulfilled_ticket_#{payment_intent.id}"
    end

    test "skips refund for non-refundable verification failures" do
      order = ticket_order_fixture(%{status: :pending})

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_skip_ticket_refund_#{System.unique_integer([:positive])}",
        status: "succeeded",
        amount: 3000,
        latest_charge: "ch_test_skip_ticket"
      }

      assert :skipped =
               Tickets.maybe_refund_unfulfilled_ticket_payment(
                 order,
                 payment_intent,
                 :payment_metadata_mismatch
               )
    end
  end

  describe "create_ticket_order/3 per-buyer tier limits (max_per_buyer)" do
    setup do
      ctx = tickets_setup()

      {:ok, member_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Member",
          type: :paid,
          price: Money.new(20, :USD),
          quantity: 50,
          member_only: true,
          event_id: ctx.event.id
        })

      {:ok, guest_tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Guest (+1)",
          type: :paid,
          price: Money.new(30, :USD),
          quantity: 50,
          max_per_buyer: 1,
          event_id: ctx.event.id
        })

      Map.merge(ctx, %{member_tier: member_tier, guest_tier: guest_tier})
    end

    defp confirm_order_tickets!(order) do
      order
      |> Ysc.Repo.preload(:tickets)
      |> Map.fetch!(:tickets)
      |> Enum.each(fn ticket ->
        ticket
        |> Ecto.Changeset.change(status: :confirmed)
        |> Ysc.Repo.update!()
      end)
    end

    test "member can buy member tickets plus one guest ticket", %{
      user: user,
      event: event,
      member_tier: member,
      guest_tier: guest
    } do
      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 member.id => 3,
                 guest.id => 1
               })
    end

    test "rejects more than the limit in a single order", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 2})
    end

    test "counts confirmed tickets already held against the limit", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{guest.id => 1})

      confirm_order_tickets!(order)

      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 1})
    end

    test "a higher limit allows topping up to it", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      {:ok, _} = Events.update_ticket_tier(guest, %{max_per_buyer: 3})

      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{guest.id => 2})

      confirm_order_tickets!(order)

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 1})

      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 2})
    end

    test "pending tickets do not consume the limit", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      %Ticket{
        id: Ecto.ULID.generate(),
        event_id: event.id,
        user_id: user.id,
        ticket_tier_id: guest.id,
        status: :pending,
        expires_at:
          DateTime.utc_now()
          |> DateTime.add(1, :day)
          |> DateTime.truncate(:second)
      }
      |> Repo.insert!()

      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 1})
    end

    test "other buyers are not affected by someone else's tickets", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      {:ok, order} =
        Tickets.create_ticket_order(user.id, event.id, %{guest.id => 1})

      confirm_order_tickets!(order)

      other = give_plan_membership(user_fixture_unique(), :family)

      assert {:ok, _order} =
               Tickets.create_ticket_order(other.id, event.id, %{guest.id => 1})
    end

    test "Finding 103: confirmed guest tickets on the same mailbox consume the member limit",
         %{
           user: user,
           event: event
         } do
      {:ok, tier} =
        Events.create_ticket_tier(%{
          name: "Public limited",
          type: :paid,
          price: Money.new(30, :USD),
          quantity: 50,
          max_per_buyer: 1,
          sale_audience: :public,
          event_id: event.id
        })

      {:ok, order} =
        Ysc.Tickets.GuestCheckout.create_order(
          %{
            email: user.email,
            first_name: "Gus",
            last_name: "Buyer"
          },
          event.id,
          %{tier.id => 1}
        )

      confirm_order_tickets!(order)

      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
    end

    test "tiers without a limit are never restricted", %{
      user: user,
      event: event,
      member_tier: member
    } do
      assert {:ok, _order} =
               Tickets.create_ticket_order(user.id, event.id, %{member.id => 5})
    end

    test "bypass_guards does not skip the per-buyer limit", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 2},
                 bypass_guards: true
               )
    end

    test "preloaded tiers still enforce the limit", %{
      user: user,
      event: event,
      guest_tier: guest
    } do
      assert {:error, :tier_purchase_limit_exceeded} =
               Tickets.create_ticket_order(user.id, event.id, %{guest.id => 2},
                 tiers: [guest]
               )
    end
  end

  describe "ci_query_explain_* query builders" do
    test "ci_query_explain_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} = Tickets.ci_query_explain_query()
    end

    test "ci_query_explain_order_tickets_for_refund_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_order_tickets_for_refund_query()
    end

    test "ci_query_explain_list_tickets_for_admin_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_list_tickets_for_admin_query()
    end

    test "ci_query_explain_list_orders_for_event_refund_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_list_orders_for_event_refund_query()
    end

    test "ci_query_explain_list_user_tickets_for_event_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_list_user_tickets_for_event_query()
    end

    test "ci_query_explain_list_user_event_tickets_for_page_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_list_user_event_tickets_for_page_query()
    end

    test "ci_query_explain_ticket_order_for_checkout_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_ticket_order_for_checkout_query()
    end

    test "ci_query_explain_ticket_order_for_confirmation_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_ticket_order_for_confirmation_query()
    end

    test "ci_query_explain_guest_ticket_order_for_confirmation_query/0 builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_guest_ticket_order_for_confirmation_query()
    end

    test "owned_tickets_by_tier_query is exposed" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_owned_tickets_by_tier_query()
    end

    test "owned_tickets_by_tier compares guest_email with equality" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Tickets.ci_query_explain_owned_tickets_by_tier_query()
        )

      refute sql =~ "regexp_replace"
      refute sql =~ "split_part"
      assert sql =~ "guest_email"
    end
  end

  describe "get_completed_ticket_order_by_payment_id/1" do
    test "returns the completed order paid by that payment" do
      order = ticket_order_fixture(%{status: :completed})
      payment = LedgersFixtures.payment_fixture(%{user_id: order.user_id})

      order
      |> Ecto.Changeset.change(payment_id: payment.id)
      |> Ysc.Repo.update!()

      assert %TicketOrder{id: id} =
               Tickets.get_completed_ticket_order_by_payment_id(payment.id)

      assert id == order.id
    end

    test "ignores orders that are not completed" do
      order = ticket_order_fixture(%{status: :pending})
      payment = LedgersFixtures.payment_fixture(%{user_id: order.user_id})

      order
      |> Ecto.Changeset.change(payment_id: payment.id)
      |> Ysc.Repo.update!()

      assert Tickets.get_completed_ticket_order_by_payment_id(payment.id) == nil
    end

    test "returns nil when no order is linked to the payment" do
      assert Tickets.get_completed_ticket_order_by_payment_id(
               Ecto.ULID.generate()
             ) == nil
    end
  end

  describe "list_cancelled_tickets_for_order/1" do
    test "returns only the order's cancelled tickets, with their tiers" do
      event = event_fixture()
      tier = ticket_tier_fixture(%{event_id: event.id})

      order =
        ticket_order_fixture(%{
          event: event,
          tier: tier,
          ticket_selections: %{tier.id => 3},
          status: :completed
        })

      tickets =
        Ysc.Repo.all(from t in Ticket, where: t.ticket_order_id == ^order.id)

      assert length(tickets) == 3

      [cancelled | rest] = tickets

      cancelled
      |> Ecto.Changeset.change(status: :cancelled)
      |> Ysc.Repo.update!()

      assert [%Ticket{id: id} = listed] =
               Tickets.list_cancelled_tickets_for_order(order.id)

      assert id == cancelled.id
      assert Ecto.assoc_loaded?(listed.ticket_tier)
      assert listed.ticket_tier.id == tier.id
      assert listed.ticket_tier.name == tier.name
      assert listed.ticket_tier.description == nil
      refute Enum.any?(rest, &(&1.id == id))
    end

    test "omits unused ticket-tier columns" do
      event = event_fixture()

      {:ok, tier} =
        Events.update_ticket_tier(
          ticket_tier_fixture(%{event_id: event.id}),
          %{description: "toast copy confirmation must not load"}
        )

      order =
        ticket_order_fixture(%{
          event: event,
          tier: tier,
          ticket_selections: %{tier.id => 1},
          status: :completed
        })

      from(t in Ticket, where: t.ticket_order_id == ^order.id)
      |> Repo.all()
      |> Enum.each(fn ticket ->
        ticket
        |> Ecto.Changeset.change(status: :cancelled)
        |> Repo.update!()
      end)

      {_listed, description_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Tickets.list_cancelled_tickets_for_order(order.id) end,
          pattern: ~r/description/i,
          caller_pids: [self()]
        )

      assert description_cols == 0
    end

    test "is empty when nothing was cancelled or the order is unknown" do
      order = ticket_order_fixture(%{status: :completed})

      assert Tickets.list_cancelled_tickets_for_order(order.id) == []

      assert Tickets.list_cancelled_tickets_for_order(Ecto.ULID.generate()) ==
               []
    end
  end

  describe "ci_query_explain_cancelled_tickets_for_order_query/0" do
    test "builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_cancelled_tickets_for_order_query()
    end
  end

  describe "ci_query_explain_tickets_confirmed_stats_query/0" do
    test "builds an Ecto.Query" do
      assert %Ecto.Query{} =
               Tickets.ci_query_explain_tickets_confirmed_stats_query()
    end
  end
end
