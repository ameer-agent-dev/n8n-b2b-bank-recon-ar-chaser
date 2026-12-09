# B2B Bank-to-Invoice Reconciliation & Reply-Aware AR Chaser (n8n)

Automated bank/Stripe reconciliation and context-aware overdue invoice follow-up built for a 6-person B2B agency issuing 20–35 invoices/month ($600k–$1.8M/year). Connects QuickBooks Online, Stripe, Google Drive, Gmail, Slack, OpenAI, and PostgreSQL to save 2.5–4 hours/week while handling lump-sum client wires, $15–$40 bank wire-fee shortfalls, and batched Stripe payouts without ever sending tone-deaf overdue reminders.

## Finance Pain Points Solved

B2B consulting retainers rarely pay cleanly one-to-one: international clients wire $4,975.00 on a $5,000.00 invoice after intermediary bank fees, enterprise AP departments settle three monthly invoices in one lump-sum ACH, and Stripe payouts hit the bank feed as a single lump deposit that standard rules double-count against individual Stripe invoices. Worse, scheduled AR chasers embarrassed account managers by nudging clients who had already emailed the founder promising payment on Friday—or whose wire had landed that morning before the bank feed synced.

## System Overview

![AR Reconciliation and Follow-Up Orchestrator](assets/orchestrator-overview.png)

| Workflow File | Display Name | Responsibility |
|---|---|---|
| `workflows/ar-reconciliation-orchestrator.json` | AR Reconciliation & Follow-Up Orchestrator | Runs weekday 8:30 AM bank sync & 9:00 AM AR sweep, watches Drive CSVs, receives Stripe `payout.paid` & Slack callbacks under `pg_advisory_xact_lock(884201)` |
| `workflows/bank-stripe-feed-ingestion.json` | Bank, CSV & Stripe Feed Ingestion | Enforces Bad-CSV halt gate, fetches Stripe `po_...` balance transactions, masks IBANs (`****1234`), tags `"STRIPE"` rows as clearing, updates `bank_sync_watermark` |
| `workflows/invoice-matching-engine.json` | Invoice Reconciliation & Wire-Fee Matcher | Runs deterministic Tier 1/2/3 integer-cents matching (exact ref, 2–3 invoice subset-sum capped at 50/client, $15–$40 wire-fee shortfall band) |
| `workflows/ar-aging-thread-classifier.json` | AR Aging Scan & Client Thread Classifier | Checks `<24h` `bank_sync_watermark`, buckets invoices (`-3d`, `0d`, `+7d`, `+14d`, `+30d`), batches 10 at a time, classifies 14-day domain-wide Gmail threads |
| `workflows/ar-reminder-and-approval-router.json` | AR Reminder Sender & Finance Approval Router | Double-rechecks live Gmail + QBO before sending early silent reminders; holds stale/overdue/active threads as Gmail Drafts; applies approved QBO payments |
| `workflows/ar-error-handler-and-watchdog.json` | AR Error Handler & Morning Sync Watchdog | Scrubs bank PII, enforces 60-min error cooldown, and verifies at 10:00 AM Mon–Fri that `ar_bank_sync` completed after 8:30 AM |

## Control Matrix: AI Context vs. Accounting Determinism

| OpenAI Scope | JavaScript & PostgreSQL Scope |
|---|---|
| Reading 14 days of scrubbed Gmail threads across the client's entire domain (`billing@`, founder, AM aliases) to return `thread_status` (`silent`, `payment_promised`, `dispute_or_question`, `paid_claimed`) | Excluding `"STRIPE"` bank rows (`is_stripe_clearing = true`) and reconciling Stripe strictly via `po_...` Balance Transactions + separate fee lines |
| Drafting polite follow-up emails for review | Occurrence-sequenced SHA-256 CSV row fingerprinting, IBAN masking (`****1234`), and spreadsheet formula escaping (`^[=+\-@]`) |
| — | Integer-cents Tier 1/2/3 matching, same-client 2–3 invoice subset-sum, and `1500–4000` cent wire-fee shortfall detection |
| — | Enforcing `<24h` bank-feed freshness, `UNIQUE(invoice_id, reminder_stage)` send locks, and live pre-send Gmail + QBO re-verification |

## Key Workflows in Detail

### AR Aging Scan & Client Thread Classifier (`ar-aging-thread-classifier.json`)

![AR Aging Scan and Client Thread Classifier](assets/aging-scan-classifier.png)

Upstream, `bank-stripe-feed-ingestion.json` halts malformed bank CSVs immediately and tags `"STRIPE"` clearing lines so payouts are never double-counted. Before any reminder runs, the aging scanner verifies `bank_sync_watermark` is under 24 hours old, assigns aging buckets, loops 10 invoices per batch, scans 14 days of domain-wide Gmail threads, strips signatures and bank details, and classifies each thread with a safe draft-only fallback on error.

### Invoice Reconciliation & Wire-Fee Matcher (`invoice-matching-engine.json`)

![Invoice Reconciliation and Wire-Fee Matcher](assets/invoice-reconciliation-engine.png)

Merges live open QuickBooks Online invoices with unmatched non-clearing bank rows and scores every candidate in integer cents. A `$4,975.00` wire against a `$5,000.00` invoice is surfaced in Slack as `"Accept $25.00 Bank Fee Write-Off?"` instead of sitting unmatched, while multi-subset collisions and partial/FX wires route to Tier 3 finance review.

### AR Reminder Sender & Finance Approval Router (`ar-reminder-and-approval-router.json`)

![AR Reminder Sender and Finance Approval Router](assets/reminder-and-approval-router.png)

Automatic sending is restricted strictly to `pre_due_3d` and `due_today` invoices where `bank_feed_fresh === true` and `thread_status === 'silent'`—and even then, the router acquires the `UNIQUE(invoice_id, reminder_stage)` lock and re-checks both live Gmail replies and live QBO unpaid status immediately before sending. Stale feeds (`>24h`), overdue invoices (`+7d/+14d/+30d`), or active client conversations always save as Gmail Drafts with a Slack heads-up to finance.

## Deployment Steps

1. **Apply the PostgreSQL schema:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Creates `bank_transactions`, `reconciliation_proposals`, `ar_reminder_log`, `bank_sync_watermark`, `alert_cooldowns`, and `workflow_heartbeats`.
2. **Import the five sub-workflows, then the orchestrator:**
   Import `bank-stripe-feed-ingestion.json`, `invoice-matching-engine.json`, `ar-aging-thread-classifier.json`, `ar-reminder-and-approval-router.json`, and `ar-error-handler-and-watchdog.json`. Bind their generated IDs inside `workflows/ar-reconciliation-orchestrator.json` and attach `ar-error-handler-and-watchdog.json` as Error Workflow on the other five workflows.
3. **Update placeholders & credentials:**
   Replace `REPLACE_WITH_QBO_REALM_ID`, `REPLACE_WITH_PAYOUT_ID`, `REPLACE_WITH_BANK_CSV_ID`, and finance alert emails, then bind QuickBooks, Stripe, Google Drive, Gmail, Slack, OpenAI, SMTP, and PostgreSQL credentials.
4. **Verify before activating:**
   Pin sample payloads (a `$4,975.00` wire against `$5,000.00`, a `"STRIPE PAYOUT"` bank CSV row, and a stale `>24h` bank watermark on a `due_today` invoice) while keeping production triggers inactive.

## Technical Notes

- Concurrent bank syncs and Drive CSV uploads are serialized via PostgreSQL `pg_advisory_xact_lock(884201)`.
- Exported workflow JSONs ship with credentials, instance IDs, and webhook IDs stripped.
