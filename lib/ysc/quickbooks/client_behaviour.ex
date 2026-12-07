defmodule Ysc.Quickbooks.ClientBehaviour do
  @moduledoc """
  Behaviour for QuickBooks API client to enable testing with mocks.
  """

  @doc """
  Creates a SalesReceipt in QuickBooks.
  """
  @callback create_sales_receipt(map()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback create_sales_receipt(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Creates a Deposit in QuickBooks.
  """
  @callback create_deposit(map()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback create_deposit(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Creates a JournalEntry in QuickBooks. Used for payouts that a Deposit can't
  represent (e.g. a negative-amount payout, which is a bank withdrawal, not
  a deposit).
  """
  @callback create_journal_entry(map()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback create_journal_entry(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Fetches a Deposit by ID from QuickBooks.
  """
  @callback get_deposit_by_id(String.t()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Sparse-updates an existing Deposit's Line array in QuickBooks, adding the
  given line items to whatever lines it already has. Reads the deposit first
  to get its current SyncToken and Line array, so callers only need to pass
  the new lines to append. `opts` may carry `:line_amount_adjustments`
  (`%{line_id => Decimal delta}`) to resize existing lines in the same update.
  """
  @callback update_deposit(String.t(), [map()]) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback update_deposit(String.t(), [map()], keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Creates a Customer in QuickBooks.
  """
  @callback create_customer(map()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback create_customer(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Creates a RefundReceipt in QuickBooks.
  """
  @callback create_refund_receipt(map()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @callback create_refund_receipt(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Gets or creates an item in QuickBooks.
  """
  @callback get_or_create_item(String.t()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @callback get_or_create_item(String.t(), keyword()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Fetches an Item by ID from QuickBooks.
  """
  @callback get_item_by_id(String.t()) :: {:ok, map()} | {:error, atom()}

  @doc """
  Updates an existing Item's income account in QuickBooks.
  """
  @callback update_item_income_account(String.t(), map()) ::
              {:ok, map()} | {:error, atom()}

  @doc """
  Queries for an account by name in QuickBooks.
  """
  @callback query_account_by_name(String.t()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Creates an account in QuickBooks.
  """
  @callback create_account(String.t(), keyword()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Queries for a class by name in QuickBooks.
  """
  @callback query_class_by_name(String.t()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Queries for a vendor by display name in QuickBooks.
  """
  @callback query_vendor_by_display_name(String.t()) ::
              {:ok, String.t()} | {:error, atom()}

  @callback query_vendor_by_display_name(String.t(), keyword()) ::
              {:ok, String.t()} | {:error, atom()}

  @doc """
  Creates a vendor in QuickBooks.
  """
  @callback create_vendor(map()) :: {:ok, map()} | {:error, atom() | String.t()}

  @callback create_vendor(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Gets or creates a vendor in QuickBooks.
  """
  @callback get_or_create_vendor(String.t(), map()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Creates a bill in QuickBooks.
  """
  @callback create_bill(map()) :: {:ok, map()} | {:error, atom() | String.t()}

  @callback create_bill(map(), keyword()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Uploads an attachment to QuickBooks.
  """
  @callback upload_attachment(String.t(), String.t(), String.t()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @callback upload_attachment(String.t(), String.t(), String.t(), keyword()) ::
              {:ok, String.t()} | {:error, atom() | String.t()}

  @doc """
  Links an attachment to a bill in QuickBooks.
  """
  @callback link_attachment_to_bill(String.t(), String.t()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Gets a BillPayment by ID from QuickBooks.
  """
  @callback get_bill_payment(String.t()) ::
              {:ok, map()} | {:error, atom() | String.t()}

  @doc """
  Gets a Bill by ID from QuickBooks.
  """
  @callback get_bill(String.t()) ::
              {:ok, map()} | {:error, atom() | String.t()}
end
