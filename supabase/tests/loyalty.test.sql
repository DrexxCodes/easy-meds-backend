-- Behaviour tests for Phase 5: loyalty tiers, spending, earning, returns, late payments and reversals.
-- Runs after rpc.test.sql and settlement.test.sql on the same database (see run.sh). The first failed expectation aborts the run.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

CREATE FUNCTION pg_temp.coins(p_user uuid) RETURNS bigint LANGUAGE sql AS $$
  SELECT COALESCE(sum(coins), 0)::bigint FROM loyalty_ledger WHERE user_id = p_user
$$;

-- Prices the buyer's whole cart the way the API does (one seller, no fees or delivery) and creates the checkout.
-- p_quoted_discount lets a test send a wrong discount on purpose.
CREATE FUNCTION pg_temp.checkout(p_buyer uuid, p_seller uuid, p_tier uuid, p_ref text, p_quoted_discount bigint DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE
  s bigint;
  bps integer := 0;
  d bigint;
BEGIN
  SELECT sum(price_kobo * quantity)::bigint INTO s FROM cart_lines_v WHERE user_id = p_buyer;
  IF p_tier IS NOT NULL THEN SELECT percent_bps INTO bps FROM discount_tiers WHERE id = p_tier; END IF;
  d := COALESCE(p_quoted_discount, round(s::numeric * bps / 10000)::bigint);
  RETURN checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', d, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'totalKobo', s - d,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', s, 'deliveryFeeKobo', 0))),
    p_ref, '1 Road', 'Lagos', '+2348000000001', p_tier);
END $$;

CREATE FUNCTION pg_temp.paid(p_ref text) RETURNS bigint LANGUAGE sql AS $$
  SELECT amount_kobo FROM payments WHERE ref = p_ref
$$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000aa01';
  buyer uuid := '00000000-0000-0000-0000-00000000aa02';
  buyer2 uuid := '00000000-0000-0000-0000-00000000aa03';
  seller uuid := '00000000-0000-0000-0000-00000000aa04';
  pE uuid; pN uuid;
  tier5 uuid; tier10 uuid; tierOff uuid;
  sub uuid; pay uuid; res payment_status; j jsonb; n integer;
  before_stock integer; before_balance bigint;
  co checkouts%ROWTYPE;
  settings jsonb := jsonb_build_object('buyer_fee_bps', 0, 'buyer_fee_flat_kobo', 0, 'withdrawal_fee_bps', 0,
    'withdrawal_fee_flat_kobo', 0, 'delivery_fee_kobo', 0, 'hold_hours', 24, 'coins_per_naira', 1,
    'reserved_slugs', jsonb_build_array('www'));
BEGIN
  ------------------------------------------------------------------ setup
  INSERT INTO auth.users (id, email) VALUES (admin,'ladmin@l.ng'),(buyer,'lbuyer@l.ng'),(buyer2,'lbuyer2@l.ng'),(seller,'lseller@l.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'ladmin@l.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(buyer,'lbuyer@l.ng','Buyer L','+2348000000011','customer','pcn','PCN-L1');
  PERFORM register_account(buyer2,'lbuyer2@l.ng','Buyer L2','+2348000000012','customer','pcn','PCN-L2');
  PERFORM register_account(seller,'lseller@l.ng','Seller L','+2348000000013','wholesaler','cac','CAC-L1','Seller L Ltd','seller-l','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (buyer, buyer2, seller) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;
  PERFORM settings_publish(admin, (SELECT max(version) + 1 FROM platform_settings), settings, '{}'::jsonb);

  pE := product_create(seller, jsonb_build_object('name','Eligible Tabs','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',true,'status','active'), ARRAY[]::text[]);
  pN := product_create(seller, jsonb_build_object('name','Plain Gauze','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);

  ------------------------------------------------------------------ tiers
  tier5  := tier_create(admin, 500, 1000, jsonb_build_object('note', 'five'));
  tier10 := tier_create(admin, 1000, 5000, '{}'::jsonb);
  tierOff := tier_create(admin, 2000, 9000, '{}'::jsonb);
  PERFORM tier_update(admin, tierOff, NULL, NULL, false, '{}'::jsonb);
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'loyalty.tier_create') = 3, 'tier creation is audited';
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'loyalty.tier_update') = 1, 'tier update is audited';
  PERFORM pg_temp.expect_error(format($q$SELECT tier_update(%L, gen_random_uuid(), 100, NULL, NULL, '{}')$q$, admin), 'not_found');
  BEGIN
    PERFORM tier_create(admin, 700, 1000, '{}'::jsonb);
    RAISE EXCEPTION 'two live tiers with one price accepted';
  EXCEPTION WHEN unique_violation THEN
    ASSERT SQLERRM LIKE '%discount_tiers_active_coins_idx%', SQLERRM;
  END;
  BEGIN
    INSERT INTO discount_tiers (percent_bps, coins_required) VALUES (6000, 10);
    RAISE EXCEPTION 'a 60 percent tier was accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  -- A switched-off tier frees its price for a new one.
  PERFORM tier_create(admin, 2500, 9000, '{}'::jsonb);

  ------------------------------------------------------------------ earning: only eligible items, only on payment
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 2), (buyer, pN, 1);
  pay := pg_temp.checkout(buyer, seller, NULL, 'ezm-1764100000001-LAA');
  ASSERT pg_temp.coins(buyer) = 0, 'nothing is earned before the payment succeeds';
  res := payment_apply_outcome('ezm-1764100000001-LAA', 'success', 300000, 'NGN');
  ASSERT res = 'held', 'paid';
  ASSERT pg_temp.coins(buyer) = 2000, 'two eligible items of 1000 naira earn 2000 coins, the plain gauze earns none: ' || pg_temp.coins(buyer);
  res := payment_apply_outcome('ezm-1764100000001-LAA', 'success', 300000, 'NGN');
  ASSERT pg_temp.coins(buyer) = 2000, 'a replayed success earns nothing more';
  ASSERT (SELECT count(*) FROM loyalty_ledger WHERE user_id = buyer AND type = 'earn') = 1, 'one earn row per checkout';

  -- Only ineligible items: nothing earned.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer2, pN, 3);
  pay := pg_temp.checkout(buyer2, seller, NULL, 'ezm-1764100000002-LAB');
  PERFORM payment_apply_outcome('ezm-1764100000002-LAB', 'success', 300000, 'NGN');
  ASSERT pg_temp.coins(buyer2) = 0, 'ineligible items never earn';

  -- A failed or abandoned payment earns nothing.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer2, pE, 1);
  pay := pg_temp.checkout(buyer2, seller, NULL, 'ezm-1764100000003-LAC');
  PERFORM payment_apply_outcome('ezm-1764100000003-LAC', 'failed');
  ASSERT pg_temp.coins(buyer2) = 0, 'failed payment earns nothing';

  -- A mismatched amount earns nothing and credits nothing.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer2, pE, 1);
  pay := pg_temp.checkout(buyer2, seller, NULL, 'ezm-1764100000004-LAD');
  PERFORM payment_apply_outcome('ezm-1764100000004-LAD', 'success', 50000, 'NGN');
  ASSERT pg_temp.coins(buyer2) = 0, 'wrong amount earns nothing';

  ------------------------------------------------------------------ spending a tier
  ASSERT (SELECT balance FROM loyalty_balances_v WHERE user_id = buyer) = 2000, 'balance view agrees with the ledger';
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 2), (buyer, pN, 1);   -- S = 300000
  SELECT stock INTO before_stock FROM products WHERE id = pE;
  pay := pg_temp.checkout(buyer, seller, tier5, 'ezm-1764100000005-LAE');
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT co.discount_kobo = 15000 AND co.total_kobo = 285000, '5 percent of 300000 is 15000';
  ASSERT co.loyalty_tier_id = tier5 AND co.loyalty_tier_bps = 500 AND co.coins_redeemed = 1000, 'the tier is copied onto the checkout';
  ASSERT pg_temp.coins(buyer) = 1000, 'the coins are spent at checkout: ' || pg_temp.coins(buyer);
  ASSERT pg_temp.paid('ezm-1764100000005-LAE') = 285000, 'the buyer pays the discounted total';

  -- Editing the tier afterwards never rewrites the checkout.
  PERFORM tier_update(admin, tier5, 900, 1500, NULL, '{}'::jsonb);
  ASSERT (SELECT loyalty_tier_bps FROM checkouts WHERE id = co.id) = 500 AND (SELECT coins_redeemed FROM checkouts WHERE id = co.id) = 1000,
    'a tier edit leaves past checkouts alone';
  PERFORM tier_update(admin, tier5, 500, 1000, NULL, '{}'::jsonb);

  res := payment_apply_outcome('ezm-1764100000005-LAE', 'success', 285000, 'NGN');
  -- eligible 200000 of 300000. The 15000 discount is shared by value: 10000 off the eligible part, cash 190000, 1900 coins.
  ASSERT pg_temp.coins(buyer) = 1000 + 1900, 'coins earn on cash paid for eligible items only: ' || pg_temp.coins(buyer);
  SELECT details INTO j FROM loyalty_ledger WHERE checkout_id = co.id AND type = 'earn';
  ASSERT (j->>'cashKobo')::bigint = 190000, 'the earn row records the cash it was based on';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE payment_id = pay AND type = 'sale') = 300000, 'the wholesaler is credited in full, discount or not';

  -- Order view carries the discount and the coins.
  ASSERT (SELECT checkout_discount_kobo FROM order_details_v WHERE checkout_id = co.id) = 15000, 'order view shows the discount';
  ASSERT (SELECT coins_redeemed FROM order_details_v WHERE checkout_id = co.id) = 1000, 'order view shows coins spent';
  ASSERT (SELECT coins_earned FROM order_details_v WHERE checkout_id = co.id) = 1900, 'order view shows coins earned';

  ------------------------------------------------------------------ refusals leave no trace
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer2, pE, 4);
  SELECT stock INTO before_stock FROM products WHERE id = pE;
  SELECT count(*) INTO n FROM checkouts;
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, %L, 'ezm-1764100000006-LAF')$q$, buyer2, seller, tier5), 'insufficient_coins');
  ASSERT (SELECT count(*) FROM checkouts) = n, 'no checkout was created';
  ASSERT (SELECT stock FROM products WHERE id = pE) = before_stock, 'no stock was taken';
  ASSERT (SELECT count(*) FROM cart_items WHERE user_id = buyer2) = 1, 'the cart is intact';
  ASSERT pg_temp.coins(buyer2) = 0, 'no coins moved';

  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, %L, 'ezm-1764100000007-LAG')$q$, buyer, seller, tierOff), 'tier_unavailable');
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, gen_random_uuid(), 'ezm-1764100000008-LAH', 1)$q$, buyer, seller), 'tier_unavailable');
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, %L, 'ezm-1764100000009-LAI', 1)$q$, buyer2, seller, tier5), 'tier_changed');
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, NULL, 'ezm-1764100000010-LAJ', 5000)$q$, buyer2, seller), 'tier_changed');
  DELETE FROM cart_items WHERE user_id IN (buyer, buyer2);

  -- A discount that rounds to nothing is refused rather than costing coins for no gain.
  PERFORM tier_create(admin, 1, 100, '{}'::jsonb);
  UPDATE products SET price_kobo = 100 WHERE id = pN;
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pN, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.checkout(%L, %L, (SELECT id FROM discount_tiers WHERE coins_required = 100), 'ezm-1764100000011-LAK')$q$, buyer, seller), 'discount_too_small');
  DELETE FROM cart_items WHERE user_id = buyer;
  UPDATE products SET price_kobo = 100000 WHERE id = pN;

  ------------------------------------------------------------------ failure and abandonment give the coins back
  before_balance := pg_temp.coins(buyer);   -- 2900
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 1);
  pay := pg_temp.checkout(buyer, seller, tier5, 'ezm-1764100000012-LAL');
  ASSERT pg_temp.coins(buyer) = before_balance - 1000, 'spent';
  res := payment_apply_outcome('ezm-1764100000012-LAL', 'abandoned');
  ASSERT pg_temp.coins(buyer) = before_balance, 'abandoned checkout returns the coins';
  res := payment_apply_outcome('ezm-1764100000012-LAL', 'failed');
  ASSERT pg_temp.coins(buyer) = before_balance, 'a second close does not return them twice';
  PERFORM payment_apply_outcome('ezm-1764100000012-LAL', 'abandoned');
  ASSERT (SELECT count(*) FROM loyalty_ledger WHERE checkout_id = (SELECT checkout_id FROM payments WHERE ref = 'ezm-1764100000012-LAL')) = 2, 'one spend and one return';
  ASSERT (SELECT spent FROM loyalty_balances_v WHERE user_id = buyer) = 1000, 'returned coins are not counted as spent (only the earlier real spend remains)';

  -- Wrong amount on an open checkout is a failure too, so the coins return.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 1);
  pay := pg_temp.checkout(buyer, seller, tier5, 'ezm-1764100000013-LAM');
  PERFORM payment_apply_outcome('ezm-1764100000013-LAM', 'success', 1, 'NGN');
  ASSERT pg_temp.coins(buyer) = before_balance, 'amount mismatch returns the coins and earns none';

  ------------------------------------------------------------------ a late payment spends them again
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pE, 2);   -- S = 200000, 5 percent = 10000
  pay := pg_temp.checkout(buyer, seller, tier5, 'ezm-1764100000014-LAN');
  PERFORM payment_apply_outcome('ezm-1764100000014-LAN', 'abandoned');
  ASSERT pg_temp.coins(buyer) = before_balance, 'returned';
  res := payment_apply_outcome('ezm-1764100000014-LAN', 'success', 190000, 'NGN');
  ASSERT res = 'held', 'a late payment with the right amount is accepted';
  -- cash 190000 earns 1900. The 1000 coins are spent again.
  ASSERT pg_temp.coins(buyer) = before_balance - 1000 + 1900, 'late payment: coins spent again then earned: ' || pg_temp.coins(buyer);
  PERFORM payment_apply_outcome('ezm-1764100000014-LAN', 'success', 190000, 'NGN');
  ASSERT pg_temp.coins(buyer) = before_balance - 1000 + 1900, 'replay changes nothing';

  -- Late payment when the buyer has meanwhile spent the coins elsewhere: take what is left, never go negative.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer2, pE, 10);
  INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (buyer2, 'reverse', 1000, 'test_grant');
  pay := pg_temp.checkout(buyer2, seller, tier5, 'ezm-1764100000015-LAO');
  PERFORM payment_apply_outcome('ezm-1764100000015-LAO', 'abandoned');
  ASSERT pg_temp.coins(buyer2) = 1000, 'returned';
  INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (buyer2, 'expire', -700, 'test_spend_elsewhere');
  res := payment_apply_outcome('ezm-1764100000015-LAO', 'success', 950000, 'NGN');
  ASSERT res = 'held', 'the payment is never refused over coins';
  SELECT details INTO j FROM loyalty_ledger WHERE user_id = buyer2 AND reason = 'late_payment';
  ASSERT (j->>'shortfall')::int = 700, 'the shortfall is recorded: ' || j::text;
  ASSERT pg_temp.coins(buyer2) = 0 + 9500, 'balance floored at zero before the earn, then 9500 earned: ' || pg_temp.coins(buyer2);

  ------------------------------------------------------------------ the ledger itself
  PERFORM pg_temp.expect_error(format($q$INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (%L, 'expire', -99999999, 'x')$q$, buyer), 'insufficient_coins');
  BEGIN UPDATE loyalty_ledger SET coins = 1; RAISE EXCEPTION 'update allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'loyalty_ledger is append-only', SQLERRM; END;
  BEGIN DELETE FROM loyalty_ledger; RAISE EXCEPTION 'delete allowed'; EXCEPTION WHEN OTHERS THEN ASSERT SQLERRM = 'loyalty_ledger is append-only', SQLERRM; END;
  BEGIN
    INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (buyer, 'earn', -5, 'x');
    RAISE EXCEPTION 'negative earn accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  ------------------------------------------------------------------ refund: reverse earned coins, return spent ones
  -- LAE: spent 1000, earned 1900. Buyer holds more than that, so both halves go through.
  before_balance := pg_temp.coins(buyer);
  j := loyalty_reverse_checkout(admin, 'ezm-1764100000005-LAE', 'refund', true);
  ASSERT (j->>'reversedCoins')::int = 1900 AND (j->>'returnedCoins')::int = 1000 AND (j->>'shortfallCoins')::int = 0, 'refund result: ' || j::text;
  ASSERT pg_temp.coins(buyer) = before_balance - 1900 + 1000, 'refund moved the coins';
  j := loyalty_reverse_checkout(admin, 'ezm-1764100000005-LAE', 'refund again', true);
  ASSERT (j->>'reversedCoins')::int = 0 AND (j->>'returnedCoins')::int = 0, 'a second reversal does nothing';
  ASSERT pg_temp.coins(buyer) = before_balance - 1900 + 1000, 'still the same';
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'loyalty.reverse') = 2, 'reversals are audited';
  PERFORM pg_temp.expect_error(format($q$SELECT loyalty_reverse_checkout(%L, 'ezm-1764100000013-LAM', 'x')$q$, admin), 'payment_not_settled');
  PERFORM pg_temp.expect_error(format($q$SELECT loyalty_reverse_checkout(%L, 'ezm-1764100000000-NOP', 'x')$q$, admin), 'not_found');

  -- The buyer already spent the earned coins: reverse what is left, report the rest.
  INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (buyer, 'expire', -(pg_temp.coins(buyer) - 300), 'test_spend_elsewhere');
  j := loyalty_reverse_checkout(admin, 'ezm-1764100000001-LAA', 'refund', true);   -- earned 2000, buyer has 300
  ASSERT (j->>'reversedCoins')::int = 300 AND (j->>'shortfallCoins')::int = 1700, 'only what is left is taken: ' || j::text;
  ASSERT pg_temp.coins(buyer) = 0, 'balance is zero, not negative';

  ------------------------------------------------------------------ read models and access
  ASSERT (SELECT outstanding_coins FROM loyalty_summary_v) = (SELECT sum(coins) FROM loyalty_ledger), 'summary matches the ledger';
  ASSERT (SELECT discount_given_kobo FROM loyalty_summary_v) >= 15000, 'summary counts paid discounts';
  ASSERT (SELECT count(*) FROM loyalty_history_v WHERE user_id = buyer AND ref = 'ezm-1764100000005-LAE') = 4, 'history joins the payment reference (spend, earn, two reversals)';

  BEGIN
    SET LOCAL ROLE anon;
    PERFORM 1 FROM loyalty_ledger LIMIT 1;
    RAISE EXCEPTION 'anon could read the ledger';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SET LOCAL ROLE authenticated;
    PERFORM loyalty_award(gen_random_uuid(), 1);
    RAISE EXCEPTION 'authenticated could call a loyalty function';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    SET LOCAL ROLE authenticated;
    PERFORM 1 FROM loyalty_balances_v LIMIT 1;
    RAISE EXCEPTION 'authenticated could read balances';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  SET LOCAL ROLE service_role;
  ASSERT (SELECT count(*) FROM discount_tiers WHERE active) >= 3, 'service_role reads tiers';
  RESET ROLE;

  RAISE NOTICE 'all loyalty expectations held';
END $$;
