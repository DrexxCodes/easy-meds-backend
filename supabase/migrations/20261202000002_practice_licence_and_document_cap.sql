-- Two rules about documents.
--
-- 1. A Practice Licence does the same job as a Premises Licence. Someone is verified with either one, so a doctor or
--    nurse who practises without premises is not stuck. It is one slot: while a Premises Licence or a Practice Licence
--    is waiting or verified the other cannot be added. After a rejection or a withdrawal the person can switch.
-- 2. At most 5 other (supporting) documents per person. The CAC certificate keeps its own single slot.
--
-- Accounts that already hold more than 5 other documents keep them. They just cannot add more.

-- Only used from the function below, never in this file (a new enum value cannot be used in the transaction that adds it).
ALTER TYPE verification_kind ADD VALUE IF NOT EXISTS 'practice';

CREATE OR REPLACE FUNCTION verification_add_document(p_user uuid, p_kind verification_kind, p_name text, p_document_key text) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_latest verification_status;
  v_id uuid;
BEGIN
  -- Serialises two quick uploads from the same user.
  PERFORM 1 FROM users WHERE id = p_user FOR UPDATE;

  IF p_kind::text IN ('premises', 'practice', 'cac') THEN
    -- One slot for the licence (Premises or Practice, whichever was added last) and one slot for the CAC certificate.
    SELECT status INTO v_latest FROM verification_submissions
     WHERE user_id = p_user AND name IS NOT NULL
       AND CASE WHEN p_kind::text = 'cac' THEN kind::text = 'cac' ELSE kind::text IN ('premises', 'practice') END
     ORDER BY created_at DESC LIMIT 1;
    IF v_latest IN ('submitted', 'under_review') THEN PERFORM raise_app_error('already_in_review'); END IF;
    IF v_latest = 'verified' THEN PERFORM raise_app_error('already_verified'); END IF;
  ELSIF (SELECT count(*) FROM verification_submissions WHERE user_id = p_user AND kind = p_kind AND name IS NOT NULL) >= 5 THEN
    PERFORM raise_app_error('too_many_documents');
  END IF;

  INSERT INTO verification_submissions (user_id, kind, name, document_key, gates_account)
  VALUES (p_user, p_kind, p_name, p_document_key, p_kind::text IN ('premises', 'practice'))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION verification_add_document(uuid, verification_kind, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION verification_add_document(uuid, verification_kind, text, text) TO service_role;
