-- Behaviour tests for Phase 6c: profession, documents, and which documents gate the account.

CREATE FUNCTION pg_temp.err(q text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE q; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000dd01';
  buyer uuid := '00000000-0000-0000-0000-00000000dd02';
  seller uuid := '00000000-0000-0000-0000-00000000dd03';
  d_prem uuid; d_cac uuid; d_other uuid; d_prem2 uuid; i int;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'iadmin@d.ng'),(buyer,'ibuyer@d.ng'),(seller,'iseller@d.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'iadmin@d.ng','Admin','+2340000000011','admin','super_admin','verified');

  -- Signup with a profession and no documents: no number, no review row.
  PERFORM register_account(buyer,'ibuyer@d.ng','Dr Buyer','+2348000000041','customer', p_profession => 'doctor');
  PERFORM register_account(seller,'iseller@d.ng','Seller','+2348000000042','wholesaler', p_business_name => 'Drug Dude', p_slug => 'drug-dude',
          p_city => 'Port Harcourt', p_state => 'Rivers', p_address => '1 Aba Road', p_profession => 'other', p_profession_other => '  Clinic owner ');
  ASSERT (SELECT profession FROM users WHERE id = buyer) = 'doctor', 'profession stored';
  ASSERT (SELECT profession_other FROM users WHERE id = seller) = 'Clinic owner', 'other is described and trimmed';
  ASSERT (SELECT pcn_number FROM buyer_profiles WHERE user_id = buyer) IS NULL, 'no pcn needed';
  ASSERT NOT EXISTS (SELECT 1 FROM verification_submissions WHERE user_id IN (buyer, seller)), 'no review row without documents';
  ASSERT (SELECT status FROM users WHERE id = buyer) = 'pending', 'still pending';
  ASSERT pg_temp.err(format($q$SELECT register_account(gen_random_uuid(),'x@d.ng','X','+2348000000049','customer', p_profession => 'other')$q$)) LIKE '%users_profession_other_check%',
    'other needs a description';

  -- Documents.
  d_prem := verification_add_document(buyer, 'premises', 'Premises Licence 2026', 'k/' || buyer || '/p1.pdf');
  ASSERT (SELECT gates_account FROM verification_submissions WHERE id = d_prem), 'premises gates the account';
  ASSERT pg_temp.err(format($q$SELECT verification_add_document(%L,'premises','Again','k/x.pdf')$q$, buyer)) LIKE '%already_in_review%', 'one premises licence in review at a time';
  d_cac := verification_add_document(buyer, 'cac', 'CAC certificate', 'k/' || buyer || '/c1.pdf');
  d_other := verification_add_document(buyer, 'other', 'MDCN practising licence', 'k/' || buyer || '/o1.pdf');
  ASSERT NOT (SELECT gates_account FROM verification_submissions WHERE id = d_cac), 'cac only supports';
  ASSERT NOT (SELECT gates_account FROM verification_submissions WHERE id = d_other), 'other only supports';

  -- Supporting documents never verify the account.
  PERFORM verification_decide(admin, d_cac, 'submitted', 'verified');
  PERFORM verification_decide(admin, d_other, 'submitted', 'verified');
  ASSERT (SELECT status FROM users WHERE id = buyer) = 'pending', 'CAC and other documents do not verify the account';
  ASSERT (SELECT verification_status FROM admin_users_v WHERE id = buyer) = 'submitted', 'admin list shows the premises licence status';

  -- A rejection is recorded with its reason and the account stays pending.
  PERFORM verification_decide(admin, d_prem, 'submitted', 'rejected', 'Photo is blurred');
  ASSERT (SELECT reason FROM verification_submissions WHERE id = d_prem) = 'Photo is blurred', 'reason kept';
  ASSERT (SELECT status FROM users WHERE id = buyer) = 'pending', 'rejected premises licence leaves the account pending';
  UPDATE verification_submissions SET created_at = created_at - interval '1 day' WHERE user_id = buyer;

  -- Upload again, approve: the account is verified.
  d_prem2 := verification_add_document(buyer, 'premises', 'Premises Licence 2026 (clear)', 'k/' || buyer || '/p2.pdf');
  PERFORM verification_decide(admin, d_prem2, 'submitted', 'verified');
  ASSERT (SELECT status FROM users WHERE id = buyer) = 'verified', 'premises licence verified';
  ASSERT pg_temp.err(format($q$SELECT verification_add_document(%L,'premises','Third','k/x.pdf')$q$, buyer)) LIKE '%already_verified%', 'no new premises licence once verified';
  ASSERT (SELECT verification_status FROM admin_users_v WHERE id = buyer) = 'verified', 'admin list shows verified';

  -- Revoking the premises licence drops the account back to pending, and it cannot be restored by status alone.
  PERFORM verification_decide(admin, d_prem2, 'verified', 'revoked', 'expired');
  ASSERT (SELECT status FROM users WHERE id = buyer) = 'pending', 'revoked premises licence: pending again';
  PERFORM pg_temp.err(format($q$SELECT admin_set_status(%L,%L,'suspended','x')$q$, admin, buyer));
  ASSERT pg_temp.err(format($q$SELECT admin_set_status(%L,%L,'verified','x')$q$, admin, buyer)) LIKE '%not_verified%', 'cannot skip review';

  -- Other documents are limited to 10.
  FOR i IN 1..9 LOOP
    PERFORM verification_add_document(seller, 'other', 'Doc ' || i, 'k/' || seller || '/' || i || '.pdf');
  END LOOP;
  PERFORM verification_add_document(seller, 'other', 'Doc 10', 'k/' || seller || '/10.pdf');
  ASSERT pg_temp.err(format($q$SELECT verification_add_document(%L,'other','Doc 11','k/x.pdf')$q$, seller)) LIKE '%too_many_documents%', 'at most 10 other documents';

  -- The review queue shows the document name and who the person says they are.
  ASSERT (SELECT profession_other FROM verification_queue_v WHERE user_id = seller LIMIT 1) = 'Clinic owner', 'queue carries the profession';
  ASSERT (SELECT name FROM verification_queue_v WHERE id = d_prem2) = 'Premises Licence 2026 (clear)', 'queue carries the document name';
  RAISE NOTICE 'all identity expectations held';
END $$;
