-- Behaviour tests for a wholesaler's orders on one drug: the filters, the totals, paging, the export cap and who may ask.
-- Runs after the other SQL tests on the same database (see run.sh).

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
END $$;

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
  admin uuid := '00000000-0000-0000-0000-00000000fc01';
  b1 uuid := '00000000-0000-0000-0000-00000000fc02';
  b2 uuid := '00000000-0000-0000-0000-00000000fc03';
  seller uuid := '00000000-0000-0000-0000-00000000fc04';
  rival uuid := '00000000-0000-0000-0000-00000000fc05';
  sub uuid; p uuid; other uuid; j jsonb; o3 uuid; today date := lagos_day(now());
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'poadmin@po.ng'),(b1,'pob1@po.ng'),(b2,'pob2@po.ng'),(seller,'poseller@po.ng'),(rival,'porival@po.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'poadmin@po.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(b1,'pob1@po.ng','Ada Buyer','+2348000000081','customer','pcn','PCN-P1');
  PERFORM register_account(b2,'pob2@po.ng','Bola Buyer','+2348000000082','customer','pcn','PCN-P2');
  PERFORM register_account(seller,'poseller@po.ng','Seller P','+2348000000083','wholesaler','cac','CAC-P1','Seller P Ltd','seller-p','Lagos');
  PERFORM register_account(rival,'porival@po.ng','Rival P','+2348000000084','wholesaler','cac','CAC-P2','Rival P Ltd','rival-p','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (b1, b2, seller, rival) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  p := product_create(seller, jsonb_build_object('name','Cough Drug','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  other := product_create(seller, jsonb_build_object('name','Other Drug','price_kobo',100000,'stock',100,'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);

  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 0 AND jsonb_array_length(j->'rows') = 0, 'no orders yet';

  PERFORM pg_temp.buy(b1, seller, p, 2, 'ezm-po-1', true);
  PERFORM pg_temp.buy(b1, seller, p, 1, 'ezm-po-2', true);
  PERFORM pg_temp.buy(b2, seller, p, 3, 'ezm-po-3', true);
  PERFORM pg_temp.buy(b2, seller, p, 4, 'ezm-po-4', false);   -- never paid: not an order the seller sees
  PERFORM pg_temp.buy(b2, seller, other, 5, 'ezm-po-5', true); -- another drug

  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 3 AND jsonb_array_length(j->'rows') = 3, 'three paid orders on this drug';
  ASSERT (j->'totals'->>'orders')::int = 3 AND (j->'totals'->>'units')::int = 6 AND (j->'totals'->>'revenueKobo')::bigint = 600000 AND (j->'totals'->>'buyers')::int = 2, 'totals cover this drug only';
  ASSERT (j->'rows'->0->>'ref') = 'ezm-po-3' OR (j->'rows'->0->>'ref') IN ('ezm-po-1','ezm-po-2'), 'rows carry the payment reference';

  -- paging keeps the totals of the whole filter
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, 1, 0);
  ASSERT jsonb_array_length(j->'rows') = 1 AND (j->>'total')::int = 3 AND (j->'totals'->>'units')::int = 6, 'a page of one still reports everything';
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, 1, 2);
  ASSERT jsonb_array_length(j->'rows') = 1, 'the last page has the last row';

  -- filters
  SELECT id INTO o3 FROM orders WHERE wholesaler_id = seller AND buyer_id = b2 AND status = 'paid' AND id IN (SELECT order_id FROM order_items WHERE product_id = p);
  UPDATE orders SET status = 'dispatched' WHERE id = o3;
  j := wholesaler_product_orders(seller, p, 'dispatched', NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 1 AND (j->'totals'->>'units')::int = 3, 'status filter';
  j := wholesaler_product_orders(seller, p, 'paid', NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 2, 'status filter, the other side';
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, 'bola', 20, 0);
  ASSERT (j->>'total')::int = 1 AND (j->'rows'->0->>'buyerName') = 'Bola Buyer', 'search by buyer name, any case';
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, 'EZM-PO-2', 20, 0);
  ASSERT (j->>'total')::int = 1, 'search by reference, any case';
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, '%', 20, 0);
  ASSERT (j->>'total')::int = 0, 'a % in the search is a character, not a wildcard';
  j := wholesaler_product_orders(seller, p, NULL, today, today, NULL, 20, 0);
  ASSERT (j->>'total')::int = 3, 'today is inside today to today';
  j := wholesaler_product_orders(seller, p, NULL, today + 1, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 0, 'from tomorrow matches nothing';
  j := wholesaler_product_orders(seller, p, NULL, NULL, today - 1, NULL, 20, 0);
  ASSERT (j->>'total')::int = 0, 'up to yesterday matches nothing';

  -- the export: no limit asked means up to 1000
  j := wholesaler_product_orders(seller, p, NULL, NULL, NULL, NULL, NULL, 0);
  ASSERT jsonb_array_length(j->'rows') = 3, 'no limit returns every match';

  -- who may ask
  PERFORM pg_temp.expect_error(format($q$SELECT wholesaler_product_orders(%L, %L, NULL, NULL, NULL, NULL, 20, 0)$q$, rival, p), 'not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT wholesaler_product_orders(%L, gen_random_uuid(), NULL, NULL, NULL, NULL, 20, 0)$q$, seller), 'not_found');
  ASSERT NOT has_function_privilege('authenticated', 'wholesaler_product_orders(uuid, uuid, text, date, date, text, integer, integer)', 'EXECUTE'), 'browser roles cannot call it';
  ASSERT (SELECT count(*) FROM pg_indexes WHERE indexname = 'orders_wholesaler_paid_idx') = 1, 'the waiting-orders index exists';

  RAISE NOTICE 'productorders tests passed';
END $$;
