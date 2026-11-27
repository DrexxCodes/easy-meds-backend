-- Phase 6c: who you are, and documents instead of registration numbers.
--
-- 1. Everyone who signs up says who they are: doctor, pharmacist, nurse or other (other comes with a short description).
-- 2. Signup no longer needs a PCN, CAC or Premises number. Proof is uploaded afterwards as documents: a Premises Licence
--    (required to buy or sell), a CAC certificate (supporting) and any number of other named licence documents (supporting).
--    Each document is one row of verification_submissions with a name and a file, reviewed on its own by an admin.
-- 3. An account becomes verified when its Premises Licence is verified. Supporting documents can be approved or rejected
--    without changing the account (gates_account = false). Rows from before this migration keep gates_account = true, so
--    old number-only submissions still verify the account when approved.
-- 4. Documents live in a private bucket. Nothing here is public: the API hands out short-lived signed links.

-- ---------------------------------------------------------------------------------------------
-- Who you are
-- ---------------------------------------------------------------------------------------------

ALTER TABLE users
  ADD COLUMN profession text CHECK (profession IN ('doctor', 'pharmacist', 'nurse', 'other')),
  ADD COLUMN profession_other text,
  ADD CONSTRAINT users_profession_other_check CHECK (profession IS DISTINCT FROM 'other' OR COALESCE(length(btrim(profession_other)), 0) >= 2);

-- ---------------------------------------------------------------------------------------------
-- Registration numbers are no longer asked for at signup
-- ---------------------------------------------------------------------------------------------

ALTER TABLE buyer_profiles ALTER COLUMN pcn_number DROP NOT NULL;

DO $$
DECLARE
  c text;
BEGIN
  SELECT conname INTO c FROM pg_constraint
   WHERE conrelid = 'wholesaler_profiles'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%cac_number IS NOT NULL%';
  IF c IS NOT NULL THEN EXECUTE format('ALTER TABLE wholesaler_profiles DROP CONSTRAINT %I', c); END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Documents
-- ---------------------------------------------------------------------------------------------

-- 'other' is any further licence document. It is only used from the functions below, never in this file.
ALTER TYPE verification_kind ADD VALUE IF NOT EXISTS 'other';

ALTER TABLE verification_submissions
  ALTER COLUMN number DROP NOT NULL,
  ADD COLUMN name text,
  ADD COLUMN gates_account boolean NOT NULL DEFAULT true;

-- Adds one document. A Premises Licence or a CAC certificate can be added again only after the last one of that kind
-- was rejected or revoked (one at a time, so a reviewer never sees two copies). Other documents can be added freely, up to 10.
-- Rows with no name are old number-only submissions and are ignored here.
CREATE FUNCTION verification_add_document(p_user uuid, p_kind verification_kind, p_name text, p_document_key text) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_latest verification_status;
  v_id uuid;
BEGIN
  -- Serialises two quick uploads from the same user.
  PERFORM 1 FROM users WHERE id = p_user FOR UPDATE;

  IF p_kind IN ('premises', 'cac') THEN
    SELECT status INTO v_latest FROM verification_submissions
     WHERE user_id = p_user AND kind = p_kind AND name IS NOT NULL
     ORDER BY created_at DESC LIMIT 1;
    IF v_latest IN ('submitted', 'under_review') THEN PERFORM raise_app_error('already_in_review'); END IF;
    IF v_latest = 'verified' THEN PERFORM raise_app_error('already_verified'); END IF;
  ELSIF (SELECT count(*) FROM verification_submissions WHERE user_id = p_user AND kind = p_kind AND name IS NOT NULL) >= 10 THEN
    PERFORM raise_app_error('too_many_documents');
  END IF;

  INSERT INTO verification_submissions (user_id, kind, name, document_key, gates_account)
  VALUES (p_user, p_kind, p_name, p_document_key, p_kind = 'premises')
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Same function as before with one change: only a document that gates the account (the Premises Licence, or an old
-- number-only submission) moves the account between pending and verified. Supporting documents just change themselves.
CREATE OR REPLACE FUNCTION verification_decide(
  p_reviewer uuid, p_id uuid, p_expected verification_status, p_decision verification_status, p_reason text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_sub verification_submissions%ROWTYPE;
  v_user_status account_status;
BEGIN
  SELECT * INTO v_sub FROM verification_submissions WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  IF v_sub.status <> p_expected THEN PERFORM raise_app_error('state_changed'); END IF;

  UPDATE verification_submissions
     SET status = p_decision, reason = p_reason, reviewed_by = p_reviewer, reviewed_at = now()
   WHERE id = p_id;

  IF v_sub.gates_account THEN
    -- Account status follows verification, but never overrides a suspension or block.
    SELECT status INTO v_user_status FROM users WHERE id = v_sub.user_id FOR UPDATE;
    IF v_user_status = 'pending' AND p_decision = 'verified' THEN
      UPDATE users SET status = 'verified', updated_at = now() WHERE id = v_sub.user_id;
    ELSIF v_user_status = 'verified' AND p_decision IN ('rejected', 'revoked') THEN
      UPDATE users SET status = 'pending', updated_at = now() WHERE id = v_sub.user_id;
    END IF;
  END IF;

  PERFORM write_audit(p_reviewer, 'verification.' || p_decision::text, 'user', v_sub.user_id::text,
    jsonb_build_object('submissionId', v_sub.id, 'kind', v_sub.kind, 'name', v_sub.name, 'reason', p_reason));
END $$;

-- "Verified" can only be restored for someone with an approved document that gates the account.
CREATE OR REPLACE FUNCTION admin_set_status(p_actor uuid, p_target uuid, p_status account_status, p_reason text) RETURNS account_status
LANGUAGE plpgsql
AS $$
DECLARE
  v_user users%ROWTYPE;
BEGIN
  SELECT * INTO v_user FROM users WHERE id = p_target FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  IF p_status = 'verified' AND v_user.role <> 'admin' THEN
    IF NOT EXISTS (SELECT 1 FROM verification_submissions WHERE user_id = p_target AND gates_account AND status = 'verified') THEN
      PERFORM raise_app_error('not_verified');
    END IF;
  END IF;

  UPDATE users SET status = p_status, updated_at = now() WHERE id = p_target;
  PERFORM write_audit(p_actor, 'user.' || p_status::text, 'user', p_target::text,
    jsonb_build_object('from', v_user.status, 'reason', p_reason));
  RETURN v_user.status;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Signup creates the account and profile only. No review row until a document is uploaded.
-- ---------------------------------------------------------------------------------------------

DROP FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text, text, text);

CREATE FUNCTION register_account(
  p_id uuid, p_email text, p_full_name text, p_phone text, p_role user_role,
  p_kind verification_kind DEFAULT NULL, p_number text DEFAULT NULL,
  p_business_name text DEFAULT NULL, p_slug text DEFAULT NULL, p_city text DEFAULT NULL,
  p_state text DEFAULT NULL, p_address text DEFAULT NULL,
  p_profession text DEFAULT NULL, p_profession_other text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_role NOT IN ('customer', 'wholesaler') THEN
    PERFORM raise_app_error('bad_role');
  END IF;

  INSERT INTO users (id, email, full_name, phone, role, profession, profession_other)
  VALUES (p_id, p_email, p_full_name, p_phone, p_role, p_profession,
          CASE WHEN p_profession = 'other' THEN btrim(p_profession_other) END);

  IF p_role = 'customer' THEN
    INSERT INTO buyer_profiles (user_id, pcn_number, business_name) VALUES (p_id, p_number, p_business_name);
  ELSE
    INSERT INTO wholesaler_profiles (user_id, business_name, slug, cac_number, premises_number, city, state, address)
    VALUES (p_id, p_business_name, p_slug,
            CASE WHEN p_kind = 'cac' THEN p_number END,
            CASE WHEN p_kind = 'premises' THEN p_number END,
            p_city, p_state, p_address);
  END IF;

  -- Only the old number-based signup passes a kind.
  IF p_kind IS NOT NULL THEN
    INSERT INTO verification_submissions (user_id, kind, number) VALUES (p_id, p_kind, p_number);
  END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Read models. New columns go at the end.
-- ---------------------------------------------------------------------------------------------

-- Account-level verification status: verified if a gating document is verified, otherwise the latest gating one.
CREATE OR REPLACE VIEW admin_users_v WITH (security_invoker = true) AS
SELECT u.id, u.email, u.full_name, u.phone, u.role, u.admin_role, u.status, u.created_at,
       w.business_name, w.slug,
       (SELECT v.status FROM verification_submissions v WHERE v.user_id = u.id AND v.gates_account
         ORDER BY (v.status = 'verified') DESC, v.created_at DESC LIMIT 1) AS verification_status,
       lower(concat_ws(' ', u.email, u.full_name, w.business_name, w.slug)) AS search_text
  FROM users u
  LEFT JOIN wholesaler_profiles w ON w.user_id = u.id;

CREATE OR REPLACE VIEW verification_queue_v WITH (security_invoker = true) AS
SELECT v.id, v.user_id, v.kind, v.number, v.document_key, v.status, v.reason, v.created_at,
       u.email, u.full_name, u.phone, u.role, w.business_name, w.slug,
       v.name, v.gates_account, u.profession, u.profession_other
  FROM verification_submissions v
  JOIN users u ON u.id = v.user_id
  LEFT JOIN wholesaler_profiles w ON w.user_id = u.id;

-- ---------------------------------------------------------------------------------------------
-- Storage: a private bucket. The API signs every upload and every read.
-- ---------------------------------------------------------------------------------------------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('verification-documents', 'verification-documents', false, 5242880, ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO UPDATE
  SET public = EXCLUDED.public, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;

REVOKE ALL ON FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text, text, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text, text, text, text, text) TO service_role;
REVOKE ALL ON FUNCTION verification_add_document(uuid, verification_kind, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION verification_add_document(uuid, verification_kind, text, text) TO service_role;
