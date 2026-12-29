defmodule Ysc.Ledgers do
  @moduledoc """
  The Ledgers context for managing double-entry accounting.

  This module provides utilities for:
  - Creating and managing ledger accounts
  - Processing payments with double-entry bookkeeping
  - Handling refunds and credits
  - Tracking Stripe fees
  - Managing subscription, event, and booking payments
  """

  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.ReportingPeriods
  alias Ysc.Bookings.PropertyDisplay
  alias Ysc.Bookings.{Booking, Room}
  alias Ysc.Events.{Event, Ticket, TicketTier}
  alias Ysc.Payments.PaymentMethod
  alias Ysc.Subscriptions.{Subscription, SubscriptionItem}
  alias Ysc.Tickets.Display, as: TicketDisplay
  alias Ysc.Tickets.TicketOrder

  alias Ysc.Ledgers.{
    LedgerAccount,
    LedgerEntry,
    LedgerTransaction,
    Payment,
    Refund,
    Payout
  }

  @payment_tab_filters [
    :all,
    :tahoe,
    :clear_lake,
    :events,
    :donations,
    :membership,
    :merch
  ]

  # Payment detail modal + refund emails need identity, amount, Stripe id,
  # and QuickBooks status. Skip `quickbooks_response` JSON and the Stripe
  # payment-method `payload` blob — neither surface renders them.
  @admin_payment_detail_fields [
    :id,
    :reference_id,
    :external_provider,
    :external_payment_id,
    :amount,
    :status,
    :payment_date,
    :user_id,
    :quickbooks_sales_receipt_id,
    :quickbooks_sync_status,
    :quickbooks_sync_error,
    :quickbooks_synced_at,
    :quickbooks_last_sync_attempt_at,
    :inserted_at,
    :updated_at
  ]
  # Overview table: identity, amount, status, date. Skip QuickBooks JSON
  # (`quickbooks_response`) and Stripe ids the rows never render.
  @admin_payment_list_fields [
    :id,
    :reference_id,
    :amount,
    :status,
    :payment_date,
    :user_id
  ]
  @admin_payment_type_entry_fields [
    :id,
    :payment_id,
    :related_entity_type,
    :related_entity_id,
    :account_id
  ]
  @admin_ledger_list_payment_fields [:id, :reference_id]
  @admin_ledger_list_refund_fields [:id, :reference_id]
  @related_booking_fields [
    :id,
    :reference_id,
    :property,
    :status,
    :checkin_date,
    :checkout_date
  ]
  @related_ticket_fields [:id]
  @admin_refund_list_fields [
    :id,
    :reference_id,
    :amount,
    :reason,
    :status,
    :payment_id,
    :quickbooks_sync_status,
    :quickbooks_sync_error,
    :inserted_at
  ]
  # Admin booking-detail payments: identity, amount, Stripe/QB ids the
  # sidebar renders, plus `external_provider` so Process Refund can call
  # `Refunds.issue/3` without a second load. Skip `quickbooks_response`
  # JSON, `metadata`, and unused user / payment_method preloads.
  @booking_detail_payment_fields [
    :id,
    :reference_id,
    :external_provider,
    :external_payment_id,
    :amount,
    :status,
    :payment_date,
    :quickbooks_sales_receipt_id
  ]
  # Admin booking-detail refunds: identity, amount, reason, Stripe/QB ids.
  # Skip `quickbooks_response` JSON and unused payment / user preloads.
  @booking_detail_refund_fields [
    :id,
    :reference_id,
    :external_refund_id,
    :amount,
    :reason,
    :status,
    :payment_id,
    :quickbooks_sales_receipt_id,
    :inserted_at
  ]
  @admin_ledger_account_fields [:id, :name, :account_type]
  @admin_payout_list_fields [:id, :payment_id, :stripe_payout_id]
  # Treasurer payout modal: identity, amounts, arrival, QuickBooks status.
  # Skip `quickbooks_response` JSON and Stripe metadata the modal never shows.
  @admin_payout_detail_fields [
    :id,
    :stripe_payout_id,
    :amount,
    :fee_total,
    :reserve_adjustment,
    :status,
    :arrival_date,
    :inserted_at,
    :payment_id,
    :quickbooks_deposit_id,
    :quickbooks_transaction_type,
    :quickbooks_sync_status,
    :quickbooks_sync_error,
    :quickbooks_synced_at,
    :quickbooks_last_sync_attempt_at
  ]
  @admin_payout_payment_fields [
    :id,
    :reference_id,
    :amount,
    :status,
    :payment_date,
    :user_id,
    :quickbooks_sync_status,
    :quickbooks_sync_error
  ]
  @admin_payout_refund_fields [
    :id,
    :reference_id,
    :amount,
    :reason,
    :status,
    :inserted_at,
    :user_id,
    :payment_id,
    :quickbooks_sync_status,
    :quickbooks_sync_error
  ]
  @admin_subscription_list_fields [:id]

  @admin_subscription_item_list_fields [
    :id,
    :subscription_id,
    :stripe_price_id
  ]

  # Member payment-history display fields. Omits event body HTML, Stripe
  # payment-method `payload` JSON, unused room categories, unused ledger
  # account rows, and ticket-tier descriptions — the settings tab only
  # renders titles, tier names, room names, and plan labels.
  @history_event_fields [:id, :title]
  @history_ticket_order_fields [
    :id,
    :status,
    :reference_id,
    :payment_id,
    :event_id,
    :inserted_at
  ]
  # Guest orders have no account, so the payment detail modal shows the buyer
  # from these columns instead of the payment's user.
  @related_ticket_order_fields @history_ticket_order_fields ++
                                 [
                                   :user_id,
                                   :guest_email,
                                   :guest_first_name,
                                   :guest_last_name
                                 ]
  @guest_buyer_fields [
    :id,
    :payment_id,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name
  ]
  @history_ticket_fields [:id, :status, :ticket_tier_id, :ticket_order_id]
  @history_ticket_tier_fields [:id, :name]
  @history_booking_fields [
    :id,
    :property,
    :status,
    :reference_id,
    :checkin_date,
    :checkout_date,
    :guests_count
  ]
  @history_room_fields [:id, :name]
  @history_subscription_fields [:id]
  @history_subscription_item_fields [
    :id,
    :subscription_id,
    :stripe_price_id
  ]
  @history_payment_method_fields [
    :id,
    :last_four,
    :display_brand,
    :type,
    :provider_type,
    :is_default
  ]
  @history_revenue_entry_fields [
    :id,
    :payment_id,
    :related_entity_type,
    :related_entity_id,
    :description
  ]

  @admin_dashboard_revenue_account_names [
    "membership_revenue",
    "event_revenue",
    "tahoe_booking_revenue",
    "clear_lake_booking_revenue",
    "donation_revenue",
    "merch_revenue",
    "merch_shipping_revenue"
  ]

  alias YscWeb.Workers.{
    QuickbooksSyncPaymentWorker,
    QuickbooksSyncRefundWorker
  }

  # Basic account names for the system
  # Format: {name, account_type, normal_balance, description}
  # Assets and Expenses are debit-normal
  # Liabilities, Revenue, and Equity are credit-normal
  # Only accounts that are actually used in the codebase
  @basic_accounts [
    # Asset accounts (debit-normal)
    {"cash", "asset", "debit", "Cash account for holding funds"},
    {"stripe_account", "asset", "debit", "Stripe account balance"},
    {"accounts_receivable", "asset", "debit",
     "Outstanding payments from customers"},

    # Revenue accounts (credit-normal)
    {"membership_revenue", "revenue", "credit",
     "Revenue from membership subscriptions"},
    {"event_revenue", "revenue", "credit", "Revenue from event registrations"},
    {"tahoe_booking_revenue", "revenue", "credit",
     "Revenue from Tahoe cabin bookings"},
    {"clear_lake_booking_revenue", "revenue", "credit",
     "Revenue from Clear Lake cabin bookings"},
    {"donation_revenue", "revenue", "credit", "Revenue from donations"},
    {"merch_revenue", "revenue", "credit", "Revenue from merch shop sales"},
    {"merch_shipping_revenue", "revenue", "credit",
     "Shipping charged on merch shop orders"},

    # Expense accounts (debit-normal)
    {"stripe_fees", "expense", "debit", "Stripe processing fees"},
    {"discount_expense", "expense", "debit", "Reserved ticket discounts"}
  ]

  ## Account Management

  @doc """
  Ensures all basic ledger accounts exist in the system.
  Creates accounts if they don't exist.

  Uses INSERT ON CONFLICT DO NOTHING to avoid race conditions
  when multiple processes try to initialize accounts concurrently.
  """
  def ensure_basic_accounts do
    Enum.each(@basic_accounts, fn {name, type, normal_balance, description} ->
      # Use INSERT ON CONFLICT to avoid race condition
      # Unique constraint is on [:account_type, :name]
      %LedgerAccount{}
      |> LedgerAccount.changeset(%{
        name: name,
        account_type: type,
        normal_balance: normal_balance,
        description: description
      })
      |> Repo.insert(
        on_conflict: :nothing,
        conflict_target: [:account_type, :name]
      )
    end)
  end

  @doc """
  Gets a ledger account by name.
  """
  def get_account_by_name(name) do
    Repo.get_by(LedgerAccount, name: name)
  end

  @doc """
  Gets all ledger accounts.
  """
  def list_accounts do
    Repo.all(LedgerAccount)
  end

  @doc """
  Gets a ledger account by ID.
  """
  def get_account(id), do: Repo.get(LedgerAccount, id)

  @doc """
  Creates a new ledger account.
  """
  def create_account(attrs \\ %{}) do
    %LedgerAccount{}
    |> LedgerAccount.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a ledger account.
  """
  def update_account(%LedgerAccount{} = account, attrs) do
    account
    |> LedgerAccount.changeset(attrs)
    |> Repo.update()
  end

  ## Payment Processing

  @doc """
  Processes a payment with double-entry bookkeeping.

  Creates:
  1. A payment record
  2. A ledger transaction
  3. Debit and credit entries

  ## Parameters:
  - `user_id`: The user making the payment
  - `amount`: Payment amount
  - `entity_type`: Type of entity being paid for (event, membership, booking, donation, merch)
  - `entity_id`: ID of the entity being paid for
  - `external_payment_id`: External payment provider ID (e.g., Stripe payment intent)
  - `stripe_fee`: Stripe processing fee (optional)
  - `description`: Description of the payment
  - `property`: Property for booking payments (:tahoe, :clear_lake, or nil)
  - `payment_method_id`: ID of the payment method used (optional)
  - `shipping_amount`: For merch, the part of `amount` that is shipping (optional).
    It is booked to `merch_shipping_revenue` instead of `merch_revenue`.
  """
  def process_payment(attrs) do
    %{
      user_id: user_id,
      amount: amount,
      entity_type: entity_type,
      entity_id: entity_id,
      external_payment_id: external_payment_id,
      stripe_fee: stripe_fee,
      description: description,
      property: property,
      payment_method_id: payment_method_id
    } = attrs

    ensure_basic_accounts()

    metadata = Map.get(attrs, :metadata)

    # Check if payment already exists (idempotency check)
    case get_payment_by_external_id(external_payment_id) do
      nil ->
        payment_attrs = %{
          user_id: user_id,
          amount: amount,
          external_provider: :stripe,
          external_payment_id: external_payment_id,
          status: :completed,
          payment_date: DateTime.utc_now(),
          payment_method_id: payment_method_id
        }

        payment_attrs =
          if is_map(metadata) do
            Map.put(payment_attrs, :metadata, metadata)
          else
            payment_attrs
          end

        insert_payment_with_ledger_entries(%{
          external_payment_id: external_payment_id,
          payment_attrs: payment_attrs,
          transaction_amount: amount,
          create_entries: fn payment, transaction ->
            create_payment_entries(%{
              payment: payment,
              transaction: transaction,
              amount: amount,
              entity_type: entity_type,
              entity_id: entity_id,
              stripe_fee: stripe_fee,
              description: description,
              property: property,
              shipping_amount: Map.get(attrs, :shipping_amount)
            })
          end
        })

      _existing_payment ->
        return_existing_completed_payment(external_payment_id)
    end
    |> case do
      {:ok, {payment, transaction, entries}} ->
        # Emit telemetry event for payment recording
        :telemetry.execute(
          [:ysc, :ledgers, :payment_recorded],
          %{count: 1},
          %{
            payment_id: payment.id,
            entity_type: to_string(entity_type),
            user_id: user_id,
            amount: Money.to_decimal(amount)
          }
        )

        # Enqueue QuickBooks sync job after successful payment creation
        enqueue_quickbooks_sync_payment(payment)
        {:ok, {payment, transaction, entries}}

      error ->
        # Report to Sentry
        require Ysc.Logging

        Ysc.Logging.error("Failed to process payment in ledger",
          user_id: user_id,
          amount: Money.to_string!(amount),
          entity_type: entity_type,
          entity_id: entity_id,
          external_payment_id: external_payment_id,
          error: inspect(error)
        )

        error
    end
  end

  @doc """
  Processes an event payment that may include donations and discounts.

  This function handles ticket orders that contain regular tickets, donation tickets, and discounts.
  It creates separate revenue entries for event revenue, donation revenue, and discount expense entries.

  ## Parameters:
  - `user_id`: The user making the payment
  - `total_amount`: Total payment amount (net after discounts)
  - `gross_event_amount`: Gross event amount before discounts
  - `event_amount`: Amount for regular event tickets (same as gross_event_amount)
  - `donation_amount`: Amount for donation tickets
  - `discount_amount`: Total discount amount applied
  - `event_id`: Event ID
  - `external_payment_id`: External payment provider ID (e.g., Stripe payment intent)
  - `stripe_fee`: Stripe processing fee (optional)
  - `description`: Description of the payment
  - `payment_method_id`: ID of the payment method used (optional)
  - `ticket_order_id`: Ticket order ID for traceability (optional)
  """
  def process_event_payment_with_donations_and_discounts(attrs) do
    %{
      user_id: user_id,
      total_amount: total_amount,
      gross_event_amount: gross_event_amount,
      event_amount: _event_amount,
      donation_amount: donation_amount,
      discount_amount: discount_amount,
      event_id: event_id,
      external_payment_id: external_payment_id,
      stripe_fee: stripe_fee,
      description: description,
      payment_method_id: payment_method_id,
      ticket_order_id: ticket_order_id
    } = attrs

    ensure_basic_accounts()

    case get_payment_by_external_id(external_payment_id) do
      nil ->
        insert_payment_with_ledger_entries(%{
          external_payment_id: external_payment_id,
          payment_attrs: %{
            user_id: user_id,
            amount: total_amount,
            external_provider: :stripe,
            external_payment_id: external_payment_id,
            status: :completed,
            payment_date: DateTime.utc_now(),
            payment_method_id: payment_method_id
          },
          transaction_amount: total_amount,
          create_entries: fn payment, transaction ->
            create_mixed_event_donation_discount_entries(%{
              payment: payment,
              transaction: transaction,
              total_amount: total_amount,
              gross_event_amount: gross_event_amount,
              donation_amount: donation_amount,
              discount_amount: discount_amount,
              event_id: event_id,
              stripe_fee: stripe_fee,
              description: description,
              ticket_order_id: ticket_order_id
            })
          end
        })

      _existing_payment ->
        return_existing_completed_payment(external_payment_id)
    end
    |> case do
      {:ok, {payment, transaction, entries}} ->
        # Enqueue QuickBooks sync job after successful payment creation
        enqueue_quickbooks_sync_payment(payment)
        {:ok, {payment, transaction, entries}}

      error ->
        # Report to Sentry
        require Ysc.Logging

        Ysc.Logging.error(
          "Failed to process event payment with donations and discounts in ledger",
          user_id: user_id,
          total_amount: Money.to_string!(total_amount),
          gross_event_amount: Money.to_string!(gross_event_amount),
          donation_amount: Money.to_string!(donation_amount),
          discount_amount: Money.to_string!(discount_amount),
          event_id: event_id,
          external_payment_id: external_payment_id,
          error: inspect(error)
        )

        error
    end
  end

  @doc """
  Processes an event payment that may include donations.

  This function handles ticket orders that contain both regular tickets and donation tickets.
  It creates separate revenue entries for event revenue and donation revenue.

  ## Parameters:
  - `user_id`: The user making the payment
  - `total_amount`: Total payment amount
  - `event_amount`: Amount for regular event tickets
  - `donation_amount`: Amount for donation tickets
  - `event_id`: Event ID
  - `external_payment_id`: External payment provider ID (e.g., Stripe payment intent)
  - `stripe_fee`: Stripe processing fee (optional)
  - `description`: Description of the payment
  - `payment_method_id`: ID of the payment method used (optional)
  """
  def process_event_payment_with_donations(attrs) do
    %{
      user_id: user_id,
      total_amount: total_amount,
      event_amount: event_amount,
      donation_amount: donation_amount,
      event_id: event_id,
      external_payment_id: external_payment_id,
      stripe_fee: stripe_fee,
      description: description,
      payment_method_id: payment_method_id
    } = attrs

    ensure_basic_accounts()

    case get_payment_by_external_id(external_payment_id) do
      nil ->
        insert_payment_with_ledger_entries(%{
          external_payment_id: external_payment_id,
          payment_attrs: %{
            user_id: user_id,
            amount: total_amount,
            external_provider: :stripe,
            external_payment_id: external_payment_id,
            status: :completed,
            payment_date: DateTime.utc_now(),
            payment_method_id: payment_method_id
          },
          transaction_amount: total_amount,
          create_entries: fn payment, transaction ->
            create_mixed_event_donation_entries(%{
              payment: payment,
              transaction: transaction,
              total_amount: total_amount,
              event_amount: event_amount,
              donation_amount: donation_amount,
              event_id: event_id,
              stripe_fee: stripe_fee,
              description: description
            })
          end
        })

      _existing_payment ->
        return_existing_completed_payment(external_payment_id)
    end
    |> case do
      {:ok, {payment, transaction, entries}} ->
        # Enqueue QuickBooks sync job after successful payment creation
        enqueue_quickbooks_sync_payment(payment)
        {:ok, {payment, transaction, entries}}

      error ->
        # Report to Sentry
        require Ysc.Logging

        Ysc.Logging.error(
          "Failed to process mixed event/donation payment in ledger",
          user_id: user_id,
          total_amount: Money.to_string!(total_amount),
          event_amount: Money.to_string!(event_amount),
          donation_amount: Money.to_string!(donation_amount),
          event_id: event_id,
          external_payment_id: external_payment_id,
          error: inspect(error)
        )

        error
    end
  end

  defp insert_payment_with_ledger_entries(opts) do
    %{
      external_payment_id: external_payment_id,
      payment_attrs: payment_attrs,
      transaction_amount: transaction_amount,
      create_entries: create_entries
    } = opts

    # The insert runs in a savepoint: when this is nested in a caller's
    # transaction (e.g. the webhook handler's), a lost race on the unique
    # external_payment_id must not abort that outer transaction. For the same
    # reason the duplicate is returned as a value instead of via Repo.rollback/1,
    # which would mark the whole outer transaction as rolled back.
    case Repo.transaction(fn ->
           case create_payment(payment_attrs, mode: :savepoint) do
             {:ok, payment} ->
               {:ok, transaction} =
                 create_transaction(%{
                   type: :payment,
                   payment_id: payment.id,
                   total_amount: transaction_amount,
                   status: :completed
                 })

               entries = create_entries.(payment, transaction)
               {payment, transaction, entries}

             {:error, %Ecto.Changeset{} = changeset} ->
               if duplicate_external_payment_id_error?(changeset) do
                 :duplicate_external_payment_id
               else
                 Repo.rollback(changeset)
               end
           end
         end) do
      {:ok, :duplicate_external_payment_id} ->
        return_existing_completed_payment(external_payment_id)

      {:ok, result} ->
        {:ok, result}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp return_existing_completed_payment(external_payment_id) do
    require Ysc.Logging

    case get_payment_by_external_id(external_payment_id) do
      nil ->
        {:error, :payment_not_found_after_duplicate}

      %Payment{status: :completed} = existing_payment ->
        Ysc.Logging.info("Payment already exists, returning existing payment",
          external_payment_id: external_payment_id,
          payment_id: existing_payment.id,
          status: existing_payment.status
        )

        transaction =
          from(t in LedgerTransaction,
            where: t.payment_id == ^existing_payment.id,
            limit: 1
          )
          |> Repo.one()

        entries = get_entries_by_payment(existing_payment.id)
        {:ok, {existing_payment, transaction, entries}}

      %Payment{} = existing_payment ->
        Ysc.Logging.warning(
          "Payment already exists but is not completed",
          external_payment_id: external_payment_id,
          payment_id: existing_payment.id,
          status: existing_payment.status
        )

        {:error, :payment_exists_but_not_completed}
    end
  end

  defp duplicate_external_payment_id_error?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {:external_payment_id, {"has already been taken", opts}} ->
        Keyword.get(opts, :constraint) == :unique

      _ ->
        false
    end)
  end

  defp enqueue_quickbooks_sync_payment(
         %Payment{
           quickbooks_sales_receipt_id: receipt_id
         } = payment
       )
       when is_binary(receipt_id) and receipt_id != "" do
    Ysc.Quickbooks.Sync.check_and_enqueue_payout_syncs_for_payment(payment)
    :ok
  end

  defp enqueue_quickbooks_sync_payment(%Payment{} = payment) do
    if quickbooks_auto_sync?(), do: do_enqueue_quickbooks_sync_payment(payment)

    :ok
  end

  # Dev seeds turn this off: their payments are fake and must not be exported.
  defp quickbooks_auto_sync?,
    do: Application.get_env(:ysc, :quickbooks_auto_sync, true)

  defp do_enqueue_quickbooks_sync_payment(%Payment{} = payment) do
    # Mark payment as pending sync
    payment
    |> Payment.changeset(%{quickbooks_sync_status: "pending"})
    |> Repo.update()

    # Enqueue sync job
    %{payment_id: to_string(payment.id)}
    |> QuickbooksSyncPaymentWorker.new()
    |> Oban.insert()

    :ok
  rescue
    error ->
      require Ysc.Logging

      Ysc.Logging.warning("Failed to enqueue QuickBooks sync for payment",
        payment_id: payment.id,
        error: inspect(error)
      )

      :ok
  end

  @doc """
  Creates a payment record.
  """
  def create_payment(attrs \\ %{}, opts \\ []) do
    %Payment{}
    |> Payment.changeset(attrs)
    |> Repo.insert(opts)
  end

  @doc """
  Creates a refund record.
  """
  def create_refund(attrs \\ %{}) do
    %Refund{}
    |> Refund.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a ledger transaction.
  """
  def create_transaction(attrs \\ %{}) do
    %LedgerTransaction{}
    |> LedgerTransaction.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates double-entry ledger entries for a payment.

  NOTE: This function should be called within a Repo.transaction block
  to ensure atomicity of all entry creations.
  """
  def create_payment_entries(attrs) do
    %{
      payment: payment,
      amount: amount,
      entity_type: entity_type,
      entity_id: entity_id,
      stripe_fee: stripe_fee,
      description: description,
      property: property
    } = attrs

    shipping_amount = Map.get(attrs, :shipping_amount)

    # Determine revenue account based on entity type and property
    revenue_account_name =
      case entity_type do
        :membership ->
          "membership_revenue"

        :event ->
          "event_revenue"

        :booking ->
          case property do
            :tahoe ->
              "tahoe_booking_revenue"

            :clear_lake ->
              "clear_lake_booking_revenue"

            _ ->
              raise "Booking payment requires property to be specified (tahoe or clear_lake)"
          end

        :donation ->
          "donation_revenue"

        :merch ->
          "merch_revenue"

        _ ->
          "membership_revenue"
      end

    revenue_account = get_account_by_name(revenue_account_name)

    if !revenue_account do
      raise "Revenue account '#{revenue_account_name}' not found"
    end

    stripe_receivable_account = get_account_by_name("stripe_account")

    if !stripe_receivable_account do
      raise "Stripe account not found"
    end

    # Entry 1: Debit Stripe Receivable (Asset) - money owed to us by Stripe
    {:ok, stripe_receivable_entry} =
      create_entry(%{
        account_id: stripe_receivable_account.id,
        payment_id: payment.id,
        amount: amount,
        debit_credit: :debit,
        description: "Payment receivable from Stripe: #{description}",
        related_entity_type: entity_type,
        related_entity_id: entity_id
      })

    # Entry 2: Credit Revenue (explicit credit with positive amount). Shipping
    # charged on a merch order is its own revenue, not product sales.
    {revenue_amount, shipping_revenue_amount} =
      split_shipping(entity_type, amount, shipping_amount)

    {:ok, revenue_entry} =
      create_entry(%{
        account_id: revenue_account.id,
        payment_id: payment.id,
        amount: revenue_amount,
        debit_credit: :credit,
        description: "Revenue from #{entity_type}: #{description}",
        related_entity_type: entity_type,
        related_entity_id: entity_id
      })

    shipping_revenue_entries =
      if shipping_revenue_amount do
        shipping_account = get_account_by_name("merch_shipping_revenue")

        if !shipping_account do
          raise "Revenue account 'merch_shipping_revenue' not found"
        end

        {:ok, shipping_entry} =
          create_entry(%{
            account_id: shipping_account.id,
            payment_id: payment.id,
            amount: shipping_revenue_amount,
            debit_credit: :credit,
            description: "Shipping revenue from merch: #{description}",
            related_entity_type: entity_type,
            related_entity_id: entity_id
          })

        [shipping_entry]
      else
        []
      end

    # Entry 3: If there's a Stripe fee, track the flow through Stripe account
    entries =
      if stripe_fee && Money.positive?(stripe_fee) do
        stripe_fee_account = get_account_by_name("stripe_fees")

        if !stripe_fee_account do
          raise "Stripe fees account not found"
        end

        stripe_account = get_account_by_name("stripe_account")

        if !stripe_account do
          raise "Stripe account not found"
        end

        # Entry 3a: Debit Stripe Fee Expense
        {:ok, fee_expense_entry} =
          create_entry(%{
            account_id: stripe_fee_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :debit,
            description:
              "Stripe processing fee for payment #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        # Entry 3b: Credit Stripe Account (reducing receivable by fee amount)
        {:ok, stripe_fee_deduction_entry} =
          create_entry(%{
            account_id: stripe_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :credit,
            description:
              "Stripe fee deduction from receivable - #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        [
          stripe_receivable_entry,
          revenue_entry
        ] ++
          shipping_revenue_entries ++
          [fee_expense_entry, stripe_fee_deduction_entry]
      else
        [stripe_receivable_entry, revenue_entry] ++ shipping_revenue_entries
      end

    entries
  end

  # Returns `{revenue_amount, shipping_amount | nil}`. Only merch orders split
  # off shipping, and only when there is some and it is less than the whole
  # payment (a shipping-only payment would leave nothing for product sales).
  defp split_shipping(:merch, amount, %Money{} = shipping) do
    if Money.positive?(shipping) and Money.compare(shipping, amount) == :lt do
      {:ok, rest} = Money.sub(amount, shipping)
      {rest, shipping}
    else
      {amount, nil}
    end
  end

  defp split_shipping(_entity_type, amount, _shipping), do: {amount, nil}

  @doc """
  Creates double-entry ledger entries for a mixed event/donation payment.

  This handles ticket orders that contain both regular tickets and donation tickets.
  Creates separate revenue entries for each type while maintaining double-entry balance.

  NOTE: This function should be called within a Repo.transaction block
  to ensure atomicity of all entry creations.
  """
  def create_mixed_event_donation_entries(attrs) do
    %{
      payment: payment,
      total_amount: total_amount,
      event_amount: event_amount,
      donation_amount: donation_amount,
      event_id: event_id,
      stripe_fee: stripe_fee,
      description: description
    } = attrs

    entries = []

    stripe_receivable_account = get_account_by_name("stripe_account")

    if !stripe_receivable_account do
      raise "Stripe account not found"
    end

    event_revenue_account = get_account_by_name("event_revenue")

    if !event_revenue_account do
      raise "Event revenue account not found"
    end

    donation_revenue_account = get_account_by_name("donation_revenue")

    if !donation_revenue_account do
      raise "Donation revenue account not found"
    end

    # Entry 1: Debit Stripe Receivable (Asset) - money owed to us by Stripe
    {:ok, stripe_receivable_entry} =
      create_entry(%{
        account_id: stripe_receivable_account.id,
        payment_id: payment.id,
        amount: total_amount,
        debit_credit: :debit,
        description: "Payment receivable from Stripe: #{description}",
        related_entity_type: :event,
        related_entity_id: event_id
      })

    entries = [stripe_receivable_entry | entries]

    # Entry 2a: Credit Event Revenue (if there's event revenue)
    entries =
      if Money.positive?(event_amount) do
        {:ok, event_revenue_entry} =
          create_entry(%{
            account_id: event_revenue_account.id,
            payment_id: payment.id,
            amount: event_amount,
            debit_credit: :credit,
            description: "Event revenue from tickets: #{description}",
            related_entity_type: :event,
            related_entity_id: event_id
          })

        [event_revenue_entry | entries]
      else
        entries
      end

    # Entry 2b: Credit Donation Revenue (if there's donation revenue)
    entries =
      if Money.positive?(donation_amount) do
        {:ok, donation_revenue_entry} =
          create_entry(%{
            account_id: donation_revenue_account.id,
            payment_id: payment.id,
            amount: donation_amount,
            debit_credit: :credit,
            description: "Donation revenue from tickets: #{description}",
            related_entity_type: :donation,
            related_entity_id: event_id
          })

        [donation_revenue_entry | entries]
      else
        entries
      end

    # Entry 3: If there's a Stripe fee, track the flow through Stripe account
    # We'll assign the fee proportionally or to event revenue (simpler approach)
    entries =
      if stripe_fee && Money.positive?(stripe_fee) do
        stripe_fee_account = get_account_by_name("stripe_fees")

        if !stripe_fee_account do
          raise "Stripe fees account not found"
        end

        stripe_account = get_account_by_name("stripe_account")

        if !stripe_account do
          raise "Stripe account not found"
        end

        # Entry 3a: Debit Stripe Fee Expense
        {:ok, fee_expense_entry} =
          create_entry(%{
            account_id: stripe_fee_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :debit,
            description:
              "Stripe processing fee for payment #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        # Entry 3b: Credit Stripe Account (reducing receivable by fee amount)
        {:ok, stripe_fee_deduction_entry} =
          create_entry(%{
            account_id: stripe_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :credit,
            description:
              "Stripe fee deduction from receivable - #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        [fee_expense_entry, stripe_fee_deduction_entry | entries]
      else
        entries
      end

    entries
  end

  defp create_mixed_event_donation_discount_entries(attrs) do
    %{
      payment: payment,
      total_amount: total_amount,
      gross_event_amount: gross_event_amount,
      donation_amount: donation_amount,
      discount_amount: discount_amount,
      event_id: event_id,
      stripe_fee: stripe_fee,
      description: description,
      ticket_order_id: ticket_order_id
    } = attrs

    entries = []

    stripe_receivable_account = get_account_by_name("stripe_account")

    if !stripe_receivable_account do
      raise "Stripe account not found"
    end

    event_revenue_account = get_account_by_name("event_revenue")

    if !event_revenue_account do
      raise "Event revenue account not found"
    end

    donation_revenue_account = get_account_by_name("donation_revenue")

    if !donation_revenue_account do
      raise "Donation revenue account not found"
    end

    discount_expense_account = get_account_by_name("discount_expense")

    if !discount_expense_account do
      raise "Discount expense account not found"
    end

    # Entry 1: Debit Stripe Receivable (Asset) - money owed to us by Stripe (net amount received)
    {:ok, stripe_receivable_entry} =
      create_entry(%{
        account_id: stripe_receivable_account.id,
        payment_id: payment.id,
        amount: total_amount,
        debit_credit: :debit,
        description: "Payment receivable from Stripe: #{description}",
        related_entity_type: :event,
        related_entity_id: event_id
      })

    entries = [stripe_receivable_entry | entries]

    # Entry 2: Credit Event Revenue (gross amount before discounts)
    # We credit the gross revenue first, then reduce it with discount entries
    entries =
      if Money.positive?(gross_event_amount) do
        {:ok, event_revenue_entry} =
          create_entry(%{
            account_id: event_revenue_account.id,
            payment_id: payment.id,
            amount: gross_event_amount,
            debit_credit: :credit,
            description: "Event revenue from tickets: #{description}",
            related_entity_type: :event,
            related_entity_id: event_id
          })

        [event_revenue_entry | entries]
      else
        entries
      end

    # Entry 3 & 4: Discount entries (if discounts were applied)
    # The discount reduces revenue, so we:
    # - Debit Event Revenue (to reduce the gross revenue credit to net)
    # - Credit Discount Expense (to balance the debit and track the discount)
    # This properly balances: revenue reduction (debit) is offset by discount expense credit
    entries =
      if Money.positive?(discount_amount) do
        # Entry 3: Debit Event Revenue (reducing revenue by discount amount)
        {:ok, discount_revenue_reduction_entry} =
          create_entry(%{
            account_id: event_revenue_account.id,
            payment_id: payment.id,
            amount: discount_amount,
            debit_credit: :debit,
            description:
              "Revenue reduction from discount - Order #{ticket_order_id || "N/A"}",
            related_entity_type: :event,
            related_entity_id: event_id
          })

        # Entry 4: Credit Discount Expense (to balance the revenue reduction debit)
        # This tracks the discount as an expense while balancing the entry
        {:ok, discount_expense_entry} =
          create_entry(%{
            account_id: discount_expense_account.id,
            payment_id: payment.id,
            amount: discount_amount,
            debit_credit: :credit,
            description:
              "Reserved ticket discount - Order #{ticket_order_id || "N/A"}",
            related_entity_type: :event,
            related_entity_id: event_id
          })

        [discount_expense_entry, discount_revenue_reduction_entry | entries]
      else
        entries
      end

    # Entry 5: Credit Donation Revenue (if there are donations)
    entries =
      if Money.positive?(donation_amount) do
        {:ok, donation_revenue_entry} =
          create_entry(%{
            account_id: donation_revenue_account.id,
            payment_id: payment.id,
            amount: donation_amount,
            debit_credit: :credit,
            description: "Donation revenue from tickets: #{description}",
            related_entity_type: :donation,
            related_entity_id: event_id
          })

        [donation_revenue_entry | entries]
      else
        entries
      end

    # Entry 6: Stripe fee entries (if there's a fee)
    entries =
      if stripe_fee && Money.positive?(stripe_fee) do
        stripe_fee_account = get_account_by_name("stripe_fees")

        if !stripe_fee_account do
          raise "Stripe fees account not found"
        end

        stripe_account = get_account_by_name("stripe_account")

        if !stripe_account do
          raise "Stripe account not found"
        end

        # Entry 6a: Debit Stripe Fee Expense
        {:ok, fee_expense_entry} =
          create_entry(%{
            account_id: stripe_fee_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :debit,
            description:
              "Stripe processing fee for payment #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        # Entry 6b: Credit Stripe Account (reducing receivable by fee amount)
        {:ok, stripe_fee_deduction_entry} =
          create_entry(%{
            account_id: stripe_account.id,
            payment_id: payment.id,
            amount: stripe_fee,
            debit_credit: :credit,
            description:
              "Stripe fee deduction from receivable - #{payment.reference_id}",
            related_entity_type: :administration,
            related_entity_id: payment.id
          })

        [fee_expense_entry, stripe_fee_deduction_entry | entries]
      else
        entries
      end

    entries
  end

  @doc """
  Creates a ledger entry.
  """
  def create_entry(attrs \\ %{}) do
    %LedgerEntry{}
    |> LedgerEntry.changeset(attrs)
    |> Repo.insert()
  end

  ## Refund Management

  @doc """
  Processes a refund with double-entry bookkeeping.

  ## Parameters:
  - `payment_id`: Original payment ID
  - `refund_amount`: Amount to refund (can be partial)
  - `reason`: Reason for refund
  - `external_refund_id`: External refund ID from payment provider
  - `send_email`: Set to `false` to skip the refund email (default `true`) when
    the caller sends it itself later; see `resend_refund_email/2`
  - `donation_amount`: For a ticket payment with both event and donation
    revenue, how much of this refund gives back the donation (optional). Without
    it the refund is split in proportion to what is left of each; see
    `create_refund_entries/1`
  - `enforce_refund_cap`: Set to `true` for a refund this app issued (see
    `Ysc.Refunds.issue/4`) to refuse one that would take the total refunded
    above the payment's amount, returning
    `{:error, {:exceeds_refundable, remaining}}`. The check runs under the
    payment lock, so concurrent refunds cannot both pass. Left off (the
    default) for refunds recorded from Stripe webhooks, which describe money
    that has already moved and must always be recorded. A retry of an already
    recorded refund returns it before this check.
  """
  def process_refund(attrs) do
    require Ysc.Logging

    %{
      payment_id: payment_id,
      refund_amount: refund_amount,
      reason: reason,
      external_refund_id: external_refund_id
    } = attrs

    ensure_basic_accounts()

    # Idempotency check BEFORE opening the transaction so that a duplicate refund
    # does not trigger Repo.rollback from inside a nested Repo.transaction. That
    # pattern can propagate a savepoint rollback through an outer transaction
    # (e.g. the webhook-processing transaction) and tear it down unintentionally,
    # particularly visible in the test sandbox where every call is already wrapped
    # in a transaction.
    already_processed =
      if external_refund_id do
        existing_refund = get_refund_by_external_id(external_refund_id)

        if existing_refund do
          Ysc.Logging.info(
            "Refund already processed, returning existing refund (idempotency)",
            external_refund_id: external_refund_id,
            refund_id: existing_refund.id
          )

          existing_transaction =
            from(t in LedgerTransaction,
              where: t.refund_id == ^existing_refund.id,
              where: t.type == "refund"
            )
            |> Repo.one()

          {:already_processed, existing_refund, existing_transaction}
        end
      end

    case already_processed do
      {:already_processed, existing_refund, existing_transaction} ->
        # Return the same shape as a successful process_refund so callers
        # can treat idempotent duplicates identically to first-time success.
        {:ok, {existing_refund, existing_transaction, []}}

      _ ->
        do_process_refund(
          payment_id,
          refund_amount,
          reason,
          external_refund_id,
          Map.take(attrs, [:send_email, :donation_amount, :enforce_refund_cap])
        )
    end
  end

  defp do_process_refund(
         payment_id,
         refund_amount,
         reason,
         external_refund_id,
         opts
       ) do
    send_email? = Map.get(opts, :send_email, true)

    Repo.transaction(fn ->
      # Lock the payment so refunds of it run one at a time: each splits itself
      # over what the earlier ones left (see create_refund_entries/1).
      payment = payment_id |> locked_payment_query() |> Repo.one!()

      if Map.get(opts, :enforce_refund_cap, false) do
        remaining = refundable_amount(payment)

        if Money.compare!(refund_amount, remaining) == :gt do
          Repo.rollback({:exceeds_refundable, remaining})
        end
      end

      # Create refund record
      {:ok, refund} =
        create_refund(%{
          payment_id: payment_id,
          user_id: payment.user_id,
          amount: refund_amount,
          external_provider: :stripe,
          external_refund_id: external_refund_id,
          reason: reason,
          status: :completed
        })

      # Create refund transaction
      {:ok, refund_transaction} =
        create_transaction(%{
          type: :refund,
          payment_id: payment_id,
          refund_id: refund.id,
          total_amount: refund_amount,
          status: :completed
        })

      # Create double-entry entries for refund
      entries =
        create_refund_entries(%{
          payment: payment,
          refund: refund,
          transaction: refund_transaction,
          refund_amount: refund_amount,
          donation_amount: Map.get(opts, :donation_amount),
          reason: reason
        })

      # Update original payment status if fully refunded
      if Money.equal?(refund_amount, payment.amount) do
        update_payment(payment, %{status: :refunded})
      end

      {refund, refund_transaction, entries}
    end)
    |> case do
      {:ok, {refund, refund_transaction, entries}} ->
        # Emit telemetry event for refund recording
        :telemetry.execute(
          [:ysc, :ledgers, :refund_recorded],
          %{count: 1},
          %{
            refund_id: refund.id,
            payment_id: payment_id,
            user_id: refund.user_id,
            amount: Money.to_decimal(refund_amount)
          }
        )

        # Enqueue QuickBooks sync job after successful refund creation
        enqueue_quickbooks_sync_refund(refund)
        # Send refund confirmation email
        # Reload payment with associations for email
        if send_email? do
          payment = get_payment_with_associations(payment_id)
          send_refund_email(refund, payment, [])
        end

        {:ok, {refund, refund_transaction, entries}}

      {:error, {:already_processed, existing_refund, existing_transaction}} ->
        # Refund was already processed, return it
        {:ok, {existing_refund, existing_transaction, []}}

      error ->
        # Report to Sentry
        require Ysc.Logging

        Ysc.Logging.error("Failed to process refund in ledger",
          payment_id: payment_id,
          refund_amount: Money.to_string!(refund_amount),
          external_refund_id: external_refund_id,
          error: inspect(error)
        )

        error
    end
  end

  @doc """
  How much of `payment` can still be refunded: its amount less every refund
  recorded against it (never negative).

  Refund totals are USD (see `refund_totals_by_payment_id/1`); a payment in
  another currency is returned whole rather than raising on the subtraction.
  """
  def refundable_amount(
        %Payment{amount: %Money{currency: :USD} = amount} = payment
      ) do
    refunded =
      [payment.id]
      |> refund_totals_by_payment_id()
      |> Map.get(payment.id, Money.new(0, :USD))

    remaining = Money.sub!(amount, refunded)

    if Money.negative?(remaining), do: Money.new(0, :USD), else: remaining
  end

  def refundable_amount(%Payment{amount: %Money{} = amount}), do: amount

  # NO KEY UPDATE leaves other transactions free to insert rows that reference
  # the payment.
  defp locked_payment_query(payment_id) do
    from(p in Payment, where: p.id == ^payment_id, lock: "FOR NO KEY UPDATE")
  end

  defp ledger_refund_email_notifier do
    Application.get_env(
      :ysc,
      :ledger_refund_email_notifier,
      YscWeb.Emails.Notifier
    )
  end

  @doc """
  Sends the refund confirmation email for a refund recorded with
  `send_email: false`.

  Ticket refund emails list cancelled tickets, but the admin flows record the
  Stripe refund before they cancel the tickets, so they skip the email in
  `process_refund/1` and send it here once the tickets are cancelled. The
  email's idempotency key is the refund id, so it is never sent twice.

  ## Options
    * `:ticket_ids` - list only these tickets (the ones this refund covered)
      instead of every cancelled ticket on the order, so a second partial
      refund does not repeat tickets from the first.
  """
  def resend_refund_email(%Refund{} = refund, opts \\ []) do
    send_refund_email(
      refund,
      get_payment_with_associations(refund.payment_id),
      opts
    )
  end

  defp send_refund_email(refund, nil, _opts) do
    require Ysc.Logging

    Ysc.Logging.warning("Skipping refund email - payment not found",
      refund_id: refund.id
    )
  end

  defp send_refund_email(refund, payment, opts) do
    require Ysc.Logging

    try do
      # Determine if this is for a booking or ticket order
      case get_payment_related_entity(payment) do
        {:booking, booking} ->
          # Bookings always belong to a member account.
          if payment.user do
            send_booking_refund_processed_email(refund, booking, payment)
          else
            Ysc.Logging.warning("Skipping refund email - payment missing user",
              refund_id: refund.id,
              payment_id: payment.id
            )
          end

        {:ticket_order, ticket_order} ->
          # Guest ticket orders have no account (and so no payment user); the
          # email goes to the guest address on the order.
          send_ticket_order_refund_email(refund, ticket_order, opts)

        _ ->
          # Unknown entity type, skip email
          Ysc.Logging.debug("Skipping refund email - unknown entity type",
            refund_id: refund.id,
            payment_id: payment.id
          )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send refund email",
          refund_id: refund.id,
          payment_id: payment.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp send_booking_refund_processed_email(refund, booking, payment) do
    require Ysc.Logging

    try do
      # Reload booking with associations
      booking =
        Repo.get(Ysc.Bookings.Booking, booking.id) |> Repo.preload(:user)

      if booking && booking.user && payment && payment.user do
        # Prepare email data
        email_data =
          YscWeb.Emails.BookingRefundProcessed.prepare_email_data(
            refund,
            booking,
            payment
          )

        # Generate idempotency key
        idempotency_key = "booking_refund_processed_#{refund.id}"

        # Schedule email — use configurable notifier so env/test overrides apply
        result =
          ledger_refund_email_notifier().schedule_email(
            payment.user.email,
            idempotency_key,
            YscWeb.Emails.BookingRefundProcessed.get_subject(),
            "booking_refund_processed",
            email_data,
            "",
            payment.user_id,
            Ysc.EmailConfig.booking_reply_to(booking.property)
          )

        case result do
          %Oban.Job{} = job ->
            Ysc.Logging.info(
              "Booking refund processed email scheduled successfully",
              refund_id: refund.id,
              booking_id: booking.id,
              user_id: payment.user_id,
              user_email: payment.user.email,
              job_id: job.id
            )

          {:error, reason} ->
            Ysc.Logging.error(
              "Failed to schedule booking refund processed email",
              refund_id: refund.id,
              booking_id: booking.id,
              user_id: payment.user_id,
              error: reason
            )
        end
      else
        Ysc.Logging.warning(
          "Skipping booking refund processed email - missing booking or user",
          refund_id: refund.id,
          booking_id: booking && booking.id
        )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send booking refund processed email",
          refund_id: refund.id,
          booking_id: booking && booking.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp send_ticket_order_refund_email(refund, ticket_order, opts) do
    require Ysc.Logging

    try do
      ticket_order =
        case Ysc.Tickets.get_ticket_order_for_email(ticket_order.id) do
          nil ->
            Ysc.Logging.warning("Ticket order not found for refund email",
              refund_id: refund.id,
              ticket_order_id: ticket_order.id
            )

            nil

          loaded_order ->
            loaded_order
        end

      recipient_email =
        ticket_order && Ysc.Tickets.TicketOrder.buyer_email(ticket_order)

      if ticket_order && recipient_email do
        # Get refunded tickets - we need to find which tickets were refunded
        # For now, we'll get all tickets from the order and filter by cancelled status
        # This is a simplification - ideally we'd track which specific tickets were refunded
        refunded_tickets =
          Enum.filter(ticket_order.tickets, fn ticket ->
            ticket.status == :cancelled and
              refunded_ticket_id?(ticket, Keyword.get(opts, :ticket_ids))
          end)

        if Enum.empty?(refunded_tickets) do
          Ysc.Logging.warning(
            "No refunded tickets found for ticket order refund email",
            refund_id: refund.id,
            ticket_order_id: ticket_order.id
          )
        else
          # Prepare email data
          email_data =
            YscWeb.Emails.TicketOrderRefund.prepare_email_data(
              refund,
              ticket_order,
              refunded_tickets
            )

          # Generate idempotency key
          idempotency_key = "ticket_order_refund_#{refund.id}"

          # Schedule email
          result =
            ledger_refund_email_notifier().schedule_email(
              recipient_email,
              idempotency_key,
              YscWeb.Emails.TicketOrderRefund.get_subject(),
              "ticket_order_refund",
              email_data,
              "",
              ticket_order.user_id
            )

          case result do
            %Oban.Job{} = job ->
              Ysc.Logging.info(
                "Ticket order refund email scheduled successfully",
                refund_id: refund.id,
                ticket_order_id: ticket_order.id,
                user_id: ticket_order.user_id,
                user_email: recipient_email,
                job_id: job.id
              )

            {:error, reason} ->
              Ysc.Logging.error("Failed to schedule ticket order refund email",
                refund_id: refund.id,
                ticket_order_id: ticket_order.id,
                user_id: ticket_order.user_id,
                error: reason
              )
          end
        end
      else
        Ysc.Logging.warning(
          "Skipping ticket order refund email - missing ticket order or user",
          refund_id: refund.id,
          ticket_order_id: ticket_order && ticket_order.id
        )
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send ticket order refund email",
          refund_id: refund.id,
          ticket_order_id: ticket_order && ticket_order.id,
          error: inspect(error),
          stacktrace: __STACKTRACE__
        )
    end
  end

  defp refunded_ticket_id?(_ticket, nil), do: true
  defp refunded_ticket_id?(ticket, ids), do: ticket.id in ids

  defp enqueue_quickbooks_sync_refund(%Refund{} = refund) do
    # Mark refund as pending sync
    refund
    |> Refund.changeset(%{quickbooks_sync_status: "pending"})
    |> Repo.update()

    # Enqueue sync job
    %{refund_id: to_string(refund.id)}
    |> QuickbooksSyncRefundWorker.new()
    |> Oban.insert()

    :ok
  rescue
    error ->
      require Ysc.Logging

      Ysc.Logging.warning("Failed to enqueue QuickBooks sync for refund",
        refund_id: refund.id,
        error: inspect(error)
      )

      :ok
  end

  @doc """
  Creates double-entry ledger entries for a refund.

  Uses revenue reversal approach: reverses the original payment entries
  by debiting revenue and crediting the stripe account.

  For a $100 refund:
  - DR: Revenue $100 (reverses original revenue recognition)
  - CR: Stripe Account $100 (reduces receivable)

  A ticket payment with both event and donation revenue gets one revenue debit
  per part. `:donation_amount` in `attrs` says how much of the refund is the
  donation (the refunded tickets say so). Without it the refund is split in
  proportion to what is left of each part. Either way neither part is reversed
  beyond what is left of it: event revenue less discounts and earlier refunds,
  and donation revenue less earlier refunds.

  NOTE: This function should be called within a Repo.transaction block
  to ensure atomicity of all entry creations.
  """
  def create_refund_entries(attrs) do
    %{
      payment: payment,
      refund: refund,
      refund_amount: refund_amount,
      reason: reason
    } = attrs

    # Determine original revenue account
    original_entries = get_entries_by_payment(payment.id)

    # Find the revenue entry (should be a credit entry)
    revenue_credits =
      Enum.filter(original_entries, fn entry ->
        # Convert to strings to handle EctoEnum atoms
        to_string(entry.account.account_type) == "revenue" &&
          to_string(entry.debit_credit) == "credit"
      end)

    revenue_entry = List.first(revenue_credits)

    if !revenue_entry do
      raise "Cannot process refund: no revenue entry found for payment #{payment.id}"
    end

    stripe_account = get_account_by_name("stripe_account")

    if !stripe_account do
      raise "Cannot process refund: stripe_account not found"
    end

    # Entry 1: Debit revenue account(s) (reverses original revenue). A merch
    # payment has product sales and shipping revenue; the refund reverses both
    # in proportion.
    revenue_reversal_entries =
      revenue_credits
      |> revenue_refund_allocations(
        original_entries,
        refund_amount,
        Map.get(attrs, :donation_amount)
      )
      |> Enum.map(fn {entry, amount} ->
        {:ok, reversal} =
          create_entry(%{
            account_id: entry.account_id,
            payment_id: payment.id,
            refund_id: refund.id,
            amount: amount,
            debit_credit: :debit,
            description: "Revenue reversal for refund: #{reason}",
            related_entity_type: entry.related_entity_type,
            related_entity_id: entry.related_entity_id
          })

        reversal
      end)

    # Entry 2: Credit stripe_account (reduces receivable)
    {:ok, stripe_credit_entry} =
      create_entry(%{
        account_id: stripe_account.id,
        payment_id: payment.id,
        refund_id: refund.id,
        amount: refund_amount,
        debit_credit: :credit,
        description: "Stripe account reduction for refund: #{reason}",
        related_entity_type: revenue_entry.related_entity_type,
        related_entity_id: revenue_entry.related_entity_id
      })

    revenue_reversal_entries ++ [stripe_credit_entry]
  end

  # Mixed event/donation payments split between the two parts; everything else
  # goes through refund_allocations/2.
  defp revenue_refund_allocations(
         credits,
         entries,
         refund_amount,
         donation_amount
       ) do
    event = Enum.find(credits, &(&1.account.name == "event_revenue"))
    donation = Enum.find(credits, &(&1.account.name == "donation_revenue"))

    if event && donation do
      mixed_refund_allocations(
        {event, unreversed_revenue(entries, event.account_id)},
        {donation, unreversed_revenue(entries, donation.account_id)},
        refund_amount,
        donation_amount
      )
    else
      refund_allocations(credits, refund_amount)
    end
  end

  # What a payment still has booked on a revenue account: its credits less the
  # discount and earlier refund debits.
  defp unreversed_revenue(entries, account_id) do
    entries
    |> Enum.filter(&(&1.account_id == account_id))
    |> Enum.reduce(Decimal.new(0), fn entry, total ->
      amount = Money.to_decimal(entry.amount)

      if to_string(entry.debit_credit) == "credit",
        do: Decimal.add(total, amount),
        else: Decimal.sub(total, amount)
    end)
    |> Decimal.max(0)
  end

  # The donation gets the requested amount, or its proportional share of what is
  # left. It is then held between "what the event part cannot cover" and "what
  # is left of the donation". Event revenue gets the remainder, so the two parts
  # always add up to the refund.
  defp mixed_refund_allocations(
         {event, event_left},
         {donation, donation_left},
         refund_amount,
         donation_amount
       ) do
    refund = Money.to_decimal(refund_amount)

    requested =
      case donation_amount do
        %Money{} -> Money.to_decimal(donation_amount)
        nil -> proportional_share(refund, donation_left, event_left)
      end

    donation_part =
      requested
      |> Decimal.max(Decimal.sub(refund, event_left))
      |> Decimal.max(0)
      |> Decimal.min(Decimal.min(refund, donation_left))
      |> Decimal.round(2)

    donation_part = Money.new(refund_amount.currency, donation_part)
    {:ok, event_part} = Money.sub(refund_amount, donation_part)

    [{event, event_part}, {donation, donation_part}]
    |> Enum.filter(fn {_entry, amount} -> Money.positive?(amount) end)
  end

  defp proportional_share(refund, part, other) do
    total = Decimal.add(part, other)

    if Decimal.positive?(total) do
      refund |> Decimal.mult(part) |> Decimal.div(total) |> Decimal.round(2)
    else
      Decimal.new(0)
    end
  end

  # How to spread `refund_amount` over a payment's revenue credits. Everything
  # goes to the one revenue entry, except a merch payment that booked shipping
  # separately: then product sales and shipping share the refund by their share
  # of the payment (shipping gets the remainder so the parts add up exactly).
  defp refund_allocations([only], refund_amount), do: [{only, refund_amount}]

  defp refund_allocations([first | _] = credits, refund_amount) do
    merch? = Enum.all?(credits, &(to_string(&1.related_entity_type) == "merch"))

    shipping =
      Enum.find(credits, &(&1.account.name == "merch_shipping_revenue"))

    sales = Enum.find(credits, &(&1.account.name == "merch_revenue"))

    if (merch? and shipping) && sales do
      total =
        Decimal.add(
          Money.to_decimal(sales.amount),
          Money.to_decimal(shipping.amount)
        )

      sales_part =
        refund_amount
        |> Money.to_decimal()
        |> Decimal.mult(Money.to_decimal(sales.amount))
        |> Decimal.div(total)
        |> Decimal.round(2)

      sales_part = Money.new(refund_amount.currency, sales_part)
      {:ok, shipping_part} = Money.sub(refund_amount, sales_part)

      [{sales, sales_part}, {shipping, shipping_part}]
      |> Enum.filter(fn {_entry, amount} -> Money.positive?(amount) end)
    else
      [{first, refund_amount}]
    end
  end

  ## Stripe Payout Management

  @doc """
  Processes a Stripe payout - moves money from Stripe receivable to Cash.

  ## Parameters:
  - `payout_amount`: Amount being paid out by Stripe
  - `stripe_payout_id`: Stripe payout ID
  - `description`: Description of the payout
  - `currency`: Currency code (optional, defaults to :USD)
  - `status`: Payout status (optional, defaults to "paid")
  - `arrival_date`: When the payout arrives (optional)
  - `metadata`: Additional metadata (optional)
  - `fee_total`: Total fees charged by Stripe for this payout (optional)
  - `reserve_adjustment`: Net Stripe minimum-balance hold/release for this
    payout (optional; normally set later by balance-transaction linking)
  """
  def process_stripe_payout(attrs) do
    %{
      payout_amount: payout_amount,
      stripe_payout_id: stripe_payout_id,
      description: description
    } = attrs

    currency = Map.get(attrs, :currency, "usd")
    status = Map.get(attrs, :status, "paid")
    arrival_date = Map.get(attrs, :arrival_date)
    metadata = Map.get(attrs, :metadata, %{})
    fee_total = Map.get(attrs, :fee_total)
    reserve_adjustment = Map.get(attrs, :reserve_adjustment)

    ensure_basic_accounts()

    Repo.transaction(fn ->
      # Create a virtual payment record for the payout
      {:ok, payout_payment} =
        create_payment(%{
          # System payout, not user-specific
          user_id: nil,
          amount: payout_amount,
          external_provider: :stripe,
          external_payment_id: stripe_payout_id,
          status: :completed,
          payment_date: DateTime.utc_now()
        })

      # Create transaction
      {:ok, transaction} =
        create_transaction(%{
          type: :payout,
          payment_id: payout_payment.id,
          total_amount: payout_amount,
          status: :completed
        })

      # Create double-entry entries
      entries =
        create_payout_entries(%{
          payment: payout_payment,
          transaction: transaction,
          payout_amount: payout_amount,
          description: description
        })

      # Create payout record
      {:ok, payout} =
        create_payout(%{
          stripe_payout_id: stripe_payout_id,
          amount: payout_amount,
          fee_total: fee_total,
          reserve_adjustment: reserve_adjustment,
          currency: currency,
          status: status,
          arrival_date: arrival_date,
          description: description,
          metadata: metadata,
          payment_id: payout_payment.id
        })

      {payout_payment, transaction, entries, payout}
    end)
    |> case do
      {:ok, {payout_payment, transaction, entries, payout}} ->
        # Don't enqueue QuickBooks sync yet - wait for payments/refunds to be linked
        # The sync will be triggered after linking is complete (see webhook handler)
        {:ok, {payout_payment, transaction, entries, payout}}

      error ->
        error
    end
  end

  @doc """
  Creates double-entry ledger entries for a Stripe payout.

  `payout_amount` is normally positive (money arriving in our bank account),
  but Stripe also sends `payout.paid` with a negative amount when it debits
  our bank account to cover a negative Stripe balance ("Withdrawal to cover
  a negative balance"). `LedgerEntry` amounts must always be positive, so we
  book the absolute value and flip debit/credit direction for a negative
  payout: cash goes out (credit) and the Stripe receivable is increased
  (debit) instead of reduced.
  """
  def create_payout_entries(attrs) do
    %{
      payment: payment,
      payout_amount: payout_amount,
      description: description
    } = attrs

    entries = []

    cash_account = get_account_by_name("cash")
    stripe_account = get_account_by_name("stripe_account")

    entry_amount = Money.abs(payout_amount)

    {cash_debit_credit, stripe_debit_credit, cash_description} =
      if Money.negative?(payout_amount) do
        {:credit, :debit, "Stripe payout withdrawal: #{description}"}
      else
        {:debit, :credit, "Stripe payout received: #{description}"}
      end

    # Entry 1: Cash (Asset) - money moving in/out of our bank account
    {:ok, cash_entry} =
      create_entry(%{
        account_id: cash_account.id,
        payment_id: payment.id,
        amount: entry_amount,
        debit_credit: cash_debit_credit,
        description: cash_description,
        related_entity_type: :administration,
        related_entity_id: payment.id
      })

    entries = [cash_entry | entries]

    # Entry 2: Stripe Account (Asset) - receivable reduced (normal payout) or
    # increased (withdrawal covering a negative balance)
    {:ok, stripe_credit_entry} =
      create_entry(%{
        account_id: stripe_account.id,
        payment_id: payment.id,
        amount: entry_amount,
        debit_credit: stripe_debit_credit,
        description: "Stripe payout processed: #{description}",
        related_entity_type: :administration,
        related_entity_id: payment.id
      })

    entries = [stripe_credit_entry | entries]

    entries
  end

  @doc """
  Books standalone Stripe fees deducted at payout time (e.g. Billing Usage Fee,
  instant payout fee) to the internal ledger.

  Per-charge processing fees are already booked when payments are recorded; this
  only covers fee balance transactions that appear on the payout itself.

  Creates:
  - Debit `stripe_fees` (expense)
  - Credit `stripe_account` (reduce receivable)

  Idempotent: skips if payout-time fee entries already exist for the payout's
  virtual payment.
  """
  def book_payout_stripe_fees(%Payout{} = payout, %Money{} = fee_amount) do
    require Ysc.Logging

    cond do
      is_nil(payout.payment_id) ->
        Ysc.Logging.warning(
          "Cannot book payout Stripe fees: payout has no payment_id",
          payout_id: payout.id,
          stripe_payout_id: payout.stripe_payout_id
        )

        {:error, :missing_payment_id}

      not Money.positive?(fee_amount) ->
        {:ok, :no_fees}

      payout_stripe_fees_already_booked?(payout.payment_id) ->
        Ysc.Logging.debug(
          "Payout Stripe fees already booked; skipping",
          payout_id: payout.id,
          stripe_payout_id: payout.stripe_payout_id
        )

        {:ok, :already_booked}

      true ->
        ensure_basic_accounts()

        stripe_fee_account = get_account_by_name("stripe_fees")
        stripe_account = get_account_by_name("stripe_account")

        if is_nil(stripe_fee_account) or is_nil(stripe_account) do
          {:error, :accounts_not_found}
        else
          description =
            "Stripe payout fee for #{payout.stripe_payout_id}"

          Repo.transaction(fn ->
            {:ok, fee_expense_entry} =
              create_entry(%{
                account_id: stripe_fee_account.id,
                payment_id: payout.payment_id,
                amount: fee_amount,
                debit_credit: :debit,
                description: description,
                related_entity_type: :administration,
                related_entity_id: payout.payment_id
              })

            {:ok, stripe_fee_deduction_entry} =
              create_entry(%{
                account_id: stripe_account.id,
                payment_id: payout.payment_id,
                amount: fee_amount,
                debit_credit: :credit,
                description: description,
                related_entity_type: :administration,
                related_entity_id: payout.payment_id
              })

            Ysc.Logging.info(
              "Booked payout-time Stripe fees to ledger",
              payout_id: payout.id,
              stripe_payout_id: payout.stripe_payout_id,
              fee_amount: Money.to_string!(fee_amount)
            )

            [fee_expense_entry, stripe_fee_deduction_entry]
          end)
        end
    end
  end

  defp payout_stripe_fees_already_booked?(payment_id)
       when is_binary(payment_id) do
    stripe_fee_account = get_account_by_name("stripe_fees")

    if is_nil(stripe_fee_account) do
      false
    else
      from(e in LedgerEntry,
        where: e.payment_id == ^payment_id,
        where: e.account_id == ^stripe_fee_account.id,
        where: e.debit_credit == "debit",
        where: like(e.description, "Stripe payout fee for %")
      )
      |> Repo.exists?()
    end
  end

  @doc """
  Backfills a missing Stripe processing fee ledger entry for a payment whose
  fee was never booked at payment time (see the invoice `charge_id`
  resolution fix - webhook-delivered invoices couldn't resolve a charge id,
  so the fee silently defaulted to $0 for every membership payment processed
  before that fix).

  Books the same double-entry as `process_payment/1`'s fee entry: debit
  `stripe_fees` (expense), credit `stripe_account` (reduce receivable).

  Idempotent: no-ops if a fee entry already exists for this payment.
  """
  def backfill_payment_stripe_fee(%Payment{} = payment, %Money{} = fee_amount) do
    require Ysc.Logging

    cond do
      not Money.positive?(fee_amount) ->
        {:ok, :no_fee}

      payment_stripe_fee_already_booked?(payment.id) ->
        Ysc.Logging.debug(
          "Payment Stripe fee already booked; skipping backfill",
          payment_id: payment.id
        )

        {:ok, :already_booked}

      true ->
        ensure_basic_accounts()

        stripe_fee_account = get_account_by_name("stripe_fees")
        stripe_account = get_account_by_name("stripe_account")

        if is_nil(stripe_fee_account) or is_nil(stripe_account) do
          {:error, :accounts_not_found}
        else
          Repo.transaction(fn ->
            {:ok, fee_expense_entry} =
              create_entry(%{
                account_id: stripe_fee_account.id,
                payment_id: payment.id,
                amount: fee_amount,
                debit_credit: :debit,
                description:
                  "Stripe processing fee for payment #{payment.reference_id}",
                related_entity_type: :administration,
                related_entity_id: payment.id
              })

            {:ok, stripe_fee_deduction_entry} =
              create_entry(%{
                account_id: stripe_account.id,
                payment_id: payment.id,
                amount: fee_amount,
                debit_credit: :credit,
                description:
                  "Stripe fee deduction from receivable - #{payment.reference_id}",
                related_entity_type: :administration,
                related_entity_id: payment.id
              })

            Ysc.Logging.info("Backfilled missing payment Stripe fee",
              payment_id: payment.id,
              fee_amount: Money.to_string!(fee_amount)
            )

            [fee_expense_entry, stripe_fee_deduction_entry]
          end)
        end
    end
  end

  defp payment_stripe_fee_already_booked?(payment_id)
       when is_binary(payment_id) do
    stripe_fee_account = get_account_by_name("stripe_fees")

    if is_nil(stripe_fee_account) do
      false
    else
      from(e in LedgerEntry,
        where: e.payment_id == ^payment_id,
        where: e.account_id == ^stripe_fee_account.id,
        where: e.debit_credit == "debit",
        where: like(e.description, "Stripe processing fee for %")
      )
      |> Repo.exists?()
    end
  end

  @doc """
  Lists Stripe-provided, invoice-billed payments (membership/subscription
  payments) with no Stripe processing fee ledger entry booked.

  These are payments affected by the invoice `charge_id` resolution bug:
  webhook-delivered invoices never carry an expanded `payments` collection,
  so `extract_stripe_fee_from_invoice/1` couldn't resolve a charge and fell
  back to a $0 fee, silently skipping the fee entry every time.
  """
  def list_payments_missing_stripe_fee(opts \\ []) do
    limit = Keyword.get(opts, :limit, 1000)
    stripe_fee_account = get_account_by_name("stripe_fees")

    if is_nil(stripe_fee_account) do
      []
    else
      fee_booked_payment_ids =
        from(e in LedgerEntry,
          where: e.account_id == ^stripe_fee_account.id,
          where: e.debit_credit == "debit",
          where: like(e.description, "Stripe processing fee for %"),
          select: e.payment_id,
          distinct: true
        )

      from(p in Payment,
        where: p.external_provider == :stripe,
        where: like(p.external_payment_id, "in_%"),
        where: p.status == :completed,
        where: p.id not in subquery(fee_booked_payment_ids),
        order_by: [asc: p.payment_date],
        limit: ^limit
      )
      |> Repo.all()
    end
  end

  ## Payout Management

  @doc """
  Creates a payout record.
  """
  def create_payout(attrs \\ %{}) do
    %Payout{}
    |> Payout.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Gets a payout by Stripe payout ID.
  """
  def get_payout_by_stripe_id(stripe_payout_id) do
    Repo.get_by(Payout, stripe_payout_id: stripe_payout_id)
  end

  @doc """
  Every refund recorded against a payment, newest first, with all columns.

  `list_refunds_for_payment/1` is the slim version for the treasurer table;
  this one returns whole `Refund` rows.
  """
  def list_payment_refunds(payment_id) do
    payment_id
    |> payment_refunds_query()
    |> Repo.all()
  end

  defp payment_refunds_query(payment_id) do
    from(r in Refund,
      where: r.payment_id == ^payment_id,
      order_by: [desc: r.inserted_at]
    )
  end

  @doc """
  Loads the payment's payment method (re-using it if already loaded).
  """
  def preload_payment_method(%Payment{} = payment) do
    Repo.preload(payment, :payment_method)
  end

  @doc false
  def ci_query_explain_payment_refunds_query do
    payment_refunds_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc """
  Gets the payout whose ledger payment is `payment_id`, or `nil`.

  A payout is recorded as a payment of its own; the payments table links to
  it from that side.
  """
  def get_payout_by_payment_id(payment_id) do
    Repo.one(from p in Payout, where: p.payment_id == ^payment_id, limit: 1)
  end

  @doc """
  Clears a payout's QuickBooks sync state so it can be synced again.

  Raises `Ecto.NoResultsError` if the payout does not exist. The caller is
  responsible for enqueuing the sync job.
  """
  def reset_payout_quickbooks_sync(payout_id) do
    Payout
    |> Repo.get!(payout_id)
    |> Payout.changeset(%{
      quickbooks_sync_status: nil,
      quickbooks_sync_error: nil,
      quickbooks_last_sync_attempt_at: nil
    })
    |> Repo.update()
  end

  @doc """
  True when `payment_id` has a ledger entry that relates it to an event, i.e.
  the payment bought event tickets.
  """
  def payment_has_event_entry?(payment_id) do
    Repo.exists?(
      from e in LedgerEntry,
        where: e.payment_id == ^payment_id,
        where: e.related_entity_type == :event
    )
  end

  @doc """
  Gets the booking a payment paid for, if that booking is `:complete`.
  """
  def get_complete_booking_for_payment(payment_id) do
    Repo.one(
      from e in LedgerEntry,
        join: b in Booking,
        on: e.related_entity_id == b.id,
        where: e.payment_id == ^payment_id,
        where: e.related_entity_type == :booking,
        where: b.status == :complete,
        limit: 1,
        select: b
    )
  end

  @doc """
  Gets a payout by ID with preloaded payments and refunds (including their users).

  Used by Stripe webhooks and reconciliation, which need full payment/refund
  rows. Treasurer UI should call `get_payout_for_admin/1` instead.
  """
  def get_payout!(id) do
    Repo.get!(Payout, id)
    |> Repo.preload([:payment, payments: :user, refunds: :user])
  end

  @doc """
  Gets a payout for the treasurer payout modal.

  Associated payments and refunds skip QuickBooks `quickbooks_response` JSON
  and Stripe ids the table never renders. Members are a slim name/email
  preload. The payout's own ledger payment row is not loaded — the modal
  never shows it.
  """
  def get_payout_for_admin(id) do
    id
    |> payout_for_admin_query()
    |> Repo.one()
    |> case do
      nil ->
        nil

      payout ->
        %{
          payout
          | payments: put_guest_buyers(payout.payments, & &1.id),
            refunds: put_guest_buyers(payout.refunds, & &1.payment_id)
        }
    end
  end

  defp payout_for_admin_query(id) do
    user_query = admin_payment_user_query()

    payment_query =
      from(p in Payment,
        select: struct(p, ^@admin_payout_payment_fields),
        preload: [user: ^user_query]
      )

    refund_query =
      from(r in Refund,
        select: struct(r, ^@admin_payout_refund_fields),
        preload: [user: ^user_query]
      )

    from(p in Payout,
      where: p.id == ^id,
      select: struct(p, ^@admin_payout_detail_fields),
      preload: [payments: ^payment_query, refunds: ^refund_query]
    )
  end

  # Payout linking only needs identity + log fields. Skip QuickBooks JSON
  # and the user / payment-method blobs the join does not use.
  @payout_link_payment_fields [
    :id,
    :external_payment_id,
    :reference_id,
    :amount
  ]
  @payout_link_refund_fields [
    :id,
    :external_refund_id,
    :reference_id,
    :amount,
    :payment_id
  ]

  @doc """
  Links a payment to a payout.

  Idempotent: a second call for an already-linked pair is a no-op. Does not
  reload the payout; callers that need `payments` should preload after.
  """
  def link_payment_to_payout(payout, payment) do
    link_payments_to_payout(payout, [payment])
  end

  @doc """
  Links many payments to a payout in one `INSERT ... ON CONFLICT DO NOTHING`.

  A busy week's payout can include hundreds of charges. The previous per-charge
  existence check + insert + `Repo.reload!` was three queries per payment.
  """
  def link_payments_to_payout(%Payout{} = payout, payments)
      when is_list(payments) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    payout_id_binary = dump_ulid(payout.id)

    rows =
      payments
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)
      |> Enum.map(fn payment ->
        %{
          id: dump_ulid!(Ecto.ULID.generate()),
          payout_id: payout_id_binary,
          payment_id: dump_ulid(payment.id),
          inserted_at: now,
          updated_at: now
        }
      end)

    case rows do
      [] ->
        {:ok, payout}

      rows ->
        Repo.insert_all("payout_payments", rows,
          on_conflict: :nothing,
          conflict_target: [:payout_id, :payment_id]
        )

        {:ok, payout}
    end
  end

  @doc """
  Records that a payout's Stripe balance transactions were fetched and linked,
  which lets QuickBooks sync create its deposit.
  """
  def mark_payout_linked(%Payout{} = payout) do
    payout
    |> Ecto.Changeset.change(
      linked_at: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update()
  end

  @doc """
  Links a refund to a payout.

  Idempotent. Does not reload the payout.
  """
  def link_refund_to_payout(payout, refund) do
    link_refunds_to_payout(payout, [refund])
  end

  @doc """
  Links many refunds to a payout in one `INSERT ... ON CONFLICT DO NOTHING`.
  """
  def link_refunds_to_payout(%Payout{} = payout, refunds)
      when is_list(refunds) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    payout_id_binary = dump_ulid(payout.id)

    rows =
      refunds
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)
      |> Enum.map(fn refund ->
        %{
          id: dump_ulid!(Ecto.ULID.generate()),
          payout_id: payout_id_binary,
          refund_id: dump_ulid(refund.id),
          inserted_at: now,
          updated_at: now
        }
      end)

    case rows do
      [] ->
        {:ok, payout}

      rows ->
        Repo.insert_all("payout_refunds", rows,
          on_conflict: :nothing,
          conflict_target: [:payout_id, :refund_id]
        )

        {:ok, payout}
    end
  end

  defp dump_ulid(ulid) do
    case Ecto.ULID.dump(ulid) do
      {:ok, binary} -> binary
      _ -> ulid
    end
  end

  defp dump_ulid!(ulid) do
    case Ecto.ULID.dump(ulid) do
      {:ok, binary} -> binary
      _ -> raise "Failed to dump ULID to binary"
    end
  end

  @doc """
  Gets all payments linked to a payout with preloaded associations.
  """
  def get_payout_payments(payout_id) do
    # Convert ULID to binary for comparison with join table's binary_id column
    payout_id_binary =
      cond do
        is_binary(payout_id) and byte_size(payout_id) == 16 ->
          # Already a binary UUID
          payout_id

        is_binary(payout_id) ->
          # ULID string, convert to binary
          case Ecto.ULID.dump(payout_id) do
            {:ok, binary} -> binary
            _ -> payout_id
          end

        true ->
          payout_id
      end

    from(p in Payment,
      join: pp in "payout_payments",
      on: pp.payment_id == p.id,
      where: pp.payout_id == ^payout_id_binary,
      preload: [:user, :payment_method]
    )
    |> Repo.all()
  end

  @doc """
  Gets all refunds linked to a payout.
  """
  def get_payout_refunds(payout_id) do
    # Convert ULID to binary for comparison with join table's binary_id column
    payout_id_binary =
      cond do
        is_binary(payout_id) and byte_size(payout_id) == 16 ->
          # Already a binary UUID
          payout_id

        is_binary(payout_id) ->
          # ULID string, convert to binary
          case Ecto.ULID.dump(payout_id) do
            {:ok, binary} -> binary
            _ -> payout_id
          end

        true ->
          payout_id
      end

    from(r in Refund,
      join: pr in "payout_refunds",
      on: pr.refund_id == r.id,
      where: pr.payout_id == ^payout_id_binary,
      preload: [:payment, :user]
    )
    |> Repo.all()
  end

  ## Credit Management

  @doc """
  Adds credit to a user's account.

  ## Parameters:
  - `user_id`: User to credit
  - `amount`: Credit amount
  - `reason`: Reason for credit
  - `entity_type`: Type of entity (optional)
  - `entity_id`: Entity ID (optional)
  """
  def add_credit(attrs) do
    %{
      user_id: user_id,
      amount: amount,
      reason: reason,
      entity_type: entity_type,
      entity_id: entity_id
    } = attrs

    ensure_basic_accounts()

    Repo.transaction(fn ->
      # Create a virtual payment for the credit
      {:ok, credit_payment} =
        create_payment(%{
          user_id: user_id,
          amount: amount,
          external_provider: :stripe,
          external_payment_id: "credit_#{Ecto.ULID.generate()}",
          status: :completed,
          payment_date: DateTime.utc_now()
        })

      # Create transaction
      {:ok, transaction} =
        create_transaction(%{
          type: :adjustment,
          payment_id: credit_payment.id,
          total_amount: amount,
          status: :completed
        })

      # Create double-entry entries
      entries =
        create_credit_entries(%{
          payment: credit_payment,
          transaction: transaction,
          amount: amount,
          reason: reason,
          entity_type: entity_type,
          entity_id: entity_id
        })

      {credit_payment, transaction, entries}
    end)
  end

  @doc """
  Creates double-entry ledger entries for a credit.
  """
  def create_credit_entries(attrs) do
    %{
      payment: payment,
      amount: amount,
      reason: reason,
      entity_type: entity_type,
      entity_id: entity_id
    } = attrs

    entries = []

    cash_account = get_account_by_name("cash")
    accounts_receivable_account = get_account_by_name("accounts_receivable")

    # Entry 1: Debit Accounts Receivable (Asset)
    {:ok, ar_entry} =
      create_entry(%{
        account_id: accounts_receivable_account.id,
        payment_id: payment.id,
        amount: amount,
        debit_credit: :debit,
        description: "Credit issued: #{reason}",
        related_entity_type: entity_type || :administration,
        related_entity_id: entity_id || payment.id
      })

    entries = [ar_entry | entries]

    # Entry 2: Credit Cash (Asset) - This represents the liability to the customer
    {:ok, cash_entry} =
      create_entry(%{
        account_id: cash_account.id,
        payment_id: payment.id,
        amount: amount,
        debit_credit: :credit,
        description: "Customer credit liability: #{reason}",
        related_entity_type: entity_type || :administration,
        related_entity_id: entity_id || payment.id
      })

    entries = [cash_entry | entries]

    entries
  end

  ## Query Functions

  @doc """
  Gets all ledger entries for a payment.
  """
  def get_entries_by_payment(payment_id) do
    from(e in LedgerEntry,
      where: e.payment_id == ^payment_id,
      preload: [:account]
    )
    |> Repo.all()
  end

  @doc """
  Gets all ledger entries for a specific refund.
  """
  def get_entries_by_refund(refund_id) do
    from(e in LedgerEntry,
      where: e.refund_id == ^refund_id,
      preload: [:account]
    )
    |> Repo.all()
  end

  @doc """
  Checks whether a payment has revenue debit entries, which are exclusively
  created by `create_refund_entries`. Used as a backward-compatible fallback
  for refunds processed before Feb 3, 2026, when the `refund_id` column did
  not yet exist on `ledger_entries`.
  """
  def payment_has_revenue_debit_entries?(payment_id) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.payment_id == ^payment_id,
      where: a.account_type == "revenue",
      where: e.debit_credit == "debit"
    )
    |> Repo.exists?()
  end

  @doc """
  Gets the related entity (booking or ticket order) for a payment.

  Booking rows are slim `select: struct` loads (reference/dates/status).
  Ticket orders load event title and ticket ids only — not event body HTML,
  ticket-tier copy, the paying user, or the payment row. Refund emails
  refetch the full booking / ticket order before rendering.

  Returns:
  - `{:booking, booking}` if payment is for a booking
  - `{:ticket_order, ticket_order}` if payment is for a ticket order
  - `nil` if no related entity found
  """
  def get_payment_related_entity(payment) do
    case Repo.one(payment_related_booking_id_query(payment.id)) do
      nil ->
        case Repo.one(related_ticket_order_query(payment.id)) do
          nil -> related_merch_order(payment.id)
          ticket_order -> {:ticket_order, ticket_order}
        end

      booking_id ->
        case Repo.one(related_booking_query(booking_id)) do
          nil -> nil
          booking -> {:booking, booking}
        end
    end
  end

  defp related_merch_order(payment_id) do
    entry_order_ids =
      from(e in LedgerEntry,
        where: e.payment_id == ^payment_id and e.related_entity_type == :merch,
        where: not is_nil(e.related_entity_id),
        select: e.related_entity_id
      )

    from(o in Ysc.Merch.Order,
      where: o.payment_id == ^payment_id or o.id in subquery(entry_order_ids),
      preload: [items: ^from(i in Ysc.Merch.OrderItem, order_by: i.inserted_at)],
      limit: 1
    )
    |> Repo.one()
    |> case do
      nil -> nil
      order -> {:merch_order, order}
    end
  end

  defp payment_related_booking_id_query(payment_id) do
    from(e in LedgerEntry,
      where: e.payment_id == ^payment_id,
      where: e.related_entity_type == :booking,
      where: not is_nil(e.related_entity_id),
      select: e.related_entity_id,
      limit: 1
    )
  end

  defp related_booking_query(booking_id) do
    from(b in Booking,
      where: b.id == ^booking_id,
      select: struct(b, ^@related_booking_fields)
    )
  end

  defp related_ticket_order_query(payment_id) do
    event_query = history_event_query()

    ticket_query =
      from(t in Ticket, select: struct(t, ^@related_ticket_fields))

    from(to in TicketOrder,
      where: to.payment_id == ^payment_id,
      select: struct(to, ^@related_ticket_order_fields),
      preload: [event: ^event_query, tickets: ^ticket_query],
      limit: 1
    )
  end

  @doc """
  Stripe payment ledger entries for a booking, oldest first, with each
  entry's payment and payment method preloaded.

  A booking can have several (a modification pays a difference), and a payment
  can appear on more than one entry, so callers that list payments should
  de-duplicate.
  """
  def list_stripe_payment_entries_for_booking(booking_id) do
    booking_id
    |> stripe_payment_entries_for_booking_query()
    |> Repo.all()
  end

  @doc """
  Payments for a booking via its ledger entries, newest first (admin booking
  detail).

  Selects `@booking_detail_payment_fields` only — no member, payment method,
  or QuickBooks JSON. `Refunds.issue/3` still has id, amount, Stripe id, and
  provider on these structs.
  """
  def list_payments_for_booking(booking_id) do
    booking_id
    |> payments_for_booking_query()
    |> Repo.all()
  end

  @doc """
  Refunds of the payments made for a booking, newest first (admin booking
  detail).

  Selects `@booking_detail_refund_fields` only — no payment/user preloads or
  QuickBooks JSON.
  """
  def list_refunds_for_booking(booking_id) do
    booking_id
    |> booking_payment_ids_query()
    |> Repo.all()
    |> case do
      [] ->
        []

      payment_ids ->
        payment_ids
        |> refunds_for_payments_query()
        |> Repo.all()
    end
  end

  defp payments_for_booking_query(booking_id) do
    from(p in Payment,
      join: e in LedgerEntry,
      on: e.payment_id == p.id,
      where: e.related_entity_type == ^:booking,
      where: e.related_entity_id == ^booking_id,
      select: struct(p, ^@booking_detail_payment_fields),
      order_by: [desc: p.payment_date],
      distinct: true
    )
  end

  defp booking_payment_ids_query(booking_id) do
    from(e in LedgerEntry,
      where: e.related_entity_type == ^:booking,
      where: e.related_entity_id == ^booking_id,
      where: not is_nil(e.payment_id),
      select: e.payment_id,
      distinct: true
    )
  end

  defp refunds_for_payments_query(payment_ids) do
    from(r in Refund,
      where: r.payment_id in ^payment_ids,
      select: struct(r, ^@booking_detail_refund_fields),
      order_by: [desc: r.inserted_at]
    )
  end

  @doc false
  def ci_query_explain_payments_for_booking_query do
    payments_for_booking_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_refunds_for_booking_query do
    refunds_for_payments_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  defp stripe_payment_entries_for_booking_query(booking_id) do
    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: e.related_entity_type == ^:booking,
      where: e.related_entity_id == ^booking_id,
      where: e.debit_credit == "debit",
      where: a.name == "stripe_account",
      where: not is_nil(e.payment_id),
      preload: [payment: :payment_method],
      order_by: [asc: e.inserted_at]
    )
  end

  @doc """
  Refunds shown on the treasurer payment-detail modal.

  Skips the member row and QuickBooks `quickbooks_response` JSON — the
  table only renders reference, amount, reason, status, QB status, and date.
  """
  def list_refunds_for_payment(payment_id) do
    payment_id
    |> list_refunds_for_payment_query()
    |> Repo.all()
  end

  defp list_refunds_for_payment_query(payment_id) do
    from(r in Refund,
      where: r.payment_id == ^payment_id,
      select: struct(r, ^@admin_refund_list_fields),
      order_by: [desc: r.inserted_at]
    )
  end

  @doc """
  Returns the subset of `payment_ids` that have at least one ledger refund.

  One `WHERE payment_id IN (...)` instead of N `list_refunds_for_payment/1`
  round-trips. Prefer `refund_totals_by_payment_id/1` when callers need to
  know *how much* was refunded (e.g. full vs partial).
  """
  def payment_ids_with_refunds([]), do: MapSet.new()

  def payment_ids_with_refunds(payment_ids) when is_list(payment_ids) do
    payment_ids
    |> refund_totals_by_payment_id()
    |> Map.keys()
    |> MapSet.new()
  end

  @doc """
  Returns `%{payment_id => total_refunded_money}` for the given payment ids.

  One grouped `refunds` query instead of N per-payment loads. Used by the
  event-cancellation refund modal so a *partial* refund cannot be labeled
  "Refunded" when money remains on the payment.
  """
  def refund_totals_by_payment_id([]), do: %{}

  def refund_totals_by_payment_id(payment_ids) when is_list(payment_ids) do
    ids = Enum.reject(payment_ids, &is_nil/1)

    case ids do
      [] ->
        %{}

      [_ | _] ->
        ids
        |> refund_totals_by_payment_id_query()
        |> Repo.all()
        |> Map.new(fn {payment_id, sum} ->
          {payment_id, Ysc.MoneyHelper.usd_from_db_sum(sum)}
        end)
    end
  end

  defp payment_ids_with_refunds_query(payment_ids) do
    from(r in Refund,
      where: r.payment_id in ^payment_ids,
      distinct: true,
      select: r.payment_id
    )
  end

  defp refund_totals_by_payment_id_query(payment_ids) do
    from(r in Refund,
      where: r.payment_id in ^payment_ids,
      group_by: r.payment_id,
      select: {r.payment_id, sum(fragment("(?.amount).amount", r))}
    )
  end

  @doc """
  Ledger lines shown on the treasurer payment-detail modal.

  Account is name + type only. Do not JOIN the payment or refund rows —
  they are already loaded separately for the same modal.
  """
  def list_ledger_entries_for_payment(payment_id) do
    payment_id
    |> list_ledger_entries_for_payment_query()
    |> Repo.all()
  end

  defp list_ledger_entries_for_payment_query(payment_id) do
    account_query = admin_ledger_account_query()

    from(e in LedgerEntry,
      where: e.payment_id == ^payment_id,
      preload: [account: ^account_query],
      order_by: [desc: e.inserted_at]
    )
  end

  defp admin_ledger_account_query do
    from(a in LedgerAccount,
      select: struct(a, ^@admin_ledger_account_fields)
    )
  end

  @doc """
  Gets a single ledger entry by ID with preloaded associations.
  """
  def get_entry(id) do
    from(e in LedgerEntry,
      where: e.id == ^id,
      preload: [:account, :payment]
    )
    |> Repo.one()
  end

  @doc """
  Updates a ledger entry and its corresponding entry to maintain double-entry balance.

  This is a development tool and should be used with caution.
  When updating an entry's amount, the corresponding entry (same payment_id, opposite debit_credit)
  will be updated to maintain balance.
  """
  def update_entry_with_balance(entry_id, attrs) do
    Repo.transaction(fn ->
      entry = get_entry(entry_id)

      if is_nil(entry) do
        Repo.rollback({:error, :not_found})
      end

      # If amount is being changed and entry has a payment, find and update the corresponding entry
      updated_entry =
        if Map.has_key?(attrs, :amount) && entry.payment_id do
          new_amount = Map.get(attrs, :amount, entry.amount)

          # Find the corresponding entry (same payment, opposite debit_credit, same amount)
          # We look for entries with the same amount to find the matching pair
          # Convert to string to handle EctoEnum atoms
          entry_debit_credit_str = to_string(entry.debit_credit)

          opposite_type =
            if entry_debit_credit_str == "debit", do: "credit", else: "debit"

          # Find the corresponding entry by loading matching entries and filtering in Elixir
          # This avoids PostgreSQL type recognition issues with Money composite types in WHERE clauses
          # The fragment approach can fail with "wrong_object_type" errors
          candidate_entries =
            from(e in LedgerEntry,
              where: e.payment_id == ^entry.payment_id,
              where: e.debit_credit == ^opposite_type,
              where: e.id != ^entry.id,
              preload: [:account]
            )
            |> Repo.all()

          # Find the entry with matching amount by comparing Money values
          corresponding_entry =
            Enum.find(candidate_entries, fn candidate ->
              Money.equal?(candidate.amount, entry.amount)
            end)

          # Update the main entry
          case update_entry(entry, attrs) do
            {:ok, updated_entry} ->
              # If we found a corresponding entry, update it too to maintain balance
              if corresponding_entry do
                case update_entry(corresponding_entry, %{amount: new_amount}) do
                  {:ok, _updated_corresponding} ->
                    updated_entry

                  {:error, changeset} ->
                    Repo.rollback(
                      {:error, {:corresponding_entry_update_failed, changeset}}
                    )
                end
              else
                # No corresponding entry found - this might be okay for some entries
                # but we'll still update the main entry
                updated_entry
              end

            {:error, changeset} ->
              Repo.rollback({:error, changeset})
          end
        else
          # No amount change, just update the entry normally
          case update_entry(entry, attrs) do
            {:ok, updated_entry} -> updated_entry
            {:error, changeset} -> Repo.rollback({:error, changeset})
          end
        end

      # Reload with associations
      get_entry(updated_entry.id)
    end)
    |> case do
      {:ok, entry} -> {:ok, entry}
      {:error, {:error, :not_found}} -> {:error, :not_found}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  Updates a ledger entry.
  """
  def update_entry(%LedgerEntry{} = entry, attrs) do
    entry
    |> LedgerEntry.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Gets all payments for a user.
  """
  def get_payments_by_user(user_id) do
    from(p in Payment,
      where: p.user_id == ^user_id,
      preload: [:user, :payment_method],
      order_by: [desc: p.inserted_at]
    )
    |> Repo.all()
  end

  @doc """
  Gets all payments and free ticket orders for a user with enriched details (tickets, bookings, donations, membership).
  Returns items ordered by inserted_at (created date) descending.
  """
  def list_all_user_payments(user_id) do
    # Get all payments
    payments =
      from(p in Payment,
        where: p.user_id == ^user_id,
        preload: [:user, :payment_method],
        order_by: [desc: p.inserted_at]
      )
      |> Repo.all()
      |> Enum.map(&enrich_payment_with_details/1)

    # Get all free ticket orders (completed orders without payment_id)
    alias Ysc.Tickets.TicketOrder

    free_ticket_orders =
      from(to in TicketOrder,
        where: to.user_id == ^user_id,
        where: to.status == :completed,
        where: is_nil(to.payment_id),
        preload: [:event, tickets: :ticket_tier],
        order_by: [desc: to.inserted_at]
      )
      |> Repo.all()
      |> Enum.map(&enrich_free_ticket_order/1)

    # Combine and sort by inserted_at
    (payments ++ free_ticket_orders)
    |> Enum.sort_by(
      fn item ->
        case item do
          %{payment: payment} when not is_nil(payment) ->
            payment.inserted_at

          %{ticket_order: ticket_order} when not is_nil(ticket_order) ->
            ticket_order.inserted_at

          _ ->
            DateTime.utc_now()
        end
      end,
      {:desc, DateTime}
    )
  end

  @doc """
  Gets all payments for a specific subscription.
  Returns payments ordered by payment_date descending.
  """
  def get_payments_for_subscription(subscription_id) do
    from(p in Payment,
      join: e in LedgerEntry,
      on: e.payment_id == p.id,
      where: e.related_entity_type == "membership",
      where: e.related_entity_id == ^subscription_id,
      preload: [:user, :payment_method],
      order_by: [desc: p.payment_date],
      distinct: true
    )
    |> Repo.all()
  end

  @doc """
  Gets paginated payments and free ticket orders for a user with ticket order and membership information.
  Returns items ordered by inserted_at (created date) descending.

  Optimized to batch load all related data to avoid N+1 queries.
  Related rows are slim `select: struct` loads (event title, ticket-tier
  name, room name, plan price id). Do not SELECT event body HTML, Stripe
  payment-method `payload`, or unused room categories.

  ## Options

    * `:filter` - Limits results to a payment tab filter (`:all`, `:tahoe`,
      `:clear_lake`, `:events`, `:donations`, or `:membership`). Filtering happens
      in SQL before enrichment so unrelated ledger rows are not loaded.
  """
  def list_user_payments_paginated(
        user_id,
        page \\ 1,
        per_page \\ 20,
        opts \\ []
      ) do
    filter = normalize_payment_tab_filter(Keyword.get(opts, :filter, :all))

    total_count = count_user_payments_tab_total(user_id, filter)

    # Calculate offset
    offset = (page - 1) * per_page

    # We need to fetch more items than per_page to account for mixing payments and free orders
    # Fetch enough to cover the page, then sort and slice
    fetch_limit = per_page + offset + 10

    # Get payments with pagination (don't preload user - we already have it)
    payments =
      user_id
      |> payments_for_tab_query(filter)
      |> order_by([p], desc: p.inserted_at)
      |> limit(^fetch_limit)
      |> Repo.all()

    # Get free ticket orders (only mixed into :all and :events tabs)
    free_ticket_orders =
      if include_free_ticket_orders_in_tab?(filter) do
        user_id
        |> history_free_ticket_orders_query(fetch_limit)
        |> Repo.all()
      else
        []
      end

    # Batch enrich all payments at once (this will batch load payment_methods too)
    enriched_payments = batch_enrich_payments(payments)

    # Enrich free ticket orders (already preloaded, just need to format)
    enriched_free_orders =
      Enum.map(free_ticket_orders, &enrich_free_ticket_order/1)

    # Combine and sort by inserted_at
    all_items =
      (enriched_payments ++ enriched_free_orders)
      |> Enum.sort_by(
        fn item ->
          case item do
            %{payment: payment} when not is_nil(payment) ->
              payment.inserted_at

            %{ticket_order: ticket_order} when not is_nil(ticket_order) ->
              ticket_order.inserted_at

            _ ->
              DateTime.utc_now()
          end
        end,
        {:desc, DateTime}
      )

    # Apply pagination
    paginated_items = Enum.slice(all_items, offset, per_page)

    {paginated_items, total_count}
  end

  defp normalize_payment_tab_filter(filter)
       when filter in @payment_tab_filters,
       do: filter

  defp normalize_payment_tab_filter(_filter), do: :all

  defp include_free_ticket_orders_in_tab?(filter)
       when filter in [:all, :events],
       do: true

  defp include_free_ticket_orders_in_tab?(_filter), do: false

  defp payments_for_tab_query(user_id, :all) do
    from(p in Payment, where: p.user_id == ^user_id)
  end

  defp payments_for_tab_query(user_id, filter)
       when filter in [:events, :donations, :membership, :merch] do
    entity_type =
      case filter do
        :events -> :event
        :donations -> :donation
        :membership -> :membership
        :merch -> :merch
      end

    revenue_entity_payments_query(user_id, entity_type)
  end

  defp payments_for_tab_query(user_id, property)
       when property in [:tahoe, :clear_lake] do
    from(p in Payment,
      where: p.user_id == ^user_id,
      join: e in LedgerEntry,
      on: e.payment_id == p.id,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: a.account_type == ^"revenue",
      where: e.debit_credit == ^:credit,
      where: e.related_entity_type == ^:booking,
      join: b in Booking,
      on: b.id == e.related_entity_id,
      where: b.property == ^property,
      distinct: true
    )
  end

  defp revenue_entity_payments_query(user_id, entity_type) do
    from(p in Payment,
      where: p.user_id == ^user_id,
      join: e in LedgerEntry,
      on: e.payment_id == p.id,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: a.account_type == ^"revenue",
      where: e.debit_credit == ^:credit,
      where: e.related_entity_type == ^entity_type,
      distinct: true
    )
  end

  # One DB round-trip instead of two separate count queries (member payments tab).
  defp count_user_payments_tab_total(user_id, :all) do
    user_id_binary =
      case Ecto.ULID.dump(user_id) do
        {:ok, binary} -> binary
        _ -> user_id
      end

    case Repo.query!(
           """
           SELECT
             (SELECT COUNT(*)::bigint FROM payments WHERE user_id = $1)
             +
             (SELECT COUNT(*)::bigint FROM ticket_orders
              WHERE user_id = $1
                AND status = 'completed'
                AND payment_id IS NULL)
           """,
           [user_id_binary]
         ) do
      %{rows: [[total]]} when not is_nil(total) -> total
      %{rows: [[nil]]} -> 0
      %{rows: []} -> 0
    end
  end

  defp count_user_payments_tab_total(user_id, :events) do
    count_filtered_payments(user_id, :events) +
      count_free_ticket_orders_for_user(user_id)
  end

  defp count_user_payments_tab_total(user_id, filter) do
    count_filtered_payments(user_id, filter)
  end

  defp count_filtered_payments(user_id, filter) do
    user_id
    |> payments_for_tab_query(filter)
    |> subquery()
    |> select([p], count(p.id))
    |> Repo.one()
    |> Kernel.||(0)
  end

  defp count_free_ticket_orders_for_user(user_id) do
    alias Ysc.Tickets.TicketOrder

    from(to in TicketOrder,
      where: to.user_id == ^user_id,
      where: to.status == :completed,
      where: is_nil(to.payment_id),
      select: count(to.id)
    )
    |> Repo.one()
    |> Kernel.||(0)
  end

  # Batch enrich payments to avoid N+1 queries
  defp batch_enrich_payments(payments) when payments == [], do: []

  defp batch_enrich_payments(payments) do
    payment_ids = Enum.map(payments, & &1.id)

    # Batch load payment methods for all payments
    payment_method_ids =
      payments
      |> Enum.map(& &1.payment_method_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    payment_methods_map =
      if payment_method_ids != [] do
        payment_method_ids
        |> history_payment_methods_query()
        |> Repo.all()
        |> Enum.map(fn pm -> {pm.id, pm} end)
        |> Map.new()
      else
        %{}
      end

    # Attach payment methods to payments
    payments =
      Enum.map(payments, fn payment ->
        payment_method =
          if payment.payment_method_id,
            do: Map.get(payment_methods_map, payment.payment_method_id),
            else: nil

        %{payment | payment_method: payment_method}
      end)

    # Batch load all revenue entries for all payments (no account preload —
    # the join already filters to revenue credits; the UI never renders
    # the account row).
    revenue_entries_map =
      payment_ids
      |> history_revenue_entries_query()
      |> Repo.all()
      |> Enum.group_by(& &1.payment_id)
      |> Enum.map(fn {payment_id, entries} ->
        {payment_id, List.first(entries)}
      end)
      |> Map.new()

    # Extract entity types and IDs
    event_payment_ids =
      revenue_entries_map
      |> Enum.filter(fn {_id, entry} ->
        entry && entry.related_entity_type == :event
      end)
      |> Enum.map(fn {id, _entry} -> id end)

    booking_payment_ids =
      revenue_entries_map
      |> Enum.filter(fn {_id, entry} ->
        entry && entry.related_entity_type == :booking
      end)
      |> Enum.map(fn {id, _entry} -> id end)

    membership_payment_ids =
      revenue_entries_map
      |> Enum.filter(fn {_id, entry} ->
        entry && entry.related_entity_type == :membership
      end)
      |> Enum.map(fn {id, _entry} -> id end)

    merch_orders_map = batch_load_merch_orders(revenue_entries_map)

    # Batch load ticket orders for event payments (event title + ticket
    # status/tier name only — no event body HTML or tier descriptions).
    ticket_orders_map =
      if event_payment_ids != [] do
        event_payment_ids
        |> history_ticket_orders_for_payments_query()
        |> Repo.all()
        |> Enum.group_by(& &1.payment_id)
        |> Enum.map(fn {payment_id, orders} ->
          {payment_id, List.first(orders)}
        end)
        |> Map.new()
      else
        %{}
      end

    # Batch load bookings for booking payments
    bookings_map =
      if booking_payment_ids != [] do
        booking_entity_ids =
          revenue_entries_map
          |> Enum.filter(fn {id, entry} ->
            id in booking_payment_ids && entry && entry.related_entity_id
          end)
          |> Enum.map(fn {_id, entry} -> entry.related_entity_id end)

        if booking_entity_ids != [] do
          booking_entity_ids
          |> history_bookings_query()
          |> Repo.all()
          |> Enum.map(fn booking -> {booking.id, booking} end)
          |> Map.new()
        else
          %{}
        end
      else
        %{}
      end

    # Create a reverse map from payment_id to booking_id for lookup
    payment_to_booking_id_map =
      revenue_entries_map
      |> Enum.filter(fn {_id, entry} ->
        entry && entry.related_entity_type == :booking
      end)
      |> Enum.map(fn {payment_id, entry} ->
        {payment_id, entry.related_entity_id}
      end)
      |> Map.new()

    # Batch load subscriptions for membership payments
    subscriptions_map =
      if membership_payment_ids != [] do
        subscription_ids =
          revenue_entries_map
          |> Enum.filter(fn {id, entry} ->
            id in membership_payment_ids && entry && entry.related_entity_id
          end)
          |> Enum.map(fn {_id, entry} -> entry.related_entity_id end)

        if subscription_ids != [] do
          subscription_ids
          |> history_subscriptions_query()
          |> Repo.all()
          |> Enum.map(fn subscription -> {subscription.id, subscription} end)
          |> Map.new()
        else
          %{}
        end
      else
        %{}
      end

    # Create a reverse map from payment_id to subscription_id for lookup
    payment_to_subscription_id_map =
      revenue_entries_map
      |> Enum.filter(fn {_id, entry} ->
        entry && entry.related_entity_type == :membership
      end)
      |> Enum.map(fn {payment_id, entry} ->
        {payment_id, entry.related_entity_id}
      end)
      |> Map.new()

    refund_data_map = refund_data_map_for_payments(payment_ids)

    # Enrich each payment using the preloaded data
    Enum.map(payments, fn payment ->
      revenue_entry = Map.get(revenue_entries_map, payment.id)

      entity_type =
        if revenue_entry, do: revenue_entry.related_entity_type, else: nil

      ticket_order = Map.get(ticket_orders_map, payment.id)

      booking_id = Map.get(payment_to_booking_id_map, payment.id)
      booking = if booking_id, do: Map.get(bookings_map, booking_id), else: nil

      subscription_id = Map.get(payment_to_subscription_id_map, payment.id)

      subscription =
        if subscription_id,
          do: Map.get(subscriptions_map, subscription_id),
          else: nil

      merch_order = Map.get(merch_orders_map, payment.id)

      %{
        payment: payment,
        type: determine_payment_type(entity_type),
        ticket_order: ticket_order,
        event: if(ticket_order, do: ticket_order.event, else: nil),
        booking: booking,
        subscription: subscription,
        merch_order: merch_order,
        refund_data: Map.get(refund_data_map, payment.id),
        description:
          build_payment_description(%{
            entity_type: entity_type,
            ticket_order: ticket_order,
            booking: booking,
            subscription: subscription,
            merch_order: merch_order,
            revenue_entry: revenue_entry
          })
      }
    end)
  end

  # Merch purchases, keyed by payment id. Only what the payments list renders.
  defp batch_load_merch_orders(revenue_entries_map) do
    order_id_by_payment =
      for {payment_id, %{related_entity_type: :merch, related_entity_id: id}}
          when not is_nil(id) <- revenue_entries_map,
          into: %{},
          do: {payment_id, id}

    if order_id_by_payment == %{} do
      %{}
    else
      orders =
        from(o in Ysc.Merch.Order,
          where: o.id in ^Map.values(order_id_by_payment),
          preload: [
            items: ^from(i in Ysc.Merch.OrderItem, order_by: i.inserted_at)
          ]
        )
        |> Repo.all()
        |> Map.new(&{&1.id, &1})

      for {payment_id, order_id} <- order_id_by_payment,
          order = Map.get(orders, order_id),
          into: %{},
          do: {payment_id, order}
    end
  end

  defp refund_data_map_for_payments([]), do: %{}

  defp refund_data_map_for_payments(payment_ids) do
    from(r in Refund,
      where: r.payment_id in ^payment_ids,
      order_by: [desc: r.inserted_at]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.payment_id)
    |> Enum.map(fn {payment_id, refunds} ->
      {payment_id, build_refund_data_from_refunds(refunds)}
    end)
    |> Map.new()
  end

  defp build_refund_data_from_refunds(refunds) do
    processed_total =
      Enum.reduce(refunds, Money.new(0, :USD), fn refund, acc ->
        case Money.add(acc, refund.amount) do
          {:ok, sum} -> sum
          _ -> acc
        end
      end)

    if Money.positive?(processed_total) do
      %{
        processed_refunds: refunds,
        total_refunded: processed_total
      }
    end
  end

  defp enrich_payment_with_details(payment) do
    # Get the revenue ledger entry to determine payment type
    revenue_entry = get_revenue_entry_for_payment(payment.id)

    entity_type =
      if revenue_entry, do: revenue_entry.related_entity_type, else: nil

    entity_id = if revenue_entry, do: revenue_entry.related_entity_id, else: nil

    # Get ticket order if this is an event payment
    ticket_order =
      if entity_type == :event do
        case from(to in Ysc.Tickets.TicketOrder,
               where: to.payment_id == ^payment.id,
               preload: [:event, tickets: :ticket_tier]
             )
             |> Repo.one() do
          nil -> nil
          order -> Repo.preload(order, [:event, tickets: :ticket_tier])
        end
      else
        nil
      end

    # Get booking if this is a booking payment
    booking =
      if entity_type == :booking && entity_id do
        try do
          booking = Repo.get!(Ysc.Bookings.Booking, entity_id)
          Repo.preload(booking, rooms: :room_category)
        rescue
          Ecto.NoResultsError -> nil
        end
      else
        nil
      end

    # Get membership subscription if this is a membership payment
    subscription =
      if entity_type == :membership && entity_id do
        # get_subscription already preloads subscription_items
        subscription = Ysc.Subscriptions.get_subscription(entity_id)
        # Ensure subscription_items are loaded
        if subscription do
          case subscription.subscription_items do
            %Ecto.Association.NotLoaded{} ->
              Repo.preload(subscription, :subscription_items)

            _ ->
              subscription
          end
        else
          nil
        end
      else
        nil
      end

    merch_order =
      if entity_type == :merch && entity_id do
        Repo.get(Ysc.Merch.Order, entity_id)
        |> case do
          nil -> nil
          order -> Repo.preload(order, :items)
        end
      end

    payment_info = %{
      payment: payment,
      type: determine_payment_type(entity_type),
      ticket_order: ticket_order,
      event: if(ticket_order, do: ticket_order.event, else: nil),
      booking: booking,
      subscription: subscription,
      merch_order: merch_order,
      description:
        build_payment_description(%{
          entity_type: entity_type,
          ticket_order: ticket_order,
          booking: booking,
          subscription: subscription,
          merch_order: merch_order,
          revenue_entry: revenue_entry
        })
    }

    payment_info
  end

  defp determine_payment_type(:membership), do: :membership
  defp determine_payment_type(:event), do: :ticket
  defp determine_payment_type(:booking), do: :booking
  defp determine_payment_type(:donation), do: :donation
  defp determine_payment_type(:merch), do: :merch
  defp determine_payment_type(_), do: :unknown

  defp enrich_free_ticket_order(ticket_order) do
    ticket_order = Repo.preload(ticket_order, history_ticket_order_preloads())

    description = build_ticket_order_description(ticket_order)

    %{
      payment: nil,
      refund_data: nil,
      type: :ticket,
      ticket_order: ticket_order,
      event: ticket_order.event,
      booking: nil,
      subscription: nil,
      merch_order: nil,
      description: description
    }
  end

  defp build_ticket_order_description(ticket_order) do
    TicketDisplay.format_ledger_order_description(ticket_order)
  end

  defp build_payment_description(%{
         entity_type: :membership,
         subscription: subscription,
         revenue_entry: revenue_entry
       })
       when not is_nil(revenue_entry) do
    entry_desc = revenue_entry.description || ""

    if String.contains?(entry_desc, "Prorated") do
      # Ledger entry is "Revenue from membership: Prorated upgrade (Single to Family)"
      case String.split(entry_desc, "Revenue from membership: ", parts: 2) do
        [_, rest] -> String.trim(rest)
        _ -> entry_desc
      end
    else
      if subscription do
        plan_type = get_membership_plan_type(subscription)
        "Membership Payment - #{String.capitalize(to_string(plan_type))}"
      else
        "Membership Payment"
      end
    end
  end

  defp build_payment_description(%{
         entity_type: :membership,
         subscription: subscription
       }) do
    if subscription do
      plan_type = get_membership_plan_type(subscription)
      "Membership Payment - #{String.capitalize(to_string(plan_type))}"
    else
      "Membership Payment"
    end
  end

  defp build_payment_description(%{entity_type: :membership}),
    do: "Membership Payment"

  defp build_payment_description(%{
         entity_type: :event,
         ticket_order: ticket_order
       })
       when not is_nil(ticket_order) do
    event = ticket_order.event
    ticket_count = length(ticket_order.tickets || [])
    ticket_text = if ticket_count == 1, do: "ticket", else: "tickets"

    if event do
      "#{event.title} - #{ticket_count} #{ticket_text}"
    else
      "Event Tickets - #{ticket_count} #{ticket_text}"
    end
  end

  defp build_payment_description(%{entity_type: :booking, booking: booking})
       when not is_nil(booking) do
    "#{PropertyDisplay.short_name(booking.property)} Booking"
  end

  defp build_payment_description(%{entity_type: :booking}), do: "Cabin Booking"
  defp build_payment_description(%{entity_type: :donation}), do: "Donation"

  defp build_payment_description(%{
         entity_type: :merch,
         merch_order: %{reference_id: reference_id}
       }),
       do: "Merch order #{reference_id}"

  defp build_payment_description(%{entity_type: :merch}), do: "Merch order"
  defp build_payment_description(_), do: "Payment"

  defp get_membership_plan_type(subscription) do
    subscription_items =
      case subscription.subscription_items do
        %Ecto.Association.NotLoaded{} ->
          # Preload subscription items if not loaded
          subscription = Repo.preload(subscription, :subscription_items)
          subscription.subscription_items

        items when is_list(items) ->
          items

        _ ->
          []
      end

    case subscription_items do
      [item | _] ->
        plans = Application.get_env(:ysc, :membership_plans)
        plan = Enum.find(plans, &(&1.stripe_price_id == item.stripe_price_id))
        if plan, do: plan.id, else: :single

      _ ->
        :single
    end
  end

  @doc """
  Gets account balance for a specific account.

  The balance is calculated using explicit debit/credit fields:
  - Debits increase debit-normal accounts (assets, expenses) and decrease credit-normal accounts (revenue, liabilities)
  - Credits decrease debit-normal accounts and increase credit-normal accounts
  """
  def get_account_balance(account_id) do
    account = get_account(account_id)

    entries =
      from(e in LedgerEntry,
        where: e.account_id == ^account_id,
        select: {e.amount, e.debit_credit}
      )
      |> Repo.all()

    # Calculate balance based on debit/credit and account's normal_balance
    balance =
      Enum.reduce(entries, Money.new(0, :USD), fn {entry_amount, debit_credit},
                                                  acc ->
        # Determine if this entry increases or decreases the account balance
        # Convert to strings to handle EctoEnum atoms/strings
        normal_balance_str = to_string(account.normal_balance)
        debit_credit_str = to_string(debit_credit)

        increases_balance? =
          case {normal_balance_str, debit_credit_str} do
            {"debit", "debit"} -> true
            {"debit", "credit"} -> false
            {"credit", "debit"} -> false
            {"credit", "credit"} -> true
            _ -> false
          end

        if increases_balance? do
          case Money.add(acc, entry_amount) do
            {:ok, result} -> result
            {:error, _reason} -> acc
          end
        else
          case Money.sub(acc, entry_amount) do
            {:ok, result} -> result
            {:error, _reason} -> acc
          end
        end
      end)

    balance
  end

  @doc """
  Gets account balance for a specific account within a date range.

  The balance is calculated using explicit debit/credit fields:
  - Debits increase debit-normal accounts (assets, expenses) and decrease credit-normal accounts (revenue, liabilities)
  - Credits decrease debit-normal accounts and increase credit-normal accounts
  """
  def get_account_balance(account_id, start_date, end_date) do
    account = get_account(account_id)

    entries =
      from(e in LedgerEntry,
        join: p in Payment,
        on: e.payment_id == p.id,
        where: e.account_id == ^account_id,
        where: p.payment_date >= ^start_date,
        where: p.payment_date <= ^end_date,
        select: {e.amount, e.debit_credit}
      )
      |> Repo.all()

    # Calculate balance based on debit/credit and account's normal_balance
    balance =
      Enum.reduce(entries, Money.new(0, :USD), fn {entry_amount, debit_credit},
                                                  acc ->
        # Determine if this entry increases or decreases the account balance
        # Convert to strings to handle EctoEnum atoms/strings
        normal_balance_str = to_string(account.normal_balance)
        debit_credit_str = to_string(debit_credit)

        increases_balance? =
          case {normal_balance_str, debit_credit_str} do
            {"debit", "debit"} -> true
            {"debit", "credit"} -> false
            {"credit", "debit"} -> false
            {"credit", "credit"} -> true
            _ -> false
          end

        if increases_balance? do
          case Money.add(acc, entry_amount) do
            {:ok, result} -> result
            {:error, _reason} -> acc
          end
        else
          case Money.sub(acc, entry_amount) do
            {:ok, result} -> result
            {:error, _reason} -> acc
          end
        end
      end)

    balance
  end

  @doc """
  Gets all ledger accounts with their balances.
  """
  def get_accounts_with_balances do
    accounts = Repo.all(LedgerAccount)
    account_ids = Enum.map(accounts, & &1.id)

    accounts
    |> accounts_with_balances_from_entries(
      entries_by_account_for_all(account_ids)
    )
  end

  @doc """
  Gets all ledger accounts with their balances within a date range.
  """
  def get_accounts_with_balances(start_date, end_date) do
    accounts = Repo.all(LedgerAccount)
    account_ids = Enum.map(accounts, & &1.id)

    accounts
    |> accounts_with_balances_from_entries(
      entries_by_account_for_date_range(account_ids, start_date, end_date)
    )
  end

  @doc """
  Gets period and current balances for all accounts with a single accounts fetch.

  Returns `{period_accounts, current_accounts, accounts}` for admin overview
  screens that need both balance snapshots without redundant account queries.
  """
  def get_overview_accounts_with_balances(start_date, end_date) do
    accounts = Repo.all(LedgerAccount)
    account_ids = Enum.map(accounts, & &1.id)

    current_entries_by_account = entries_by_account_for_all(account_ids)

    period_entries_by_account =
      entries_by_account_for_date_range(account_ids, start_date, end_date)

    period_accounts =
      accounts_with_balances_from_entries(accounts, period_entries_by_account)

    current_accounts =
      accounts_with_balances_from_entries(accounts, current_entries_by_account)

    {period_accounts, current_accounts, accounts}
  end

  defp entries_by_account_for_all(account_ids) do
    from(e in LedgerEntry,
      where: e.account_id in ^account_ids,
      select: {e.account_id, e.amount, e.debit_credit}
    )
    |> Repo.all()
    |> Enum.group_by(fn {account_id, _amount, _debit_credit} -> account_id end)
  end

  defp entries_by_account_for_date_range(account_ids, start_date, end_date) do
    from(e in LedgerEntry,
      join: p in Payment,
      on: e.payment_id == p.id,
      where: e.account_id in ^account_ids,
      where: p.payment_date >= ^start_date,
      where: p.payment_date <= ^end_date,
      select: {e.account_id, e.amount, e.debit_credit}
    )
    |> Repo.all()
    |> Enum.group_by(fn {account_id, _amount, _debit_credit} -> account_id end)
  end

  defp accounts_with_balances_from_entries(accounts, entries_by_account) do
    Enum.map(accounts, fn account ->
      entries = Map.get(entries_by_account, account.id, [])

      %{account: account, balance: balance_from_entries(account, entries)}
    end)
  end

  defp balance_from_entries(account, entries) do
    Enum.reduce(entries, Money.new(0, :USD), fn {_account_id, entry_amount,
                                                 debit_credit},
                                                acc ->
      normal_balance_str = to_string(account.normal_balance)
      debit_credit_str = to_string(debit_credit)

      increases_balance? =
        case {normal_balance_str, debit_credit_str} do
          {"debit", "debit"} -> true
          {"debit", "credit"} -> false
          {"credit", "debit"} -> false
          {"credit", "credit"} -> true
          _ -> false
        end

      if increases_balance? do
        case Money.add(acc, entry_amount) do
          {:ok, result} -> result
          {:error, _reason} -> acc
        end
      else
        case Money.sub(acc, entry_amount) do
          {:ok, result} -> result
          {:error, _reason} -> acc
        end
      end
    end)
  end

  @doc """
  Updates a payment.
  """
  def update_payment(%Payment{} = payment, attrs) do
    payment
    |> Payment.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Gets a payment by ID with preloaded associations.
  """
  def get_payment(id) do
    case Repo.get(Payment, id) do
      nil -> nil
      payment -> Repo.preload(payment, [:user, :payment_method])
    end
  end

  @doc """
  Gets a payment by ID with the associations the treasurer modal and refund
  emails actually render.

  Member is a slim `select: struct` preload (name/email). Payment methods
  (including Stripe `payload` JSON) and QuickBooks `quickbooks_response`
  are not loaded.
  """
  def get_payment_with_associations(id) do
    id
    |> payment_with_associations_query()
    |> Repo.one()
  end

  defp payment_with_associations_query(id) do
    user_query = admin_payment_user_query()

    from(p in Payment,
      where: p.id == ^id,
      select: struct(p, ^@admin_payment_detail_fields),
      preload: [user: ^user_query]
    )
  end

  @doc """
  Gets a payment by external payment ID.

  Callers only need the payment row (id, status, amount, Stripe id). User and
  payment-method associations are not loaded.
  """
  def get_payment_by_external_id(external_payment_id)
      when is_binary(external_payment_id) do
    Repo.get_by(Payment, external_payment_id: external_payment_id)
  end

  def get_payment_by_external_id(_), do: nil

  @doc """
  Returns `%{external_payment_id => payment}` for the given Stripe ids.

  One `IN` query, no user/payment-method preload, and no QuickBooks JSON.
  Missing ids are omitted. Used when linking a payout's charges.
  """
  def get_payments_by_external_ids(external_ids) when is_list(external_ids) do
    ids =
      external_ids
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    case ids do
      [] ->
        %{}

      ids ->
        ids
        |> payments_by_external_ids_query()
        |> Repo.all()
        |> Map.new(&{&1.external_payment_id, &1})
    end
  end

  defp payments_by_external_ids_query(external_ids) do
    from(p in Payment,
      where: p.external_payment_id in ^external_ids,
      select: struct(p, ^@payout_link_payment_fields)
    )
  end

  @doc """
  Gets a refund by external refund ID.

  The refund row is enough for payout linking and webhook idempotency; the
  user association is not loaded.
  """
  def get_refund_by_external_id(external_refund_id)
      when is_binary(external_refund_id) do
    Repo.get_by(Refund, external_refund_id: external_refund_id)
  end

  def get_refund_by_external_id(_), do: nil

  @doc """
  Returns `%{external_refund_id => refund}` for the given Stripe refund ids.

  One `IN` query and no user preload. Missing ids are omitted.
  """
  def get_refunds_by_external_ids(external_ids) when is_list(external_ids) do
    ids =
      external_ids
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    case ids do
      [] ->
        %{}

      ids ->
        ids
        |> refunds_by_external_ids_query()
        |> Repo.all()
        |> Map.new(&{&1.external_refund_id, &1})
    end
  end

  defp refunds_by_external_ids_query(external_ids) do
    from(r in Refund,
      where: r.external_refund_id in ^external_ids,
      select: struct(r, ^@payout_link_refund_fields)
    )
  end

  @doc """
  Gets a refund by ID with preloaded associations.
  """
  def get_refund(id) do
    case Repo.get(Refund, id) do
      nil -> nil
      refund -> Repo.preload(refund, [:user])
    end
  end

  @doc """
  Updates a refund record.
  """
  def update_refund(%Refund{} = refund, attrs) do
    refund
    |> Refund.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Paginated payments for the treasurer Money overview.

  Member is a slim `select: struct` preload (name/email). Payment rows skip
  `quickbooks_response` JSON and Stripe payment-method `payload`. Type labels
  are attached in one batch so event titles, membership plan names, and
  payout ids do not N+1.

  Do not JOIN full `users` or `events` rows. Event type details only
  need `title`; loading `raw_details` / `rendered_details` would pull
  TOAST HTML for every ticket payment on the page.
  """
  def list_payments_for_admin(start_date, end_date, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)

    start_date
    |> list_payments_for_admin_query(end_date, limit, offset)
    |> Repo.all()
    |> add_payment_type_info_batch()
    |> put_guest_buyers(& &1.id)
  end

  # Guest checkout has no account, so those payments and refunds have no user.
  # Adds `:guest_buyer` (the guest ticket order, or nil) to each record, with
  # one query for the whole list.
  defp put_guest_buyers(records, payment_id_fun) do
    payment_ids =
      for %{user_id: nil} = record <- records,
          payment_id = payment_id_fun.(record),
          do: payment_id

    guests =
      if payment_ids == [] do
        %{}
      else
        payment_ids
        |> guest_buyers_query()
        |> Repo.all()
        |> Map.new(&{&1.payment_id, &1})
      end

    Enum.map(records, fn record ->
      Map.put(record, :guest_buyer, Map.get(guests, payment_id_fun.(record)))
    end)
  end

  defp guest_buyers_query(payment_ids) do
    from(to in Ysc.Tickets.TicketOrder,
      where: to.payment_id in ^payment_ids,
      where: is_nil(to.user_id) and not is_nil(to.guest_email),
      select: struct(to, ^@guest_buyer_fields)
    )
  end

  defp list_payments_for_admin_query(start_date, end_date, limit, offset) do
    user_query = admin_payment_user_query()

    from(p in Payment,
      select: struct(p, ^@admin_payment_list_fields),
      preload: [user: ^user_query],
      where: p.payment_date >= ^start_date,
      where: p.payment_date <= ^end_date,
      order_by: [desc: p.payment_date],
      limit: ^limit,
      offset: ^offset
    )
  end

  # Treasurer payment tables render `<.admin_user_chip>`; the slim chip query
  # skips hashed_password, board_bio, and other columns the overview never shows.
  defp admin_payment_user_query do
    Ysc.Avatars.chip_user_preload_query()
  end

  @doc """
  Gets recent payments within a date range.
  """
  def get_recent_payments(start_date, end_date, limit \\ 50) do
    list_payments_for_admin(start_date, end_date, limit: limit)
  end

  @doc """
  Gets recent payments with payment type information.
  """
  def get_recent_payments_with_types(start_date, end_date, limit \\ 50) do
    list_payments_for_admin(start_date, end_date, limit: limit)
  end

  @doc """
  Gets ledger entries within a date range.
  """
  def get_ledger_entries(start_date, end_date, limit \\ 500) do
    list_ledger_entries_for_admin(start_date, end_date, limit: limit)
  end

  @doc """
  Paginated ledger lines for the treasurer Money ledger tab.

  Account is name + type only. Payment and refund are `reference_id` only —
  skip QuickBooks `quickbooks_response` JSON on those rows. The table never
  renders member emails, Stripe ids, or account descriptions.
  """
  def list_ledger_entries_for_admin(start_date, end_date, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)

    start_date
    |> list_ledger_entries_for_admin_query(end_date, limit, offset)
    |> Repo.all()
  end

  defp list_ledger_entries_for_admin_query(start_date, end_date, limit, offset) do
    account_query = admin_ledger_account_query()
    payment_query = admin_ledger_list_payment_query()
    refund_query = admin_ledger_list_refund_query()

    from(e in LedgerEntry,
      preload: [
        account: ^account_query,
        payment: ^payment_query,
        refund: ^refund_query
      ],
      where: e.inserted_at >= ^start_date,
      where: e.inserted_at <= ^end_date,
      order_by: [desc: e.inserted_at],
      limit: ^limit,
      offset: ^offset
    )
  end

  defp admin_ledger_list_payment_query do
    from(p in Payment, select: struct(p, ^@admin_ledger_list_payment_fields))
  end

  defp admin_ledger_list_refund_query do
    from(r in Refund, select: struct(r, ^@admin_ledger_list_refund_fields))
  end

  @doc """
  Sums Stripe processing fees booked as debits against the given payment ids.

  Used for per-event cost reporting (e.g. event statistics), where the caller
  first resolves the relevant payment ids and passes them in here.
  """
  def sum_stripe_fees_for_payments([]), do: Money.new(0, :USD)

  def sum_stripe_fees_for_payments(payment_ids) when is_list(payment_ids) do
    payment_ids
    |> stripe_fees_query()
    |> select([e], sum(fragment("(?.amount).amount", e)))
    |> Repo.one()
    |> Ysc.MoneyHelper.usd_from_db_sum()
  end

  @doc """
  Stripe processing fees booked as debits, grouped by payment id.

  The waitlist refund preview needs the fee on each payment so it can split
  it across that order's tickets. One query instead of one per payment.
  """
  def stripe_fees_by_payment_ids([]), do: %{}

  def stripe_fees_by_payment_ids(payment_ids) when is_list(payment_ids) do
    payment_ids
    |> stripe_fees_query()
    |> group_by([e], e.payment_id)
    |> select([e], {e.payment_id, sum(fragment("(?.amount).amount", e))})
    |> Repo.all()
    |> Map.new(fn {id, sum} -> {id, Ysc.MoneyHelper.usd_from_db_sum(sum)} end)
  end

  defp stripe_fees_query(payment_ids) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.payment_id in ^payment_ids,
      where: a.name == "stripe_fees",
      where: e.debit_credit == "debit"
    )
  end

  @doc """
  Total donation revenue booked against an event's donation ticket tiers.

  Donation amounts are user-entered at checkout (not `ticket_tier.price`) and
  recorded as ledger credits to the `donation_revenue` account tagged with
  `related_entity_type: :donation, related_entity_id: event_id` — this is the
  only reliable source for "how much was donated", since donation tiers don't
  carry a fixed price and always create exactly one ticket regardless of the
  amount given.
  """
  def sum_donation_revenue_for_event(event_id) do
    from(e in LedgerEntry,
      join: a in assoc(e, :account),
      where: e.related_entity_type == ^:donation,
      where: e.related_entity_id == ^event_id,
      where: a.name == "donation_revenue",
      where: e.debit_credit == "credit",
      select: sum(fragment("(?.amount).amount", e))
    )
    |> Repo.one()
    |> Ysc.MoneyHelper.usd_from_db_sum()
  end

  @doc """
  Adds payment type information to a payment struct.
  """
  def add_payment_type_info(payment) do
    # Check if this payment is linked to a payout
    payout = get_payout_by_payment_id(payment.id)

    if payout do
      # This is a payout payment
      payment_type_info = %{
        type: "Payout",
        details: "Stripe payout: #{payout.stripe_payout_id}"
      }

      Map.put(payment, :payment_type_info, payment_type_info)
    else
      # Get the revenue entry for this payment to determine the type
      revenue_entry = get_revenue_entry_for_payment(payment.id)

      payment_type_info =
        case revenue_entry do
          nil ->
            %{type: "Unknown", details: "No revenue entry found"}

          entry ->
            case entry.related_entity_type do
              :membership ->
                %{
                  type: "Membership",
                  details: get_membership_details(entry.related_entity_id)
                }

              :event ->
                %{
                  type: "Event",
                  details: get_event_details(entry.related_entity_id)
                }

              :booking ->
                %{
                  type: "Booking",
                  details:
                    get_booking_details(
                      entry.related_entity_id,
                      entry.account.name
                    )
                }

              :donation ->
                %{type: "Donation", details: "General donation"}

              :merch ->
                %{
                  type: "Merch",
                  details: merch_details(entry.related_entity_id)
                }

              :administration ->
                %{type: "Administration", details: "System transaction"}

              _ ->
                %{type: "Unknown", details: "Unknown entity type"}
            end
        end

      Map.put(payment, :payment_type_info, payment_type_info)
    end
  end

  # "MRC-261015-AB12C, 3 items" for a merch purchase.
  defp merch_details(order_id) do
    order_id
    |> List.wrap()
    |> merch_details_by_order_id()
    |> Map.get(order_id, "Merch order")
  end

  defp merch_details_by_order_id(order_ids) do
    order_ids = Enum.reject(order_ids, &is_nil/1)

    if order_ids == [] do
      %{}
    else
      from(o in Ysc.Merch.Order,
        left_join: i in assoc(o, :items),
        where: o.id in ^order_ids,
        group_by: [o.id, o.reference_id],
        select: {o.id, o.reference_id, coalesce(sum(i.quantity), 0)}
      )
      |> Repo.all()
      |> Map.new(fn {id, reference, quantity} ->
        quantity = quantity |> to_string() |> String.to_integer()

        {id,
         "#{reference}, #{quantity} #{if quantity == 1, do: "item", else: "items"}"}
      end)
    end
  end

  @doc """
  Adds payment type information to a list of payments in batch (optimized).
  This function preloads all necessary associations in batch to avoid N+1 queries.
  """
  def add_payment_type_info_batch(payments) when is_list(payments) do
    if Enum.empty?(payments) do
      []
    else
      payment_ids = Enum.map(payments, & &1.id)

      # Batch fetch all payouts (id + Stripe payout id only)
      payouts =
        from(p in Payout,
          where: p.payment_id in ^payment_ids,
          select: struct(p, ^@admin_payout_list_fields)
        )
        |> Repo.all()
        |> Map.new(&{&1.payment_id, &1})

      # Batch fetch revenue entries (entity ids + account name only)
      revenue_entries =
        payment_ids
        |> admin_payment_type_entries_query()
        |> Repo.all()
        |> Map.new(&{&1.payment_id, &1})

      # Extract unique entity IDs for batch fetching
      event_ids =
        revenue_entries
        |> Enum.filter(fn {_payment_id, entry} ->
          entry.related_entity_type == :event
        end)
        |> Enum.map(fn {_payment_id, entry} -> entry.related_entity_id end)
        |> Enum.uniq()
        |> Enum.filter(& &1)

      subscription_ids =
        revenue_entries
        |> Enum.filter(fn {_payment_id, entry} ->
          entry.related_entity_type == :membership
        end)
        |> Enum.map(fn {_payment_id, entry} -> entry.related_entity_id end)
        |> Enum.uniq()
        |> Enum.filter(& &1)

      merch_details =
        revenue_entries
        |> Enum.filter(fn {_payment_id, entry} ->
          entry.related_entity_type == :merch
        end)
        |> Enum.map(fn {_payment_id, entry} -> entry.related_entity_id end)
        |> merch_details_by_order_id()

      # Batch fetch event titles only — skip body HTML TOAST columns
      events =
        if Enum.empty?(event_ids) do
          %{}
        else
          event_ids
          |> admin_event_titles_query()
          |> Repo.all()
          |> Map.new()
        end

      # Batch fetch subscriptions (id only) so missing vs empty-item
      # memberships still distinguish "Unknown membership" / "Membership"
      subscriptions =
        if Enum.empty?(subscription_ids) do
          %{}
        else
          from(s in Ysc.Subscriptions.Subscription,
            where: s.id in ^subscription_ids,
            select: struct(s, ^@admin_subscription_list_fields)
          )
          |> Repo.all()
          |> Map.new(&{&1.id, &1})
        end

      # Batch fetch subscription items (price id only)
      subscription_items_map =
        if Enum.empty?(subscription_ids) do
          %{}
        else
          from(si in Ysc.Subscriptions.SubscriptionItem,
            where: si.subscription_id in ^subscription_ids,
            select: struct(si, ^@admin_subscription_item_list_fields)
          )
          |> Repo.all()
          |> Enum.group_by(& &1.subscription_id)
        end

      # Attach subscription items to subscriptions using struct update
      subscriptions =
        Enum.map(subscriptions, fn {id, subscription} ->
          items = Map.get(subscription_items_map, id, [])
          {id, %{subscription | subscription_items: items}}
        end)
        |> Map.new()

      # Process each payment with preloaded data
      Enum.map(payments, fn payment ->
        payout = Map.get(payouts, payment.id)

        if payout do
          payment_type_info = %{
            type: "Payout",
            details: "Stripe payout: #{payout.stripe_payout_id}"
          }

          Map.put(payment, :payment_type_info, payment_type_info)
        else
          revenue_entry = Map.get(revenue_entries, payment.id)

          payment_type_info =
            case revenue_entry do
              nil ->
                %{type: "Unknown", details: "No revenue entry found"}

              entry ->
                case entry.related_entity_type do
                  :membership ->
                    subscription =
                      Map.get(subscriptions, entry.related_entity_id)

                    details =
                      get_membership_details_from_subscription(subscription)

                    %{type: "Membership", details: details}

                  :event ->
                    details =
                      Map.get(events, entry.related_entity_id, "Unknown Event")

                    %{type: "Event", details: details}

                  :booking ->
                    details =
                      get_booking_details(
                        entry.related_entity_id,
                        entry.account.name
                      )

                    %{type: "Booking", details: details}

                  :donation ->
                    %{type: "Donation", details: "General donation"}

                  :merch ->
                    %{
                      type: "Merch",
                      details:
                        Map.get(
                          merch_details,
                          entry.related_entity_id,
                          "Merch order"
                        )
                    }

                  :administration ->
                    %{type: "Administration", details: "System transaction"}

                  _ ->
                    %{type: "Unknown", details: "Unknown entity type"}
                end
            end

          Map.put(payment, :payment_type_info, payment_type_info)
        end
      end)
    end
  end

  # Helper to get membership details from a preloaded subscription
  defp get_membership_details_from_subscription(nil), do: "Unknown membership"

  defp get_membership_details_from_subscription(subscription) do
    subscription_items =
      case subscription.subscription_items do
        %Ecto.Association.NotLoaded{} ->
          # Preload subscription items if not loaded
          subscription = Repo.preload(subscription, :subscription_items)
          subscription.subscription_items

        items when is_list(items) ->
          items

        _ ->
          []
      end

    case subscription_items do
      [] ->
        "Membership"

      [item | _] ->
        get_membership_plan_by_price_id(item.stripe_price_id)
    end
  end

  # Helper function to get the revenue entry for a payment
  defp get_revenue_entry_for_payment(payment_id) do
    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: e.payment_id == ^payment_id,
      where: a.account_type == ^"revenue",
      preload: [:account],
      limit: 1
    )
    |> Repo.one()
    |> case do
      nil ->
        nil

      entry ->
        # Filter for credit entries (revenue entries are credits)
        # Convert to string to handle EctoEnum atoms
        if to_string(entry.debit_credit) == "credit", do: entry, else: nil
    end
  end

  # Helper function to get membership details
  defp get_membership_details(subscription_id)
       when is_binary(subscription_id) do
    case Ysc.Subscriptions.get_subscription(subscription_id) do
      nil ->
        "Unknown membership"

      subscription ->
        # Get subscription items to find the price ID
        # Preload subscription items and get the first one
        subscription_with_items =
          Ysc.Repo.preload(subscription, :subscription_items)

        case subscription_with_items.subscription_items do
          [] ->
            "Membership"

          [item | _] ->
            # Map price ID to membership plan
            get_membership_plan_by_price_id(item.stripe_price_id)
        end
    end
  end

  defp get_membership_details(_), do: "Membership"

  # Helper function to get membership plan by price ID
  defp get_membership_plan_by_price_id(price_id) when is_binary(price_id) do
    membership_plans = Application.get_env(:ysc, :membership_plans, [])

    case Enum.find(membership_plans, fn plan ->
           plan.stripe_price_id == price_id
         end) do
      nil ->
        "Membership"

      plan ->
        "#{plan.name} Membership"
    end
  end

  defp get_membership_plan_by_price_id(_), do: "Membership"

  defp admin_event_titles_query(event_ids) do
    from(e in Ysc.Events.Event,
      where: e.id in ^event_ids,
      select: {e.id, e.title}
    )
  end

  defp admin_payment_type_entries_query(payment_ids) do
    account_query = admin_ledger_account_query()

    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: e.payment_id in ^payment_ids,
      where: a.account_type == ^"revenue",
      where: e.debit_credit == ^"credit",
      select: struct(e, ^@admin_payment_type_entry_fields),
      preload: [account: ^account_query]
    )
  end

  # Title only — do not load event body HTML (raw_details / rendered_details)
  defp get_event_details(event_id) when is_binary(event_id) do
    case Repo.one(admin_event_titles_query([event_id])) do
      nil -> "Unknown Event"
      {_id, title} -> title
    end
  end

  defp get_event_details(_), do: "Event"

  # Helper function to get booking details
  defp get_booking_details(booking_id, account_name)
       when is_binary(booking_id) do
    property =
      case account_name do
        "tahoe_booking_revenue" -> "Tahoe"
        "clear_lake_booking_revenue" -> "Clear Lake"
        _ -> "Unknown Property"
      end

    # Try to get booking details if we have a booking system
    # For now, just return the property
    "#{property} Booking"
  end

  defp get_booking_details(_, account_name) do
    property =
      case account_name do
        "tahoe_booking_revenue" -> "Tahoe"
        "clear_lake_booking_revenue" -> "Clear Lake"
        _ -> "Unknown Property"
      end

    "#{property} Booking"
  end

  ## Ledger Integrity

  @doc """
  Verifies that the ledger is balanced (debits = credits).

  In double-entry accounting, the sum of all debits should equal the sum of all credits.
  This function checks that invariant and returns the balance status.

  Returns:
  - `{:ok, :balanced}` if the ledger is balanced
  - `{:error, {:imbalanced, difference}}` if there's an imbalance

  ## Examples

      iex> verify_ledger_balance()
      {:ok, :balanced}

      iex> verify_ledger_balance()
      {:error, {:imbalanced, %Money{amount: 100, currency: :USD}}}

  """
  def verify_ledger_balance do
    require Ysc.Logging

    # Get total debits (all amounts with debit_credit = 'debit')
    total_debits_query =
      from(e in LedgerEntry,
        where: e.debit_credit == "debit",
        select: sum(fragment("(?.amount).amount", e))
      )

    total_debits_cents = Repo.one(total_debits_query) || Decimal.new(0)

    # Get total credits (all amounts with debit_credit = 'credit')
    total_credits_query =
      from(e in LedgerEntry,
        where: e.debit_credit == "credit",
        select: sum(fragment("(?.amount).amount", e))
      )

    total_credits_cents = Repo.one(total_credits_query) || Decimal.new(0)

    # Convert to Money for proper subtraction
    total_debits = Money.new(total_debits_cents, :USD)
    total_credits = Money.new(total_credits_cents, :USD)

    # In double-entry accounting, total debits should equal total credits
    # Since both are now positive, we subtract credits from debits
    {:ok, balance} = Money.sub(total_debits, total_credits)

    if Money.equal?(balance, Money.new(0, :USD)) do
      Ysc.Logging.info("Ledger balance verified",
        total_debits: Money.to_string!(total_debits),
        total_credits: Money.to_string!(total_credits),
        balance: "balanced"
      )

      {:ok, :balanced}
    else
      # Critical condition: report to Sentry instead of emitting error-level logs.
      Ysc.Logging.warning("LEDGER IMBALANCE DETECTED!",
        total_debits: Money.to_string!(total_debits),
        total_credits: Money.to_string!(total_credits),
        difference: Money.to_string!(balance)
      )

      {:error, {:imbalanced, balance}}
    end
  end

  @doc """
  Verifies ledger balance and raises if imbalanced.
  Useful for periodic checks and alerts.
  """
  def verify_ledger_balance! do
    case verify_ledger_balance() do
      {:ok, :balanced} ->
        :ok

      {:error, {:imbalanced, difference}} ->
        raise "Ledger imbalance detected! Difference: #{Money.to_string!(difference)}"
    end
  end

  @doc """
  Identifies which accounts are imbalanced by checking the balance of each account.

  In a balanced ledger, each account's total should follow double-entry rules.
  This function helps identify which specific accounts have issues.

  Returns a list of tuples: `{account, balance}` for accounts that have unexpected balances.

  ## Examples

      iex> get_account_balances()
      [
        {%LedgerAccount{name: "stripe_account"}, %Money{amount: 1000, currency: :USD}},
        {%LedgerAccount{name: "cash"}, %Money{amount: 500, currency: :USD}}
      ]

  """
  def get_account_balances do
    # Get all accounts
    accounts = Repo.all(LedgerAccount)

    # Calculate balance for each account
    Enum.map(accounts, fn account ->
      balance = calculate_account_balance(account.id)
      {account, balance}
    end)
    |> Enum.filter(fn {_account, balance} ->
      # Only include accounts with non-zero balances
      not Money.equal?(balance, Money.new(0, :USD))
    end)
    |> Enum.sort_by(
      fn {_account, balance} -> Money.to_decimal(balance) end,
      :desc
    )
  end

  @doc """
  Calculates the balance for a specific account.

  Returns the balance calculated using explicit debit/credit fields.
  """
  def calculate_account_balance(account_id) do
    get_account_balance(account_id)
  end

  # Note: normalize_balance_for_account is no longer needed since we use explicit debit/credit fields
  # All amounts are positive and balances are calculated directly based on debit/credit

  @doc """
  Gets detailed imbalance information including which accounts are off.

  Returns:
  - `{:ok, :balanced}` if balanced
  - `{:error, {:imbalanced, difference, imbalanced_accounts}}` if imbalanced

  The `imbalanced_accounts` will include accounts that have unusual balances
  and could be the source of the imbalance.

  ## Examples

      iex> get_ledger_imbalance_details()
      {:ok, :balanced}

      iex> get_ledger_imbalance_details()
      {:error, {:imbalanced, difference, [
        {%LedgerAccount{name: "stripe_account", account_type: "asset"}, %Money{...}},
        {%LedgerAccount{name: "membership_revenue", account_type: "revenue"}, %Money{...}}
      ]}}

  """
  def get_ledger_imbalance_details do
    require Ysc.Logging

    case verify_ledger_balance() do
      {:ok, :balanced} = result ->
        result

      {:error, {:imbalanced, difference}} ->
        # Get all account balances to identify problematic accounts
        account_balances = get_account_balances()

        # Group by account type for analysis
        balances_by_type =
          Enum.group_by(account_balances, fn {account, _balance} ->
            account.account_type
          end)

        Ysc.Logging.warning("Ledger imbalance details",
          total_difference: Money.to_string!(difference),
          account_count: length(account_balances),
          asset_accounts: length(Map.get(balances_by_type, "asset", [])),
          liability_accounts:
            length(Map.get(balances_by_type, "liability", [])),
          revenue_accounts: length(Map.get(balances_by_type, "revenue", [])),
          expense_accounts: length(Map.get(balances_by_type, "expense", []))
        )

        # Log each account with significant balance
        Enum.each(account_balances, fn {account, balance} ->
          Ysc.Logging.warning("Account balance",
            account_name: account.name,
            account_type: account.account_type,
            balance: Money.to_string!(balance)
          )
        end)

        {:error, {:imbalanced, difference, account_balances}}
    end
  end

  @doc """
  Aggregates admin-dashboard revenue in SQL instead of loading ledger rows.

  Returns period totals grouped by revenue account, a YTD total, and a 7-day
  sparkline. Month, year and sparkline-day boundaries follow club-local
  (`America/Los_Angeles`) midnight, not UTC; see `Ysc.ReportingPeriods`.
  """
  def get_admin_dashboard_revenue(now \\ DateTime.utc_now()) do
    bounds = admin_dashboard_revenue_bounds(now)

    accounts =
      from(a in LedgerAccount,
        where: a.name in ^@admin_dashboard_revenue_account_names
      )
      |> Repo.all()

    accounts_by_name = Map.new(accounts, &{&1.name, &1})
    account_ids = Enum.map(accounts, & &1.id)

    totals_by_account_id =
      if account_ids == [] do
        %{}
      else
        bounds
        |> admin_dashboard_revenue_totals_query(account_ids)
        |> Repo.all()
        |> Map.new(fn row ->
          {row.account_id,
           %{
             current_month: decimal_or_zero(row.current_month),
             prev_month: decimal_or_zero(row.prev_month),
             last_year_month: decimal_or_zero(row.last_year_month),
             ytd: decimal_or_zero(row.ytd)
           }}
        end)
      end

    sparkline =
      if account_ids == [] do
        List.duplicate(Decimal.new(0), length(bounds.sparkline_days))
      else
        daily_totals =
          bounds
          |> admin_dashboard_revenue_sparkline_query(account_ids)
          |> Repo.all()
          |> Map.new(fn row -> {row.day, decimal_or_zero(row.total)} end)

        Enum.map(bounds.sparkline_days, fn day ->
          Map.get(daily_totals, day, Decimal.new(0))
        end)
      end

    ytd_total =
      totals_by_account_id
      |> Map.values()
      |> Enum.reduce(Decimal.new(0), fn periods, acc ->
        Decimal.add(acc, periods.ytd)
      end)

    %{
      bounds: bounds,
      accounts_by_name: accounts_by_name,
      totals_by_account_id: totals_by_account_id,
      sparkline: sparkline,
      ytd_total: ytd_total
    }
  end

  @doc false
  def admin_dashboard_revenue_totals_query(bounds, account_ids) do
    from(e in LedgerEntry,
      where: e.account_id in ^account_ids,
      where: e.inserted_at >= ^bounds.earliest,
      where: e.inserted_at < ^bounds.now,
      group_by: e.account_id,
      select: %{
        account_id: e.account_id,
        current_month:
          sum(
            fragment(
              """
              CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                   ELSE -ABS((?.amount).amount) END
              """,
              e.debit_credit,
              e,
              e
            )
          )
          |> filter(
            e.inserted_at >= ^bounds.month_start and
              e.inserted_at < ^bounds.now
          ),
        prev_month:
          sum(
            fragment(
              """
              CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                   ELSE -ABS((?.amount).amount) END
              """,
              e.debit_credit,
              e,
              e
            )
          )
          |> filter(
            e.inserted_at >= ^bounds.prev_month_start and
              e.inserted_at < ^bounds.month_start
          ),
        last_year_month:
          sum(
            fragment(
              """
              CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                   ELSE -ABS((?.amount).amount) END
              """,
              e.debit_credit,
              e,
              e
            )
          )
          |> filter(
            e.inserted_at >= ^bounds.last_year_month_start and
              e.inserted_at < ^bounds.last_year_month_end
          ),
        ytd:
          sum(
            fragment(
              """
              CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                   ELSE -ABS((?.amount).amount) END
              """,
              e.debit_credit,
              e,
              e
            )
          )
          |> filter(
            e.inserted_at >= ^bounds.year_start and e.inserted_at < ^bounds.now
          )
      }
    )
  end

  @doc false
  def admin_dashboard_revenue_sparkline_query(bounds, account_ids) do
    from(e in LedgerEntry,
      where: e.account_id in ^account_ids,
      where: e.inserted_at >= ^bounds.sparkline_start,
      where: e.inserted_at < ^bounds.now,
      group_by:
        fragment(
          "((? AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date",
          e.inserted_at
        ),
      select: %{
        day:
          fragment(
            "((? AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date",
            e.inserted_at
          ),
        total:
          sum(
            fragment(
              """
              CASE WHEN ?::text = 'credit' THEN ABS((?.amount).amount)
                   ELSE -ABS((?.amount).amount) END
              """,
              e.debit_credit,
              e,
              e
            )
          )
      }
    )
  end

  defp admin_dashboard_revenue_bounds(%DateTime{} = now) do
    month_start = ReportingPeriods.start_of_month(now)
    year_start = ReportingPeriods.start_of_year(now)
    prev_month_start = ReportingPeriods.start_of_month(now, -1)
    last_year_month_start = ReportingPeriods.start_of_month(now, -12)
    last_year_month_end = ReportingPeriods.start_of_month(now, -11)

    today_local = ReportingPeriods.local_date(now)
    sparkline_days = Enum.map(6..0//-1, &Date.add(today_local, -&1))

    sparkline_start =
      ReportingPeriods.local_midnight_utc(List.first(sparkline_days))

    earliest =
      [last_year_month_start, year_start, sparkline_start]
      |> Enum.min_by(&DateTime.to_unix/1)

    %{
      now: now,
      month_start: month_start,
      year_start: year_start,
      prev_month_start: prev_month_start,
      last_year_month_start: last_year_month_start,
      last_year_month_end: last_year_month_end,
      sparkline_days: sparkline_days,
      sparkline_start: sparkline_start,
      earliest: earliest
    }
  end

  defp decimal_or_zero(nil), do: Decimal.new(0)
  defp decimal_or_zero(%Decimal{} = decimal), do: decimal

  defp history_event_query do
    from(e in Event, select: struct(e, ^@history_event_fields))
  end

  defp history_ticket_tier_query do
    from(tt in TicketTier, select: struct(tt, ^@history_ticket_tier_fields))
  end

  defp history_ticket_query do
    tier_query = history_ticket_tier_query()

    from(t in Ticket,
      select: struct(t, ^@history_ticket_fields),
      preload: [ticket_tier: ^tier_query]
    )
  end

  defp history_ticket_order_preloads do
    event_query = history_event_query()
    ticket_query = history_ticket_query()

    [event: event_query, tickets: ticket_query]
  end

  defp history_room_query do
    from(r in Room, select: struct(r, ^@history_room_fields))
  end

  defp history_subscription_item_query do
    from(si in SubscriptionItem,
      select: struct(si, ^@history_subscription_item_fields)
    )
  end

  defp history_free_ticket_orders_query(user_id, limit) do
    preloads = history_ticket_order_preloads()

    from(to in TicketOrder,
      where: to.user_id == ^user_id,
      where: to.status == :completed,
      where: is_nil(to.payment_id),
      select: struct(to, ^@history_ticket_order_fields),
      preload: ^preloads,
      order_by: [desc: to.inserted_at],
      limit: ^limit
    )
  end

  defp history_ticket_orders_for_payments_query(payment_ids) do
    preloads = history_ticket_order_preloads()

    from(to in TicketOrder,
      where: to.payment_id in ^payment_ids,
      select: struct(to, ^@history_ticket_order_fields),
      preload: ^preloads
    )
  end

  defp history_bookings_query(booking_ids) do
    room_query = history_room_query()

    from(b in Booking,
      where: b.id in ^booking_ids,
      select: struct(b, ^@history_booking_fields),
      preload: [rooms: ^room_query]
    )
  end

  defp history_subscriptions_query(subscription_ids) do
    item_query = history_subscription_item_query()

    from(s in Subscription,
      where: s.id in ^subscription_ids,
      select: struct(s, ^@history_subscription_fields),
      preload: [subscription_items: ^item_query]
    )
  end

  defp history_payment_methods_query(payment_method_ids) do
    from(pm in PaymentMethod,
      where: pm.id in ^payment_method_ids,
      select: struct(pm, ^@history_payment_method_fields)
    )
  end

  defp history_revenue_entries_query(payment_ids) do
    from(e in LedgerEntry,
      join: a in LedgerAccount,
      on: e.account_id == a.id,
      where: e.payment_id in ^payment_ids,
      where: a.account_type == ^"revenue",
      where: e.debit_credit == ^:credit,
      select: struct(e, ^@history_revenue_entry_fields)
    )
  end

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    # `payout_payments` is joined schemalessly, so Ecto cannot cast the
    # ULID: pass the 16-byte binary the column stores, as the real query does.
    {:ok, payout_id} = Ecto.ULID.dump(Fixtures.ulid())

    from(p in Payment,
      join: pp in "payout_payments",
      on: pp.payment_id == p.id,
      where: pp.payout_id == ^payout_id,
      preload: [:user, :payment_method]
    )
  end

  @doc false
  def ci_query_explain_stripe_payment_entries_for_booking_query do
    stripe_payment_entries_for_booking_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end

  @doc false
  def ci_query_explain_list_payments_for_admin_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    list_payments_for_admin_query(now, now, 20, 0)
  end

  @doc false
  def ci_query_explain_guest_buyers_query do
    guest_buyers_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_admin_event_titles_query do
    admin_event_titles_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_admin_dashboard_revenue_totals_query do
    bounds = admin_dashboard_revenue_bounds(Ysc.Ci.QueryExplain.Fixtures.now())

    admin_dashboard_revenue_totals_query(bounds, [
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    ])
  end

  @doc false
  def ci_query_explain_admin_dashboard_revenue_sparkline_query do
    bounds = admin_dashboard_revenue_bounds(Ysc.Ci.QueryExplain.Fixtures.now())

    admin_dashboard_revenue_sparkline_query(bounds, [
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    ])
  end

  @doc false
  def ci_query_explain_user_payment_history_ticket_orders_query do
    history_ticket_orders_for_payments_query([
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    ])
  end

  @doc false
  def ci_query_explain_user_payment_history_bookings_query do
    history_bookings_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_user_payment_history_free_orders_query do
    history_free_ticket_orders_query(Ysc.Ci.QueryExplain.Fixtures.ulid(), 30)
  end

  @doc false
  def ci_query_explain_payment_with_associations_query do
    payment_with_associations_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_payment_related_booking_id_query do
    payment_related_booking_id_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_related_booking_query do
    related_booking_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_related_ticket_order_query do
    related_ticket_order_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_refunds_for_payment_query do
    list_refunds_for_payment_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_payment_ids_with_refunds_query do
    payment_ids_with_refunds_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_refund_totals_by_payment_id_query do
    refund_totals_by_payment_id_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_list_ledger_entries_for_payment_query do
    list_ledger_entries_for_payment_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_ledger_entries_for_admin_query do
    now = Ysc.Ci.QueryExplain.Fixtures.now()
    list_ledger_entries_for_admin_query(now, now, 20, 0)
  end

  @doc false
  def ci_query_explain_admin_payment_type_entries_query do
    admin_payment_type_entries_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end

  @doc false
  def ci_query_explain_locked_payment_query do
    locked_payment_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_payout_for_admin_query do
    payout_for_admin_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_payments_by_external_ids_query do
    payments_by_external_ids_query(["pi_query_explain"])
  end

  @doc false
  def ci_query_explain_refunds_by_external_ids_query do
    refunds_by_external_ids_query(["re_query_explain"])
  end

  @doc false
  def ci_query_explain_stripe_fees_by_payment_ids_query do
    [Ysc.Ci.QueryExplain.Fixtures.ulid()]
    |> stripe_fees_query()
    |> group_by([e], e.payment_id)
    |> select([e], {e.payment_id, sum(fragment("(?.amount).amount", e))})
  end
end
