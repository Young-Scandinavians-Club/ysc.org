# QuickBooks Integration

How payments, refunds, payouts and expense reports are synced to QuickBooks Online (QBO). For first-time production setup (accounts, classes, items, env vars) see [QUICKBOOKS_PRODUCTION_CHECKLIST.md](QUICKBOOKS_PRODUCTION_CHECKLIST.md).

## What syncs where

| App record                   | QBO entity                              | Entry point                                  |
| ---------------------------- | --------------------------------------- | -------------------------------------------- |
| `Ledgers.Payment`            | SalesReceipt                            | `Ysc.Quickbooks.Sync.sync_payment/1`         |
| `Ledgers.Refund`             | RefundReceipt (reverses the original item) | `Ysc.Quickbooks.Sync.sync_refund/1`       |
| `Ledgers.Payout`             | Deposit (Stripe settlement → bank, with fee line) | `Ysc.Quickbooks.Sync.sync_payout/1` |
| `ExpenseReports.ExpenseReport` | Bill + receipt attachments            | `Ysc.ExpenseReports.QuickbooksSync`          |

The HTTP client is `Ysc.Quickbooks.Client` (behaviour in `client_behaviour.ex` so tests use a mock). Payment/refund/payout item, account and class mapping lives in `lib/ysc/quickbooks/sync.ex` (`@account_class_mapping`, `determine_item_name`, `determine_income_account_name`).

## Design: sync state lives on the record

`Payment`, `Refund` and `Payout` each carry their own sync state rather than a separate sync table, so state cannot drift from the data it describes and "what still needs syncing" is a single query.

| Field                                    | Meaning                                              |
| ---------------------------------------- | ---------------------------------------------------- |
| `quickbooks_sync_status`                 | `pending` / `synced` / `failed` (or `NULL` = never attempted) |
| `quickbooks_sales_receipt_id` (payments, refunds) / `quickbooks_deposit_id` (payouts) | QBO id once created |
| `quickbooks_sync_error`                  | Map of error details from the last failure           |
| `quickbooks_response`                    | Full QBO response body, for debugging                |
| `quickbooks_synced_at`, `quickbooks_last_sync_attempt_at` | Timestamps                          |

## Flow

```
Payment / Refund created
  → status "pending" + Oban job enqueued
Payout created or relinked
  → enqueued only once `fee_total` is set and every linked payment/refund is synced
  → worker takes FOR UPDATE NOWAIT lock on the row, calls QBO
  → success: "synced" + QBO id stored      failure: "failed" + error stored
```

- **Workers** (`lib/ysc_web/workers/`): `QuickbooksSyncPaymentWorker`, `…RefundWorker`, `…PayoutWorker` (default queue, 5 attempts, unique for 5 minutes). If the row lock is already held the job returns `:ok` and leaves the record for the retry worker.
- **Nightly retry** (`QuickbooksSyncRetryWorker`, 03:00 UTC): enqueues jobs for up to 1,000 unsynced payments, up to 1,000 refunds and up to 1,000 payouts per run. The queries are unordered, so with a larger backlog it is not defined which records are picked up first.
- **Expense reports**: `QuickbooksSyncExpenseReportWorker`, with `QuickbooksSyncExpenseReportBackupWorker` every 6 hours picking up approved reports that were never synced. Inbound QBO events (`/webhooks/quickbooks`) are handled by `QuickbooksBillPaymentProcessorWorker` (marks a report `paid` only once the linked Bill is confirmed fully paid) and `QuickbooksBillDeletedProcessorWorker`.
- **Payouts** are not marked `pending` and get no job until `fee_total` is populated and all linked payments and refunds are synced (`enqueue_quickbooks_sync_payout_if_ready/1`). Syncing a payment or refund re-checks any unsynced payout it belongs to, and relinking re-runs the check; if the conditions never become true the payout stays unsynced until the nightly retry.
- **`synced` is a point-in-time status.** `sync_payout/1` decides by deposit presence, not status: for an existing deposit it diffs against QuickBooks and leaves it alone, sparse-updates it, or alerts if it is too old to auto-correct (journal-entry payouts are left alone). After relinking a payout (see [REPROCESS_PAYOUTS.md](REPROCESS_PAYOUTS.md)) verify the deposit in QuickBooks, particularly the fee line.
- **Refunds** use the same item as the original sale so revenue is reversed on the right account, and the system customer is used when the user no longer exists.

## Guest ticket sales

Tickets bought without an account have no `user_id`, so the sales receipt and any refund receipt post to the one customer set in `QUICKBOOKS_SYSTEM_CUSTOMER_ID`. Their private note (internal to QBO) adds the buyer:

```
Guest buyer: <name> <<email>>
Ticket order: ORD-…
```

Guests deliberately do not get QBO customers of their own:

- The name and email come from a public form and are not verified. Matching on them could file a stranger's sale under a member, and creating from them would let any visitor add records to the books.
- `DisplayName` must be unique across customers, vendors and employees, so repeat buyers and namesakes would collide.
- There is no account to store a QBO customer id on, so reusing one would need new storage or a customer lookup.

If the variable is blank, these records fail with `:user_not_found`. A payout that contains one is not synced until it succeeds.

## Idempotency

Payment, refund, deposit and bill creates send QBO's `requestid` query parameter so a retried request replays the original response instead of creating a duplicate (scope: per company/realm). Intuit allows at most **50 characters** for a non-batch request id, and rejects longer ones with error 2130. The code only truncates at 255, so it does not enforce this: keep new keys under 50 characters. Keys are derived from the record id:

| Operation          | Key                               |
| ------------------ | --------------------------------- |
| SalesReceipt       | `sr_pay_<payment_id>`             |
| RefundReceipt      | `rr_ref_<refund_id>`              |
| Deposit / journal entry | `dep_payout_…` / `je_payout_…` (payout id) |
| Bill               | `expense_report_<expense_report_id>` |

**Exception: items.** `get_or_create_item` is called without an idempotency key. It relies on a name lookup plus a cached id, so after a lost response a failed lookup can lead to a duplicate-name error on retry rather than a replay.

Beyond the key, the app also: stores the QBO id as soon as it is created (a bill is recorded even if the receipt upload then fails), pre-checks for existing vendors/items by name or email before creating, and retries once with a refreshed OAuth token on `401` using the same key. Read-only queries and PUT updates are naturally idempotent.

Rules of thumb when adding a QBO create call: always pass an `idempotency_key` derived from the local record id; never retry validation errors; extract the existing id from duplicate-name errors rather than failing.

## Troubleshooting

- **Status stuck at `failed`**: read `quickbooks_sync_error` / `quickbooks_response` on the record; fix the cause (usually a missing account, class or item — see the checklist; QBO error 2390 means an item has no income account), then re-enqueue the sync worker or wait for the nightly retry.
- **`:user_not_found`** on a payment or refund: it has no user and `QUICKBOOKS_SYSTEM_CUSTOMER_ID` is blank. Set it, then [re-sync](#re-syncing-failed-payments-and-refunds).
- **Payout won't sync**: confirm all linked payments/refunds are `synced`; relink with [REPROCESS_PAYOUTS.md](REPROCESS_PAYOUTS.md) if links or `fee_total` are wrong.
- **Auth failures**: QBO tokens refresh automatically; persistent `401` after a refresh means the QuickBooks connection needs to be re-authorized.

## Re-syncing failed payments and refunds

Fix the cause first. The nightly retry then picks failed records up on its own. It also re-enqueues `skipped` payout payments (which are skipped again), and those count toward its 1,000-payment limit.

To retry sooner in production, open a remote console (`fly ssh console -a ysc-prod --pty -C "/app/bin/ysc remote"`; the `mix quickbooks.retry_syncs` task is for local use because releases have no Mix).

List the guest ticket payments that are not synced, with the last error:

```elixir
import Ecto.Query

from(p in Ysc.Ledgers.Payment,
  join: o in Ysc.Tickets.TicketOrder,
  on: o.payment_id == p.id,
  where: is_nil(o.user_id),
  where: is_nil(p.quickbooks_sync_status) or p.quickbooks_sync_status != "synced",
  select: {p.id, p.reference_id, o.reference_id, p.quickbooks_sync_status, p.quickbooks_sync_error}
)
|> Ysc.Repo.all()
```

For their refunds, query `Ysc.Ledgers.Refund` as `r`, join on `o.payment_id == r.payment_id`, and select from `r`.

Enqueue one record, or run the whole nightly retry now:

```elixir
Oban.insert(YscWeb.Workers.QuickbooksSyncPaymentWorker.new(%{payment_id: "<payment id>"}))
Oban.insert(YscWeb.Workers.QuickbooksSyncRefundWorker.new(%{refund_id: "<refund id>"}))
Oban.insert(YscWeb.Workers.QuickbooksSyncRetryWorker.new(%{}))
```

Records already `synced` are not sent again, so a guest receipt created before the private note named the buyer stays as it is. If it needs the buyer, edit it in QBO. Do not reset its sync status, which risks a second receipt.

To find the buyer, start from the receipt's memo:

- **Sales receipt** (`Payment: PMT-…`): find the payment with that `reference_id`. The ticket order whose `payment_id` is that payment has the guest's name and email.
- **Refund receipt** (`Refund: RFD-…`): find the refund with that `reference_id`. Its `payment_id` is the original payment, so look up the ticket order the same way. If the receipt's private note has `Original Payment SalesReceipt: <id>`, that is the QBO id of the sale's receipt.
