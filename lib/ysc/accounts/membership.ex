defmodule Ysc.Accounts.Membership do
  @moduledoc """
  The single home for interpreting a membership.

  A "membership" is either a lifetime map (`%{type: :lifetime, ...}`), a
  `Ysc.Subscriptions.Subscription`, or `nil`. This module answers questions
  about one: whether it is active, which plan it is, when it renews, and which
  membership type applies to a user for booking limits.

  Resolving *which* membership a user holds (including inheritance by linked
  sub-accounts) is `Ysc.Accounts.MembershipCache.get_active_membership/1`'s job
  (cached) or `Ysc.Accounts.has_active_membership?/1` (uncached boolean). Both
  read plan data through here.

  Everything in this module is domain logic and must not depend on `YscWeb`.
  `YscWeb.UserAuth` keeps thin delegates for its public API.
  """

  alias Ysc.Accounts
  alias Ysc.Repo
  alias Ysc.Subscriptions
  alias Ysc.Subscriptions.Subscription

  @doc """
  The configured membership plans (`:membership_plans` application env).
  """
  def plans, do: Application.get_env(:ysc, :membership_plans, [])

  @doc """
  The configured plan whose Stripe price id is `stripe_price_id`, or `nil`.
  """
  def plan_for_price_id(stripe_price_id) do
    Enum.find(plans(), &(&1.stripe_price_id == stripe_price_id))
  end

  @doc """
  Whether a membership is currently active.

  Lifetime memberships are always active; subscriptions must be
  `Ysc.Subscriptions.valid?/1`.
  """
  def active?(nil), do: false
  def active?(%{type: :lifetime}), do: true

  def active?(%Subscription{} = subscription),
    do: Subscriptions.valid?(subscription)

  def active?(_), do: false

  @doc """
  The plan id of a membership: `:lifetime`, a configured plan id such as
  `:single` or `:family`, or `nil` when it cannot be determined (no
  membership, or a subscription whose price id is not a configured plan).
  """
  def plan_type(nil), do: nil
  def plan_type(%{type: :lifetime}), do: :lifetime

  def plan_type(%Subscription{} = subscription) do
    subscription = Repo.preload(subscription, :subscription_items)

    case subscription.subscription_items do
      [item | _] ->
        case plan_for_price_id(item.stripe_price_id) do
          %{id: plan_id} when not is_nil(plan_id) -> plan_id
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def plan_type(%{plan: %{id: plan_id}}) when not is_nil(plan_id),
    do: plan_id

  def plan_type(_), do: nil

  @doc """
  The renewal date of a membership, or `nil` (lifetime memberships never
  renew).
  """
  def renewal_date(nil), do: nil
  def renewal_date(%{type: :lifetime}), do: nil

  def renewal_date(%Subscription{} = subscription),
    do: subscription.current_period_end

  def renewal_date(%{renewal_date: renewal_date}) when not is_nil(renewal_date),
    do: renewal_date

  def renewal_date(_), do: nil

  @doc """
  The membership type that governs booking limits for `user`: `:lifetime`,
  the plan id of the user's first valid subscription, or `:none`.

  This looks only at `user` itself (no sub-account inheritance); callers that
  care about family groups pass the primary user. Uncached. A valid
  subscription whose price id is not a configured plan yields `:none`.
  """
  def booking_type(user) do
    if Accounts.has_lifetime_membership?(user) do
      :lifetime
    else
      user
      |> loaded_subscriptions()
      |> Enum.filter(&Subscriptions.valid?/1)
      |> case do
        [] -> :none
        [subscription | _] -> plan_type(subscription) || :none
      end
    end
  end

  defp loaded_subscriptions(user) do
    case user.subscriptions do
      %Ecto.Association.NotLoaded{} -> Subscriptions.list_subscriptions(user)
      subscriptions when is_list(subscriptions) -> subscriptions
      _ -> []
    end
  end
end
