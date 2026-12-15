defmodule QueryConsole.Repo.Migrations.UpgradeLotusTablesToV7 do
  use Ecto.Migration

  # Lotus 2.0 adds migration V7: `owner_id` and `tenant_id` on queries and
  # dashboards, names unique per tenant, and the schedule tables. Fresh
  # databases that ran CreateLotusTables before this file already sit at V6, so
  # `Lotus.Migrations.up()` is a no-op for anything already at V7.
  def up, do: Lotus.Migrations.up()
  def down, do: Lotus.Migrations.down(version: 6)
end
