defmodule Ysc.Repo.Migrations.AddPaymentsQuickbooksIncomeAccountIndex do
  @moduledoc """
  Speeds donation-fund lookups that filter payments by QuickBooks account.

  `TahoeKitchenFund.progress/0` runs on every Tahoe booking page. It (and
  sauna-tile donation lookups) filter `payments` on
  `metadata->>'quickbooks_income_account'`. Without an expression index that
  is a sequential scan of the whole ledger.
  """
  use Ecto.Migration

  def change do
    execute """
            CREATE INDEX payments_quickbooks_income_account_index
            ON payments ((metadata->>'quickbooks_income_account'))
            WHERE metadata ? 'quickbooks_income_account'
            """,
            "DROP INDEX payments_quickbooks_income_account_index"
  end
end
