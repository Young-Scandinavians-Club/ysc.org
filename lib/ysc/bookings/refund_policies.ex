defmodule Ysc.Bookings.RefundPolicies do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.RefundPolicy
  alias Ysc.Bookings.RefundPolicyRule

  ## Refund Policies

  @doc """
  Lists all refund policies, optionally filtered by property and booking mode.
  """
  def list_refund_policies(property \\ nil, booking_mode \\ nil) do
    query =
      from rp in RefundPolicy,
        order_by: [asc: rp.property, asc: rp.booking_mode]

    query =
      if property do
        from rp in query, where: rp.property == ^property
      else
        query
      end

    query =
      if booking_mode do
        from rp in query, where: rp.booking_mode == ^booking_mode
      else
        query
      end

    # Preload rules with ordering in a single query to avoid N+1
    policies =
      query
      |> Repo.all()
      |> Repo.preload(
        rules:
          from(r in RefundPolicyRule,
            order_by: [desc: r.days_before_checkin, asc: r.priority]
          )
      )

    policies
  end

  @doc """
  Gets a single refund policy.
  """
  def get_refund_policy!(id) do
    Repo.get!(RefundPolicy, id)
    |> Repo.preload(:rules)
  end

  @doc """
  Gets the active refund policy for a property and booking mode.
  Returns nil if no active policy exists.

  Uses cache for improved performance.
  """
  def get_active_refund_policy(property, booking_mode) do
    alias Ysc.Bookings.RefundPolicyCache
    RefundPolicyCache.get_active(property, booking_mode)
  end

  @doc """
  Gets the active refund policy directly from the database, bypassing cache.
  Useful for seed scripts and migrations where the cache may not be initialized.
  """
  def get_active_refund_policy_db(property, booking_mode) do
    import Ecto.Query
    alias Ysc.Bookings.{RefundPolicy, RefundPolicyRule}

    policy =
      from(rp in RefundPolicy,
        where: rp.property == ^property,
        where: rp.booking_mode == ^booking_mode,
        where: rp.is_active == true,
        order_by: [desc: rp.inserted_at, desc: rp.id],
        limit: 1
      )
      |> Repo.one()

    if policy do
      # Load rules ordered by days_before_checkin descending
      rules =
        from(r in RefundPolicyRule,
          where: r.refund_policy_id == ^policy.id
        )
        |> RefundPolicyRule.ordered_by_days()
        |> Repo.all()

      %{policy | rules: rules}
    else
      nil
    end
  end

  @doc """
  Creates a refund policy.
  """
  def create_refund_policy(attrs \\ %{}) do
    result =
      %RefundPolicy{}
      |> RefundPolicy.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Creates a refund policy (bang version).
  """
  def create_refund_policy!(attrs \\ %{}) do
    result =
      %RefundPolicy{}
      |> RefundPolicy.changeset(attrs)
      |> Repo.insert!()

    # Invalidate refund policy cache
    Ysc.Bookings.RefundPolicyCache.invalidate()
    result
  end

  @doc """
  Updates a refund policy.
  """
  def update_refund_policy(%RefundPolicy{} = refund_policy, attrs) do
    result =
      refund_policy
      |> RefundPolicy.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a refund policy.
  """
  def delete_refund_policy(%RefundPolicy{} = refund_policy) do
    result = Repo.delete(refund_policy)

    case result do
      {:ok, _refund_policy} ->
        # Invalidate refund policy cache
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  ## Refund Policy Rules

  @doc """
  Lists all rules for a refund policy, ordered by days_before_checkin descending.
  """
  def list_refund_policy_rules(refund_policy_id) do
    from(r in RefundPolicyRule,
      where: r.refund_policy_id == ^refund_policy_id
    )
    |> RefundPolicyRule.ordered_by_days()
    |> Repo.all()
  end

  @doc """
  Gets a single refund policy rule.
  """
  def get_refund_policy_rule!(id) do
    Repo.get!(RefundPolicyRule, id)
  end

  @doc """
  Creates a refund policy rule.
  """
  def create_refund_policy_rule(attrs \\ %{}) do
    result =
      %RefundPolicyRule{}
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Creates a refund policy rule (bang version).
  """
  def create_refund_policy_rule!(attrs \\ %{}) do
    result =
      %RefundPolicyRule{}
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.insert!()

    # Invalidate refund policy cache (rules are part of the policy)
    Ysc.Bookings.RefundPolicyCache.invalidate()
    result
  end

  @doc """
  Updates a refund policy rule.
  """
  def update_refund_policy_rule(%RefundPolicyRule{} = refund_policy_rule, attrs) do
    result =
      refund_policy_rule
      |> RefundPolicyRule.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a refund policy rule.
  """
  def delete_refund_policy_rule(%RefundPolicyRule{} = refund_policy_rule) do
    result = Repo.delete(refund_policy_rule)

    case result do
      {:ok, _refund_policy_rule} ->
        # Invalidate refund policy cache (rules are part of the policy)
        Ysc.Bookings.RefundPolicyCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc false
  def ci_query_explain_query do
    from(rp in RefundPolicy,
      where: rp.property == :tahoe,
      where: rp.booking_mode == :buyout,
      where: rp.is_active == true,
      order_by: [desc: rp.inserted_at, desc: rp.id],
      limit: 1
    )
  end
end
