-- Three changes for the wholesaler orders screens.
--
-- 1. Notes on cart items. A buyer can leave a note on any item in their cart (cart_items.note, up to 300 characters). It is
--    copied onto the order item when the checkout is made (order_items.note), like the price and the name, so the seller
--    reads it with the order and a later edit of the cart changes nothing. checkout_create copies it, order_details_v and
--    wholesaler_product_orders carry it out.
-- 2. wholesaler_orders_page: the seller's orders with filters (status, Lagos date range, product, free text) in one round
--    trip, with the total the filters match. The orders page loads it 20 at a time as the seller scrolls.
--    wholesaler_ordered_products lists the drugs the seller has orders on, for the product filter.
-- 3. wholesaler_profiles.operating_as: whether the seller operates as an individual or a business. NULL means the seller
--    has not said yet, so the account page asks. It decides which licence they upload (a business a Premises Licence, an
--    individual a Practice Licence).

-- ---------------------------------------------------------------------------------------------
-- 1. Notes
-- ---------------------------------------------------------------------------------------------

ALTER TABLE cart_items  ADD COLUMN note text CHECK (note IS NULL OR char_length(note) BETWEEN 1 AND 300);
ALTER TABLE order_items ADD COLUMN note text CHECK (note IS NULL OR char_length(note) BETWEEN 1 AND 300);

-- New column at the end so existing callers and grants are untouched.
CREATE OR REPLACE VIEW cart_lines_v WITH (security_invoker = true) AS
SELECT ci.user_id, ci.product_id, ci.quantity, p.name, p.pack_description, p.price_kobo, p.stock, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.wholesaler_id, w.business_name, w.slug AS store_slug,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified' AND NOT p.admin_hidden) AS purchasable,
       (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1) AS image_key,
       ci.note
  FROM cart_items ci
  JOIN products p ON p.id = ci.product_id
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

-- Same function as the free delivery version, with one change: the order item keeps the cart item's note.
CREATE OR REPLACE FUNCTION checkout_create(
  p_buyer uuid, p_settings_version integer, p_pricing jsonb, p_ref text,
  p_address text, p_city text, p_phone text, p_tier uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_issues jsonb;
  v_have jsonb;
  v_quoted jsonb;
  v_checkout uuid;
  v_order uuid;
  v_payment uuid;
  v_sub bigint;
  v_quoted_discount bigint := COALESCE((p_pricing->>'discountKobo')::bigint, 0);
  v_discount bigint := 0;
  v_quoted_waived bigint := COALESCE((p_pricing->>'deliveryWaivedKobo')::bigint, 0);
  v_threshold bigint;
  v_fee bigint;
  v_left bigint;
  v_free boolean;
  v_waived bigint := 0;
  t discount_tiers%ROWTYPE;
  o jsonb;
  l cart_lines_v%ROWTYPE;
  n integer;
BEGIN
  -- Lock every product in the cart, in id order so two checkouts cannot deadlock, then read the cart.
  PERFORM 1 FROM products WHERE id IN (SELECT product_id FROM cart_items WHERE user_id = p_buyer) ORDER BY id FOR UPDATE;

  IF NOT EXISTS (SELECT 1 FROM cart_items WHERE user_id = p_buyer) THEN PERFORM raise_app_error('cart_empty'); END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'productId', c.product_id, 'name', c.name,
           'problem', CASE WHEN NOT c.purchasable THEN 'unavailable' ELSE 'insufficient_stock' END,
           'available', CASE WHEN c.purchasable THEN c.stock END)), '[]'::jsonb)
    INTO v_issues
    FROM cart_lines_v c
   WHERE c.user_id = p_buyer AND (NOT c.purchasable OR c.quantity > c.stock);
  IF jsonb_array_length(v_issues) > 0 THEN PERFORM raise_app_error('cart_invalid', jsonb_build_object('issues', v_issues)); END IF;

  SELECT jsonb_object_agg(s.wholesaler_id::text, s.total) INTO v_have
    FROM (SELECT wholesaler_id, SUM(price_kobo * quantity)::bigint AS total FROM cart_lines_v WHERE user_id = p_buyer GROUP BY wholesaler_id) s;
  SELECT jsonb_object_agg(x->>'wholesalerId', (x->>'subtotalKobo')::bigint) INTO v_quoted FROM jsonb_array_elements(p_pricing->'orders') x;
  IF v_have IS DISTINCT FROM v_quoted THEN PERFORM raise_app_error('cart_changed'); END IF;

  IF p_tier IS NULL THEN
    IF v_quoted_discount <> 0 THEN PERFORM raise_app_error('tier_changed'); END IF;
  ELSE
    SELECT * INTO t FROM discount_tiers WHERE id = p_tier;
    IF NOT FOUND OR NOT t.active THEN PERFORM raise_app_error('tier_unavailable'); END IF;
    SELECT SUM(price_kobo * quantity)::bigint INTO v_sub FROM cart_lines_v WHERE user_id = p_buyer;
    v_discount := round(v_sub::numeric * t.percent_bps / 10000)::bigint;
    IF v_discount <> v_quoted_discount THEN PERFORM raise_app_error('tier_changed'); END IF;
    IF v_discount <= 0 THEN PERFORM raise_app_error('discount_too_small'); END IF;
  END IF;

  -- FREE DELIVERY. Lock the buyer's row (the same lock the coin ledger takes), so the balance cannot move while this is
  -- decided. The balance that counts is what is left after this checkout's own discount tier is paid for.
  PERFORM 1 FROM users WHERE id = p_buyer FOR NO KEY UPDATE;
  SELECT free_delivery_coins, delivery_fee_kobo INTO v_threshold, v_fee FROM platform_settings WHERE version = p_settings_version;
  v_left := loyalty_balance(p_buyer) - COALESCE(t.coins_required, 0);
  v_free := v_threshold IS NOT NULL AND v_left >= v_threshold;
  IF v_free THEN
    v_waived := v_fee * jsonb_array_length(p_pricing->'orders');
    IF COALESCE((p_pricing->>'deliveryKobo')::bigint, 0) <> 0 OR v_quoted_waived <> v_waived
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_pricing->'orders') x WHERE COALESCE((x->>'deliveryFeeKobo')::bigint, 0) <> 0) THEN
      PERFORM raise_app_error('delivery_changed');
    END IF;
  ELSIF v_quoted_waived <> 0 THEN
    PERFORM raise_app_error('delivery_changed');
  END IF;

  INSERT INTO checkouts (buyer_id, settings_version, subtotal_kobo, discount_kobo, buyer_fee_kobo, delivery_kobo, total_kobo,
                         delivery_address, delivery_city, delivery_phone, loyalty_tier_id, loyalty_tier_bps, coins_redeemed,
                         free_delivery, delivery_waived_kobo)
  VALUES (p_buyer, p_settings_version, (p_pricing->>'subtotalKobo')::bigint, v_discount,
          (p_pricing->>'buyerFeeKobo')::bigint, (p_pricing->>'deliveryKobo')::bigint, (p_pricing->>'totalKobo')::bigint,
          p_address, p_city, p_phone, t.id, t.percent_bps, COALESCE(t.coins_required, 0),
          v_free, v_waived)
  RETURNING id INTO v_checkout;

  -- Spend the coins now. The ledger guard refuses with insufficient_coins if the buyer cannot afford the tier,
  -- which rolls back this whole function.
  IF p_tier IS NOT NULL THEN
    INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason, details)
    VALUES (p_buyer, v_checkout, 'redeem', -t.coins_required, 'checkout',
            jsonb_build_object('tierId', t.id, 'percentBps', t.percent_bps, 'discountKobo', v_discount));
  END IF;

  FOR o IN SELECT * FROM jsonb_array_elements(p_pricing->'orders') LOOP
    INSERT INTO orders (checkout_id, buyer_id, wholesaler_id, subtotal_kobo, delivery_fee_kobo, needs_prescription)
    VALUES (v_checkout, p_buyer, (o->>'wholesalerId')::uuid, (o->>'subtotalKobo')::bigint, (o->>'deliveryFeeKobo')::bigint,
            EXISTS (SELECT 1 FROM cart_lines_v c WHERE c.user_id = p_buyer AND c.wholesaler_id = (o->>'wholesalerId')::uuid AND c.drug_class <> 'otc'))
    RETURNING id INTO v_order;

    FOR l IN SELECT * FROM cart_lines_v WHERE user_id = p_buyer AND wholesaler_id = (o->>'wholesalerId')::uuid LOOP
      INSERT INTO order_items (order_id, product_id, name, pack_description, drug_class, eligible_for_points, unit_price_kobo, quantity, line_total_kobo, note)
      VALUES (v_order, l.product_id, l.name, l.pack_description, l.drug_class, l.eligible_for_points, l.price_kobo, l.quantity, l.price_kobo * l.quantity, l.note);

      -- Reserve stock. The guard means the last unit can never be taken twice.
      UPDATE products SET stock = stock - l.quantity WHERE id = l.product_id AND stock >= l.quantity;
      GET DIAGNOSTICS n = ROW_COUNT;
      IF n <> 1 THEN
        PERFORM raise_app_error('cart_invalid', jsonb_build_object('issues',
          jsonb_build_array(jsonb_build_object('productId', l.product_id, 'name', l.name, 'problem', 'insufficient_stock', 'available', 0))));
      END IF;
    END LOOP;
  END LOOP;

  DELETE FROM cart_items WHERE user_id = p_buyer;

  INSERT INTO payments (checkout_id, ref, amount_kobo) VALUES (v_checkout, p_ref, (p_pricing->>'totalKobo')::bigint)
  ON CONFLICT (ref) DO NOTHING RETURNING id INTO v_payment;
  IF v_payment IS NULL THEN PERFORM raise_app_error('ref_collision'); END IF;

  INSERT INTO payment_events (payment_id, status, details)
  VALUES (v_payment, 'initialized', jsonb_build_object('totalKobo', (p_pricing->>'totalKobo')::bigint));

  RETURN v_payment;
END $$;

-- Items now carry their note. The columns of the view are the same, only the JSON inside items has one more key.
CREATE OR REPLACE VIEW order_details_v WITH (security_invoker = true) AS
SELECT o.id, o.buyer_id, o.wholesaler_id, o.status, o.subtotal_kobo, o.delivery_fee_kobo, o.needs_prescription, o.created_at, o.checkout_id,
       w.business_name, w.slug AS store_slug, p.ref, p.id AS payment_id, e.status AS payment_status,
       c.delivery_address, c.delivery_city, c.delivery_phone,
       c.total_kobo, c.buyer_fee_kobo, c.subtotal_kobo AS checkout_subtotal_kobo, c.delivery_kobo AS checkout_delivery_kobo,
       b.full_name AS buyer_name, b.phone AS buyer_phone,
       COALESCE((SELECT json_agg(json_build_object('productId', i.product_id, 'name', i.name, 'packDescription', i.pack_description,
                  'unitPriceKobo', i.unit_price_kobo, 'quantity', i.quantity, 'lineTotalKobo', i.line_total_kobo, 'note', i.note) ORDER BY i.name)
                  FROM order_items i WHERE i.order_id = o.id), '[]'::json) AS items,
       c.discount_kobo AS checkout_discount_kobo,
       c.coins_redeemed,
       COALESCE((SELECT sum(l.coins) FROM loyalty_ledger l WHERE l.checkout_id = o.checkout_id AND l.type = 'earn'), 0)::bigint AS coins_earned,
       c.free_delivery AS checkout_free_delivery,
       c.delivery_waived_kobo AS checkout_delivery_waived_kobo
  FROM orders o
  JOIN wholesaler_profiles w ON w.user_id = o.wholesaler_id
  JOIN checkouts c ON c.id = o.checkout_id
  JOIN payments p ON p.checkout_id = o.checkout_id
  JOIN users b ON b.id = o.buyer_id
  JOIN LATERAL (SELECT status FROM payment_events WHERE payment_id = p.id ORDER BY id DESC LIMIT 1) e ON true;

-- Same function as before, plus hasNote on each row so the drug's order list can mark the orders that have a note.
CREATE OR REPLACE FUNCTION wholesaler_product_orders(
  p_wholesaler uuid, p_product uuid, p_status text, p_from date, p_to date, p_q text, p_limit integer, p_offset integer
) RETURNS jsonb
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 1000), 1), 1000);
  v_q text := lower(btrim(COALESCE(p_q, '')));
BEGIN
  IF NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND wholesaler_id = p_wholesaler AND status <> 'archived') THEN
    PERFORM raise_app_error('not_found');
  END IF;

  RETURN (
    WITH f AS (
      SELECT o.id AS order_id, pay.ref, o.created_at, o.status, u.full_name AS buyer_name, o.buyer_id,
             i.quantity, i.unit_price_kobo, i.line_total_kobo, (i.note IS NOT NULL) AS has_note
        FROM order_items i
        JOIN orders o ON o.id = i.order_id
        JOIN users u ON u.id = o.buyer_id
        LEFT JOIN payments pay ON pay.checkout_id = o.checkout_id
       WHERE i.product_id = p_product
         AND o.wholesaler_id = p_wholesaler
         AND o.status IN ('paid', 'dispatched', 'delivered')
         AND (p_status IS NULL OR o.status::text = p_status)
         AND (p_from IS NULL OR lagos_day(o.created_at) >= p_from)
         AND (p_to IS NULL OR lagos_day(o.created_at) <= p_to)
         -- strpos, not ILIKE, so a % or _ typed in the box is just a character.
         AND (v_q = '' OR strpos(lower(COALESCE(pay.ref, '')), v_q) > 0 OR strpos(lower(u.full_name), v_q) > 0)
    ),
    page AS (SELECT * FROM f ORDER BY created_at DESC, order_id LIMIT v_limit OFFSET GREATEST(COALESCE(p_offset, 0), 0))
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM f),
      'totals', (SELECT jsonb_build_object('orders', count(DISTINCT order_id), 'units', COALESCE(sum(quantity), 0)::bigint,
                         'revenueKobo', COALESCE(sum(line_total_kobo), 0)::bigint, 'buyers', count(DISTINCT buyer_id)) FROM f),
      'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object('orderId', order_id, 'ref', ref, 'createdAt', created_at, 'status', status,
                         'buyerName', buyer_name, 'quantity', quantity, 'unitPriceKobo', unit_price_kobo, 'lineTotalKobo', line_total_kobo, 'hasNote', has_note)
                         ORDER BY created_at DESC, order_id) FROM page), '[]'::jsonb)
    )
  );
END $$;

-- ---------------------------------------------------------------------------------------------
-- 2. The seller's orders, filtered
-- ---------------------------------------------------------------------------------------------

-- Only orders that were paid count (paid, dispatched, delivered), the same orders a seller sees everywhere else. Dates are
-- Lagos days of the order. p_q looks at the buyer's name, the payment reference, the delivery address, city and phone and
-- the names of the items (strpos, not ILIKE, so a % or _ typed in the box is just a character). p_product keeps the
-- orders that contain that drug; a drug that is not the seller's is not_found. Each row is a whole order_details_v row, the
-- same shape the plain list returns. p_limit is capped at 100.
CREATE FUNCTION wholesaler_orders_page(
  p_wholesaler uuid, p_status text, p_from date, p_to date, p_q text, p_product uuid, p_limit integer, p_offset integer
) RETURNS jsonb
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 20), 1), 100);
  v_q text := lower(btrim(COALESCE(p_q, '')));
BEGIN
  IF p_product IS NOT NULL AND NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND wholesaler_id = p_wholesaler) THEN
    PERFORM raise_app_error('not_found');
  END IF;

  RETURN (
    WITH f AS (
      SELECT o.id, o.created_at
        FROM orders o
        JOIN users b ON b.id = o.buyer_id
        JOIN checkouts c ON c.id = o.checkout_id
        LEFT JOIN payments pay ON pay.checkout_id = o.checkout_id
       WHERE o.wholesaler_id = p_wholesaler
         AND o.status IN ('paid', 'dispatched', 'delivered')
         AND (p_status IS NULL OR o.status::text = p_status)
         AND (p_from IS NULL OR lagos_day(o.created_at) >= p_from)
         AND (p_to IS NULL OR lagos_day(o.created_at) <= p_to)
         AND (p_product IS NULL OR EXISTS (SELECT 1 FROM order_items i WHERE i.order_id = o.id AND i.product_id = p_product))
         AND (v_q = ''
              OR strpos(lower(COALESCE(pay.ref, '')), v_q) > 0
              OR strpos(lower(b.full_name), v_q) > 0
              OR strpos(lower(c.delivery_address), v_q) > 0
              OR strpos(lower(c.delivery_city), v_q) > 0
              OR strpos(c.delivery_phone, v_q) > 0
              OR EXISTS (SELECT 1 FROM order_items i WHERE i.order_id = o.id AND strpos(lower(i.name), v_q) > 0))
    ),
    page AS (SELECT id FROM f ORDER BY created_at DESC, id LIMIT v_limit OFFSET GREATEST(COALESCE(p_offset, 0), 0))
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM f),
      'rows', COALESCE((SELECT jsonb_agg(to_jsonb(d) ORDER BY d.created_at DESC, d.id) FROM order_details_v d WHERE d.id IN (SELECT id FROM page)), '[]'::jsonb)
    )
  );
END $$;

-- The seller's drugs that have at least one paid order, by name, for the product filter. Archived drugs stay in: their
-- orders are still the seller's. At most 500.
CREATE FUNCTION wholesaler_ordered_products(p_wholesaler uuid) RETURNS jsonb
LANGUAGE sql STABLE
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name) ORDER BY lower(x.name), x.id), '[]'::jsonb)
    FROM (
      SELECT p.id, p.name
        FROM products p
       WHERE p.wholesaler_id = p_wholesaler
         AND EXISTS (SELECT 1 FROM order_items i JOIN orders o ON o.id = i.order_id
                      WHERE i.product_id = p.id AND o.wholesaler_id = p_wholesaler AND o.status IN ('paid', 'dispatched', 'delivered'))
       ORDER BY lower(p.name), p.id
       LIMIT 500
    ) x
$$;

REVOKE ALL ON FUNCTION wholesaler_orders_page(uuid, text, date, date, text, uuid, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION wholesaler_orders_page(uuid, text, date, date, text, uuid, integer, integer) TO service_role;
REVOKE ALL ON FUNCTION wholesaler_ordered_products(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION wholesaler_ordered_products(uuid) TO service_role;
REVOKE ALL ON FUNCTION checkout_create(uuid, integer, jsonb, text, text, text, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION checkout_create(uuid, integer, jsonb, text, text, text, text, uuid) TO service_role;
REVOKE ALL ON FUNCTION wholesaler_product_orders(uuid, uuid, text, date, date, text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION wholesaler_product_orders(uuid, uuid, text, date, date, text, integer, integer) TO service_role;

-- ---------------------------------------------------------------------------------------------
-- 3. Individual or business
-- ---------------------------------------------------------------------------------------------

-- NULL until the seller chooses. Existing sellers are not guessed at: the account page asks them on their next visit.
ALTER TABLE wholesaler_profiles
  ADD COLUMN operating_as text CHECK (operating_as IN ('individual', 'business'));
