-- Behaviour tests for inventory: cost price, the stock ledger, the price history, the cost snapshot on orders, the seller's
-- inventory list (totals, filters, sorting, paging) and the drawer's detail. Runs after the other SQL tests on the same
-- database (see run.sh).

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE EXCEPTION 'expected error "%" but statement succeeded: %', p_msg, p_sql;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM <> p_msg THEN RAISE EXCEPTION 'expected error "%" but got "%"', p_msg, SQLERRM; END IF;
  RAISE NOTICE 'inventory tests passed';
END $$;

-- One checkout of one drug at a given unit price. Paid or left unpaid.
CREATE FUNCTION pg_temp.buy(p_buyer uuid, p_seller uuid, p_product uuid, p_qty integer, p_unit bigint, p_ref text, p_pay boolean) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE s bigint := p_unit * p_qty;
BEGIN
  INSERT INTO cart_items (user_id, product_id, quantity) VALUES (p_buyer, p_product, p_qty);
  PERFORM checkout_create(p_buyer, (SELECT max(version) FROM platform_settings),
    jsonb_build_object('subtotalKobo', s, 'discountKobo', 0, 'buyerFeeKobo', 0, 'deliveryKobo', 0, 'deliveryWaivedKobo', 0,
      'totalKobo', s, 'orders', jsonb_build_array(jsonb_build_object('wholesalerId', p_seller, 'subtotalKobo', s, 'deliveryFeeKobo', 0))),
    p_ref, '1 Road', 'Lagos', '+2348000000001', NULL);
  IF p_pay THEN PERFORM payment_apply_outcome(p_ref, 'success', s, 'NGN', now()); END IF;
  RAISE NOTICE 'inventory tests passed';
END $$;

DO $$
DECLARE
  admin uuid := '00000000-0000-0000-0000-00000000fe01';
  b1 uuid := '00000000-0000-0000-0000-00000000fe02';
  seller uuid := '00000000-0000-0000-0000-00000000fe04';
  rival uuid := '00000000-0000-0000-0000-00000000fe05';
  sub uuid; cat uuid; p uuid; q uuid; nocost uuid; r uuid; j jsonb; d jsonb; res jsonb; n integer;
  soon date := current_date + 30;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (admin,'ivadmin@iv.ng'),(b1,'ivb1@iv.ng'),(seller,'ivseller@iv.ng'),(rival,'ivrival@iv.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'ivadmin@iv.ng','Admin','+2340000000000','admin','super_admin','verified');
  PERFORM register_account(b1,'ivb1@iv.ng','Ada Buyer','+2348000000091','customer','pcn','PCN-IV1');
  PERFORM register_account(seller,'ivseller@iv.ng','Seller I','+2348000000093','wholesaler','cac','CAC-IV1','Seller I Ltd','seller-i','Lagos');
  PERFORM register_account(rival,'ivrival@iv.ng','Rival I','+2348000000094','wholesaler','cac','CAC-IV2','Rival I Ltd','rival-i','Lagos');
  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (b1, seller, rival) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;
  SELECT id INTO cat FROM categories ORDER BY sort_order LIMIT 1;

  ------------------------------------------------------------------ creating a drug starts both trails
  p := product_create(seller, jsonb_build_object('name','Cough Drug','category_id',cat,'price_kobo',100000,'cost_price_kobo',60000,'stock',100,
        'expiry_date',(current_date + 400)::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  ASSERT (SELECT count(*) FROM stock_movements WHERE product_id = p) = 1, 'one opening movement';
  ASSERT (SELECT kind || ':' || delta || ':' || stock_before || ':' || stock_after FROM stock_movements WHERE product_id = p) = 'opening:100:0:100', 'opening movement';
  ASSERT (SELECT count(*) FROM product_price_history WHERE product_id = p AND kind = 'price' AND old_kobo IS NULL AND new_kobo = 100000) = 1, 'starting price recorded';
  ASSERT (SELECT count(*) FROM product_price_history WHERE product_id = p AND kind = 'cost' AND old_kobo IS NULL AND new_kobo = 60000) = 1, 'starting cost recorded';

  ------------------------------------------------------------------ the cost never reaches a buyer-facing read
  ASSERT NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name IN ('product_listing_v', 'cart_lines_v') AND column_name LIKE '%cost%'), 'no view the buyers read has a cost column';
  ASSERT (catalog_search(NULL, NULL, NULL, 'recent', 10, 0)::text) NOT LIKE '%cost%', 'catalog_search carries no cost';

  ------------------------------------------------------------------ checkout and release write movements by themselves
  PERFORM pg_temp.buy(b1, seller, p, 2, 100000, 'ezm-iv-1', true);    -- paid
  PERFORM pg_temp.buy(b1, seller, p, 3, 100000, 'ezm-iv-2', true);    -- paid
  PERFORM pg_temp.buy(b1, seller, p, 4, 100000, 'ezm-iv-3', false);   -- reserved, not yet paid
  ASSERT (SELECT stock FROM products WHERE id = p) = 91, 'stock reserved at checkout';
  ASSERT (SELECT count(*) FROM stock_movements WHERE product_id = p AND kind = 'sale') = 3, 'each checkout is a sale movement';
  ASSERT (SELECT sum(delta) FROM stock_movements WHERE product_id = p AND kind = 'sale') = -9, 'sales took 9 units';
  PERFORM payment_apply_outcome('ezm-iv-3', 'failed');
  ASSERT (SELECT stock FROM products WHERE id = p) = 95, 'the unpaid order gave its units back';
  ASSERT (SELECT delta FROM stock_movements WHERE product_id = p AND kind = 'order_release') = 4, 'released units are an order_release movement';
  ASSERT (SELECT bool_and(unit_cost_kobo = 60000) FROM order_items WHERE product_id = p), 'every order item took the cost at purchase';

  ------------------------------------------------------------------ add mode and set mode
  res := inventory_adjust_stock(seller, p, 'add', 50, 'Delivery from the depot');
  ASSERT (res->>'before')::int = 95 AND (res->>'stock')::int = 145, 'add 50 to 95 is 145';
  ASSERT (SELECT kind || ':' || delta || ':' || stock_before || ':' || stock_after || ':' || note FROM stock_movements WHERE product_id = p ORDER BY id DESC LIMIT 1) = 'restock:50:95:145:Delivery from the depot', 'restock movement with its note';
  res := inventory_adjust_stock(seller, p, 'set', 120, 'Stock take');
  ASSERT (res->>'stock')::int = 120, 'set makes it the new total';
  ASSERT (SELECT kind || ':' || delta FROM stock_movements WHERE product_id = p ORDER BY id DESC LIMIT 1) = 'set:-25', 'set records the difference';
  res := inventory_adjust_stock(seller, p, 'add', -5, 'Damaged in storage');
  ASSERT (res->>'stock')::int = 115, 'a negative add removes units';
  ASSERT (SELECT kind FROM stock_movements WHERE product_id = p ORDER BY id DESC LIMIT 1) = 'writeoff', 'removing units is a writeoff';
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'add',-500,NULL)$q$, seller, p), 'stock_below_zero');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'set',115,NULL)$q$, seller, p), 'no_change');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'add',0,NULL)$q$, seller, p), 'no_change');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'set',-1,NULL)$q$, seller, p), 'bad_quantity');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'swap',1,NULL)$q$, seller, p), 'bad_mode');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'add',1,NULL)$q$, rival, p), 'not_found');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'set',10000001,NULL)$q$, seller, p), 'stock_too_high');
  ASSERT (SELECT stock FROM products WHERE id = p) = 115, 'refused changes left the stock alone';

  -- the movement kind does not leak into a later change in the same transaction
  PERFORM pg_temp.buy(b1, seller, p, 1, 100000, 'ezm-iv-4', true);
  ASSERT (SELECT kind FROM stock_movements WHERE product_id = p ORDER BY id DESC LIMIT 1) = 'sale', 'a sale after an adjustment is still a sale';
  ASSERT (SELECT note FROM stock_movements WHERE product_id = p ORDER BY id DESC LIMIT 1) IS NULL, 'and carries no leftover note';

  ------------------------------------------------------------------ the trails cannot be rewritten
  PERFORM pg_temp.expect_error('UPDATE stock_movements SET delta = 0', 'stock_movements is append-only');
  PERFORM pg_temp.expect_error('DELETE FROM product_price_history', 'product_price_history is append-only');

  ------------------------------------------------------------------ prices
  res := inventory_set_prices(seller, p, 120000, NULL, 'Supplier raised their price');
  ASSERT (res->>'priceKobo')::bigint = 120000 AND (res->>'costKobo')::bigint = 60000, 'only the price changed';
  ASSERT (SELECT old_kobo || '>' || new_kobo || ':' || note FROM product_price_history WHERE product_id = p AND kind = 'price' ORDER BY id DESC LIMIT 1) = '100000>120000:Supplier raised their price', 'price change recorded';
  ASSERT (SELECT count(*) FROM product_price_history WHERE product_id = p AND kind = 'cost') = 1, 'the cost was not touched';
  PERFORM inventory_set_prices(seller, p, NULL, 70000, NULL);
  ASSERT (SELECT old_kobo || '>' || new_kobo FROM product_price_history WHERE product_id = p AND kind = 'cost' ORDER BY id DESC LIMIT 1) = '60000>70000', 'cost change recorded';
  PERFORM inventory_set_prices(seller, p, 130000, 75000, NULL);
  ASSERT (SELECT count(*) FROM product_price_history WHERE product_id = p) = 6, 'two starting rows plus four changes';
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_set_prices(%L,%L,130000,75000,NULL)$q$, seller, p), 'no_change');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_set_prices(%L,%L,NULL,NULL,NULL)$q$, seller, p), 'no_change');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_set_prices(%L,%L,99,NULL,NULL)$q$, seller, p), 'bad_price');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_set_prices(%L,%L,NULL,0,NULL)$q$, seller, p), 'bad_cost');
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_set_prices(%L,%L,200000,NULL,NULL)$q$, rival, p), 'not_found');

  -- old orders keep the cost they were bought at, new ones take the new cost
  PERFORM pg_temp.buy(b1, seller, p, 2, 130000, 'ezm-iv-5', true);
  ASSERT (SELECT count(*) FROM order_items WHERE product_id = p AND unit_cost_kobo = 60000) = 4, 'earlier items (the cancelled one too) keep cost 60000';
  ASSERT (SELECT count(*) FROM order_items WHERE product_id = p AND unit_cost_kobo = 75000) = 1, 'the new item took cost 75000';

  ------------------------------------------------------------------ a drug listed without a cost, then given one
  nocost := product_create(seller, jsonb_build_object('name','Old Listing','category_id',cat,'price_kobo',50000,'stock',30,
        'expiry_date',soon::text,'drug_class','otc','status','active'), ARRAY[]::text[]);
  ASSERT (SELECT count(*) FROM product_price_history WHERE product_id = nocost AND kind = 'cost') = 0, 'no cost, no cost row';
  PERFORM pg_temp.buy(b1, seller, nocost, 2, 50000, 'ezm-iv-6', true);
  ASSERT (SELECT unit_cost_kobo FROM order_items WHERE product_id = nocost) IS NULL, 'an item bought before a cost exists has none';
  j := inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->'totals'->>'missingCost')::int = 1, 'one drug is missing a cost';
  ASSERT (j->'totals'->>'uncostedRevenueKobo')::bigint = 100000, 'its sales are named as uncosted';
  PERFORM inventory_set_prices(seller, nocost, NULL, 30000, 'Found the invoice');
  ASSERT (SELECT unit_cost_kobo FROM order_items WHERE product_id = nocost) = 30000, 'the first cost fills the orders that had none';
  ASSERT (SELECT old_kobo IS NULL FROM product_price_history WHERE product_id = nocost AND kind = 'cost'), 'the first cost row has no old value';

  ------------------------------------------------------------------ the list: totals
  -- p: sold 2 + 3 + 1 + 2 = 8 units. revenue 100000 * 6 + 130000 * 2 = 860000. cost 60000 * 6 + 75000 * 2 = 510000.
  -- nocost: sold 2 units, revenue 100000, cost 60000 (30000 * 2). Stock now: p 114 - 2 = 112, nocost 28.
  j := inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0);
  ASSERT (j->>'total')::int = 2 AND jsonb_array_length(j->'items') = 2, 'two drugs';
  ASSERT (j->'totals'->>'soldUnits')::int = 10, 'units sold: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'revenueKobo')::bigint = 960000, 'revenue: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'costOfSalesKobo')::bigint = 570000, 'cost of sales: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'profitKobo')::bigint = 390000, 'profit: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'gainBps')::int = 6842, 'gain is profit over cost, 390000 / 570000 = 68.42%: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'uncostedRevenueKobo')::bigint = 0, 'nothing is uncosted now';
  ASSERT (j->'totals'->>'missingCost')::int = 0, 'no drug is missing a cost';
  ASSERT (j->'totals'->>'units')::int = 140, 'units on the shelf: ' || (j->'totals')::text;
  ASSERT (j->'totals'->>'stockCostKobo')::bigint = 112 * 75000 + 28 * 30000, 'stock at cost';
  ASSERT (j->'totals'->>'stockRetailKobo')::bigint = 112 * 130000 + 28 * 50000, 'stock at the selling price';
  ASSERT (j->'totals'->>'potentialProfitKobo')::bigint = 112 * 55000 + 28 * 20000, 'potential profit';
  ASSERT (j->'totals'->'health'->>'inStock')::int = 2 AND (j->'totals'->'health'->>'expiringSoon')::int = 1, 'health counts';

  -- per drug
  SELECT x INTO d FROM jsonb_array_elements(j->'items') x WHERE x->>'id' = p::text;
  ASSERT (d->>'soldUnits')::int = 8 AND (d->>'revenueKobo')::bigint = 860000 AND (d->>'profitKobo')::bigint = 350000, 'per drug sales: ' || d::text;
  ASSERT (d->>'gainBps')::int = 6863, 'per drug gain 350000 / 510000 = 68.63%: ' || d::text;
  ASSERT (d->>'costKobo')::bigint = 75000 AND (d->>'priceKobo')::bigint = 130000, 'per drug prices';

  ------------------------------------------------------------------ the list: filters, sort and paging
  ASSERT (inventory_list(seller, 'cough', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 1, 'name search';
  ASSERT (inventory_list(seller, '%', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 0, 'a % is a character, not a wildcard';
  ASSERT (inventory_list(seller, NULL, NULL, 'draft', NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 0, 'status filter';
  ASSERT (inventory_list(seller, NULL, cat, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 2, 'category filter';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, 'out', NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 0, 'nothing is out of stock';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, 'in', NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 2, 'both are well stocked';
  PERFORM inventory_adjust_stock(seller, nocost, 'set', 4, NULL);
  ASSERT (inventory_list(seller, NULL, NULL, NULL, 'low', NULL, NULL, NULL, NULL, 20, 0)->'items'->0->>'id') = nocost::text, 'low filter finds 4 units';
  PERFORM inventory_adjust_stock(seller, nocost, 'set', 0, NULL);
  ASSERT (inventory_list(seller, NULL, NULL, NULL, 'out', NULL, NULL, NULL, NULL, 20, 0)->'items'->0->>'id') = nocost::text, 'out filter finds none left';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, 'soon', NULL, NULL, NULL, 20, 0)->'items'->0->>'id') = nocost::text, 'expiring within 90 days';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, 'ok', NULL, NULL, NULL, 20, 0)->'items'->0->>'id') = p::text, 'expiry ok';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, 'expired', NULL, NULL, NULL, 20, 0)->>'total')::int = 0, 'nothing expired';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'stock_asc', 20, 0)->'items'->0->>'id') = nocost::text, 'sort by least stock';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'name', 20, 0)->'items'->0->>'name') = 'Cough Drug', 'sort by name';
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'profit_desc', 20, 0)->'items'->0->>'id') = p::text, 'sort by profit';
  j := inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'name', 1, 1);
  ASSERT (j->>'total')::int = 2 AND jsonb_array_length(j->'items') = 1 AND j->'items'->0->>'name' = 'Old Listing', 'page 2 of 1 keeps the total';
  ASSERT (j->'totals'->>'products')::int = 2, 'totals cover every match, not the page';
  -- the sales window
  j := inventory_list(seller, NULL, NULL, NULL, NULL, NULL, lagos_day(now()) + 1, NULL, NULL, 20, 0);
  ASSERT (j->'totals'->>'revenueKobo')::bigint = 0 AND (j->'totals'->>'soldUnits')::int = 0, 'a window that starts tomorrow has no sales';
  j := inventory_list(seller, NULL, NULL, NULL, NULL, NULL, lagos_day(now()), lagos_day(now()), NULL, 20, 0);
  ASSERT (j->'totals'->>'revenueKobo')::bigint = 960000, 'today covers all of it';
  -- another seller sees none of this
  ASSERT (inventory_list(rival, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 0, 'a rival has no drugs';

  ------------------------------------------------------------------ detail
  d := inventory_detail(seller, p, 200);
  ASSERT (d->>'stockTotal')::int = (SELECT count(*) FROM stock_movements WHERE product_id = p), 'true stock count';
  ASSERT (d->'stockMovements'->0->>'kind') = 'sale' AND (d->'stockMovements'->0->>'after')::int = 112, 'newest movement first: ' || (d->'stockMovements'->0)::text;
  ASSERT (d->>'priceTotal')::int = 6 AND jsonb_array_length(d->'priceChanges') = 6, 'price trail';
  ASSERT (d->'priceChanges'->0->>'kind') = 'cost' AND (d->'priceChanges'->0->>'new')::bigint = 75000, 'newest price change first';
  ASSERT (d->'sales'->>'units')::int = 8 AND (d->'sales'->>'profitKobo')::bigint = 350000, 'detail sales';
  d := inventory_detail(seller, p, 3);
  ASSERT jsonb_array_length(d->'stockMovements') = 3 AND (d->>'stockTotal')::int > 3, 'limit trims the rows, not the count';
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_detail(%L,%L,10)$q$, rival, p), 'not_found');

  ------------------------------------------------------------------ an archived drug leaves the inventory
  UPDATE products SET status = 'archived' WHERE id = nocost;
  ASSERT (inventory_list(seller, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 20, 0)->>'total')::int = 1, 'archived drugs are not listed';
  PERFORM pg_temp.expect_error(format($q$SELECT inventory_adjust_stock(%L,%L,'add',1,NULL)$q$, seller, nocost), 'not_found');

  ------------------------------------------------------------------ the browser roles cannot call any of it
  ASSERT NOT has_function_privilege('authenticated', 'inventory_adjust_stock(uuid,uuid,text,integer,text)', 'EXECUTE'), 'authenticated cannot adjust stock';
  ASSERT NOT has_function_privilege('anon', 'inventory_list(uuid,text,uuid,text,text,text,date,date,text,integer,integer)', 'EXECUTE'), 'anon cannot list';
  ASSERT NOT has_table_privilege('authenticated', 'stock_movements', 'SELECT'), 'authenticated cannot read the ledger';
  ASSERT NOT has_table_privilege('anon', 'product_price_history', 'SELECT'), 'anon cannot read the price history';
  RAISE NOTICE 'inventory tests passed';
END $$;
