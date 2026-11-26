-- Behaviour tests for Phase 6: loyalty policy (drug flag, category override), branding columns, wholesaler overview.
-- Runs after the other SQL tests on the same database (see run.sh). The first failed expectation aborts the run.

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000bb01';
  buyer uuid := '00000000-0000-0000-0000-00000000bb02';
  seller uuid := '00000000-0000-0000-0000-00000000bb04';
  catOn uuid; catOff uuid; catPer uuid;
  pDefault uuid; pFlagged uuid; pInOn uuid; pInOff uuid;
  sub uuid; pay uuid; j jsonb; v_eff boolean;
BEGIN
  ------------------------------------------------------------------ setup
  INSERT INTO auth.users (id, email) VALUES (admin,'sadmin@s.ng'),(buyer,'sbuyer@s.ng'),(seller,'sseller@s.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'sadmin@s.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(buyer,'sbuyer@s.ng','Buyer S','+2348000000021','customer','pcn','PCN-SF1');
  PERFORM register_account(seller,'sseller@s.ng','Seller S','+2348000000023','wholesaler','cac','CAC-SF1','Seller S Ltd','seller-s','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (buyer, seller) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  catPer := category_create(admin, 'Per drug cat', 'per-drug-cat', 90, '{}'::jsonb);
  catOn  := category_create(admin, 'Always on cat', 'always-on-cat', 91, '{}'::jsonb);
  catOff := category_create(admin, 'Always off cat', 'always-off-cat', 92, '{}'::jsonb);
  ASSERT (SELECT loyalty_policy FROM categories WHERE id = catPer) = 'per_drug', 'a new category follows each drug by default';

  ------------------------------------------------------------------ every drug starts off
  pDefault := product_create(seller, jsonb_build_object('name','Plain','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','status','active','category_id',catPer), ARRAY[]::text[]);
  ASSERT (SELECT eligible_for_points FROM products WHERE id = pDefault) = false, 'a drug created without the key is off';
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pDefault) = false, 'and it shows as off';

  ------------------------------------------------------------------ the drug flag counts only in a per_drug category
  PERFORM product_set_loyalty(admin, pDefault, true, jsonb_build_object('eligible', true));
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pDefault) = true, 'admin turned the drug on';
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'product.loyalty' AND target_id = pDefault::text) = 1, 'the toggle is audited';
  PERFORM pg_temp.expect_error(format($q$SELECT product_set_loyalty(%L, gen_random_uuid(), true, '{}')$q$, admin), 'not_found');

  pInOn := product_create(seller, jsonb_build_object('name','In on cat','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','status','active','category_id',catOn,'eligible_for_points',false), ARRAY[]::text[]);
  pInOff := product_create(seller, jsonb_build_object('name','In off cat','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','status','active','category_id',catOff,'eligible_for_points',true), ARRAY[]::text[]);
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pInOn) = false, 'per_drug: the drug is off, so it is off';

  PERFORM category_set_loyalty(admin, catOn, 'always_on', jsonb_build_object('policy', 'always_on'));
  PERFORM category_set_loyalty(admin, catOff, 'always_off', jsonb_build_object('policy', 'always_off'));
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pInOn) = true, 'always_on wins over an off drug';
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pInOff) = false, 'always_off wins over an on drug';
  ASSERT (SELECT loyalty_flag FROM admin_products_v WHERE id = pInOff) = true, 'the admin list still shows the drug own flag';
  ASSERT (SELECT loyalty_effective FROM admin_products_v WHERE id = pInOff) = false, 'and the effective value';
  ASSERT (SELECT product_count FROM admin_categories_v WHERE id = catOn) = 1, 'category counts its drugs';
  ASSERT (SELECT count(*) FROM admin_audit_log WHERE action = 'category.loyalty') = 2, 'category policy changes are audited';
  PERFORM pg_temp.expect_error(format($q$SELECT category_set_loyalty(%L, %L, 'sometimes', '{}')$q$, admin, catOn), 'bad_policy');
  PERFORM pg_temp.expect_error(format($q$SELECT category_set_loyalty(%L, gen_random_uuid(), 'always_on', '{}')$q$, admin), 'not_found');

  -- A drug without a category follows its own flag.
  UPDATE products SET category_id = NULL WHERE id = pInOff;
  ASSERT (SELECT eligible_for_points FROM product_listing_v WHERE id = pInOff) = true, 'no category: own flag';
  UPDATE products SET category_id = catOff WHERE id = pInOff;

  ------------------------------------------------------------------ checkout copies the effective value
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (buyer, pInOn, 2), (buyer, pInOff, 1);
  ASSERT (SELECT eligible_for_points FROM cart_lines_v WHERE user_id = buyer AND product_id = pInOn) = true, 'cart sees the category override';
  ASSERT (SELECT eligible_for_points FROM cart_lines_v WHERE user_id = buyer AND product_id = pInOff) = false, 'cart sees the category block';

  pay := checkout_create(buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', 300000, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'totalKobo', 300000,
      'orders', jsonb_build_array(jsonb_build_object('wholesalerId', seller, 'subtotalKobo', 300000, 'deliveryFeeKobo', 0))),
    'sf-ref-1', '1 Road', 'Lagos', '+2348000000021');
  ASSERT (SELECT bool_and(eligible_for_points) FROM order_items WHERE name = 'In on cat'), 'the order item kept eligible = true';
  ASSERT (SELECT NOT bool_or(eligible_for_points) FROM order_items WHERE name = 'In off cat'), 'the order item kept eligible = false';

  -- Changing the policy later never rewrites a placed order.
  PERFORM category_set_loyalty(admin, catOn, 'always_off', '{}'::jsonb);
  ASSERT (SELECT bool_and(eligible_for_points) FROM order_items WHERE name = 'In on cat'), 'placed orders are not rewritten';
  PERFORM category_set_loyalty(admin, catOn, 'always_on', '{}'::jsonb);

  ------------------------------------------------------------------ wholesaler overview
  j := wholesaler_overview(seller, 7);
  ASSERT (j->'sales'->>'periodKobo')::bigint = 0, 'unpaid checkouts are not sales';
  ASSERT jsonb_array_length(j->'sales'->'series') = 7, 'one point per day in the window';
  ASSERT (j->'orders'->>'toDispatch')::int = 0, 'nothing to dispatch before payment';

  PERFORM payment_apply_outcome('sf-ref-1', 'success', 300000, 'NGN');
  j := wholesaler_overview(seller, 7);
  ASSERT (j->'sales'->>'periodKobo')::bigint = 300000, 'a paid order is a sale: ' || (j->'sales')::text;
  ASSERT (j->'sales'->>'allTimeKobo')::bigint = 300000, 'all time total';
  ASSERT (j->'sales'->>'previousKobo')::bigint = 0, 'nothing in the window before';
  ASSERT ((j->'sales'->'series'->6)->>'salesKobo')::bigint = 300000, 'the sale lands on today';
  ASSERT (j->'orders'->>'toDispatch')::int = 1, 'one order to dispatch';
  ASSERT (j->'topProducts'->0->>'name') IS NOT NULL AND (j->'topProducts'->0->>'units')::int >= 1, 'top products listed';
  ASSERT (j->'products'->>'active')::int = 3, 'three live drugs: ' || (j->'products')::text;
  ASSERT (j->'products'->>'draft')::int = 0, 'no drafts';
  ASSERT jsonb_array_length(wholesaler_overview(seller, 365)->'sales'->'series') = 365, 'a year window';

  ------------------------------------------------------------------ branding
  UPDATE wholesaler_profiles SET logo_key = 'stores/x/logo.png', cover_key = 'stores/x/cover.jpg' WHERE user_id = seller;
  ASSERT (SELECT logo_key FROM store_public_v WHERE slug = 'seller-s') = 'stores/x/logo.png', 'storefront view exposes the logo';
  ASSERT (SELECT store_logo_key FROM product_listing_v WHERE id = pDefault) = 'stores/x/logo.png', 'product listing carries the store logo';

  ------------------------------------------------------------------ access
  ASSERT NOT has_function_privilege('anon', 'wholesaler_overview(uuid,integer)', 'EXECUTE'), 'anon cannot read an overview';
  ASSERT NOT has_function_privilege('authenticated', 'product_set_loyalty(uuid,uuid,boolean,jsonb)', 'EXECUTE'), 'signed-in users cannot flip loyalty';
  ASSERT has_function_privilege('service_role', 'category_set_loyalty(uuid,uuid,text,jsonb)', 'EXECUTE'), 'the API can';
  ASSERT NOT has_table_privilege('anon', 'admin_products_v', 'SELECT'), 'anon cannot read the admin list';

  RAISE NOTICE 'all storefront expectations held';
END $$;
