-- Behaviour tests for the licence slot (Premises or Practice, one at a time, either verifies the account) and the cap of
-- 5 supporting documents. Runs after the other SQL tests on the same database (see run.sh).

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000fb01';
  u uuid := '00000000-0000-0000-0000-00000000fb02';
  u2 uuid := '00000000-0000-0000-0000-00000000fb03';
  prem uuid; prac uuid; i integer;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'lcadmin@lc.ng'),(u,'lcu@lc.ng'),(u2,'lcu2@lc.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'lcadmin@lc.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(u,'lcu@lc.ng','Licence U','+2348000000071','customer');
  PERFORM register_account(u2,'lcu2@lc.ng','Licence U2','+2348000000072','customer');

  ------------------------------------------------------------------ one licence slot
  prem := verification_add_document(u, 'premises', 'Premises Licence', 'docs/' || u || '/p1.pdf');
  UPDATE verification_submissions SET created_at = clock_timestamp() WHERE id = prem; -- a DO block is one transaction, so now() repeats. Real requests each get their own time.
  ASSERT (SELECT gates_account FROM verification_submissions WHERE id = prem), 'a Premises Licence gates the account';
  PERFORM pg_temp.expect_error(format($q$SELECT verification_add_document(%L, 'practice', 'Practice Licence', 'docs/x/p2.pdf')$q$, u), 'already_in_review');
  PERFORM pg_temp.expect_error(format($q$SELECT verification_add_document(%L, 'premises', 'Premises Licence', 'docs/x/p3.pdf')$q$, u), 'already_in_review');

  PERFORM verification_decide(admin, prem, 'submitted', 'rejected', 'Blurry');
  prac := verification_add_document(u, 'practice', 'Practice Licence', 'docs/' || u || '/p4.pdf');
  UPDATE verification_submissions SET created_at = clock_timestamp() WHERE id = prac;
  ASSERT (SELECT gates_account FROM verification_submissions WHERE id = prac), 'a Practice Licence gates the account too';
  ASSERT (SELECT status FROM users WHERE id = u) = 'pending', 'still pending until a licence is verified';

  PERFORM verification_decide(admin, prac, 'submitted', 'verified');
  ASSERT (SELECT status FROM users WHERE id = u) = 'verified', 'a verified Practice Licence verifies the account';
  PERFORM pg_temp.expect_error(format($q$SELECT verification_add_document(%L, 'premises', 'Premises Licence', 'docs/x/p5.pdf')$q$, u), 'already_verified');

  PERFORM verification_decide(admin, prac, 'verified', 'revoked', 'Expired');
  ASSERT (SELECT status FROM users WHERE id = u) = 'pending', 'withdrawing it sends the account back to pending';
  PERFORM verification_add_document(u, 'premises', 'Premises Licence', 'docs/' || u || '/p6.pdf');

  ------------------------------------------------------------------ five supporting documents at most
  FOR i IN 1..5 LOOP
    PERFORM verification_add_document(u2, 'other', 'Support ' || i, 'docs/' || u2 || '/s' || i || '.pdf');
  END LOOP;
  PERFORM pg_temp.expect_error(format($q$SELECT verification_add_document(%L, 'other', 'Support 6', 'docs/x/s6.pdf')$q$, u2), 'too_many_documents');
  ASSERT (SELECT count(*) FROM verification_submissions WHERE user_id = u2 AND kind = 'other') = 5, 'five and no more';
  PERFORM verification_add_document(u2, 'cac', 'CAC certificate', 'docs/' || u2 || '/c.pdf');
  PERFORM verification_add_document(u2, 'practice', 'Practice Licence', 'docs/' || u2 || '/l.pdf');
  ASSERT (SELECT count(*) FROM verification_submissions WHERE user_id = u2 AND kind = 'other') = 5, 'the CAC certificate and the licence do not use up supporting slots';

  RAISE NOTICE 'licence tests passed';
END $$;
