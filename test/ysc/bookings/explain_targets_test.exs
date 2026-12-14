defmodule Ysc.Bookings.ExplainTargetsTest do
  @moduledoc """
  The query-EXPLAIN CI job discovers `ci_query_explain_query/0` on each
  `lib/ysc` module with Ecto queries. These modules were split out of
  `Ysc.Bookings`; check each target is a plain query PostgreSQL can plan.
  """
  use Ysc.DataCase, async: true

  @modules [
    Ysc.Bookings.Blackouts,
    Ysc.Bookings.DoorCodes,
    Ysc.Bookings.PendingRefunds,
    Ysc.Bookings.PricingRules,
    Ysc.Bookings.RefundPolicies,
    Ysc.Bookings.Rooms,
    Ysc.Bookings.Seasons
  ]

  for module <- @modules do
    test "#{inspect(module)}.ci_query_explain_query/0 returns a query PostgreSQL can plan" do
      query = unquote(module).ci_query_explain_query()

      assert %Ecto.Query{} = query
      assert is_binary(Ecto.Adapters.SQL.explain(Ysc.Repo, :all, query))
    end
  end
end
