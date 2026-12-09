-- Suite 5: Bank-to-Invoice Reconciliation & Reply-Aware Overdue AR Chaser
-- PostgreSQL DDL Schema (integer-cents ledger, Stripe clearing guard, freshness watermark, unique AR lock)

CREATE TABLE IF NOT EXISTS bank_transactions (
    tx_hash             TEXT PRIMARY KEY,
    source              TEXT NOT NULL,
    posted_date         DATE NOT NULL,
    amount_cents        BIGINT NOT NULL,
    payer_clean         TEXT NOT NULL,
    reference_memo      TEXT,
    account_masked      TEXT,
    is_stripe_clearing  BOOLEAN NOT NULL DEFAULT FALSE,
    status              TEXT NOT NULL DEFAULT 'UNMATCHED',
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_bank_tx_unmatched ON bank_transactions (status, is_stripe_clearing, posted_date);

CREATE TABLE IF NOT EXISTS reconciliation_proposals (
    proposal_id             TEXT PRIMARY KEY,
    tx_hash                 TEXT NOT NULL REFERENCES bank_transactions(tx_hash),
    match_tier              TEXT NOT NULL,
    matched_invoice_ids     JSONB NOT NULL DEFAULT '[]'::jsonb,
    wire_fee_shortfall_cents BIGINT NOT NULL DEFAULT 0,
    proposal_summary        TEXT NOT NULL,
    status                  TEXT NOT NULL DEFAULT 'AWAITING_HITL',
    slack_channel           TEXT,
    slack_ts                TEXT,
    resolved_by             TEXT,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS ar_reminder_log (
    id                  BIGSERIAL PRIMARY KEY,
    invoice_id          TEXT NOT NULL,
    reminder_stage      TEXT NOT NULL,
    client_domain       TEXT NOT NULL,
    thread_status       TEXT NOT NULL,
    status              TEXT NOT NULL DEFAULT 'DRAFT_CREATED',
    draft_id            TEXT,
    sent_at             TIMESTAMPTZ,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (invoice_id, reminder_stage)
);

CREATE TABLE IF NOT EXISTS bank_sync_watermark (
    id                  TEXT PRIMARY KEY,
    source              TEXT NOT NULL,
    last_sync_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    rows_ingested       INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS alert_cooldowns (
    fingerprint         TEXT PRIMARY KEY,
    last_alerted_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    occurrence_count    INTEGER NOT NULL DEFAULT 1,
    last_error_message  TEXT
);

CREATE TABLE IF NOT EXISTS workflow_heartbeats (
    service_name        TEXT PRIMARY KEY,
    last_ok_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status              TEXT NOT NULL DEFAULT 'OK',
    details_json        JSONB NOT NULL DEFAULT '{}'::jsonb
);
