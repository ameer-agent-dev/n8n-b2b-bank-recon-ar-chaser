# Bank-to-Invoice Reconciliation & Reply-Aware Overdue AR Chaser (n8n + Postgres)

Automates bank-feed/CSV wire matching, Stripe `po_...` payout reconciliation, and reply-aware accounts-receivable follow-ups for a 6-person B2B agency or consulting firm issuing 20–35 invoices/month ($600k–$1.8M/year) across QuickBooks Online, Stripe, Google Drive, Gmail, Slack, and PostgreSQL. Keeps AI limited to classifying 14-day domain-wide client email threads and drafting polite follow-ups while deterministic JavaScript and Postgres own integer-cents subset-sum matching, wire-fee shortfall bands, Stripe clearing double-count prevention, `<24h` bank-feed freshness gates, and live pre-send double checks.

## The Problem This Solves

A 6-person B2B agency or consulting shop spends 2.5 to 4 hours every week reconciling wires and chasing overdue invoices. Most of that friction comes from edge cases that standard accounting rules miss:
- **Lump-sum wires and bank-fee shortfalls:** A client wires `$4,975.00` against a `$5,000.00` invoice because an intermediary bank deducted a `$25.00` wire fee, or pays two invoices in a single lump-sum transfer.
- **Double-counted Stripe payouts:** A bank CSV shows a net `"STRIPE PAYOUT"` deposit while Stripe Balance Transactions already detail the gross invoice payments and Stripe processing fees. Naive reconciliation counts the revenue twice.
- **Tone-deaf overdue reminders:** An automated AR chaser emails a client *"Invoice #1042 is 7 days overdue"* when the client already emailed the founder yesterday promising payment Friday—or when the bank feed hasn't synced in 36 hours and the wire already landed.

Enterprise AR automation platforms ($400–$1,000/month) are overkill for 25 invoices a month and still fire embarrassing reminders because they only check one billing email address instead of the client's whole email domain. This suite runs directly against QuickBooks, Gmail, Stripe, and Postgres with strict human approval gates.

## System Architecture

![AR Reconciliation and Chaser Architecture Overview](assets/01-architecture-overview.png)

| Workflow | Role | Trigger / Invocation |
|---|---|---|
| `MW00` — `MW00-ar-reconciliation-chaser-orchestrator.json` | Runs the `08:30 Mon–Fri` bank sync, `09:00 Mon–Fri` AR sweep, Google Drive CSV folder watch, Stripe `payout.paid` trigger, and raw-body HMAC-verified Slack action webhook (`200 OK`), serialized with `pg_advisory_xact_lock`. | 2 Schedules + Google Drive Trigger + Stripe Trigger + Webhook `POST /slack/ar-actions` |
| `SW01` — `SW01-bank-feed-csv-stripe-ingestion-double-count-guard.json` | Routes QBO bank feed, Drive CSV (with a `Stop and Error` malformed-CSV halt gate), and Stripe `po_...` Balance Transactions; masks IBAN/routing numbers (`****1234`), tags `"STRIPE"` bank rows as `is_stripe_clearing = true` to prevent double-counting, computes occurrence-sequenced SHA-256 `tx_hash`, and updates `bank_sync_watermark`. | Sub-workflow (`MW00`) |
| `SW02` — `SW02-deterministic-integer-cents-reconciliation.json` | Fetches live open QBO invoices, excludes Stripe clearing rows, and runs integer-cents Tier 1 (exact ref + cents), Tier 2 (exact cents + payer, same-client 2–3 invoice subset-sum capped at 50 invoices/client, or `$15–$40` wire-fee shortfall), and Tier 3 (collisions/partial/FX) matching before persisting `reconciliation_proposals`. | Sub-workflow (`MW00`) |
| `SW03` — `SW03-freshness-gated-aging-scan-domain-ai-classifier.json` | Checks `bank_sync_watermark < 24h` and `ar_reminder_log`, computes aging buckets (`-3d`, `0d`, `+7d`, `+14d`, `+30d`), batches invoices (size 10 + `Limit 1`), searches Gmail across the entire **client domain** (`newer_than:14d`), scrubs signatures/IBANs, and classifies `thread_status` (`silent`, `payment_promised`, `dispute_or_question`, `paid_claimed`). | Sub-workflow (`MW00`) |
| `SW04` — `SW04-hitl-ar-chaser-double-reverified-send-router.json` | Posts Slack HITL cards for Tier 1/2/3 match & bank-fee write-off proposals; auto-sends reminders **only** when `bank_feed_fresh === true`, `stage IN ['pre_due_3d','due_today']`, and `thread_status === 'silent'`—and still runs a live pre-send re-check of **both** Gmail replies and QBO unpaid status. Stale, overdue (`+7d/+14d/+30d`), or non-silent invoices route to Gmail Draft + Slack warning. | Sub-workflow (`MW00`) |
| `SW05` — `SW05-global-error-handler-business-day-watchdog.json` | Scrubs IBAN/account PII, hashes SHA-256 `alert_key`, enforces a 60-minute cooldown, and runs a `10:00 Mon–Fri` watchdog verifying the `08:30` bank sync heartbeat succeeded. | Error Trigger + Mon–Fri 10:00 Schedule |

## Where AI Stops & Deterministic Code Takes Over

| LLM Responsibility (`SW03` Domain Thread Classifier Only) | Deterministic Code + PostgreSQL (`SW01`, `SW02`, `SW03`, `SW04`, `MW00`) |
|---|---|
| Reading scrubbed 14-day domain-wide Gmail threads (billing + founder + AM aliases) to return `thread_status` (`silent`, `payment_promised`, `dispute_or_question`, `paid_claimed`) | Excluding `"STRIPE"` bank CSV rows (`is_stripe_clearing = true`) and reconciling Stripe strictly via `po_...` Balance Transactions + fee lines |
| Drafting a polite, context-aware reminder copy (falls back to safe Draft-only mode on any error) | Halting malformed bank CSVs (`Stop and Error`), masking IBAN/account numbers (`****1234`), and computing occurrence-sequenced SHA-256 `tx_hash` |
| — | Running all integer-cents Tier 1/2/3 matching, 2–3 invoice subset-sum (capped at 50 open invoices/client), and `1500–4000` cent (`$15–$40`) wire-fee shortfall detection |
| — | Enforcing `<24h` `bank_sync_watermark` freshness, `UNIQUE(invoice_id, reminder_stage)` locks, and live pre-send Gmail + QBO double re-verification |
| — | Applying approved QBO payments and bank-fee write-offs strictly after atomic Slack HITL approval |

## Walkthrough With Workflow Overviews

### 1. Freshness-Gated Aging Scan & Domain-Wide AI Classifier (`SW03`)

![Freshness-Gated Aging Scan and Domain-Wide AI Classifier Overview](assets/02-stage-intake-guardrail.png)

Upstream, `SW01` enforces the Bad-CSV halt gate, masks IBANs to `****1234`, and tags `"STRIPE"` bank rows as clearing so they never double-count `po_...` payouts. Before any reminder is considered, `SW03` checks the `<24h` `bank_sync_watermark`, groups open invoices into aging buckets (`-3d`, `0d`, `+7d`, `+14d`, `+30d`), batches them (`batchSize: 10`), scans 14 days of domain-wide Gmail threads, scrubs signatures and bank details, and classifies each thread (`silent`, `payment_promised`, `dispute_or_question`, `paid_claimed`).

### 2. Deterministic Integer-Cents Reconciliation Engine (`SW02`)

![Deterministic Integer-Cents Tier 1/2/3 Reconciliation Engine](assets/03-stage-deterministic-engine.png)

`SW02` merges live open QBO invoices with unmatched bank rows and evaluates matches in integer cents: exact reference + amount (Tier 1), exact amount + payer, same-client 2–3 invoice subset-sum, or a `$15–$40` wire-fee shortfall (Tier 2). A `$4,975.00` wire against a `$5,000.00` invoice is proposed to finance in Slack as `"Accept $25.00 Bank Fee Write-Off?"` instead of silently marking it partial or unmatched.

### 3. Freshness-Gated AR Chaser & Live Pre-Send Double Re-Check (`SW04`)

![HITL AR Chaser and Double-Reverified Send Overview](assets/04-stage-hitl-approval.png)

Even when an invoice is in `pre_due_3d` or `due_today` and `thread_status === 'silent'`, `SW04` blocks auto-send whenever `bank_feed_fresh` is `false` (`bank_sync_watermark > 24h`)—creating a Gmail Draft and alerting finance in Slack instead. When eligible for auto-send, `SW04` acquires the `UNIQUE(invoice_id, reminder_stage)` Postgres lock and re-checks **both** live Gmail domain replies and live QBO unpaid status right before sending.

## Setup & Safe Testing (Mock Data First)

1. **Apply the PostgreSQL schema:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Creates `bank_transactions`, `reconciliation_proposals`, `ar_reminder_log`, `bank_sync_watermark`, `alert_cooldowns`, and `workflow_heartbeats`.
2. **Import sub-workflows first, then `MW00`:**
   Import `workflows/SW01-*.json` through `workflows/SW05-*.json`, record their workflow IDs, then import `workflows/MW00-*.json`.
3. **Wire workflow IDs and Error Workflow:**
   Replace every `REPLACE_WITH_S5_SW0X_WORKFLOW_ID` placeholder in `MW00`, and attach `S5-SW05` as Error Workflow for `MW00` and `SW01`–`SW04`.
4. **Bind credentials:**
   Connect PostgreSQL, QuickBooks OAuth2 (sandbox first), Stripe API (test mode first), Google Drive OAuth2, Gmail OAuth2, Slack API, OpenAI API, and SMTP credentials. Leave `MW00` and `SW01`–`SW04` **inactive**.
5. **Run safe mock-data dry runs:**
   - **Wire-fee shortfall:** `$4,975.00` wire vs. `$5,000.00` invoice -> must produce a Tier 2 HITL proposal `"Accept $25.00 Bank Fee Write-Off?"`.
   - **Stripe clearing row:** Bank CSV row containing `"STRIPE PAYOUT"` -> must be tagged `is_stripe_clearing = true` and excluded from double-counting.
   - **Stale bank feed (`> 24h`) on `due_today` invoice:** Must block auto-send and route to Gmail Draft + Slack finance warning.

## Notes

- Built for n8n (`executionOrder: "v1"`) and PostgreSQL 14+.
- All exported workflow JSONs are sanitized with placeholder credentials and workflow IDs; no secrets, IBANs, or client records are included.
- MIT License.
