ALTER TABLE assistant.subscription_checkouts ADD COLUMN provider_status text;
ALTER TABLE assistant.subscription_checkouts ADD COLUMN cancel_state text NOT NULL DEFAULT 'none'
  CHECK (cancel_state IN ('none','requested','confirmed'));
CREATE TABLE assistant.subscription_refunds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id text NOT NULL UNIQUE REFERENCES assistant.subscription_invoices(invoice_id),
  user_id text NOT NULL REFERENCES assistant.accounts(user_id),
  payment_id text NOT NULL UNIQUE,
  amount integer NOT NULL CHECK (amount>0),
  currency text NOT NULL,
  seconds integer NOT NULL CHECK (seconds>0),
  state text NOT NULL DEFAULT 'requested' CHECK (state IN ('requested','pending','processed','failed')),
  provider_refund text UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE assistant.subscription_refunds ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON assistant.subscription_refunds FROM PUBLIC;
ALTER TABLE assistant.credit_ledger DROP CONSTRAINT credit_ledger_kind_check;
ALTER TABLE assistant.credit_ledger ADD CONSTRAINT credit_ledger_kind_check CHECK
  (kind IN ('opening','grant','reserve','consume','release','refund','refund_reversal'));
ALTER TABLE assistant.credit_ledger DROP CONSTRAINT credit_ledger_check;
ALTER TABLE assistant.credit_ledger ADD CONSTRAINT credit_ledger_check CHECK (
  (kind='opening' AND available_delta>=0 AND reserved_delta>=0 AND consumed_seconds=0) OR
  (kind='grant' AND available_delta>0 AND reserved_delta=0 AND consumed_seconds=0 AND reference IS NOT NULL) OR
  (kind='reserve' AND available_delta<0 AND reserved_delta=-available_delta AND consumed_seconds=0) OR
  (kind='consume' AND available_delta=0 AND reserved_delta<0 AND consumed_seconds=-reserved_delta) OR
  (kind='release' AND available_delta>0 AND reserved_delta=-available_delta AND consumed_seconds=0) OR
  (kind='refund' AND available_delta<0 AND reserved_delta=0 AND consumed_seconds=0 AND reference IS NOT NULL) OR
  (kind='refund_reversal' AND available_delta>0 AND reserved_delta=0 AND consumed_seconds=0 AND reference IS NOT NULL)
);
