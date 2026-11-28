-- Behaviour tests for Phase 6 analytics: counters follow events in the same transaction, monthly and yearly rows agree
-- with the days, the reconcile finds and fixes drift (and finds none when there is none), and the reads are zero filled.
-- Runs after the other SQL tests on the same database (see run.sh). The first failed expectation aborts the run.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

-- One metric of one scope on one day (0 when there is no row).
CREATE FUNCTION pg_temp.m(p_scope text, p_day date, p_metric text) RETURNS bigint LANGUAGE sql AS $$
  SELECT COALESCE((SELECT (to_jsonb(a)->>p_metric)::bigint FROM analytics_daily a WHERE scope = p_scope AND period_start = p_day), 0)
$$;

-- Prices one order the way the API does and pays it at p_paid.
CREATE FUNCTION pg_temp.pay(p_buyer uuid, p_seller uuid, p_product uuid, p_qty integer, p_ref text, p_paid timestamptz,
                            p_fee bigint, p_delivery bigint, p_waived bigint, p_tier uuid) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  s bigint := 100000::bigint * p_qty;
  d bigint := 0;
  total bigint;
BEGIN
  IF p_tier IS NOT NULL THEN d := round(s::numeric * (SELECT percent_bps FROM discount_tiers WHERE id = p_tier) / 10000)::bigint; END IF;
  total := s - d + p_fee + p_delivery;
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (p_buyer, p_product, p_qty);
  PERFORM checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', d, 'buyerFeeKobo', p_fee, 'deliveryKobo', p_delivery, 'deliveryWaivedKobo', p_waived,
      'totalKobo', total, 'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', s, 'deliveryFeeKobo', p_delivery))),
    p_ref, '1 Road', 'Lagos', '+2348000000001', p_tier);
  PERFORM payment_apply_outcome(p_ref, 'success', total, 'NGN', p_paid);
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000ea01';
  buyer uuid := '00000000-0000-0000-0000-00000000ea02';
  s1 uuid := '00000000-0000-0000-0000-00000000ea03';
  s2 uuid := '00000000-0000-0000-0000-00000000ea04';
  today date := lagos_day(now());
  d2 date := lagos_day(now() - interval '2 days');
  m date := date_trunc('month', lagos_day(now()))::date;
  p1 uuid; p1b uuid; p2 uuid; tier uuid; bank uuid; wd uuid; sub uuid;
  base jsonb;
  b_signups bigint; b_wsignups bigint; b_drugs bigint; b_orders bigint; b_sales bigint; b_paid bigint; b_pays bigint;
  b_bfees bigint; b_dfees bigint; b_waived bigint; b_disc bigint; b_coins bigint; b_wfees bigint; b_wd bigint;
  r jsonb; series jsonb; pt jsonb; n integer;
BEGIN
  ------------------------------------------------------------------ baselines (the database is shared with other tests)
  b_signups := pg_temp.m('platform', today, 'signups');       b_wsignups := pg_temp.m('platform', today, 'wholesaler_signups');
  b_drugs := pg_temp.m('platform', today, 'drugs_uploaded'); b_orders := pg_temp.m('platform', today, 'orders');
  b_sales := pg_temp.m('platform', today, 'sales_kobo');      b_paid := pg_temp.m('platform', today, 'paid_kobo');
  b_pays := pg_temp.m('platform', today, 'payments');         b_bfees := pg_temp.m('platform', today, 'buyer_fees_kobo');
  b_dfees := pg_temp.m('platform', today, 'delivery_fees_kobo'); b_waived := pg_temp.m('platform', today, 'delivery_waived_kobo');
  b_disc := pg_temp.m('platform', today, 'discount_kobo');    b_coins := pg_temp.m('platform', today, 'coins_redeemed');
  b_wfees := pg_temp.m('platform', today, 'withdrawal_fees_kobo'); b_wd := pg_temp.m('platform', today, 'withdrawn_kobo');

  ------------------------------------------------------------------ signups
  INSERT INTO auth.users (id, email) VALUES (admin,'aadmin@a.ng'),(buyer,'abuyer@a.ng'),(s1,'as1@a.ng'),(s2,'as2@a.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'aadmin@a.ng','Admin','+2340000000000','admin','super_admin','verified');
  ASSERT pg_temp.m('platform', today, 'signups') = b_signups AND pg_temp.m('platform', today, 'wholesaler_signups') = b_wsignups, 'an admin is not a signup';
  PERFORM register_account(buyer,'abuyer@a.ng','Buyer A','+2348000000201','customer','pcn','PCN-AN1');
  PERFORM register_account(s1,'as1@a.ng','Seller A1','+2348000000202','wholesaler','cac','CAC-AN1','Seller A1 Ltd','seller-a1','Lagos');
  PERFORM register_account(s2,'as2@a.ng','Seller A2','+2348000000203','wholesaler','cac','CAC-AN2','Seller A2 Ltd','seller-a2','Lagos');
  ASSERT pg_temp.m('platform', today, 'signups') = b_signups + 1, 'one buyer signed up';
  ASSERT pg_temp.m('platform', today, 'wholesaler_signups') = b_wsignups + 2, 'two wholesalers signed up';
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (buyer, s1, s2) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  ------------------------------------------------------------------ drugs
  p1  := product_create(s1, jsonb_build_object('name','AN Tabs','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  p1b := product_create(s1, jsonb_build_object('name','AN Caps','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',false,'status','draft'), ARRAY[]::text[]);
  p2  := product_create(s2, jsonb_build_object('name','AN Syrup','price_kobo',100000,'stock',1000,'expiry_date',(current_date + 400)::text,'drug_class','otc','eligible_for_points',false,'status','active'), ARRAY[]::text[]);
  ASSERT pg_temp.m(s1::text, today, 'drugs_uploaded') = 2 AND pg_temp.m(s2::text, today, 'drugs_uploaded') = 1, 'drugs counted per wholesaler, drafts included';
  ASSERT pg_temp.m('platform', today, 'drugs_uploaded') = b_drugs + 3, 'and across the platform';

  ------------------------------------------------------------------ money
  base := jsonb_build_object('buyer_fee_bps', 150, 'buyer_fee_flat_kobo', 0, 'withdrawal_fee_bps', 100, 'withdrawal_fee_flat_kobo', 5000,
    'delivery_fee_kobo', 50000, 'hold_hours', 24, 'coins_per_naira', 1, 'reserved_slugs', jsonb_build_array('www'), 'free_delivery_coins', 100);
  PERFORM settings_publish(admin, (SELECT max(version) + 1 FROM platform_settings), base, '{}'::jsonb);

  -- A plain sale today: 300000 of items, 4500 service fee, 50000 delivery.
  PERFORM pg_temp.pay(buyer, s1, p1, 3, 'ezm-1764300000001-ANA', now(), 4500, 50000, 0, NULL);
  ASSERT pg_temp.m(s1::text, today, 'orders') = 1 AND pg_temp.m(s1::text, today, 'sales_kobo') = 300000 AND pg_temp.m(s1::text, today, 'accrued_kobo') = 300000, 'the seller sees the sale';
  ASSERT pg_temp.m('platform', today, 'orders') = b_orders + 1 AND pg_temp.m('platform', today, 'sales_kobo') = b_sales + 300000, 'the platform sees the sale';
  ASSERT pg_temp.m('platform', today, 'buyer_fees_kobo') = b_bfees + 4500 AND pg_temp.m('platform', today, 'delivery_fees_kobo') = b_dfees + 50000, 'fees are counted';
  ASSERT pg_temp.m('platform', today, 'paid_kobo') = b_paid + 354500 AND pg_temp.m('platform', today, 'payments') = b_pays + 1, 'money in is counted';
  ASSERT pg_temp.m(s1::text, today, 'buyer_fees_kobo') = 0, 'platform fees never show on a seller';

  -- An unpaid checkout counts for nothing.
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, p1, 1);
  PERFORM checkout_create(buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', 100000, 'discountKobo', 0, 'buyerFeeKobo', 1500, 'deliveryKobo', 50000, 'totalKobo', 151500,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', s1, 'subtotalKobo', 100000, 'deliveryFeeKobo', 50000))),
    'ezm-1764300000002-ANB', '1 Road', 'Lagos', '+2348000000001');
  PERFORM payment_apply_outcome('ezm-1764300000002-ANB', 'failed');
  ASSERT pg_temp.m(s1::text, today, 'orders') = 1 AND pg_temp.m('platform', today, 'payments') = b_pays + 1, 'a failed payment is not counted';

  -- A sale with a loyalty discount and free delivery.
  tier := tier_create(admin, 500, 7777, '{}'::jsonb);
  INSERT INTO loyalty_ledger (user_id, type, coins, reason) VALUES (buyer, 'earn', 8000, 'seed');
  PERFORM pg_temp.pay(buyer, s1, p1, 2, 'ezm-1764300000003-ANC', now(), 3000, 0, 50000, tier);
  ASSERT pg_temp.m('platform', today, 'discount_kobo') = b_disc + 10000 AND pg_temp.m('platform', today, 'coins_redeemed') = b_coins + 7777, 'discounts and coins are counted';
  ASSERT pg_temp.m('platform', today, 'delivery_waived_kobo') = b_waived + 50000 AND pg_temp.m('platform', today, 'delivery_fees_kobo') = b_dfees + 50000, 'free delivery is counted apart from delivery paid';
  ASSERT pg_temp.m(s1::text, today, 'sales_kobo') = 500000, 'the seller is credited the items in full, discount or not';

  -- A sale from two days ago for the other seller lands on that day, then withdrawing it.
  PERFORM pg_temp.pay(buyer, s2, p2, 2, 'ezm-1764300000004-AND', now() - interval '2 days', 0, 0, 50000, NULL);
  ASSERT pg_temp.m(s2::text, d2, 'sales_kobo') = 200000 AND pg_temp.m(s2::text, today, 'sales_kobo') = 0, 'a sale belongs to the day it was paid';
  PERFORM payments_release_holds(500);
  INSERT INTO bank_accounts (wholesaler_id, bank_code, bank_name, account_number, account_name, recipient_code)
  VALUES (s2, '058', 'GTBank', '0123456789', 'SELLER A2 LTD', 'RCP_a2') RETURNING id INTO bank;
  wd := withdrawal_create(s2, d2, bank, 'ezw-1764300000000-ana', 200000, 7000, 10000);
  ASSERT pg_temp.m(s2::text, today, 'withdrawn_kobo') = 200000 AND pg_temp.m('platform', today, 'withdrawn_kobo') = b_wd + 200000, 'a withdrawal counts the day it is made';
  ASSERT pg_temp.m('platform', today, 'withdrawal_fees_kobo') = b_wfees + 7000, 'and its fee';
  ASSERT pg_temp.m(s2::text, today, 'withdrawal_fees_kobo') = 0, 'withdrawal fees are the platform''s';
  PERFORM withdrawal_apply_outcome('ezw-1764300000000-ana', 'failed', NULL, 'bank said no');
  ASSERT pg_temp.m(s2::text, today, 'withdrawn_kobo') = 0 AND pg_temp.m('platform', today, 'withdrawn_kobo') = b_wd, 'a failed transfer gives the amount back';
  ASSERT pg_temp.m('platform', today, 'withdrawal_fees_kobo') = b_wfees, 'and the fee';

  ------------------------------------------------------------------ monthly and yearly rows agree with the days
  ASSERT (SELECT sales_kobo FROM analytics_monthly WHERE scope = s1::text AND period_start = m) = 500000, 'the month';
  ASSERT (SELECT sales_kobo FROM analytics_yearly WHERE scope = s1::text AND period_start = date_trunc('year', today)::date) = 500000, 'the year';
  ASSERT (SELECT sales_kobo FROM analytics_monthly WHERE scope = s2::text AND period_start = date_trunc('month', d2)::date) = 200000, 'the month of the earlier day';

  ------------------------------------------------------------------ the rollups and the source tables agree: nothing to fix
  r := analytics_reconcile(DATE '2020-01-01', today);
  ASSERT r = '{"daily":0,"monthly":0,"yearly":0}'::jsonb, 'triggers and the recompute agree on every event: ' || r::text;

  ------------------------------------------------------------------ drift is found and fixed
  UPDATE analytics_daily   SET sales_kobo = sales_kobo + 999, orders = orders + 4 WHERE scope = s1::text AND period_start = today;
  UPDATE analytics_monthly SET drugs_uploaded = drugs_uploaded + 7 WHERE scope = s1::text AND period_start = m;
  UPDATE analytics_yearly  SET payments = payments + 3 WHERE scope = 'platform' AND period_start = date_trunc('year', today)::date;
  DELETE FROM analytics_daily WHERE scope = s2::text AND period_start = d2;
  r := analytics_reconcile(today, today);
  ASSERT (r->>'daily')::int >= 1, 'the drifted day was found: ' || r::text;
  ASSERT pg_temp.m(s1::text, today, 'sales_kobo') = 500000 AND pg_temp.m(s1::text, today, 'orders') = 2, 'and fixed';
  ASSERT (SELECT drugs_uploaded FROM analytics_monthly WHERE scope = s1::text AND period_start = m) = 2, 'a month that drifted on its own is fixed from its days';
  ASSERT (SELECT payments FROM analytics_yearly WHERE scope = 'platform' AND period_start = date_trunc('year', today)::date) = (SELECT sum(payments) FROM analytics_daily WHERE scope = 'platform' AND period_start >= date_trunc('year', today)::date),
    'a year that drifted on its own is fixed from its days';
  ASSERT pg_temp.m(s2::text, d2, 'sales_kobo') = 0, 'a day outside the range is left alone';
  r := analytics_reconcile(d2, today);
  ASSERT pg_temp.m(s2::text, d2, 'sales_kobo') = 200000, 'a deleted day comes back when its range is reconciled';
  ASSERT (SELECT sales_kobo FROM analytics_monthly WHERE scope = s2::text AND period_start = date_trunc('month', d2)::date) = 200000, 'and its month is still right';
  ASSERT analytics_reconcile(DATE '2020-01-01', today) = '{"daily":0,"monthly":0,"yearly":0}'::jsonb, 'a second run finds nothing';

  ------------------------------------------------------------------ reads
  series := analytics_series(s1::text, 'day', today - 6, today);
  ASSERT jsonb_array_length(series) = 7, 'seven days';
  ASSERT series->0->>'period' = (today - 6)::text AND series->6->>'period' = today::text, 'oldest first, as YYYY-MM-DD';
  ASSERT (series->6->>'sales_kobo')::bigint = 500000 AND (series->6->>'orders')::int = 2, 'today carries the sales';
  ASSERT (series->0->>'sales_kobo')::bigint = 0 AND (series->0->>'drugs_uploaded')::int = 0, 'quiet days are zero filled' ;
  ASSERT series->0 ? 'delivery_waived_kobo', 'every metric is present';
  series := analytics_series(s1::text, 'month', (date_trunc('month', today) - interval '5 months')::date, m);
  ASSERT jsonb_array_length(series) = 6 AND (series->5->>'sales_kobo')::bigint = 500000 AND (series->0->>'sales_kobo')::bigint = 0, 'six months, newest last';
  pt := analytics_point(s1::text, 'day', today);
  ASSERT (pt->>'sales_kobo')::bigint = 500000, 'a single day';
  pt := analytics_point(s1::text, 'month', (date_trunc('month', today) - interval '2 months')::date);
  ASSERT (pt->>'sales_kobo')::bigint = 0 AND pt->>'period' = to_char(date_trunc('month', today) - interval '2 months', 'YYYY-MM-DD'), 'an empty month is zeros, not null';
  ASSERT analytics_series('00000000-0000-0000-0000-0000000000aa', 'day', today - 2, today) -> 0 ->> 'orders' = '0', 'a scope with no rows is all zeros';
  ASSERT analytics_series(s1::text, 'day', today, today - 1) = '[]'::jsonb, 'an inverted range is empty';
  PERFORM pg_temp.expect_error(format($q$SELECT analytics_series(%L, 'day', %L, %L)$q$, s1::text, today - 800, today), 'range_too_long');
  PERFORM pg_temp.expect_error(format($q$SELECT analytics_series(%L, 'week', %L, %L)$q$, s1::text, today - 2, today), 'unknown grain week');

  ------------------------------------------------------------------ guards
  BEGIN
    INSERT INTO analytics_daily (scope, period_start) VALUES ('not-a-scope', today);
    RAISE EXCEPTION 'a bad scope was accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  ASSERT (SELECT relrowsecurity FROM pg_class WHERE relname = 'analytics_daily'), 'row level security is on';
  RAISE NOTICE 'all analytics expectations held';
END $$;
