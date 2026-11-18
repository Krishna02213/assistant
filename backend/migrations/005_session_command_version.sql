-- Distinct delayed commands must not override a more recent pause/resume.
ALTER TABLE assistant.billing_sessions ADD COLUMN command_version integer NOT NULL DEFAULT 0
  CHECK (command_version >= 0);
