-- Metadata only: raw questions and generated answers are not persisted here.
CREATE TABLE assistant.answer_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES assistant.accounts(user_id),
  session_id uuid NOT NULL,
  operation_key text NOT NULL,
  fingerprint text NOT NULL,
  state text NOT NULL CHECK (state IN ('running','completed','failed','cancelled')),
  failure_code text,
  expires_ms bigint NOT NULL,
  created_ms bigint NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (session_id,user_id) REFERENCES assistant.billing_sessions(id,user_id),
  UNIQUE (user_id,operation_key)
);
CREATE UNIQUE INDEX one_running_answer_per_account ON assistant.answer_requests(user_id) WHERE state='running';
CREATE INDEX answer_session_budget ON assistant.answer_requests(session_id);
CREATE INDEX answer_user_rate_budget ON assistant.answer_requests(user_id,created_ms);
ALTER TABLE assistant.answer_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON assistant.answer_requests FROM PUBLIC;
