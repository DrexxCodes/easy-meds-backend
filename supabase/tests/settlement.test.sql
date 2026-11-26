-- Behaviour tests for Phase 4: wallet read models, hold release, bank accounts and withdrawals.
-- Runs after rpc.test.sql on a fresh database (see run.sh). The first failed expectation aborts the run.
-- The whole script is one transaction, so now() is frozen: older sales are made by passing an earlier paid_at.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

-- One buyer, one seller, one order, paid at p_paid. Every product costs 100000 kobo, so p_qty sets the amount.
CREATE FUNCTION pg_temp.sell(p_buyer uuid, p_seller uuid, p_product uuid, p_qty integer, p_ref text, p_paid timestamptz) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE
  amount bigint := 100000::bigint * p_qty;
  pay uuid;
BEGIN
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (p_buyer, p_product, p_qty);
  pay := checkout_create(p_buyer, 3,
    jsonb_build_object('subtotalKobo', amount, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'totalKobo', amount,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', amount, 'deliveryFeeKobo', 0))),
    p_ref, '1 Road', 'Lagos', '+2348000000001');
  PERFORM payment_apply_outcome(p_ref, 'success', amount, 'NGN', p_paid);
  RETURN pay;
END $$;

CREATE FUNCTION pg_temp.latest(p_ref text) RETURNS text LANGUAGE sql AS $$
  SELECT status::text FROM payment_overview_v WHERE ref = p_ref
$$;

CREATE FUNCTION pg_temp.trail(p_ref text) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(e.status::text, ',' ORDER BY e.id) FROM payment_events e JOIN payments p ON p.id = e.payment_id WHERE p.ref = p_ref
$$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-0000000000f1';
  buyer uuid := '00000000-0000-0000-0000-0000000000f2';
  sellerA uuid := '00000000-0000-0000-0000-0000000000f3';
  sellerB uuid := '00000000-0000-0000-0000-0000000000f4';
  pA uuid; pB uuid;
  bankA uuid; bankB uuid; bankNoRecipient uuid;
  pay1 uuid; sub uuid;
  d1 date; d2 date; d3 date; d4 date; d5 date; today date;
  now_ts timestamptz := now();
  w1 uuid; w2 uuid; w3 uuid; w4 uuid;
  st withdrawal_status;
  s record;
  n integer;
  v_detail text;
  settings jsonb := jsonb_build_object('buyer_fee_bps', 0, 'buyer_fee_flat_kobo', 0, 'withdrawal_fee_bps', 100,
    'withdrawal_fee_flat_kobo', 5000, 'delivery_fee_kobo', 0, 'hold_hours', 24, 'coins_per_naira', 0,
    'reserved_slugs', jsonb_build_array('www'));
BEGIN
  ------------------------------------------------------------------ setup
  INSERT INTO auth.users (id, email) VALUES (admin,'admin@s.ng'),(buyer,'buyer@s.ng'),(sellerA,'a@s.ng'),(sellerB,'b@s.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'admin@s.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(buyer,'buyer@s.ng','Buyer One','+2348000000001','customer','pcn','PCN-S1');
  PERFORM register_account(sellerA,'a@s.ng','Seller A','+2348000000002','wholesaler','cac','CAC-SA','Seller A Ltd','seller-sa','Lagos');
  PERFORM register_account(sellerB,'b@s.ng','Seller B','+2348000000003','wholesaler','cac','CAC-SB','Seller B Ltd','seller-sb',NULL);
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (buyer, sellerA, sellerB) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;
  PERFORM settings_publish(admin, 3, settings, '{}'::jsonb);

  pA := product_create(sellerA, jsonb_build_object('name','Paracetamol','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',true,'status','active'), ARRAY[]::text[]);
  pB := product_create(sellerB, jsonb_build_object('name','Vitamin C','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',true,'status','active'), ARRAY[]::text[]);

  today := (now_ts AT TIME ZONE 'Africa/Lagos')::date;
  d1 := ((now_ts - interval '3 days') AT TIME ZONE 'Africa/Lagos')::date;
  d2 := ((now_ts - interval '2 days') AT TIME ZONE 'Africa/Lagos')::date;

  ------------------------------------------------------------------ sales: two on matured days, one still held
  -- Payment 1 has two wholesalers: seller A is credited 200000 and seller B 300000
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pA, 2), (buyer, pB, 3);
  pay1 := checkout_create(buyer, 3,
    jsonb_build_object('subtotalKobo', 500000, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'totalKobo', 500000,
      'orders', jsonb_build_array(
        jsonb_build_object('wholesalerId', sellerA, 'subtotalKobo', 200000, 'deliveryFeeKobo', 0),
        jsonb_build_object('wholesalerId', sellerB, 'subtotalKobo', 300000, 'deliveryFeeKobo', 0))),
    'ezm-1764000000000-SA1', '1 Road', 'Lagos', '+2348000000001');
  PERFORM payment_apply_outcome('ezm-1764000000000-SA1', 'success', 500000, 'NGN', now_ts - interval '3 days');

  PERFORM pg_temp.sell(buyer, sellerA, pA, 3, 'ezm-1764000000001-SA2', now_ts - interval '2 days');   -- 300000 on d2, matured
  PERFORM pg_temp.sell(buyer, sellerA, pA, 1, 'ezm-1764000000002-SA3', now_ts);                              -- 100000 today, held

  ------------------------------------------------------------------ read models
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d1;
  ASSERT s.accrued_kobo = 200000 AND s.available_kobo = 200000 AND s.pending_kobo = 0 AND s.status = 'payable', 'day 1 is payable: ' || s::text;
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d2;
  ASSERT s.available_kobo = 300000 AND s.status = 'payable', 'day 2 is payable';
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = today;
  ASSERT s.available_kobo = 0 AND s.pending_kobo = 100000 AND s.status = 'held' AND s.matures_at IS NOT NULL, 'today is held: ' || s::text;
  SELECT * INTO s FROM wallet_summary_v WHERE wholesaler_id = sellerA;
  ASSERT s.accrued_kobo = 600000 AND s.available_kobo = 500000 AND s.pending_kobo = 100000 AND s.withdrawn_kobo = 0, 'summary adds up: ' || s::text;
  ASSERT (SELECT count(*) FROM wallet_transactions_v WHERE wholesaler_id = sellerA AND lagos_day = d1) = 1, 'one transaction on day 1';
  ASSERT (SELECT ref FROM wallet_transactions_v WHERE wholesaler_id = sellerB) = 'ezm-1764000000000-SA1', 'transaction carries the payment reference';

  ------------------------------------------------------------------ hold release is bookkeeping for the trail
  ASSERT pg_temp.trail('ezm-1764000000000-SA1') = 'initialized,success,held', 'before release: ' || pg_temp.trail('ezm-1764000000000-SA1');
  n := payments_release_holds(500);
  -- >= because rpc.test.sql leaves a payment with a fixed 2026-11-25 date that matures as the calendar moves on.
  ASSERT n >= 2, 'two payments matured: ' || n;
  ASSERT pg_temp.trail('ezm-1764000000000-SA1') = 'initialized,success,held,payable', 'payable event added';
  ASSERT pg_temp.latest('ezm-1764000000002-SA3') = 'held', 'a payment still inside its hold stays held';
  ASSERT payments_release_holds(500) = 0, 'second run releases nothing';
  ASSERT (SELECT count(*) FROM payment_events WHERE status = 'payable' AND payment_id IN (SELECT id FROM payments WHERE ref IN ('ezm-1764000000000-SA1', 'ezm-1764000000001-SA2'))) = 2, 'no duplicate payable events';
  ASSERT (SELECT max(c) FROM (SELECT count(*) AS c FROM payment_events WHERE status = 'payable' GROUP BY payment_id) x) = 1, 'at most one payable event per payment';

  ------------------------------------------------------------------ bank accounts
  INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name, recipient_code)
  VALUES (sellerA, '058', 'GTBank', '0123456789', 'SELLER A LTD', 'RCP_a') RETURNING id INTO bankA;
  INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name, recipient_code)
  VALUES (sellerB, '044', 'Access Bank', '0987654321', 'SELLER B LTD', 'RCP_b') RETURNING id INTO bankB;
  INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name)
  VALUES (sellerA, '011', 'First Bank', '1111111111', 'SELLER A LTD') RETURNING id INTO bankNoRecipient;
  BEGIN
    INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name) VALUES (sellerA, '058', 'GTBank', '0123456789', 'X');
    RAISE EXCEPTION 'same account saved twice';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name) VALUES (sellerA, '058', 'GTBank', '12345', 'X');
    RAISE EXCEPTION 'short account number accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  ------------------------------------------------------------------ withdrawal_create: refusals change nothing
  -- fee on 200000 at 1% plus 50 naira flat is 2000 + 5000 = 7000
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,7000,10000)$q$, admin, d1, bankA), 'not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,7000,10000)$q$, sellerA, d1, bankB), 'bank_account_not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,7000,10000)$q$, sellerA, d1, bankNoRecipient), 'bank_account_not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',100000,5000,10000)$q$, sellerA, today, bankA), 'nothing_to_withdraw');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',1,1,10000)$q$, sellerA, DATE '2020-01-01', bankA), 'nothing_to_withdraw');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,6000,10000)$q$, sellerA, d1, bankA), 'amount_changed');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,7000,999999999)$q$, sellerA, d1, bankA), 'amount_too_small');
  BEGIN
    PERFORM withdrawal_create(sellerA, d1, bankA, 'ezw-1764000000000-aaa', 199999, 7000, 10000);
    RAISE EXCEPTION 'stale amount accepted';
  EXCEPTION WHEN OTHERS THEN
    ASSERT SQLERRM = 'amount_changed', 'expected amount_changed got ' || SQLERRM;
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    ASSERT (v_detail::jsonb->>'grossKobo')::bigint = 200000 AND (v_detail::jsonb->>'feeKobo')::bigint = 7000, 'detail carries the current figures: ' || v_detail;
  END;
  PERFORM admin_set_status(admin, sellerA, 'suspended', 'test');
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-aaa',200000,7000,10000)$q$, sellerA, d1, bankA), 'withdrawals_frozen');
  PERFORM admin_set_status(admin, sellerA, 'verified', 'back');
  ASSERT (SELECT count(*) FROM withdrawals) = 0 AND (SELECT count(*) FROM wallet_ledger WHERE type = 'withdrawal') = 0, 'refusals left no trace';

  ------------------------------------------------------------------ withdrawal_create: the happy path
  w1 := withdrawal_create(sellerA, d1, bankA, 'ezw-1764000000000-aaa', 200000, 7000, 10000);
  SELECT * INTO s FROM withdrawals WHERE id = w1;
  ASSERT s.gross_kobo = 200000 AND s.fee_kobo = 7000 AND s.net_kobo = 193000 AND s.status = 'pending' AND s.settings_version = 3, 'withdrawal figures: ' || s::text;
  ASSERT s.bank_name = 'GTBank' AND s.account_number = '0123456789' AND s.account_name = 'SELLER A LTD', 'bank details are copied';
  ASSERT (SELECT count(*) FROM withdrawal_items WHERE withdrawal_id = w1) = 1, 'the day''s sale is claimed';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE withdrawal_id = w1 AND type = 'withdrawal') = -200000, 'wallet debited by the gross amount';
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d1;
  ASSERT s.status = 'withdrawing' AND s.withdrawing_kobo = 200000 AND s.available_kobo = 0, 'day shows withdrawing: ' || s::text;
  PERFORM pg_temp.expect_error(format($q$SELECT withdrawal_create(%L,%L,%L,'ezw-1764000000000-bbb',200000,7000,10000)$q$, sellerA, d1, bankA), 'withdrawal_in_progress');
  BEGIN
    PERFORM withdrawal_create(sellerA, d2, bankA, 'ezw-1764000000000-aaa', 300000, 8000, 10000);
    RAISE EXCEPTION 'reference reused';
  EXCEPTION WHEN unique_violation THEN
    ASSERT SQLERRM LIKE '%withdrawals_reference_key%', 'constraint name is in the message: ' || SQLERRM;
  END;
  ASSERT (SELECT count(*) FROM withdrawals) = 1 AND (SELECT count(*) FROM wallet_ledger WHERE type = 'withdrawal') = 1, 'a reused reference rolls everything back';

  ------------------------------------------------------------------ outcomes
  PERFORM pg_temp.expect_error($q$SELECT withdrawal_apply_outcome('ezw-0-zzz','success')$q$, 'not_found');
  PERFORM pg_temp.expect_error($q$SELECT withdrawal_apply_outcome('ezw-1764000000000-aaa','teleported')$q$, 'bad_status');
  st := withdrawal_apply_outcome('ezw-1764000000000-aaa', 'processing', 'TRF_1');
  ASSERT st = 'processing' AND (SELECT transfer_code FROM withdrawals WHERE id = w1) = 'TRF_1', 'processing stores the transfer code';
  ASSERT withdrawal_apply_outcome('ezw-1764000000000-aaa', 'processing', 'TRF_other') = 'processing' AND (SELECT transfer_code FROM withdrawals WHERE id = w1) = 'TRF_1', 'replay changes nothing';

  -- Payment 1 also credited seller B, who has not withdrawn: it must not be marked withdrawn yet.
  ASSERT withdrawal_apply_outcome('ezw-1764000000000-aaa', 'success', 'TRF_1') = 'success', 'success';
  ASSERT pg_temp.latest('ezm-1764000000000-SA1') = 'payable', 'payment is not withdrawn until every wholesaler in it is paid out: ' || pg_temp.latest('ezm-1764000000000-SA1');
  ASSERT (SELECT completed_at FROM withdrawals WHERE id = w1) IS NOT NULL, 'completion time set';
  ASSERT withdrawal_apply_outcome('ezw-1764000000000-aaa', 'success') = 'success', 'success replay is a no-op';
  ASSERT withdrawal_apply_outcome('ezw-1764000000000-aaa', 'failed', NULL, 'late failure') = 'success', 'a paid out withdrawal cannot be failed';
  ASSERT (SELECT count(*) FROM wallet_ledger WHERE type = 'withdrawal_reversal') = 0, 'and nothing was credited back';
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d1;
  ASSERT s.status = 'withdrawn' AND s.withdrawn_kobo = 200000 AND s.available_kobo = 0, 'day is withdrawn: ' || s::text;

  -- Seller B withdraws the other half of payment 1 (300000: fee 3000 + 5000)
  w2 := withdrawal_create(sellerB, d1, bankB, 'ezw-1764000000001-bbb', 300000, 8000, 10000);
  ASSERT withdrawal_apply_outcome('ezw-1764000000001-bbb', 'success', 'TRF_2') = 'success', 'seller B paid out';
  ASSERT pg_temp.trail('ezm-1764000000000-SA1') = 'initialized,success,held,payable,withdrawn', 'full trail: ' || pg_temp.trail('ezm-1764000000000-SA1');

  ------------------------------------------------------------------ failure releases the money
  w3 := withdrawal_create(sellerA, d2, bankA, 'ezw-1764000000002-ccc', 300000, 8000, 10000);
  ASSERT (SELECT available_kobo FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d2) = 0, 'claimed while in flight';
  st := withdrawal_apply_outcome('ezw-1764000000002-ccc', 'failed', NULL, 'Recipient bank unavailable');
  ASSERT st = 'failed' AND (SELECT failure_reason FROM withdrawals WHERE id = w3) = 'Recipient bank unavailable', 'failed with reason';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE withdrawal_id = w3 AND type = 'withdrawal_reversal') = 300000, 'credited back in full, fee never taken';
  SELECT * INTO s FROM wallet_days_v WHERE wholesaler_id = sellerA AND lagos_day = d2;
  ASSERT s.status = 'payable' AND s.available_kobo = 300000, 'day is payable again: ' || s::text;
  ASSERT withdrawal_apply_outcome('ezw-1764000000002-ccc', 'failed') = 'failed', 'failure replay returns failed';
  ASSERT (SELECT count(*) FROM wallet_ledger WHERE withdrawal_id = w3 AND type = 'withdrawal_reversal') = 1, 'credited back once only';
  ASSERT withdrawal_apply_outcome('ezw-1764000000002-ccc', 'success', 'TRF_x') = 'failed', 'a failed withdrawal never turns into a success';
  ASSERT (SELECT COALESCE(sum(amount_kobo), 0) FROM wallet_ledger WHERE wholesaler_id = sellerA) = 300000 + 100000, 'balance is the matured day 2 plus today''s held sale';

  -- the same day can be withdrawn again with a new reference, and the payment trail is brought up to date
  w4 := withdrawal_create(sellerA, d2, bankA, 'ezw-1764000000003-ddd', 300000, 8000, 10000);
  ASSERT pg_temp.trail('ezm-1764000000001-SA2') = 'initialized,success,held,payable', 'payment 2 was released by the job earlier';
  ASSERT withdrawal_apply_outcome('ezw-1764000000003-ddd', 'success', 'TRF_4') = 'success', 'second attempt succeeds';
  ASSERT pg_temp.trail('ezm-1764000000001-SA2') = 'initialized,success,held,payable,withdrawn', 'payment 2 withdrawn';

  ------------------------------------------------------------------ a payment withdrawn before the release job ran
  d3 := ((now_ts - interval '4 days') AT TIME ZONE 'Africa/Lagos')::date;
  PERFORM pg_temp.sell(buyer, sellerA, pA, 5, 'ezm-1764000000004-SA4', now_ts - interval '4 days');
  ASSERT pg_temp.latest('ezm-1764000000004-SA4') = 'held', 'held until the job runs';
  PERFORM withdrawal_create(sellerA, d3, bankA, 'ezw-1764000000004-eee', 500000, 10000, 10000);
  PERFORM withdrawal_apply_outcome('ezw-1764000000004-eee', 'success', 'TRF_5');
  ASSERT pg_temp.trail('ezm-1764000000004-SA4') = 'initialized,success,held,payable,withdrawn', 'trail never skips payable: ' || pg_temp.trail('ezm-1764000000004-SA4');
  ASSERT (SELECT payable_at FROM payments WHERE ref = 'ezm-1764000000004-SA4') IS NOT NULL, 'payable_at set';
  ASSERT payments_release_holds(500) = 0, 'the release job has nothing left to do for it';

  ------------------------------------------------------------------ a transfer the bank sent back
  d4 := ((now_ts - interval '5 days') AT TIME ZONE 'Africa/Lagos')::date;
  PERFORM pg_temp.sell(buyer, sellerB, pB, 2, 'ezm-1764000000005-SB5', now_ts - interval '5 days');
  PERFORM withdrawal_create(sellerB, d4, bankB, 'ezw-1764000000005-fff', 200000, 7000, 10000);
  PERFORM withdrawal_apply_outcome('ezw-1764000000005-fff', 'success', 'TRF_6');
  ASSERT withdrawal_apply_outcome('ezw-1764000000005-fff', 'reversed', NULL, 'Bank reversed the transfer') = 'reversed', 'reversed after success';
  ASSERT (SELECT available_kobo FROM wallet_days_v WHERE wholesaler_id = sellerB AND lagos_day = d4) = 200000, 'money is payable again';
  ASSERT (SELECT count(*) FROM wallet_ledger WHERE wholesaler_id = sellerB AND type = 'withdrawal_reversal') = 1, 'one reversal credit';
  ASSERT withdrawal_apply_outcome('ezw-1764000000005-fff', 'reversed') = 'reversed', 'reversal replay is a no-op';
  ASSERT (SELECT count(*) FROM wallet_ledger WHERE wholesaler_id = sellerB AND type = 'withdrawal_reversal') = 1, 'no second credit';

  -- an open withdrawal that is reported reversed behaves like a failure
  d5 := ((now_ts - interval '6 days') AT TIME ZONE 'Africa/Lagos')::date;
  PERFORM pg_temp.sell(buyer, sellerB, pB, 1, 'ezm-1764000000006-SB6', now_ts - interval '6 days');
  PERFORM withdrawal_create(sellerB, d5, bankB, 'ezw-1764000000006-ggg', 100000, 6000, 10000);
  ASSERT withdrawal_apply_outcome('ezw-1764000000006-ggg', 'reversed') = 'failed', 'open + reversed = failed';

  ------------------------------------------------------------------ ledger identity and fees
  FOR s IN SELECT wholesaler_id, accrued_kobo, pending_kobo, available_kobo, withdrawing_kobo, withdrawn_kobo FROM wallet_summary_v LOOP
    ASSERT s.accrued_kobo = s.pending_kobo + s.available_kobo + s.withdrawing_kobo + s.withdrawn_kobo, 'accrued is the sum of its parts for ' || s.wholesaler_id;
  END LOOP;
  -- ledger balance = money not yet paid out: sales minus successful withdrawals
  ASSERT (SELECT COALESCE(sum(amount_kobo), 0) FROM wallet_ledger WHERE wholesaler_id = sellerA)
       = (SELECT pending_kobo + available_kobo FROM wallet_summary_v WHERE wholesaler_id = sellerA), 'ledger balance equals pending plus available';
  -- fee rounding: half a kobo rounds up, as Math.round does in the API
  ASSERT round(1 * 5000 / 10000.0)::bigint = 1 AND round(3 * 5000 / 10000.0)::bigint = 2 AND round(149 * 100 / 10000.0)::bigint = 1, 'fee rounding';

  ------------------------------------------------------------------ append-only
  BEGIN UPDATE withdrawal_items SET ledger_id = ledger_id; RAISE EXCEPTION 'update allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'withdrawal_items is append-only', SQLERRM; END;
  BEGIN DELETE FROM wallet_ledger WHERE type = 'withdrawal'; RAISE EXCEPTION 'delete allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'wallet_ledger is append-only', SQLERRM; END;

  ------------------------------------------------------------------ who may call what
  BEGIN SET LOCAL ROLE anon; PERFORM withdrawal_create(sellerA, d1, bankA, 'x', 1, 1, 1); RAISE EXCEPTION 'anon called a money function';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN SET LOCAL ROLE authenticated; PERFORM withdrawal_apply_outcome('x', 'success'); RAISE EXCEPTION 'authenticated called a money function';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN SET LOCAL ROLE authenticated; PERFORM payments_release_holds(1); RAISE EXCEPTION 'authenticated called the release job';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN SET LOCAL ROLE anon; PERFORM 1 FROM bank_accounts LIMIT 1; RAISE EXCEPTION 'anon read bank accounts';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN SET LOCAL ROLE authenticated; PERFORM 1 FROM withdrawals LIMIT 1; RAISE EXCEPTION 'authenticated read withdrawals';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN SET LOCAL ROLE authenticated; PERFORM 1 FROM wallet_days_v LIMIT 1; RAISE EXCEPTION 'authenticated read a wallet view';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  SET LOCAL ROLE service_role;
  ASSERT (SELECT count(*) FROM withdrawals_admin_v) = 7, 'service_role reads the admin view';
  ASSERT (SELECT business_name FROM withdrawals_admin_v WHERE reference = 'ezw-1764000000000-aaa') = 'Seller A Ltd', 'admin view names the wholesaler';
  ASSERT (SELECT count(*) FROM withdrawals_admin_v WHERE search_text LIKE '%seller b%') = 3, 'admin search column';
  RESET ROLE;

  RAISE NOTICE 'all settlement expectations held';
END $$;
