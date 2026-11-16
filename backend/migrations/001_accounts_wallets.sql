-- Identity subject is provider-issued, not an email. No auth provider is selected
-- by this migration. Only trusted backend provisioning may insert these records.
CREATE SCHEMA assistant;
REVOKE ALL ON SCHEMA assistant FROM PUBLIC;

CREATE TABLE assistant.accounts (
  user_id text PRIMARY KEY CHECK (length(user_id) BETWEEN 1 AND 256),
  email text NOT NULL CHECK (length(email) BETWEEN 3 AND 320),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
  role text NOT NULL DEFAULT 'customer' CHECK (role IN ('customer', 'admin')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE assistant.wallets (
  user_id text PRIMARY KEY REFERENCES assistant.accounts(user_id) ON DELETE RESTRICT,
  available_seconds integer NOT NULL DEFAULT 0 CHECK (available_seconds >= 0),
  reserved_seconds integer NOT NULL DEFAULT 0 CHECK (reserved_seconds >= 0),
  version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- With no policies, unprivileged clients get no rows even if SELECT is later
-- granted accidentally. Owners/superusers still bypass RLS; these are not app users.
ALTER TABLE assistant.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE assistant.wallets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA assistant FROM PUBLIC;

-- Wallet starts at zero. Grants/debits and their atomic ledger updates will be a
-- separate tested migration; no customer balance mutation API exists in this slice.
