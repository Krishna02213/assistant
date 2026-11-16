-- Backend logout blocks the provider's entire session ID, including refreshed
-- access tokens from that session. Provider refresh-token signout is separate.
CREATE TABLE assistant.revoked_auth_sessions (
  user_id text NOT NULL REFERENCES assistant.accounts(user_id) ON DELETE RESTRICT,
  session_id uuid NOT NULL,
  revoked_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, session_id)
);
ALTER TABLE assistant.revoked_auth_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON assistant.revoked_auth_sessions FROM PUBLIC;
