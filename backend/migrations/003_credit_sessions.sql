CREATE TABLE assistant.billing_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES assistant.accounts(user_id),
  state text NOT NULL CHECK (state IN ('preparing','active','paused','stopped','expired','exhausted')),
  active_ms bigint NOT NULL DEFAULT 0 CHECK (active_ms BETWEEN 0 AND 9007199254740991),
  charged_seconds integer NOT NULL DEFAULT 0 CHECK (charged_seconds >= 0),
  reserved_seconds integer NOT NULL DEFAULT 0 CHECK (reserved_seconds >= 0),
  last_metered_ms bigint,
  lease_expires_ms bigint,
  UNIQUE (id,user_id)
);
CREATE UNIQUE INDEX one_open_session_per_account ON assistant.billing_sessions(user_id)
  WHERE state IN ('preparing','active','paused');
CREATE INDEX expired_session_leases ON assistant.billing_sessions(lease_expires_ms)
  WHERE state IN ('preparing','active');

CREATE TABLE assistant.credit_ledger (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES assistant.wallets(user_id),
  session_id uuid,
  kind text NOT NULL CHECK (kind IN ('opening','grant','reserve','consume','release')),
  available_delta integer NOT NULL,
  reserved_delta integer NOT NULL,
  consumed_seconds integer NOT NULL DEFAULT 0,
  reference text UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (session_id,user_id) REFERENCES assistant.billing_sessions(id,user_id),
  CHECK (
    (kind='opening' AND available_delta>=0 AND reserved_delta>=0 AND consumed_seconds=0) OR
    (kind='grant' AND available_delta>0 AND reserved_delta=0 AND consumed_seconds=0 AND reference IS NOT NULL) OR
    (kind='reserve' AND available_delta<0 AND reserved_delta=-available_delta AND consumed_seconds=0) OR
    (kind='consume' AND available_delta=0 AND reserved_delta<0 AND consumed_seconds=-reserved_delta) OR
    (kind='release' AND available_delta>0 AND reserved_delta=-available_delta AND consumed_seconds=0)
  )
);

-- Preserve any pre-ledger local balance exactly once, before enabling projections.
INSERT INTO assistant.credit_ledger(user_id,kind,available_delta,reserved_delta,reference)
  SELECT user_id,'opening',available_seconds,reserved_seconds,'opening/'||user_id FROM assistant.wallets;

CREATE FUNCTION assistant.project_credit_entry() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.kind='opening' THEN RAISE EXCEPTION 'opening entries are migration-only'; END IF;
  UPDATE assistant.wallets SET available_seconds=available_seconds+NEW.available_delta,
    reserved_seconds=reserved_seconds+NEW.reserved_delta,version=version+1,updated_at=now()
    WHERE user_id=NEW.user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'wallet missing'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER project_credit_entry AFTER INSERT ON assistant.credit_ledger
  FOR EACH ROW EXECUTE FUNCTION assistant.project_credit_entry();

CREATE FUNCTION assistant.protect_credit_entry() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'credit ledger is append-only'; END $$;
CREATE TRIGGER protect_credit_entry BEFORE UPDATE OR DELETE ON assistant.credit_ledger
  FOR EACH ROW EXECUTE FUNCTION assistant.protect_credit_entry();

CREATE TABLE assistant.billing_operations (
  user_id text NOT NULL REFERENCES assistant.accounts(user_id),
  operation_key text NOT NULL,
  payload_hash text NOT NULL,
  response jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id,operation_key)
);
ALTER TABLE assistant.billing_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE assistant.credit_ledger ENABLE ROW LEVEL SECURITY;
ALTER TABLE assistant.billing_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA assistant FROM PUBLIC;
