-- Behaviour tests for cart item notes, the seller's filtered order list and the individual or business choice.
-- Runs after the other SQL tests on the same database (see run.sh).

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

-- Puts one line in the buyer's cart (with an optional note), checks out and optionally pays.
CREATE FUNCTION pg_temp.buy(p_buyer uuid, p_seller uuid, p_product uuid, p_qty integer, p_ref text, p_pay boolean, p_note text, p_city text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE s bigint := 100000::bigint * p_qty;
BEGIN
  INSERT INTO cart_items (user_id, product_id, quantity, note) VALUES (p_buyer, p_product, p_qty, p_note);
  PERFORM checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'deliveryWaivedKobo', 0,
      'totalKobo', s, 'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', s, 'deliveryFeeKobo', 0))),
    p_ref, '1 Road', p_city, '+2348000000001', NULL);
  IF p_pay THEN PERFORM payment_apply_outcome(p_ref, 'success', s, 'NGN', now()); END IF;
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000fd01';
  b1 uuid := '00000000-0000-0000-0000-00000000fd02';
  b2 uuid := '00000000-0000-0000-0000-00000000fd03';
  seller uuid := '00000000-0000-0000-0000-00000000fd04';
  rival uuid := '00000000-0000-0000-0000-00000000fd05';
  sub uuid; p uuid; q uuid; rp uuid; j jsonb; o uuid; today date := lagos_day(now()); i integer;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'onadmin@on.ng'),(b1,'onb1@on.ng'),(b2,'onb2@on.ng'),(seller,'onseller@on.ng'),(rival,'onrival@on.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'onadmin@on.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(b1,'onb1@on.ng','Ada Buyer','+2348000000091','customer','pcn','PCN-N1');
  PERFORM register_account(b2,'onb2@on.ng','Bola Buyer','+2348000000092','customer','pcn','PCN-N2');
  PERFORM register_account(seller,'onseller@on.ng','Seller N','+2348000000093','wholesaler','cac','CAC-N1','Seller N Ltd','seller-n','Lagos');
  PERFORM register_account(rival,'onrival@on.ng','Rival N','+2348000000094','wholesaler','cac','CAC-N2','Rival N Ltd','rival-n','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (b1, b2, seller, rival) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  p := product_create(seller, jsonb_build_object('name','Cough Drug','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  q := product_create(seller, jsonb_build_object('name','Malaria Tabs','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  rp := product_create(rival, jsonb_build_object('name','Rival Drug','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);

  ------------------------------------------------------------------ notes
  PERFORM pg_temp.expect_error(format($q$INSERT INTO cart_items (user_id, product_id, quantity, note) VALUES (%L, %L, 1, %L)$q$, b1, p, repeat('x', 301)), 'new row for relation "cart_items" violates check constraint "cart_items_note_check"');
  PERFORM pg_temp.expect_error(format($q$INSERT INTO cart_items (user_id, product_id, quantity, note) VALUES (%L, %L, 1, '')$q$, b1, p), 'new row for relation "cart_items" violates check constraint "cart_items_note_check"');

  PERFORM pg_temp.buy(b1, seller, p, 2, 'ezm-on-1', true, 'Call before you deliver', 'Kano');
  ASSERT (SELECT note FROM order_items WHERE order_id IN (SELECT id FROM orders WHERE buyer_id = b1)) = 'Call before you deliver', 'the note is copied onto the order item';
  ASSERT (SELECT count(*) FROM cart_items WHERE user_id = b1) = 0, 'the cart is emptied';
  j := (SELECT to_jsonb(d) FROM order_details_v d WHERE d.buyer_id = b1);
  ASSERT j->'items'->0->>'note' = 'Call before you deliver', 'the order view carries the note';

  PERFORM pg_temp.buy(b1, seller, q, 1, 'ezm-on-2', true, NULL, 'Kano');
  ASSERT (SELECT note FROM order_items WHERE product_id = q) IS NULL, 'no note stays no note';
  ASSERT (SELECT to_jsonb(d)->'items'->0->'note' FROM order_details_v d WHERE d.ref = 'ezm-on-2') = 'null'::jsonb, 'and the view says null';

  -- editing the cart later does not touch an order that was already made
  INSERT INTO cart_items (user_id, product_id, quantity, note) VALUES (b1, p, 1, 'A different note');
  ASSERT (SELECT note FROM order_items WHERE order_id IN (SELECT id FROM orders WHERE buyer_id = b1 AND subtotal_kobo = 200000)) = 'Call before you deliver', 'a later cart change leaves the order alone';
  DELETE FROM cart_items WHERE user_id = b1;

  ------------------------------------------------------------------ the seller's order list
  PERFORM pg_temp.buy(b2, seller, p, 3, 'ezm-on-3', true, 'Prefer the later expiry', 'Lagos');
  PERFORM pg_temp.buy(b2, seller, q, 4, 'ezm-on-4', false, NULL, 'Lagos');   -- never paid: not an order the seller sees
  PERFORM pg_temp.buy(b2, rival, rp, 1, 'ezm-on-5', true, NULL, 'Lagos');    -- another seller's order

  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 3 AND jsonb_array_length(j->'rows') = 3, 'the seller has three paid orders';
  ASSERT (SELECT bool_and(r->>'wholesaler_id' = seller::text) FROM jsonb_array_elements(j->'rows') r), 'only their own orders';
  ASSERT j->'rows'->0->>'buyer_name' IS NOT NULL AND j->'rows'->0->'items'->0->>'name' IS NOT NULL, 'rows are whole order_details_v rows';

  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, NULL, 2, 0);
  ASSERT jsonb_array_length(j->'rows') = 2 AND (j->>'total')::int = 3, 'a page of two still reports all three';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, NULL, 2, 2);
  ASSERT jsonb_array_length(j->'rows') = 1, 'the next page has the last one';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, NULL, 2, 4);
  ASSERT jsonb_array_length(j->'rows') = 0 AND (j->>'total')::int = 3, 'past the end is empty';

  SELECT id INTO o FROM orders WHERE wholesaler_id = seller AND buyer_id = b2 AND status = 'paid';
  UPDATE orders SET status = 'dispatched' WHERE id = o;
  j := wholesaler_orders_page(seller, 'dispatched', NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 1 AND j->'rows'->0->>'buyer_name' = 'Bola Buyer', 'status filter';
  j := wholesaler_orders_page(seller, 'paid', NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 2, 'status filter, the other side';

  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, q, 20, 0);
  ASSERT (j->>'total')::int = 1 AND j->'rows'->0->'items'->0->>'name' = 'Malaria Tabs', 'product filter';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, 'ADA', NULL, 20, 0);
  ASSERT (j->>'total')::int = 2, 'search by buyer name, any case';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, 'ezm-on-3', NULL, 20, 0);
  ASSERT (j->>'total')::int = 1, 'search by reference';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, 'malaria', NULL, 20, 0);
  ASSERT (j->>'total')::int = 1, 'search by item name';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, 'kano', NULL, 20, 0);
  ASSERT (j->>'total')::int = 2, 'search by delivery city';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, '%', NULL, 20, 0);
  ASSERT (j->>'total')::int = 0, 'a % in the search is a character, not a wildcard';
  j := wholesaler_orders_page(seller, 'paid', NULL, NULL, 'kano', q, 20, 0);
  ASSERT (j->>'total')::int = 1, 'filters combine';
  j := wholesaler_orders_page(seller, NULL, today, today, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 3, 'today is inside today to today';
  j := wholesaler_orders_page(seller, NULL, today + 1, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 0, 'from tomorrow matches nothing';
  j := wholesaler_orders_page(seller, NULL, NULL, today - 1, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 0, 'up to yesterday matches nothing';
  j := wholesaler_orders_page(seller, NULL, NULL, NULL, NULL, NULL, 1000, 0);
  ASSERT jsonb_array_length(j->'rows') = 3, 'the limit is capped, never an error';

  PERFORM pg_temp.expect_error(format($q$SELECT wholesaler_orders_page(%L, NULL, NULL, NULL, NULL, %L, 20, 0)$q$, seller, rp), 'not_found');
  j := wholesaler_orders_page(rival, NULL, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 1, 'the rival sees only their own order';

  -- hasNote on the drug's order list
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (SELECT count(*) FROM jsonb_array_elements(j->'rows') r WHERE (r->>'hasNote')::boolean) = 2, 'both orders on this drug that had a note say so';
  j := wholesaler_product_orders(seller, q, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (SELECT count(*) FROM jsonb_array_elements(j->'rows') r WHERE (r->>'hasNote')::boolean) = 0, 'and the others do not';

  -- the product filter list
  j := wholesaler_ordered_products(seller);
  ASSERT jsonb_array_length(j) = 2 AND j->0->>'name' = 'Cough Drug' AND j->1->>'name' = 'Malaria Tabs', 'both drugs have paid orders, sorted by name';
  j := wholesaler_ordered_products(rival);
  ASSERT jsonb_array_length(j) = 1, 'only the rival''s own drug';
  PERFORM product_create(seller, jsonb_build_object('name','Never Ordered','price_kobo',100000,'stock',1,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  ASSERT jsonb_array_length(wholesaler_ordered_products(seller)) = 2, 'a drug with no paid order is not in the list';

  ASSERT NOT has_function_privilege('authenticated', 'wholesaler_orders_page(uuid, text, date, date, text, uuid, integer, integer)', 'EXECUTE'), 'browser roles cannot call it';
  ASSERT NOT has_function_privilege('authenticated', 'wholesaler_ordered_products(uuid)', 'EXECUTE'), 'nor this one';
  ASSERT has_function_privilege('service_role', 'checkout_create(uuid, integer, jsonb, text, text, text, text, uuid)', 'EXECUTE'), 'the API can still check out';

  ------------------------------------------------------------------ individual or business
  ASSERT (SELECT operating_as FROM wholesaler_profiles WHERE user_id = seller) IS NULL, 'nobody is guessed at';
  UPDATE wholesaler_profiles SET operating_as = 'business' WHERE user_id = seller;
  UPDATE wholesaler_profiles SET operating_as = 'individual' WHERE user_id = seller;
  PERFORM pg_temp.expect_error(format($q$UPDATE wholesaler_profiles SET operating_as = 'company' WHERE user_id = %L$q$, seller), 'new row for relation "wholesaler_profiles" violates check constraint "wholesaler_profiles_operating_as_check"');

  RAISE NOTICE 'ordernotes tests passed';
END $$;
