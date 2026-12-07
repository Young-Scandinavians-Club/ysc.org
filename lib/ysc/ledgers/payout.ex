defmodule Ysc.Ledgers.Payout do
  @moduledoc """
  Payout schema and changesets.

  Defines the Payout database schema for tracking Stripe payouts
  and linking them to payments and refunds.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  schema "payouts" do
    field :stripe_payout_id, :string
    field :amount, Money.Ecto.Composite.Type, default_currency: :USD
    field :fee_total, Money.Ecto.Composite.Type, default_currency: :USD

    # Net of Stripe `payout_minimum_balance_hold` / `payout_minimum_balance_release`
    # balance transactions in this payout. Negative when Stripe withholds funds as
    # a minimum-balance reserve this cycle, positive when it releases a previously
    # withheld reserve. Reconciliation adds this to (payments - refunds - fees) to
    # arrive at the amount actually wired to the bank.
    field :reserve_adjustment, Money.Ecto.Composite.Type, default_currency: :USD

    # When the payout's Stripe balance transactions were last fetched and
    # linked. nil until linking succeeds; QuickBooks sync won't create a
    # deposit before then. Set by Ledgers.mark_payout_linked/1, not cast.
    field :linked_at, :utc_datetime

    field :currency, :string
    field :status, :string
    field :arrival_date, :utc_datetime
    field :description, :string
    field :metadata, :map

    # QuickBooks sync fields
    field :quickbooks_deposit_id, :string
    # "deposit" (default) or "journal_entry" - which kind of QuickBooks
    # transaction quickbooks_deposit_id actually points to. Negative-amount
    # payouts sync as a JournalEntry since a Deposit can't represent a
    # withdrawal.
    field :quickbooks_transaction_type, :string
    field :quickbooks_sync_status, :string
    field :quickbooks_sync_error, :map
    field :quickbooks_response, :map
    field :quickbooks_synced_at, :utc_datetime
    field :quickbooks_last_sync_attempt_at, :utc_datetime

    # Link to the payment record created for this payout in the ledger
    belongs_to :payment, Ysc.Ledgers.Payment,
      foreign_key: :payment_id,
      references: :id

    # Many-to-many relationships with payments and refunds
    many_to_many :payments, Ysc.Ledgers.Payment,
      join_through: "payout_payments",
      join_keys: [payout_id: :id, payment_id: :id]

    many_to_many :refunds, Ysc.Ledgers.Refund,
      join_through: "payout_refunds",
      join_keys: [payout_id: :id, refund_id: :id]

    timestamps()
  end

  def changeset(payout, attrs \\ %{}) do
    payout
    |> cast(attrs, [
      :stripe_payout_id,
      :amount,
      :fee_total,
      :reserve_adjustment,
      :currency,
      :status,
      :arrival_date,
      :description,
      :metadata,
      :payment_id,
      :quickbooks_deposit_id,
      :quickbooks_sync_status,
      :quickbooks_sync_error,
      :quickbooks_response,
      :quickbooks_synced_at,
      :quickbooks_last_sync_attempt_at
    ])
    |> validate_required([:stripe_payout_id, :amount, :currency, :status])
    |> validate_length(:stripe_payout_id, max: 255)
    |> validate_length(:description, max: 1000)
    |> unique_constraint(:stripe_payout_id)
  end
end
