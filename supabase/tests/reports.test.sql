-- Behaviour tests for Phase 6 reports: who may report what, one live report per target, the queue's state machine and the audit trail.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000eb01';
  buyer uuid := '00000000-0000-0000-0000-00000000eb02';
  other uuid := '00000000-0000-0000-0000-00000000eb03';
  seller uuid := '00000000-0000-0000-0000-00000000eb04';
  p uuid; o uuid; rid uuid; rid2 uuid; rid3 uuid; n integer; r record; i integer;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'badmin@a.ng'),(buyer,'bbuyer@a.ng'),(other,'bother@a.ng'),(seller,'bseller@a.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'badmin@a.ng','Admin','+2340000000001','admin','super_admin','verified');
  PERFORM register_account(buyer,'bbuyer@a.ng','Buyer B','+2348000000301','customer','pcn','PCN-RB1');
  PERFORM register_account(other,'bother@a.ng','Buyer C','+2348000000302','customer','pcn','PCN-RB2');
  PERFORM register_account(seller,'bseller@a.ng','Seller B','+2348000000303','wholesaler','cac','CAC-RB1','Seller B Ltd','seller-rb','Lagos');
  UPDATE users SET status = 'verified' WHERE id IN (buyer, other, seller);
  p := product_create(seller, jsonb_build_object('name','RB Tabs','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, p, 1);
  PERFORM checkout_create(buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', 100000, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'deliveryWaivedKobo', 0, 'totalKobo', 100000,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', seller, 'subtotalKobo', 100000, 'deliveryFeeKobo', 0))),
    'ezm-1764400000001-RBA', '1 Road', 'Lagos', '+2348000000001');
  SELECT id INTO o FROM orders WHERE buyer_id = buyer;

  ------------------------------------------------------------------ who may report what
  rid := report_create(buyer, 'user', seller, 'fraud', '  Took payment, never shipped  ');
  ASSERT (SELECT details FROM reports WHERE id = rid) = 'Took payment, never shipped', 'details are trimmed';
  ASSERT (SELECT subject_id FROM reports WHERE id = rid) = seller AND (SELECT status FROM reports WHERE id = rid) = 'open', 'filed open against the seller';
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'user',%L,'fraud','again')$q$, buyer, seller), 'report_exists');
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'user',%L,'other','myself')$q$, buyer, buyer), 'report_self');
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'user',%L,'other','an admin')$q$, buyer, admin), 'report_target_not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'order',%L,'other','not my order')$q$, other, o), 'report_target_not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'product',%L,'other','nothing there')$q$, buyer, gen_random_uuid()), 'report_target_not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'product',%L,'other','my own')$q$, seller, p), 'report_self');
  rid2 := report_create(buyer, 'order', o, 'not_delivered', 'Two weeks and nothing');
  ASSERT (SELECT subject_id FROM reports WHERE id = rid2) = seller, 'an order report points at the other party';
  rid3 := report_create(seller, 'order', o, 'abusive', 'Buyer shouted at the rider');
  ASSERT (SELECT subject_id FROM reports WHERE id = rid3) = buyer, 'and the seller can report the buyer on the same order';
  PERFORM report_create(other, 'product', p, 'fake_or_expired', 'Looks relabelled');
  ASSERT (SELECT subject_report_count FROM admin_reports_v WHERE id = rid) = 3, 'the queue counts reports against the same person';

  ------------------------------------------------------------------ the daily limit
  -- Ten a day per person: other already has one, so top up directly and check the next is refused.
  INSERT INTO reports (reporter_id, target_type, target_id, subject_id, reason, details, status, handled_by, handled_at)
  SELECT other, 'user', gen_random_uuid(), seller, 'other', 'bulk', 'dismissed', admin, now() FROM generate_series(1, 9);
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'user',%L,'other','one too many')$q$, other, seller), 'report_limit');

  ------------------------------------------------------------------ the queue
  SELECT id INTO rid FROM reports WHERE reporter_id = buyer AND target_type = 'user';
  PERFORM pg_temp.expect_error(format($q$SELECT report_update(%L,%L,'open',NULL,NULL)$q$, admin, rid), 'report_bad_transition');
  PERFORM pg_temp.expect_error(format($q$SELECT report_update(%L,%L,'resolved',NULL,'Suspended')$q$, admin, rid), 'report_note_required');
  PERFORM pg_temp.expect_error(format($q$SELECT report_update(%L,%L,'dismissed','No evidence','Suspended')$q$, admin, rid), 'report_bad_transition');
  PERFORM pg_temp.expect_error(format($q$SELECT report_update(%L,gen_random_uuid(),'reviewing','x',NULL)$q$, admin), 'report_not_found');
  PERFORM report_update(admin, rid, 'reviewing', 'Asked the seller for proof', NULL);
  ASSERT (SELECT status FROM reports WHERE id = rid) = 'reviewing' AND (SELECT handled_at FROM reports WHERE id = rid) IS NULL, 'reviewing is not closed';
  -- The one live report slot is still taken while reviewing.
  PERFORM pg_temp.expect_error(format($q$SELECT report_create(%L,'user',%L,'fraud','again')$q$, buyer, seller), 'report_exists');
  PERFORM report_update(admin, rid, 'resolved', 'Proof not provided', 'Suspended the account');
  ASSERT (SELECT handled_by FROM reports WHERE id = rid) = admin AND (SELECT handled_at FROM reports WHERE id = rid) IS NOT NULL, 'closing records who and when';
  ASSERT (SELECT action_taken FROM reports WHERE id = rid) = 'Suspended the account', 'and what was done';
  PERFORM pg_temp.expect_error(format($q$SELECT report_update(%L,%L,'dismissed','late',NULL)$q$, admin, rid), 'report_closed');
  -- A closed report frees the slot so the same person can report again.
  rid2 := report_create(buyer, 'user', seller, 'abusive', 'New incident');
  ASSERT rid2 <> rid, 'a fresh report after the old one closed';
  -- Close the new one dismissed, then the old one can be reopened.
  SELECT id INTO rid FROM reports WHERE reporter_id = buyer AND target_type = 'user' AND status = 'open';
  PERFORM report_update(admin, rid, 'dismissed', 'Duplicate of the earlier case', NULL);
  ASSERT (SELECT action_taken FROM reports WHERE id = rid) IS NULL, 'dismissing records no action';
  SELECT id INTO rid FROM reports WHERE reporter_id = buyer AND target_type = 'user' AND status = 'resolved';
  PERFORM report_update(admin, rid, 'reviewing', 'New facts', NULL, true);
  ASSERT (SELECT status FROM reports WHERE id = rid) = 'reviewing' AND (SELECT handled_by FROM reports WHERE id = rid) IS NULL, 'reopened and unassigned';
  ASSERT (SELECT admin_note FROM reports WHERE id = rid) = 'New facts', 'the note is kept';

  ------------------------------------------------------------------ audit, views, access
  SELECT count(*) INTO n FROM admin_audit_log WHERE action LIKE 'report.%' AND actor_id = admin;
  ASSERT n = 4, 'every change is audited: ' || n;
  ASSERT NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'buyer_reports_v' AND column_name IN ('admin_note', 'action_taken', 'details')), 'a reporter never sees admin notes';
  ASSERT (SELECT relrowsecurity FROM pg_class WHERE relname = 'reports'), 'row level security is on';
  ASSERT NOT has_table_privilege('authenticated', 'reports', 'SELECT') AND NOT has_table_privilege('anon', 'admin_reports_v', 'SELECT'), 'no public access';
  ASSERT has_function_privilege('service_role', 'report_create(uuid, report_target, uuid, report_reason, text)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'report_update(uuid, uuid, report_status, text, text, boolean)', 'EXECUTE'), 'only the API can call them';
  RAISE NOTICE 'all report expectations held';
END $$;
