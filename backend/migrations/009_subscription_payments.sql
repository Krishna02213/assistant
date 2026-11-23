-- Test-mode subscription checkout and minimal payment metadata. No card/PII payloads.
CREATE TABLE assistant.subscription_checkouts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL UNIQUE REFERENCES assistant.accounts(user_id),
  operation_key text NOT NULL CHECK (length(operation_key) BETWEEN 8 AND 128),
  plan_id text NOT NULL,
  amount integer NOT NULL CHECK (amount>0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  included_seconds integer NOT NULL CHECK (included_seconds BETWEEN 60 AND 86400000),
  total_count integer NOT NULL CHECK (total_count BETWEEN 1 AND 120),
  state text NOT NULL DEFAULT 'creating' CHECK (state IN ('creating','checkout_open','credited')),
  provider_subscription text UNIQUE,
  checkout_url text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE assistant.subscription_invoices (
  invoice_id text PRIMARY KEY,
  payment_id text NOT NULL UNIQUE,
  checkout_id uuid NOT NULL REFERENCES assistant.subscription_checkouts(id),
  provider_subscription text NOT NULL,
  billing_start bigint NOT NULL CHECK (billing_start>0),
  billing_end bigint NOT NULL CHECK (billing_end>billing_start),
  included_seconds integer NOT NULL CHECK (included_seconds>0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider_subscription,billing_start,billing_end)
);
CREATE TABLE assistant.payment_events (
  event_id text PRIMARY KEY,
  payload_hash text NOT NULL,
  event_type text NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('ignored','credited','duplicate_invoice')),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE assistant.subscription_checkouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE assistant.subscription_invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE assistant.payment_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA assistant FROM PUBLIC;
