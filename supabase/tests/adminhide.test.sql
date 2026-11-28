-- Behaviour tests for hiding a drug and for the per-drug stats. A hidden drug leaves the public listing, the product page and
-- the cart rules, but stays with its seller. Stats count paid orders only, once per buyer, per Lagos day, month and year.
-- Runs after the other SQL tests on the same database (see run.sh). The first failed expectation aborts the run.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

-- Prices one order of 100000 kobo a unit the way the API does. Pays it at now() when p_pay is true.
CREATE FUNCTION pg_temp.buy(p_buyer uuid, p_seller uuid, p_product uuid, p_qty integer, p_ref text, p_pay boolean) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE s bigint := 100000::bigint * p_qty;
BEGIN
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (p_buyer, p_product, p_qty);
  PERFORM checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'deliveryWaivedKobo', 0,
      'totalKobo', s, 'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', s, 'deliveryFeeKobo', 0))),
    p_ref, '1 Road', 'Lagos', '+2348000000001', NULL);
  IF p_pay THEN PERFORM payment_apply_outcome(p_ref, 'success', s, 'NGN', now()); END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000fa01';
  b1 uuid := '00000000-0000-0000-0000-00000000fa02';
  b2 uuid := '00000000-0000-0000-0000-00000000fa03';
  seller uuid := '00000000-0000-0000-0000-00000000fa04';
  sub uuid; p uuid; other uuid; j jsonb; today date := lagos_day(now()); n integer;
BEGIN
  ------------------------------------------------------------------ setup
  INSERT INTO auth.users (id, email) VALUES (admin,'hadmin@h.ng'),(b1,'hb1@h.ng'),(b2,'hb2@h.ng'),(seller,'hseller@h.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'hadmin@h.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(b1,'hb1@h.ng','Buyer One','+2348000000061','customer','pcn','PCN-H1');
  PERFORM register_account(b2,'hb2@h.ng','Buyer Two','+2348000000062','customer','pcn','PCN-H2');
  PERFORM register_account(seller,'hseller@h.ng','Seller H','+2348000000063','wholesaler','cac','CAC-H1','Seller H Ltd','seller-h','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (b1, b2, seller) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  p := product_create(seller, jsonb_build_object('name','Hide Me','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  other := product_create(seller, jsonb_build_object('name','Other Drug','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);

  ------------------------------------------------------------------ stats before any sale
  j := admin_product_stats(p);
  ASSERT (j->'totals'->>'buyers')::int = 0 AND (j->'totals'->>'revenueKobo')::bigint = 0, 'no sales, no buyers';
  ASSERT jsonb_array_length(j->'daily') = 30 AND jsonb_array_length(j->'monthly') = 12 AND jsonb_array_length(j->'yearly') = 5, 'every period is zero filled';

  ------------------------------------------------------------------ stats after sales
  PERFORM pg_temp.buy(b1, seller, p, 2, 'ezm-h-1', true);
  PERFORM pg_temp.buy(b1, seller, p, 2, 'ezm-h-2', true);
  PERFORM pg_temp.buy(b2, seller, p, 1, 'ezm-h-3', true);
  PERFORM pg_temp.buy(b2, seller, p, 4, 'ezm-h-4', false);   -- never paid, so it must not count
  PERFORM pg_temp.buy(b2, seller, other, 3, 'ezm-h-5', true); -- another drug, so it must not count

  j := admin_product_stats(p);
  ASSERT (j->'totals'->>'buyers')::int = 2, 'two different people bought it';
  ASSERT (j->'totals'->>'orders')::int = 3, 'three paid orders';
  ASSERT (j->'totals'->>'units')::int = 5, 'five units';
  ASSERT (j->'totals'->>'revenueKobo')::bigint = 500000, 'the line totals of this drug only';
  ASSERT (j->'daily'->-1->>'day') = to_char(today, 'YYYY-MM-DD'), 'the last day is today (Lagos)';
  ASSERT (j->'daily'->-1->>'buyers')::int = 2 AND (j->'daily'->-1->>'revenueKobo')::bigint = 500000, 'today carries the sales, buyers counted once';
  ASSERT (j->'daily'->0->>'revenueKobo')::bigint = 0, 'older days are zero';
  ASSERT (j->'monthly'->-1->>'month') = to_char(today, 'YYYY-MM') AND (j->'monthly'->-1->>'revenueKobo')::bigint = 500000, 'this month carries the sales';
  ASSERT (j->'yearly'->-1->>'year')::int = extract(year FROM today)::int AND (j->'yearly'->-1->>'revenueKobo')::bigint = 500000, 'this year carries the sales';
  ASSERT (j->'yearly'->-1->>'buyers')::int = 2, 'two buyers this year';

  ------------------------------------------------------------------ hiding
  ASSERT (SELECT is_public FROM product_listing_v WHERE id = p), 'visible to start with';
  ASSERT (SELECT NOT admin_hidden FROM admin_products_v WHERE id = p), 'not hidden to start with';
  PERFORM product_set_hidden(admin, p, true, '{"reason":"test"}');
  ASSERT NOT (SELECT is_public FROM product_listing_v WHERE id = p), 'hidden drugs are not public';
  ASSERT (SELECT admin_hidden FROM product_listing_v WHERE id = p), 'the seller view still has the drug and says why';
  ASSERT (SELECT admin_hidden FROM admin_products_v WHERE id = p), 'admins see it as hidden';
  ASSERT (SELECT status FROM products WHERE id = p) = 'active', 'hiding does not change the seller status';
  SELECT (catalog_search('Hide Me', NULL, NULL, 'recent', 10, 0)->>'total')::int INTO n;
  ASSERT n = 0, 'search does not find a hidden drug';
  ASSERT (SELECT count(*) FROM store_public_v WHERE slug = 'seller-h' AND product_count = 1) = 1, 'the store counts only the drug that is still public';
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (b1, p, 1);
  ASSERT NOT (SELECT purchasable FROM cart_lines_v WHERE user_id = b1 AND product_id = p), 'a hidden drug cannot be bought from a cart';
  ASSERT (SELECT count(*) FROM admin_audit_v WHERE action = 'product.hide' AND target_id = p::text) = 1, 'hiding is audited';
  ASSERT (admin_product_stats(p)->'totals'->>'orders')::int = 3, 'stats still work for a hidden drug';

  PERFORM product_set_hidden(admin, p, false, '{}');
  ASSERT (SELECT is_public FROM product_listing_v WHERE id = p), 'showing it again makes it public';
  ASSERT (SELECT purchasable FROM cart_lines_v WHERE user_id = b1 AND product_id = p), 'and buyable';
  ASSERT (SELECT count(*) FROM admin_audit_v WHERE action = 'product.unhide' AND target_id = p::text) = 1, 'showing is audited';

  PERFORM pg_temp.expect_error(format($q$SELECT product_set_hidden(%L, gen_random_uuid(), true, '{}')$q$, admin), 'not_found');
  ASSERT NOT has_function_privilege('authenticated', 'product_set_hidden(uuid, uuid, boolean, jsonb)', 'EXECUTE'), 'browser roles cannot hide drugs';
  ASSERT NOT has_function_privilege('anon', 'admin_product_stats(uuid, integer, integer)', 'EXECUTE'), 'browser roles cannot read stats';

  RAISE NOTICE 'adminhide tests passed';
END $$;
