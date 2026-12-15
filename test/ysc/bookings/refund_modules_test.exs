defmodule Ysc.Bookings.RefundModulesTest do
  @moduledoc """
  Refund policies and pending refunds live in their own modules; `Ysc.Bookings`
  keeps its public API as delegates. Behavior is covered through the facade in
  `Ysc.BookingsTest`; this checks the modules and the facade agree.
  """
  use Ysc.DataCase, async: false

  alias Ysc.Bookings
  alias Ysc.Bookings.{PendingRefunds, RefundPolicies}

  describe "RefundPolicies" do
    test "create, get, list, update and delete work through the module and the facade" do
      attrs = %{
        property: :clear_lake,
        booking_mode: :day,
        is_active: false,
        name: "Delegation Policy #{System.unique_integer()}"
      }

      assert {:ok, policy} = RefundPolicies.create_refund_policy(attrs)

      assert Bookings.get_refund_policy!(policy.id) ==
               RefundPolicies.get_refund_policy!(policy.id)

      assert policy.id in Enum.map(Bookings.list_refund_policies(), & &1.id)

      assert {:ok, updated} =
               Bookings.update_refund_policy(policy, %{name: "Renamed"})

      assert RefundPolicies.get_refund_policy!(policy.id).name == updated.name

      assert {:ok, _} = RefundPolicies.delete_refund_policy(updated)

      assert_raise Ecto.NoResultsError, fn ->
        Bookings.get_refund_policy!(policy.id)
      end
    end

    test "an invalid policy returns an error changeset" do
      assert {:error, %Ecto.Changeset{}} =
               RefundPolicies.create_refund_policy(%{})
    end

    test "rules can be created, listed and deleted" do
      {:ok, policy} =
        RefundPolicies.create_refund_policy(%{
          property: :clear_lake,
          booking_mode: :day,
          is_active: false,
          name: "Rules Policy #{System.unique_integer()}"
        })

      assert {:ok, rule} =
               Bookings.create_refund_policy_rule(%{
                 refund_policy_id: policy.id,
                 days_before_checkin: 7,
                 refund_percentage: Decimal.new("50")
               })

      assert rule.id in Enum.map(
               RefundPolicies.list_refund_policy_rules(policy.id),
               & &1.id
             )

      assert {:ok, _} = Bookings.delete_refund_policy_rule(rule)
      assert RefundPolicies.list_refund_policy_rules(policy.id) == []
    end
  end

  describe "PendingRefunds" do
    test "the facade and the module agree when nothing is pending" do
      assert Bookings.list_pending_refunds() ==
               PendingRefunds.list_pending_refunds()

      assert Bookings.list_pending_refunds_for_admin(:tahoe) ==
               PendingRefunds.list_pending_refunds_for_admin(:tahoe)
    end

    test "get_pending_refund!/1 raises for an unknown id" do
      assert_raise Ecto.NoResultsError, fn ->
        PendingRefunds.get_pending_refund!(Ecto.ULID.generate())
      end
    end
  end
end
