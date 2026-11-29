-- Behaviour tests for the SQL functions and views. The first failed expectation aborts the run.
-- Runs as the database owner; the last block switches roles to check who may call what.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-0000000000a1';
  buyer uuid := '00000000-0000-0000-0000-0000000000b1';
  sellerA uuid := '00000000-0000-0000-0000-0000000000c1';
  sellerB uuid := '00000000-0000-0000-0000-0000000000c2';
  loner uuid := '00000000-0000-0000-0000-0000000000e1';
  cat uuid; pA uuid; pB uuid; pRx uuid; pDraft uuid; pay uuid; pay2 uuid; pay3 uuid;
  res payment_status; j jsonb; v_status account_status; sub uuid; ord record;
  pricing jsonb; v_detail text;
  settings jsonb := jsonb_build_object('buyer_fee_bps', 150, 'buyer_fee_flat_kobo', 0, 'withdrawal_fee_bps', 0,
    'withdrawal_fee_flat_kobo', 0, 'delivery_fee_kobo', 50000, 'hold_hours', 24, 'coins_per_naira', 0,
    'reserved_slugs', jsonb_build_array('www','api'));
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'admin@x.ng'),(buyer,'buyer@x.ng'),(sellerA,'a@x.ng'),(sellerB,'b@x.ng'),(loner,'l@x.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'admin@x.ng','Admin','+2340000000000','admin','super_admin','verified');

  ------------------------------------------------------------------ register_account
  PERFORM register_account(buyer,'buyer@x.ng','Buyer One','+2348000000001','customer','pcn','PCN-1','Buyer Pharmacy');
  PERFORM register_account(sellerA,'a@x.ng','Seller A','+2348000000002','wholesaler','cac','CAC-A','Seller A Ltd','seller-a','Lagos');
  PERFORM register_account(sellerB,'b@x.ng','Seller B','+2348000000003','wholesaler','premises','PREM-B','Seller B Ltd','seller-b',NULL);
  PERFORM register_account(loner,'l@x.ng','Loner','+2348000000004','customer','pcn','PCN-L');
  ASSERT (SELECT count(*) FROM verification_submissions) = 4, 'one submission per registration';
  ASSERT (SELECT cac_number FROM wholesaler_profiles WHERE user_id = sellerA) = 'CAC-A', 'cac stored';
  ASSERT (SELECT premises_number FROM wholesaler_profiles WHERE user_id = sellerB) = 'PREM-B', 'premises stored';
  PERFORM pg_temp.expect_error($q$SELECT register_account(gen_random_uuid(),'z@x.ng','Z','+2348000000009','admin','pcn','PCN-9')$q$, 'bad_role');

  INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d1','dup@x.ng');
  BEGIN
    PERFORM register_account('00000000-0000-0000-0000-0000000000d1','dup@x.ng','Dup','+2348000000008','customer','pcn','PCN-1');
    RAISE EXCEPTION 'duplicate pcn accepted';
  EXCEPTION WHEN unique_violation THEN
    ASSERT SQLERRM LIKE '%buyer_profiles_pcn_number_key%', 'constraint name should be in the message: ' || SQLERRM;
  END;
  ASSERT NOT EXISTS (SELECT 1 FROM users WHERE id = '00000000-0000-0000-0000-0000000000d1'), 'failed registration left a user behind';

  ------------------------------------------------------------------ verification
  PERFORM pg_temp.expect_error(format($q$SELECT verification_resubmit(%L,'pcn','PCN-2')$q$, buyer), 'already_in_review');
  SELECT id INTO sub FROM verification_submissions WHERE user_id = sellerA;
  PERFORM pg_temp.expect_error(format($q$SELECT verification_decide(%L,%L,'under_review','verified')$q$, admin, sub), 'state_changed');
  PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  ASSERT (SELECT status FROM users WHERE id = sellerA) = 'verified', 'seller A verified';
  SELECT id INTO sub FROM verification_submissions WHERE user_id = sellerB;
  PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  SELECT id INTO sub FROM verification_submissions WHERE user_id = buyer;
  PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'verification.verified') = 3, 'audit rows written with the decision';
  PERFORM pg_temp.expect_error(format($q$SELECT verification_resubmit(%L,'pcn','PCN-2')$q$, buyer), 'already_verified');
  PERFORM pg_temp.expect_error(format($q$SELECT verification_decide(%L,gen_random_uuid(),'submitted','verified')$q$, admin), 'not_found');

  -- rejecting a verified user's submission (revoke) drops the account back to pending
  SELECT id INTO sub FROM verification_submissions WHERE user_id = sellerB;
  PERFORM verification_decide(admin, sub, 'verified', 'revoked', 'bad papers');
  ASSERT (SELECT status FROM users WHERE id = sellerB) = 'pending', 'revoked user is pending again';
  -- (this script is one transaction, so now() is frozen: back-date older rows as separate requests would be)
  UPDATE verification_submissions SET created_at = created_at - interval '1 day' WHERE user_id = sellerB;
  -- and a resubmission is allowed after a revoke
  PERFORM verification_resubmit(sellerB, 'premises', 'PREM-B2');
  ASSERT (SELECT premises_number FROM wholesaler_profiles WHERE user_id = sellerB) = 'PREM-B2', 'profile number follows resubmission';
  SELECT id INTO sub FROM verification_submissions WHERE user_id = sellerB AND status = 'submitted';
  PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  ASSERT (SELECT status FROM users WHERE id = sellerB) = 'verified', 'seller B verified again';

  ------------------------------------------------------------------ admin_set_status
  v_status := admin_set_status(admin, sellerB, 'suspended', 'test');
  ASSERT v_status = 'verified', 'returns the previous status';
  PERFORM admin_set_status(admin, sellerB, 'verified', 'back');
  PERFORM pg_temp.expect_error(format($q$SELECT admin_set_status(%L,%L,'verified','skip review')$q$, admin, loner), 'not_verified');
  PERFORM pg_temp.expect_error(format($q$SELECT admin_set_status(%L,gen_random_uuid(),'blocked','x')$q$, admin), 'not_found');
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'user.suspended') = 1, 'status change audited';

  ------------------------------------------------------------------ settings
  PERFORM settings_publish(admin, 2, settings, '{"note":"first"}'::jsonb);
  ASSERT (SELECT delivery_fee_kobo FROM platform_settings WHERE version = 2) = 50000, 'settings stored';
  ASSERT (SELECT reserved_slugs FROM platform_settings WHERE version = 2) = ARRAY['www','api'], 'slugs stored';
  BEGIN
    PERFORM settings_publish(admin, 2, settings, '{}'::jsonb);
    RAISE EXCEPTION 'same version accepted twice';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'settings.update') = 1, 'failed publish wrote no audit row';

  ------------------------------------------------------------------ categories
  cat := category_create(admin, 'Test cat', 'test-cat', 5, '{"a":1}'::jsonb);
  PERFORM category_update(admin, cat, 'Renamed', NULL, false, '{"b":2}'::jsonb);
  ASSERT (SELECT name || active::text || sort_order FROM categories WHERE id = cat) = 'Renamedfalse5', 'category partial update keeps untouched fields';
  PERFORM pg_temp.expect_error(format($q$SELECT category_update(%L,gen_random_uuid(),'x',NULL,NULL,'{}'::jsonb)$q$, admin), 'not_found');
  BEGIN
    PERFORM category_create(admin, 'Dup', 'test-cat', 5, '{}'::jsonb);
    RAISE EXCEPTION 'dup slug accepted';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;

  ------------------------------------------------------------------ products
  pA := product_create(sellerA, jsonb_build_object('category_id', NULL, 'name','Paracetamol 500mg','generic_name','Acetaminophen',
        'description',NULL,'pack_description','Box of 100','price_kobo',100000,'stock',10,'expiry_date', (current_date + 400)::text,
        'drug_class','otc','eligible_for_points',true,'status','active'), ARRAY['products/a/1.jpg','products/a/2.jpg']);
  pRx := product_create(sellerA, jsonb_build_object('name','Amoxicillin 500mg','generic_name',NULL,'price_kobo',300000,'stock',20,
        'expiry_date',(current_date + 400)::text,'drug_class','prescription','eligible_for_points',true,'status','active'), ARRAY[]::text[]);
  pB := product_create(sellerB, jsonb_build_object('name','Vitamin C 1000mg','price_kobo',250000,'stock',5,
        'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  pDraft := product_create(sellerA, jsonb_build_object('name','Draft thing','price_kobo',100,'stock',1,
        'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',true,'status','draft'), ARRAY[]::text[]);
  ASSERT (SELECT image_keys FROM product_listing_v WHERE id = pA) = ARRAY['products/a/1.jpg','products/a/2.jpg'], 'images keep their order';

  PERFORM product_update(sellerA, pA, '{"price_kobo": 110000, "stock": 99, "generic_name": null}'::jsonb, NULL);
  ASSERT (SELECT price_kobo FROM products WHERE id = pA) = 100000, 'price is changed by inventory_set_prices only';
  ASSERT (SELECT stock FROM products WHERE id = pA) = 10, 'stock is changed by inventory_adjust_stock only';
  ASSERT (SELECT generic_name FROM products WHERE id = pA) IS NULL, 'null clears a nullable column';
  ASSERT (SELECT name FROM products WHERE id = pA) = 'Paracetamol 500mg', 'untouched columns stay';
  ASSERT (SELECT array_length(image_keys,1) FROM product_listing_v WHERE id = pA) = 2, 'NULL image list leaves images alone';
  PERFORM product_update(sellerA, pA, '{"price_kobo": 100000, "generic_name": "Acetaminophen"}'::jsonb, ARRAY['products/a/9.jpg']);
  ASSERT (SELECT image_keys FROM product_listing_v WHERE id = pA) = ARRAY['products/a/9.jpg'], 'images replaced';
  PERFORM pg_temp.expect_error(format($q$SELECT product_update(%L,%L,'{"stock":1}'::jsonb,NULL)$q$, sellerB, pA), 'not_found');
  -- a caller cannot smuggle protected columns in through the JSON
  PERFORM product_update(sellerA, pA, jsonb_build_object('wholesaler_id', sellerB, 'id', gen_random_uuid()), NULL);
  ASSERT (SELECT wholesaler_id FROM products WHERE id = pA) = sellerA, 'wholesaler_id cannot be changed';

  ------------------------------------------------------------------ catalog_search
  j := catalog_search(NULL, NULL, NULL, 'recent', 10, 0);
  ASSERT (j->>'total')::int = 3, 'draft is hidden: ' || (j->>'total');
  ASSERT jsonb_array_length(j->'items') = 3, 'three items';
  j := catalog_search('parcetamol', NULL, NULL, 'recent', 10, 0);
  ASSERT j->'items'->0->>'name' = 'Paracetamol 500mg', 'typo still finds paracetamol: ' || j::text;
  j := catalog_search('acetaminophen', NULL, NULL, 'recent', 10, 0);
  ASSERT (j->>'total')::int = 1, 'generic name is searched';
  j := catalog_search('50%', NULL, NULL, 'recent', 10, 0);
  ASSERT (j->>'total')::int = 0, 'percent sign is literal, not a wildcard';
  j := catalog_search(NULL, NULL, 'seller-b', 'recent', 10, 0);
  ASSERT (j->>'total')::int = 1, 'store filter';
  j := catalog_search(NULL, NULL, NULL, 'price_desc', 10, 0);
  ASSERT j->'items'->0->>'name' = 'Amoxicillin 500mg' AND j->'items'->2->>'name' = 'Paracetamol 500mg', 'price desc order';
  j := catalog_search(NULL, NULL, NULL, 'price_asc', 2, 1);
  ASSERT (j->>'total')::int = 3 AND jsonb_array_length(j->'items') = 2 AND j->'items'->0->>'name' = 'Vitamin C 1000mg', 'paging with total: ' || j::text;
  ASSERT j->'items'->0 ? 'rank' = false AND j->'items'->0 ? 'ord' = false, 'helper columns are not leaked';
  ASSERT j->'items'->0->>'price_kobo' = '250000' AND jsonb_typeof(j->'items'->0->'price_kobo') = 'number', 'bigint arrives as a JSON number';
  PERFORM admin_set_status(admin, sellerB, 'suspended', 'hide me');
  ASSERT (catalog_search(NULL, NULL, 'seller-b', 'recent', 10, 0)->>'total')::int = 0, 'suspended seller is hidden at once';
  ASSERT NOT EXISTS (SELECT 1 FROM store_public_v WHERE slug = 'seller-b'), 'and so is the store';
  PERFORM admin_set_status(admin, sellerB, 'verified', 'restored');

  ------------------------------------------------------------------ checkout
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pA, 2), (buyer, pB, 1);
  pricing := jsonb_build_object('subtotalKobo', 450000, 'discountKobo', 0, 'buyerFeeKobo', 6750, 'deliveryKobo', 100000, 'totalKobo', 556750,
    'orders', jsonb_build_array(
      jsonb_build_object('wholesalerId', sellerA, 'subtotalKobo', 200000, 'deliveryFeeKobo', 50000),
      jsonb_build_object('wholesalerId', sellerB, 'subtotalKobo', 250000, 'deliveryFeeKobo', 50000)));

  -- quoted prices that no longer match the cart are refused and change nothing
  PERFORM pg_temp.expect_error(format($q$SELECT checkout_create(%L,2,%L::jsonb,'ezm-1764000000000-AAA','1 Road','Lagos','+2348000000001')$q$,
    buyer, jsonb_set(pricing, '{orders,0,subtotalKobo}', '1')::text), 'cart_changed');
  ASSERT (SELECT stock FROM products WHERE id = pA) = 10, 'refused checkout reserved nothing';

  -- not enough stock
  UPDATE cart_items SET quantity = 11 WHERE user_id = buyer AND product_id = pA;
  BEGIN
    PERFORM checkout_create(buyer, 2, pricing, 'ezm-1764000000000-AAB', '1 Road', 'Lagos', '+2348000000001');
    RAISE EXCEPTION 'oversold';
  EXCEPTION WHEN OTHERS THEN
    ASSERT SQLERRM = 'cart_invalid', 'expected cart_invalid got ' || SQLERRM;
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    ASSERT (v_detail::jsonb->'issues'->0->>'problem') = 'insufficient_stock' AND (v_detail::jsonb->'issues'->0->>'available')::int = 10, 'detail lists the short item: ' || v_detail;
  END;
  UPDATE cart_items SET quantity = 2 WHERE user_id = buyer AND product_id = pA;

  pay := checkout_create(buyer, 2, pricing, 'ezm-1764000000000-KQA', '1 Road', 'Lagos', '+2348000000001');
  ASSERT (SELECT stock FROM products WHERE id = pA) = 8 AND (SELECT stock FROM products WHERE id = pB) = 4, 'stock reserved';
  ASSERT NOT EXISTS (SELECT 1 FROM cart_items WHERE user_id = buyer), 'cart cleared';
  ASSERT (SELECT count(*) FROM orders WHERE buyer_id = buyer AND status = 'awaiting_payment') = 2, 'one order per wholesaler';
  ASSERT (SELECT count(*) FROM order_items) = 2, 'items copied';
  ASSERT (SELECT status FROM payment_overview_v WHERE ref = 'ezm-1764000000000-KQA') = 'initialized', 'first event';
  ASSERT (SELECT amount_kobo FROM payments WHERE id = pay) = 556750, 'amount is the quoted total';
  ASSERT (SELECT needs_prescription FROM orders WHERE wholesaler_id = sellerA AND buyer_id = buyer) = false, 'otc only';

  -- a reference that is already taken rolls the whole checkout back
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pRx, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT checkout_create(%L,2,%L::jsonb,'ezm-1764000000000-KQA','1 Road','Lagos','+2348000000001')$q$,
    buyer, jsonb_build_object('subtotalKobo',300000,'discountKobo',0,'buyerFeeKobo',4500,'deliveryKobo',50000,'totalKobo',354500,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', sellerA, 'subtotalKobo', 300000, 'deliveryFeeKobo', 50000)))::text), 'ref_collision');
  ASSERT (SELECT stock FROM products WHERE id = pRx) = 20 AND EXISTS (SELECT 1 FROM cart_items WHERE user_id = buyer AND product_id = pRx), 'collision left stock and cart alone';
  DELETE FROM cart_items WHERE user_id = buyer;

  ------------------------------------------------------------------ payments: mismatch, then a late correct payment
  res := payment_apply_outcome('ezm-1764000000000-KQA', 'success', 1000, 'NGN', now());
  ASSERT res = 'failed', 'wrong amount fails: ' || res;
  ASSERT (SELECT stock FROM products WHERE id = pA) = 10 AND (SELECT stock FROM products WHERE id = pB) = 5, 'mismatch returned the stock';
  ASSERT (SELECT count(*) FROM wallet_ledger) = 0, 'mismatch credited nobody';
  ASSERT (SELECT details->>'reason' FROM payment_events WHERE payment_id = pay AND status = 'failed') = 'amount_mismatch', 'reason recorded';
  ASSERT (SELECT (details->>'expectedKobo')::bigint FROM payment_events WHERE payment_id = pay AND status = 'failed') = 556750, 'expected amount recorded';

  res := payment_apply_outcome('ezm-1764000000000-KQA', 'success', 556750, 'NGN', '2026-11-24 23:30:00+00');
  ASSERT res = 'held', 'late correct payment is accepted: ' || res;
  ASSERT (SELECT details->>'late' FROM payment_events WHERE payment_id = pay AND status = 'success') = 'true', 'marked late';
  ASSERT (SELECT stock FROM products WHERE id = pA) = 8 AND (SELECT stock FROM products WHERE id = pB) = 4, 'late payment retook the stock';
  ASSERT (SELECT count(*) FROM orders WHERE checkout_id = (SELECT checkout_id FROM payments WHERE id = pay) AND status = 'paid') = 2, 'orders paid';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE wholesaler_id = sellerA) = 200000, 'seller A credited in full';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE wholesaler_id = sellerB) = 250000, 'seller B credited in full';
  ASSERT (SELECT lagos_day FROM wallet_ledger WHERE wholesaler_id = sellerA) = DATE '2026-11-25', 'Lagos day crosses midnight: 23:30 UTC is 00:30 next day';
  ASSERT (SELECT hold_until FROM wallet_ledger WHERE wholesaler_id = sellerA) = timestamptz '2026-11-25 23:30:00+00', 'held for 24 hours (settings version 2)';
  ASSERT (SELECT details->>'holdUntil' FROM payment_events WHERE payment_id = pay AND status = 'held') = '2026-11-25T23:30:00.000Z', 'hold event uses ISO text';
  ASSERT (SELECT paid_at FROM payments WHERE id = pay) = timestamptz '2026-11-24 23:30:00+00', 'paid_at stored';

  res := payment_apply_outcome('ezm-1764000000000-KQA', 'success', 556750, 'NGN', now());
  ASSERT res = 'held', 'replay answers the settled status';
  ASSERT (SELECT count(*) FROM wallet_ledger) = 2, 'replay credits nobody twice';
  ASSERT (SELECT count(*) FROM payment_events WHERE payment_id = pay AND status = 'held') = 1, 'replay adds no event';
  res := payment_apply_outcome('ezm-1764000000000-KQA', 'failed');
  ASSERT res = 'held', 'a settled payment cannot be failed';
  PERFORM pg_temp.expect_error($q$SELECT payment_apply_outcome('ezm-0-ZZZ','success',1,'NGN',now())$q$, 'not_found');

  ------------------------------------------------------------------ payments: normal success, and abandonment
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pRx, 1);
  pay2 := checkout_create(buyer, 2, jsonb_build_object('subtotalKobo',300000,'discountKobo',0,'buyerFeeKobo',4500,'deliveryKobo',50000,'totalKobo',354500,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', sellerA, 'subtotalKobo', 300000, 'deliveryFeeKobo', 50000))),
      'ezm-1764000000001-KQB', '2 Road', 'Abuja', '+2348000000001');
  ASSERT (SELECT needs_prescription FROM orders WHERE checkout_id = (SELECT checkout_id FROM payments WHERE id = pay2)) = true, 'prescription flag set';
  INSERT INTO payment_events (payment_id, status, details) VALUES (pay2, 'pending', '{}');
  res := payment_apply_outcome('ezm-1764000000001-KQB', 'success', 354500, 'NGN', NULL);
  ASSERT res = 'held', 'normal success';
  ASSERT (SELECT details->>'late' FROM payment_events WHERE payment_id = pay2 AND status = 'success') = 'false', 'not late';
  ASSERT (SELECT stock FROM products WHERE id = pRx) = 19, 'stock stays taken after success';

  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pRx, 4);
  pay3 := checkout_create(buyer, 2, jsonb_build_object('subtotalKobo',1200000,'discountKobo',0,'buyerFeeKobo',18000,'deliveryKobo',50000,'totalKobo',1268000,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', sellerA, 'subtotalKobo', 1200000, 'deliveryFeeKobo', 50000))),
      'ezm-1764000000002-KQC', '3 Road', 'Abuja', '+2348000000001');
  ASSERT (SELECT stock FROM products WHERE id = pRx) = 15, 'reserved four more';
  res := payment_apply_outcome('ezm-1764000000002-KQC', 'abandoned');
  ASSERT res = 'abandoned', 'open payment can be abandoned';
  ASSERT (SELECT stock FROM products WHERE id = pRx) = 19, 'abandonment returned the stock';
  res := payment_apply_outcome('ezm-1764000000002-KQC', 'failed');
  ASSERT res = 'abandoned', 'a closed payment does not change to failed';
  ASSERT (SELECT stock FROM products WHERE id = pRx) = 19, 'and does not return stock twice';

  ------------------------------------------------------------------ read views
  ASSERT (SELECT count(*) FROM order_details_v WHERE buyer_id = buyer) = 4, 'one row per order';
  SELECT * INTO ord FROM order_details_v WHERE buyer_id = buyer AND wholesaler_id = sellerB;
  ASSERT ord.payment_status = 'held' AND ord.ref = 'ezm-1764000000000-KQA', 'order view carries the latest payment status';
  ASSERT json_array_length(ord.items) = 1 AND ord.items->0->>'name' = 'Vitamin C 1000mg', 'items aggregated';
  ASSERT (SELECT count(*) FROM admin_users_v WHERE search_text LIKE '%seller a%') = 1, 'admin search column';
  ASSERT (SELECT verification_status FROM admin_users_v WHERE id = loner) = 'submitted', 'latest verification status on the user list';
  ASSERT (SELECT actor_email FROM admin_audit_v LIMIT 1) = 'admin@x.ng', 'audit view joins the actor';
  ASSERT (SELECT count(*) FROM cart_lines_v) = 0, 'cart view is empty after checkouts';

  ------------------------------------------------------------------ append-only tables stay append-only
  BEGIN UPDATE payment_events SET status = 'success'; RAISE EXCEPTION 'update allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'payment_events is append-only', SQLERRM; END;
  BEGIN DELETE FROM wallet_ledger; RAISE EXCEPTION 'delete allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'wallet_ledger is append-only', SQLERRM; END;
  BEGIN UPDATE admin_audit_log SET action = 'x'; RAISE EXCEPTION 'update allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'admin_audit_log is append-only', SQLERRM; END;

  ------------------------------------------------------------------ who may call what
  BEGIN
    SET LOCAL ROLE anon;
    PERFORM catalog_search(NULL, NULL, NULL, 'recent', 10, 0);
    RAISE EXCEPTION 'anon could call a function';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SET LOCAL ROLE authenticated;
    PERFORM payment_apply_outcome('ezm-1764000000000-KQA', 'failed');
    RAISE EXCEPTION 'authenticated could call a money function';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SET LOCAL ROLE anon;
    PERFORM 1 FROM users LIMIT 1;
    RAISE EXCEPTION 'anon could read a table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SET LOCAL ROLE anon;
    PERFORM 1 FROM order_details_v LIMIT 1;
    RAISE EXCEPTION 'anon could read a view';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  SET LOCAL ROLE service_role;
  ASSERT (catalog_search(NULL, NULL, NULL, 'recent', 10, 0)->>'total')::int = 3, 'service_role can call it and read through the views';
  ASSERT (SELECT count(*) FROM order_details_v) = 4, 'service_role reads the views';
  RESET ROLE;

  RAISE NOTICE 'all SQL expectations held';
END $$;
