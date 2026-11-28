-- Behaviour tests for free delivery from loyalty coins: the threshold setting, eligibility under the buyer's lock,
-- the interplay with discount tiers, several sellers, settings snapshots and the reporting views.
-- Runs after the other SQL tests on the same database (see run.sh). The first failed expectation aborts the run.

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

-- Gives a buyer coins without going through an order.
CREATE FUNCTION pg_temp.give(p_user uuid, p_coins bigint) RETURNS void LANGUAGE sql AS $$
  INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (p_user, 'earn', p_coins, 'seed')
$$;

-- Prices the buyer's whole cart the way the API does and creates the checkout. p_free says whether the quote waives
-- delivery. p_fee is the platform's delivery fee per order.
CREATE FUNCTION pg_temp.quote(p_buyer uuid, p_tier uuid, p_ref text, p_free boolean, p_fee bigint) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE
  s bigint;
  bps integer := 0;
  d bigint;
  orders jsonb;
  n integer;
  delivery bigint;
BEGIN
  SELECT sum(price_kobo * quantity)::bigint INTO s FROM cart_lines_v WHERE user_id = p_buyer;
  IF p_tier IS NOT NULL THEN SELECT percent_bps INTO bps FROM discount_tiers WHERE id = p_tier; END IF;
  d := round(s::numeric * bps / 10000)::bigint;
  SELECT jsonb_agg(jsonb_build_object('wholesalerId', w, 'subtotalKobo', t, 'deliveryFeeKobo', CASE WHEN p_free THEN 0 ELSE p_fee END)), count(*)
    INTO orders, n
    FROM (SELECT wholesaler_id AS w, sum(price_kobo * quantity)::bigint AS t FROM cart_lines_v WHERE user_id = p_buyer GROUP BY wholesaler_id) x;
  delivery := CASE WHEN p_free THEN 0 ELSE p_fee * n END;
  RETURN checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', d, 'buyerFeeKobo', 0, 'deliveryKobo', delivery,
      'deliveryWaivedKobo', CASE WHEN p_free THEN p_fee * n ELSE 0 END, 'totalKobo', s - d + delivery, 'orders', orders),
    p_ref, '1 Road', 'Lagos', '+2348000000001', p_tier);
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000ee01';
  bA uuid := '00000000-0000-0000-0000-00000000ee02';
  bB uuid := '00000000-0000-0000-0000-00000000ee03';
  bC uuid := '00000000-0000-0000-0000-00000000ee04';
  bD uuid := '00000000-0000-0000-0000-00000000ee05';
  bE uuid := '00000000-0000-0000-0000-00000000ee06';
  s1 uuid := '00000000-0000-0000-0000-00000000ee07';
  s2 uuid := '00000000-0000-0000-0000-00000000ee08';
  p1 uuid; p2 uuid;
  t1000 uuid; t400 uuid;
  sub uuid; pay uuid; co checkouts%ROWTYPE; res payment_status; before_stock integer;
  fee constant bigint := 150000;
  base jsonb := jsonb_build_object('buyer_fee_bps', 0, 'buyer_fee_flat_kobo', 0, 'withdrawal_fee_bps', 0,
    'withdrawal_fee_flat_kobo', 0, 'delivery_fee_kobo', 150000, 'hold_hours', 24, 'coins_per_naira', 1,
    'reserved_slugs', jsonb_build_array('www'));
BEGIN
  ------------------------------------------------------------------ setup
  INSERT INTO auth.users (id, email) VALUES (admin,'fadmin@f.ng'),(bA,'fa@f.ng'),(bB,'fb@f.ng'),(bC,'fc@f.ng'),(bD,'fd@f.ng'),(bE,'fe@f.ng'),(s1,'fs1@f.ng'),(s2,'fs2@f.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'fadmin@f.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(bA,'fa@f.ng','Buyer FA','+2348000000101','customer','pcn','PCN-FD1');
  PERFORM register_account(bB,'fb@f.ng','Buyer FB','+2348000000102','customer','pcn','PCN-FD2');
  PERFORM register_account(bC,'fc@f.ng','Buyer FC','+2348000000103','customer','pcn','PCN-FD3');
  PERFORM register_account(bD,'fd@f.ng','Buyer FD','+2348000000104','customer','pcn','PCN-FD4');
  PERFORM register_account(bE,'fe@f.ng','Buyer FE','+2348000000105','customer','pcn','PCN-FD5');
  PERFORM register_account(s1,'fs1@f.ng','Seller F1','+2348000000106','wholesaler','cac','CAC-FD1','Seller F1 Ltd','seller-f1','Lagos');
  PERFORM register_account(s2,'fs2@f.ng','Seller F2','+2348000000107','wholesaler','cac','CAC-FD2','Seller F2 Ltd','seller-f2','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (bA,bB,bC,bD,bE,s1,s2) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;
  p1 := product_create(s1, jsonb_build_object('name','FD Tabs','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  p2 := product_create(s2, jsonb_build_object('name','FD Syrup','price_kobo',200000,'stock',1000,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  t1000 := tier_create(admin, 500, 1100, '{}'::jsonb);
  t400  := tier_create(admin, 300, 400, '{}'::jsonb);

  ------------------------------------------------------------------ the setting
  ASSERT (SELECT free_delivery_coins FROM platform_settings WHERE version = (SELECT max(version) FROM platform_settings)) IS NULL, 'free delivery starts off';
  PERFORM settings_publish(admin, (SELECT max(version) + 1 FROM platform_settings), base || jsonb_build_object('free_delivery_coins', 500), '{}'::jsonb);
  ASSERT (SELECT free_delivery_coins FROM platform_settings WHERE version = (SELECT max(version) FROM platform_settings)) = 500, 'the threshold is saved with the version';
  PERFORM pg_temp.expect_error(format($q$SELECT settings_publish(%L, 99, %L::jsonb, '{}')$q$, admin, (base || jsonb_build_object('free_delivery_coins', 0))::text), 'new row for relation "platform_settings" violates check constraint "platform_settings_free_delivery_coins_check"');
  ASSERT pg_temp.coins(bA) = 0 AND loyalty_balance(bA) = 0, 'loyalty_balance of a buyer with no coins is zero';

  ------------------------------------------------------------------ eligible buyer rides free, and keeps the coins
  PERFORM pg_temp.give(bA, 600);
  ASSERT loyalty_balance(bA) = 600, 'loyalty_balance agrees with the ledger';
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bA, p1, 1);
  pay := pg_temp.quote(bA, NULL, 'ezm-1764200000001-FAA', true, fee);
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT co.free_delivery AND co.delivery_kobo = 0 AND co.delivery_waived_kobo = fee, 'the checkout records free delivery and what it saved';
  ASSERT co.total_kobo = 100000, 'the buyer pays no delivery';
  ASSERT (SELECT delivery_fee_kobo FROM orders WHERE checkout_id = co.id) = 0, 'the order carries no delivery fee';
  ASSERT pg_temp.coins(bA) = 600, 'holding coins is enough: none are spent on free delivery';
  ASSERT (SELECT checkout_free_delivery FROM order_details_v WHERE checkout_id = co.id), 'the order view says so';
  ASSERT (SELECT checkout_delivery_waived_kobo FROM order_details_v WHERE checkout_id = co.id) = fee, 'and shows what was waived';

  -- Charging delivery to an eligible buyer is refused and leaves no trace.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bA, p1, 2);
  SELECT stock INTO before_stock FROM products WHERE id = p1;
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.quote(%L, NULL, 'ezm-1764200000002-FAB', false, %s)$q$, bA, fee), 'delivery_changed');
  ASSERT (SELECT stock FROM products WHERE id = p1) = before_stock, 'a refused checkout reserves no stock';
  ASSERT (SELECT count(*) FROM cart_items WHERE user_id = bA) = 1, 'and keeps the cart';
  ASSERT NOT EXISTS (SELECT 1 FROM payments WHERE ref = 'ezm-1764200000002-FAB'), 'and creates no payment';
  DELETE FROM cart_items WHERE user_id = bA;

  ------------------------------------------------------------------ one coin short pays; exactly on the line rides free
  PERFORM pg_temp.give(bB, 499);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bB, p1, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.quote(%L, NULL, 'ezm-1764200000003-FAC', true, %s)$q$, bB, fee), 'delivery_changed');
  pay := pg_temp.quote(bB, NULL, 'ezm-1764200000004-FAD', false, fee);
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT NOT co.free_delivery AND co.delivery_waived_kobo = 0 AND co.delivery_kobo = fee AND co.total_kobo = 100000 + fee, 'below the threshold the buyer pays delivery';
  PERFORM payment_apply_outcome('ezm-1764200000004-FAD', 'failed');
  PERFORM pg_temp.give(bB, 1);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bB, p1, 1);
  pay := pg_temp.quote(bB, NULL, 'ezm-1764200000005-FAE', true, fee);
  ASSERT (SELECT free_delivery FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay)), 'exactly the threshold is enough';

  ------------------------------------------------------------------ a discount tier is paid for first
  PERFORM pg_temp.give(bC, 1300);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bC, p1, 1);
  -- 1300 - 1100 = 200 left, under 500: the tier costs the buyer their free delivery.
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.quote(%L, %L, 'ezm-1764200000006-FAF', true, %s)$q$, bC, t1000, fee), 'delivery_changed');
  ASSERT pg_temp.coins(bC) = 1300, 'the refused checkout spent no coins';
  pay := pg_temp.quote(bC, t1000, 'ezm-1764200000007-FAG', false, fee);
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT NOT co.free_delivery AND co.discount_kobo = 5000 AND co.delivery_kobo = fee, 'discount applies, delivery is charged';
  ASSERT pg_temp.coins(bC) = 200, 'the tier spent its coins';

  PERFORM pg_temp.give(bD, 1000);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bD, p1, 1);
  -- 1000 - 400 = 600 left, still at least 500: discount and free delivery together.
  pay := pg_temp.quote(bD, t400, 'ezm-1764200000008-FAH', true, fee);
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT co.free_delivery AND co.discount_kobo = 3000 AND co.delivery_kobo = 0 AND co.total_kobo = 97000, 'a cheaper tier keeps the buyer above the line';
  ASSERT pg_temp.coins(bD) = 600, 'only the tier spent coins';

  ------------------------------------------------------------------ every order of the checkout rides free
  PERFORM pg_temp.give(bE, 800);
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bE, p1, 1), (bE, p2, 1);
  pay := pg_temp.quote(bE, NULL, 'ezm-1764200000009-FAI', true, fee);
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay);
  ASSERT co.delivery_waived_kobo = 2 * fee AND co.delivery_kobo = 0, 'two sellers, two delivery fees waived';
  ASSERT (SELECT count(*) FROM orders WHERE checkout_id = co.id AND delivery_fee_kobo = 0) = 2, 'both orders carry no fee';

  -- A quote that waives the wrong amount is refused.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bE, p1, 1), (bE, p2, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT checkout_create(%L, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', 300000, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'deliveryWaivedKobo', %s, 'totalKobo', 300000,
      'orders', (SELECT jsonb_agg(jsonb_build_object('wholesalerId', wholesaler_id, 'subtotalKobo', price_kobo, 'deliveryFeeKobo', 0)) FROM cart_lines_v WHERE user_id = %L)),
    'ezm-1764200000010-FAJ', 'a b c d e f', 'Lagos', '+2348000000001', NULL)$q$, bE, fee, bE), 'delivery_changed');
  DELETE FROM cart_items WHERE user_id = bE;

  ------------------------------------------------------------------ settings are snapshotted per checkout
  PERFORM settings_publish(admin, (SELECT max(version) + 1 FROM platform_settings), base || jsonb_build_object('free_delivery_coins', 5000), '{}'::jsonb);
  ASSERT (SELECT free_delivery FROM checkouts WHERE id = co.id) AND (SELECT delivery_waived_kobo FROM checkouts WHERE id = co.id) = 2 * fee,
    'raising the threshold later leaves past checkouts alone';
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bE, p1, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.quote(%L, NULL, 'ezm-1764200000011-FAK', true, %s)$q$, bE, fee), 'delivery_changed');
  DELETE FROM cart_items WHERE user_id = bE;

  ------------------------------------------------------------------ switched off again
  PERFORM settings_publish(admin, (SELECT max(version) + 1 FROM platform_settings), base, '{}'::jsonb);
  ASSERT (SELECT free_delivery_coins FROM platform_settings WHERE version = (SELECT max(version) FROM platform_settings)) IS NULL, 'a version without the key turns it off';
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (bE, p1, 1);
  PERFORM pg_temp.expect_error(format($q$SELECT pg_temp.quote(%L, NULL, 'ezm-1764200000012-FAL', true, %s)$q$, bE, fee), 'delivery_changed');
  pay := pg_temp.quote(bE, NULL, 'ezm-1764200000012-FAL', false, fee);
  ASSERT NOT (SELECT free_delivery FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE id = pay)), 'with the setting off nobody rides free, whatever they hold';

  ------------------------------------------------------------------ reporting counts paid checkouts only
  SELECT * INTO co FROM checkouts WHERE id = (SELECT checkout_id FROM payments WHERE ref = 'ezm-1764200000001-FAA');
  ASSERT (SELECT delivery_waived_kobo FROM loyalty_summary_v) = 0 AND (SELECT free_delivery_checkouts FROM loyalty_summary_v) = 0, 'unpaid checkouts waive nothing yet';
  res := payment_apply_outcome('ezm-1764200000001-FAA', 'success', 100000, 'NGN');
  ASSERT res = 'held', 'the free delivery checkout is paid';
  ASSERT (SELECT delivery_waived_kobo FROM loyalty_summary_v) = fee AND (SELECT free_delivery_checkouts FROM loyalty_summary_v) = 1, 'a paid checkout counts';
  ASSERT (SELECT amount_kobo FROM wallet_ledger WHERE payment_id = (SELECT id FROM payments WHERE ref = 'ezm-1764200000001-FAA') AND type = 'sale') = 100000,
    'the wholesaler is credited the items in full, delivery fee or not';

  -- A failed payment gives the coins back and never counts as waived.
  res := payment_apply_outcome('ezm-1764200000007-FAG', 'failed');
  ASSERT pg_temp.coins(bC) = 1300, 'the discount coins come back when the payment fails';
  ASSERT (SELECT free_delivery_checkouts FROM loyalty_summary_v) = 1, 'unpaid checkouts still do not count';

  RAISE NOTICE 'all free delivery expectations held';
END $$;
