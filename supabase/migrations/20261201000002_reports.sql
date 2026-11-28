-- Phase 6: reports. A buyer or wholesaler flags a seller, buyer, product or order. Support and the super admin work a queue.
-- Reports are records, not actions: suspending someone is the existing users status endpoint, and the report only notes what was done.

CREATE TYPE report_target AS ENUM ('user', 'product', 'order');
CREATE TYPE report_reason AS ENUM ('fake_or_expired', 'wrong_item', 'not_delivered', 'abusive', 'fraud', 'other');
CREATE TYPE report_status AS ENUM ('open', 'reviewing', 'resolved', 'dismissed');

CREATE TABLE reports (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id   uuid NOT NULL REFERENCES users(id),
  target_type   report_target NOT NULL,
  target_id     uuid NOT NULL,
  subject_id    uuid REFERENCES users(id),          -- the account behind the target, so the queue can group by who is reported
  reason        report_reason NOT NULL,
  details       text NOT NULL CHECK (char_length(details) BETWEEN 3 AND 1000),
  status        report_status NOT NULL DEFAULT 'open',
  admin_note    text CHECK (admin_note IS NULL OR char_length(admin_note) BETWEEN 1 AND 1000),
  action_taken  text CHECK (action_taken IS NULL OR char_length(action_taken) BETWEEN 1 AND 300),
  handled_by    uuid REFERENCES users(id),
  handled_at    timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT reports_closed_has_handler CHECK ((status IN ('resolved','dismissed')) = (handled_at IS NOT NULL AND handled_by IS NOT NULL))
);
CREATE INDEX reports_queue_idx ON reports (status, created_at DESC);
CREATE INDEX reports_reporter_idx ON reports (reporter_id, created_at DESC);
CREATE INDEX reports_subject_idx ON reports (subject_id) WHERE subject_id IS NOT NULL;
-- One live report per person per target, so tapping twice or resubmitting never piles up the queue.
CREATE UNIQUE INDEX reports_one_live_idx ON reports (reporter_id, target_type, target_id) WHERE status IN ('open', 'reviewing');

ALTER TABLE reports ENABLE ROW LEVEL SECURITY;

-- Files a report. The database decides who may report what: you can report a seller you bought from or one whose product you can see,
-- an order you are part of, and never yourself. At most 10 reports a day per person.
CREATE FUNCTION report_create(p_reporter uuid, p_target_type report_target, p_target_id uuid, p_reason report_reason, p_details text)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_subject uuid;
  v_id uuid;
BEGIN
  IF p_target_type = 'user' THEN
    SELECT id INTO v_subject FROM users WHERE id = p_target_id AND role <> 'admin';
  ELSIF p_target_type = 'product' THEN
    SELECT wholesaler_id INTO v_subject FROM products WHERE id = p_target_id AND status <> 'draft';
  ELSE
    SELECT CASE WHEN buyer_id = p_reporter THEN wholesaler_id ELSE buyer_id END INTO v_subject
      FROM orders WHERE id = p_target_id AND p_reporter IN (buyer_id, wholesaler_id);
  END IF;
  IF v_subject IS NULL THEN PERFORM raise_app_error('report_target_not_found'); END IF;
  IF v_subject = p_reporter THEN PERFORM raise_app_error('report_self'); END IF;
  IF (SELECT count(*) FROM reports WHERE reporter_id = p_reporter AND created_at > now() - interval '1 day') >= 10 THEN
    PERFORM raise_app_error('report_limit');
  END IF;
  BEGIN
    INSERT INTO reports (reporter_id, target_type, target_id, subject_id, reason, details)
    VALUES (p_reporter, p_target_type, p_target_id, v_subject, p_reason, btrim(p_details)) RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    PERFORM raise_app_error('report_exists');
  END;
  RETURN v_id;
END $$;

-- Moves a report along. open -> reviewing -> resolved | dismissed, and a closed report can be reopened once by the super admin
-- (p_reopen) if new facts arrive. Closing needs a note, so the history says why. Every change lands in the audit log.
CREATE FUNCTION report_update(p_actor uuid, p_id uuid, p_status report_status, p_note text, p_action text, p_reopen boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  r reports%ROWTYPE;
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_action text := NULLIF(btrim(COALESCE(p_action, '')), '');
BEGIN
  SELECT * INTO r FROM reports WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('report_not_found'); END IF;
  IF r.status IN ('resolved', 'dismissed') THEN
    IF NOT (p_reopen AND p_status IN ('open', 'reviewing')) THEN PERFORM raise_app_error('report_closed'); END IF;
  ELSIF p_status = 'open' OR (r.status = 'reviewing' AND p_status = 'reviewing' AND v_note IS NULL AND v_action IS NULL) THEN
    PERFORM raise_app_error('report_bad_transition');
  END IF;
  IF p_status IN ('resolved', 'dismissed') AND v_note IS NULL THEN PERFORM raise_app_error('report_note_required'); END IF;
  IF p_status = 'dismissed' AND v_action IS NOT NULL THEN PERFORM raise_app_error('report_bad_transition'); END IF;

  UPDATE reports SET status = p_status,
         admin_note = COALESCE(v_note, admin_note),
         action_taken = CASE WHEN p_status = 'dismissed' THEN NULL ELSE COALESCE(v_action, action_taken) END,
         handled_by = CASE WHEN p_status IN ('resolved','dismissed') THEN p_actor ELSE NULL END,
         handled_at = CASE WHEN p_status IN ('resolved','dismissed') THEN now() ELSE NULL END,
         updated_at = now()
   WHERE id = p_id;
  PERFORM write_audit(p_actor, 'report.' || p_status::text, 'report', p_id::text,
    jsonb_build_object('from', r.status, 'subject', r.subject_id, 'action', v_action));
END $$;

-- The queue. Joins the reporter and the person reported, and how many reports that person has had.
CREATE VIEW admin_reports_v WITH (security_invoker = true) AS
SELECT r.id, r.reporter_id, r.target_type, r.target_id, r.subject_id, r.reason, r.details, r.status, r.admin_note, r.action_taken,
       r.handled_by, r.handled_at, r.created_at, r.updated_at,
       rp.full_name AS reporter_name, rp.role AS reporter_role,
       sj.full_name AS subject_name, sj.role AS subject_role, sj.status AS subject_status,
       (SELECT count(*) FROM reports o WHERE o.subject_id = r.subject_id) AS subject_report_count
  FROM reports r
  JOIN users rp ON rp.id = r.reporter_id
  LEFT JOIN users sj ON sj.id = r.subject_id;

-- What a reporter may see of their own reports: never the admin note.
CREATE VIEW buyer_reports_v WITH (security_invoker = true) AS
SELECT r.id, r.reporter_id, r.target_type, r.target_id, r.reason, r.status, r.created_at,
       (r.status IN ('resolved', 'dismissed')) AS closed
  FROM reports r;

REVOKE ALL ON reports, admin_reports_v, buyer_reports_v FROM PUBLIC, anon, authenticated;
GRANT SELECT ON reports, admin_reports_v, buyer_reports_v TO service_role;
REVOKE ALL ON FUNCTION report_create(uuid, report_target, uuid, report_reason, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION report_update(uuid, uuid, report_status, text, text, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION report_create(uuid, report_target, uuid, report_reason, text), report_update(uuid, uuid, report_status, text, text, boolean) TO service_role;
