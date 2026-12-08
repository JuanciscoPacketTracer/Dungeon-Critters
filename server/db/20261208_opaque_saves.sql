CREATE TABLE opaque_cloud_save_slots (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  slot integer NOT NULL CHECK (slot BETWEEN 1 AND 99),
  current_version_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, slot)
);

CREATE TABLE opaque_save_versions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  slot integer NOT NULL,
  parent_version_id uuid,
  status text NOT NULL CHECK (status IN ('accepted', 'conflict')),
  payload bytea NOT NULL,
  payload_sha256 char(64) NOT NULL,
  payload_size integer NOT NULL CHECK (payload_size > 0),
  game_version text NOT NULL,
  psdk_version text NOT NULL,
  compatibility_id text NOT NULL,
  medals integer NOT NULL CHECK (medals BETWEEN 0 AND 100),
  species_caught integer NOT NULL CHECK (species_caught BETWEEN 0 AND 100000),
  play_time_seconds integer NOT NULL CHECK (play_time_seconds BETWEEN 0 AND 2147483647),
  upload_id text NOT NULL,
  accepted_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (user_id, slot) REFERENCES opaque_cloud_save_slots(user_id, slot) ON DELETE CASCADE,
  UNIQUE (id, user_id, slot),
  UNIQUE (user_id, upload_id)
);

ALTER TABLE opaque_cloud_save_slots
  ADD CONSTRAINT opaque_cloud_save_slots_current_version_fk
  FOREIGN KEY (current_version_id, user_id, slot)
  REFERENCES opaque_save_versions(id, user_id, slot)
  DEFERRABLE INITIALLY DEFERRED;

CREATE INDEX opaque_save_versions_slot_history_idx
  ON opaque_save_versions (user_id, slot, accepted_at DESC, id DESC);

CREATE TABLE opaque_save_upload_idempotency (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  upload_id text NOT NULL,
  request_sha256 char(64) NOT NULL,
  response jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, upload_id)
);

CREATE TABLE opaque_leaderboard_entries (
  user_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  best_version_id uuid,
  medals integer NOT NULL CHECK (medals BETWEEN 0 AND 100),
  species_caught integer NOT NULL CHECK (species_caught BETWEEN 0 AND 100000),
  play_time_seconds integer NOT NULL CHECK (play_time_seconds BETWEEN 0 AND 2147483647),
  accepted_at timestamptz NOT NULL
);

CREATE INDEX opaque_leaderboard_order_idx ON opaque_leaderboard_entries
  (medals DESC, species_caught DESC, play_time_seconds ASC, accepted_at ASC, user_id ASC);

CREATE INDEX opaque_save_upload_idempotency_age_idx ON opaque_save_upload_idempotency (created_at);

ALTER TABLE opaque_cloud_save_slots ENABLE ROW LEVEL SECURITY;
ALTER TABLE opaque_save_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE opaque_save_upload_idempotency ENABLE ROW LEVEL SECURITY;
ALTER TABLE opaque_leaderboard_entries ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON opaque_cloud_save_slots, opaque_save_versions,
  opaque_save_upload_idempotency, opaque_leaderboard_entries FROM PUBLIC;
