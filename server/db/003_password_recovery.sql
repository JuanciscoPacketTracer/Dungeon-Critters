-- Add account recovery state and HMAC-keyed rate limits.
ALTER TABLE email_outbox
  ADD COLUMN IF NOT EXISTS purpose text NOT NULL DEFAULT 'verification'
  CHECK (purpose IN ('verification', 'password_recovery'));

CREATE TABLE IF NOT EXISTS password_recoveries (
  token_digest text PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires_at timestamptz NOT NULL,
  used_at timestamptz
);

CREATE TABLE IF NOT EXISTS password_recovery_rate_limits (
  scope text NOT NULL CHECK (scope IN ('account', 'ip')),
  key_digest text NOT NULL,
  window_started_at timestamptz NOT NULL,
  request_count integer NOT NULL CHECK (request_count >= 0),
  blocked_until timestamptz,
  backoff_level integer NOT NULL DEFAULT 0 CHECK (backoff_level >= 0),
  PRIMARY KEY (scope, key_digest)
);
