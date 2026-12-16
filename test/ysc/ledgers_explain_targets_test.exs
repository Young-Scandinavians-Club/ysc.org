defmodule Ysc.LedgersExplainTargetsTest do
  @moduledoc """
  The query-EXPLAIN CI job runs every `ci_query_explain_*` target on
  `Ysc.Ledgers`. Each must be a query PostgreSQL can plan: a ULID passed
  against a column Ecto has no type for (a schemaless join) raises instead.
  """
  use Ysc.DataCase, async: true

  @targets for {name, 0} <- Ysc.Ledgers.__info__(:functions),
               String.starts_with?(Atom.to_string(name), "ci_query_explain"),
               do: name

  test "there are explain targets to check" do
    assert :ci_query_explain_query in @targets
    assert length(@targets) > 10
  end

  for target <- @targets do
    test "Ysc.Ledgers.#{target}/0 returns a query PostgreSQL can plan" do
      query = apply(Ysc.Ledgers, unquote(target), [])

      assert %Ecto.Query{} = query
      assert is_binary(Ecto.Adapters.SQL.explain(Ysc.Repo, :all, query))
    end
  end
end
