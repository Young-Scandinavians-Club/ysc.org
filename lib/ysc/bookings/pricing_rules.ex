defmodule Ysc.Bookings.PricingRules do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.PricingRule

  ## Pricing Rules

  @doc """
  Lists all pricing rules, with preloaded associations.

  Optionally filters by `property` so admin views can load only the active
  property's rules instead of fetching every rule and filtering in memory.
  """
  def list_pricing_rules(property \\ nil) do
    query =
      from(pr in PricingRule,
        order_by: [asc: pr.property, asc: pr.booking_mode, asc: pr.price_unit],
        preload: [:room, :room_category, :season]
      )

    query =
      if property do
        from pr in query, where: pr.property == ^property
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Gets a single pricing rule.
  """
  def get_pricing_rule!(id) do
    Repo.get!(PricingRule, id)
    |> Repo.preload([:room, :room_category, :season])
  end

  @doc """
  Creates a pricing rule.
  """
  def create_pricing_rule(attrs \\ %{}) do
    result =
      %PricingRule{}
      |> PricingRule.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Updates a pricing rule.
  """
  def update_pricing_rule(%PricingRule{} = pricing_rule, attrs) do
    result =
      pricing_rule
      |> PricingRule.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc """
  Deletes a pricing rule.
  """
  def delete_pricing_rule(%PricingRule{} = pricing_rule) do
    result = Repo.delete(pricing_rule)

    case result do
      {:ok, _pricing_rule} ->
        # Invalidate pricing rule cache
        Ysc.Bookings.PricingRuleCache.invalidate()
        result

      _ ->
        result
    end
  end

  @doc false
  def ci_query_explain_query do
    from(r in PricingRule, where: r.property == :tahoe, limit: 50)
  end
end
