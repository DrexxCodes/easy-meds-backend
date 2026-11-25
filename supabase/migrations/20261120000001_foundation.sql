-- Phase 1 foundation: identity, verification, settings, audit, sessions.
-- Money is integer kobo. Percentages are integer basis points (250 = 2.5%).

CREATE EXTENSION IF NOT EXISTS citext;

CREATE TYPE user_role AS ENUM ('customer', 'wholesaler', 'admin');
CREATE TYPE admin_role AS ENUM ('super_admin', 'finance', 'support', 'verifier');
CREATE TYPE account_status AS ENUM ('pending', 'verified', 'suspended', 'blocked');
CREATE TYPE verification_status AS ENUM ('submitted', 'under_review', 'verified', 'rejected', 'revoked');
CREATE TYPE verification_kind AS ENUM ('pcn', 'cac', 'premises');

CREATE TABLE users (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email          citext NOT NULL UNIQUE,
  password_hash  text NOT NULL,
  full_name      text NOT NULL,
  phone          text NOT NULL,
  role           user_role NOT NULL,
  admin_role     admin_role,
  status         account_status NOT NULL DEFAULT 'pending',
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK ((role = 'admin') = (admin_role IS NOT NULL))
);
CREATE INDEX users_role_status_idx ON users (role, status);

CREATE TABLE buyer_profiles (
  user_id      uuid PRIMARY KEY REFERENCES users(id),
  pcn_number   text NOT NULL UNIQUE,
  business_name text
);

CREATE TABLE wholesaler_profiles (
  user_id          uuid PRIMARY KEY REFERENCES users(id),
  business_name    text NOT NULL,
  slug             text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9](?:[a-z0-9-]{1,28})[a-z0-9]$'),
  cac_number       text UNIQUE,
  premises_number  text UNIQUE,
  CHECK (cac_number IS NOT NULL OR premises_number IS NOT NULL)
);

CREATE TABLE verification_submissions (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES users(id),
  kind          verification_kind NOT NULL,
  number        text NOT NULL,
  document_key  text,
  status        verification_status NOT NULL DEFAULT 'submitted',
  reason        text,
  reviewed_by   uuid REFERENCES users(id),
  reviewed_at   timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX verification_user_idx ON verification_submissions (user_id, created_at DESC);
CREATE INDEX verification_queue_idx ON verification_submissions (status, created_at);

CREATE TABLE refresh_tokens (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id),
  token_hash  text NOT NULL UNIQUE,
  expires_at  timestamptz NOT NULL,
  revoked_at  timestamptz,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX refresh_tokens_user_idx ON refresh_tokens (user_id);

CREATE TABLE password_resets (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id),
  token_hash  text NOT NULL UNIQUE,
  expires_at  timestamptz NOT NULL,
  used_at     timestamptz,
  created_at  timestamptz NOT NULL DEFAULT now()
);

-- Versioned settings. Each save inserts a new row; checkouts will store the version id they used.
CREATE TABLE platform_settings (
  id                        bigserial PRIMARY KEY,
  version                   integer NOT NULL UNIQUE,
  buyer_fee_bps             integer NOT NULL DEFAULT 0 CHECK (buyer_fee_bps BETWEEN 0 AND 10000),
  buyer_fee_flat_kobo       bigint  NOT NULL DEFAULT 0 CHECK (buyer_fee_flat_kobo >= 0),
  withdrawal_fee_bps        integer NOT NULL DEFAULT 0 CHECK (withdrawal_fee_bps BETWEEN 0 AND 10000),
  withdrawal_fee_flat_kobo  bigint  NOT NULL DEFAULT 0 CHECK (withdrawal_fee_flat_kobo >= 0),
  delivery_fee_kobo         bigint  NOT NULL DEFAULT 0 CHECK (delivery_fee_kobo >= 0),
  hold_hours                integer NOT NULL DEFAULT 24 CHECK (hold_hours >= 0),
  coins_per_naira           numeric(10,4) NOT NULL DEFAULT 0 CHECK (coins_per_naira >= 0),
  reserved_slugs            text[] NOT NULL DEFAULT ARRAY['www','api','admin','app','mail'],
  changed_by                uuid REFERENCES users(id),
  created_at                timestamptz NOT NULL DEFAULT now()
);
INSERT INTO platform_settings (version) VALUES (1);

CREATE TABLE admin_audit_log (
  id           bigserial PRIMARY KEY,
  actor_id     uuid NOT NULL REFERENCES users(id),
  action       text NOT NULL,
  target_type  text NOT NULL,
  target_id    text NOT NULL,
  details      jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_created_idx ON admin_audit_log (created_at DESC);

-- Append-only guard, reused by later ledgers.
CREATE FUNCTION reject_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% is append-only', TG_TABLE_NAME;
END $$;

CREATE TRIGGER admin_audit_log_no_update BEFORE UPDATE OR DELETE ON admin_audit_log
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER platform_settings_no_update BEFORE UPDATE OR DELETE ON platform_settings
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

-- Deny-all RLS as a safety net. The API connects with a role that bypasses it.
ALTER TABLE users ENABLE ROW LEVEL SECURITY;
ALTER TABLE buyer_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE wholesaler_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE verification_submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE refresh_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE password_resets ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE admin_audit_log ENABLE ROW LEVEL SECURITY;
