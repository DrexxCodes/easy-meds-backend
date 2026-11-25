-- Move identity to Supabase Auth.
-- Passwords, sessions and reset tokens now live in auth.users. public.users keeps the profile and the
-- account state (role, status), keyed by the same id.

ALTER TABLE users ALTER COLUMN id DROP DEFAULT;

-- Kept only so scripts/backfill-auth-users.ts can carry old argon2 hashes across. It is emptied by that script.
ALTER TABLE users ALTER COLUMN password_hash DROP NOT NULL;
ALTER TABLE users RENAME COLUMN password_hash TO legacy_password_hash;

-- NOT VALID so rows created before this migration do not block it. New rows are always checked.
ALTER TABLE users ADD CONSTRAINT users_auth_fk FOREIGN KEY (id) REFERENCES auth.users (id) NOT VALID;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.users u WHERE NOT EXISTS (SELECT 1 FROM auth.users a WHERE a.id = u.id)) THEN
    ALTER TABLE public.users VALIDATE CONSTRAINT users_auth_fk;
  END IF;
END $$;

-- Supabase Auth owns these now.
DROP TABLE refresh_tokens;
DROP TABLE password_resets;

-- Defense in depth. The API talks to the database only as service_role, which bypasses RLS.
-- Nothing in public is meant to be reachable by the anon or authenticated roles through the Data API.
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon, authenticated;
