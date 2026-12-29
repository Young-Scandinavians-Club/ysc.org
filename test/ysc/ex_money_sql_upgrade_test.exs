defmodule Ysc.ExMoneySqlUpgradeTest do
  @moduledoc """
  Guards staying on ex_money_sql 1.12 / ex_money 5.x.

  Dependabot #2158 bumped to 2.2.0, which pulls ex_money 6.6.0 (Localize
  instead of Cldr). That fails `mix compile` on module attributes like
  `Money.new(:USD, "0.30")` because Localize.Locale.Loader is not started,
  and `Money.Ecto.Composite.Type.equal?/2` raises on a nil amount during
  changeset cast. Do not bump until `Ysc.Cldr` /
  `config :ex_money, default_cldr_backend` is migrated.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)

  test "locks ex_money_sql 1.12.0 and ex_money 5.24.2" do
    lock = File.read!(@mix_lock)
    assert lock =~ ~s|"ex_money_sql": {:hex, :ex_money_sql, "1.12.0"|
    refute lock =~ ~s|"ex_money_sql": {:hex, :ex_money_sql, "2.2.0"|
    assert lock =~ ~s|"ex_money": {:hex, :ex_money, "5.24.2"|
    refute lock =~ ~s|"ex_money": {:hex, :ex_money, "6.6.0"|
    refute lock =~ ~s|"localize": {:hex, :localize,|
  end

  test "mix.exs stays on the 1.12 floor" do
    mix_exs = File.read!(@mix_exs)
    assert mix_exs =~ ~s({:ex_money_sql, "~> 1.12"})
    refute mix_exs =~ ~s({:ex_money_sql, "~> 2.2"})
  end
end
