-- Metadata only; no PCM or transcript bodies are stored.
CREATE TABLE assistant.audio_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES assistant.accounts(user_id),
  session_id uuid NOT NULL,
  channel text NOT NULL CHECK (channel IN ('me','them')),
  sequence integer NOT NULL CHECK (sequence >= 0),
  operation_key text NOT NULL,
  fingerprint text NOT NULL,
  byte_count integer NOT NULL CHECK (byte_count BETWEEN 2 AND 32000 AND byte_count % 2 = 0),
  state text NOT NULL CHECK (state IN ('running','completed','failed','cancelled')),
  failure_code text,
  created_ms bigint NOT NULL,
  expires_ms bigint NOT NULL,
  FOREIGN KEY (session_id,user_id) REFERENCES assistant.billing_sessions(id,user_id),
  UNIQUE (user_id,operation_key),
  UNIQUE (session_id,channel,sequence)
);
CREATE UNIQUE INDEX one_audio_request_per_channel ON assistant.audio_requests(user_id,channel) WHERE state='running';
CREATE INDEX audio_user_rate ON assistant.audio_requests(user_id,created_ms);
ALTER TABLE assistant.audio_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON assistant.audio_requests FROM PUBLIC;
