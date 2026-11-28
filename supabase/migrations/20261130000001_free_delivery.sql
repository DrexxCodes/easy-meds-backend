-- Free delivery from loyalty coins.
--
-- The super admin sets a coin threshold in the (versioned) platform settings. A buyer who holds at least that many
-- coins at checkout pays no delivery fee on any order of that checkout. Holding is what counts: no coins are spent
-- on it. The coins a buyer spends on a discount tier in the same checkout are taken off first, so what counts is the
-- balance they will have left. That keeps "spend it all on a discount and still ride free" from being possible.
--
-- The threshold is read from the settings version the checkout is made under, so a later change never rewrites a past
-- order. The database decides eligibility under the buyer's row lock and refuses ('delivery_changed') a quote that
-- disagrees, the same way it already refuses a stale discount.

-- ---------------------------------------------------------------------------------------------
-- Columns
-- ---------------------------------------------------------------------------------------------

-- NULL means free delivery is off. A positive number is the coins a buyer must hold.
ALTER TABLE platform_settings
  ADD COLUMN free_delivery_coins bigint CHECK (free_delivery_coins IS NULL OR free_delivery_coins > 0);

-- free_delivery: the buyer qualified. delivery_waived_kobo: the delivery fees this checkout would have paid.
ALTER TABLE checkouts
  ADD COLUMN free_delivery        boolean NOT NULL DEFAULT false,
  ADD COLUMN delivery_waived_kobo bigint  NOT NULL DEFAULT 0 CHECK (delivery_waived_kobo >= 0),
  ADD CONSTRAINT checkouts_free_delivery_consistent CHECK (delivery_waived_kobo = 0 OR (free_delivery AND delivery_kobo = 0));

-- ---------------------------------------------------------------------------------------------
-- Settings: the new key travels with every version
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION settings_publish(p_actor uuid, p_version integer, p_settings jsonb, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO platform_settings
    (version, buyer_fee_bps, buyer_fee_flat_kobo, withdrawal_fee_bps, withdrawal_fee_flat_kobo,
     delivery_fee_kobo, hold_hours, coins_per_naira, reserved_slugs, free_delivery_coins, changed_by)
  VALUES
    (p_version, (p_settings->>'buyer_fee_bps')::int, (p_settings->>'buyer_fee_flat_kobo')::bigint,
     (p_settings->>'withdrawal_fee_bps')::int, (p_settings->>'withdrawal_fee_flat_kobo')::bigint,
     (p_settings->>'delivery_fee_kobo')::bigint, (p_settings->>'hold_hours')::int, (p_settings->>'coins_per_naira')::numeric,
     ARRAY(SELECT jsonb_array_elements_text(p_settings->'reserved_slugs')),
     NULLIF(p_settings->>'free_delivery_coins', '')::bigint, p_actor);
  PERFORM write_audit(p_actor, 'settings.update', 'platform_settings', p_version::text, p_audit);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Helper
-- ---------------------------------------------------------------------------------------------

-- A buyer's coin balance: the sum of their ledger rows.
CREATE FUNCTION loyalty_balance(p_user uuid) RETURNS bigint
LANGUAGE sql STABLE
AS $$ SELECT COALESCE(sum(coins), 0)::bigint FROM loyalty_ledger WHERE user_id = p_user $$;

-- ---------------------------------------------------------------------------------------------
-- checkout_create: now decides free delivery
-- ---------------------------------------------------------------------------------------------

-- Same as the loyalty version, plus the free delivery check marked FREE DELIVERY. The quote in p_pricing says whether
-- delivery is waived (deliveryWaivedKobo) and the function checks it against the buyer's balance under their row lock:
--   eligible   -> every order must carry no delivery fee and the waived amount must equal fee x orders
--   not eligible -> nothing may be waived
-- A mismatch raises delivery_changed and changes nothing. Delivery amounts for a buyer who is not eligible are not
-- re-checked here, exactly as before (the API prices them).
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
      INSERT INTO order_items (order_id, product_id, name, pack_description, drug_class, eligible_for_points, unit_price_kobo, quantity, line_total_kobo)
      VALUES (v_order, l.product_id, l.name, l.pack_description, l.drug_class, l.eligible_for_points, l.price_kobo, l.quantity, l.price_kobo * l.quantity);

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

-- ---------------------------------------------------------------------------------------------
-- Read models: new columns go at the end so existing callers and grants are untouched
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE VIEW order_details_v WITH (security_invoker = true) AS
SELECT o.id, o.buyer_id, o.wholesaler_id, o.status, o.subtotal_kobo, o.delivery_fee_kobo, o.needs_prescription, o.created_at, o.checkout_id,
       w.business_name, w.slug AS store_slug, p.ref, p.id AS payment_id, e.status AS payment_status,
       c.delivery_address, c.delivery_city, c.delivery_phone,
       c.total_kobo, c.buyer_fee_kobo, c.subtotal_kobo AS checkout_subtotal_kobo, c.delivery_kobo AS checkout_delivery_kobo,
       b.full_name AS buyer_name, b.phone AS buyer_phone,
       COALESCE((SELECT json_agg(json_build_object('productId', i.product_id, 'name', i.name, 'packDescription', i.pack_description,
                  'unitPriceKobo', i.unit_price_kobo, 'quantity', i.quantity, 'lineTotalKobo', i.line_total_kobo) ORDER BY i.name)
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

-- delivery_waived_kobo counts paid checkouts only, like discount_given_kobo.
CREATE OR REPLACE VIEW loyalty_summary_v WITH (security_invoker = true) AS
SELECT
  COALESCE((SELECT sum(coins) FROM loyalty_ledger), 0)::bigint AS outstanding_coins,
  COALESCE((SELECT sum(coins) FROM loyalty_ledger WHERE type = 'earn'), 0)::bigint AS earned_coins,
  COALESCE((SELECT -sum(coins) FROM loyalty_ledger WHERE type = 'redeem' OR (type = 'reverse' AND reason IN ('redeem_returned', 'redeem_refunded'))), 0)::bigint AS spent_coins,
  (SELECT count(*) FROM loyalty_balances_v WHERE balance > 0)::int AS holders,
  COALESCE((SELECT sum(c.discount_kobo) FROM checkouts c JOIN payments p ON p.checkout_id = c.id WHERE p.paid_at IS NOT NULL), 0)::bigint AS discount_given_kobo,
  COALESCE((SELECT sum(c.delivery_waived_kobo) FROM checkouts c JOIN payments p ON p.checkout_id = c.id WHERE p.paid_at IS NOT NULL), 0)::bigint AS delivery_waived_kobo,
  (SELECT count(*) FROM checkouts c JOIN payments p ON p.checkout_id = c.id WHERE p.paid_at IS NOT NULL AND c.free_delivery AND c.delivery_waived_kobo > 0)::int AS free_delivery_checkouts;

-- ---------------------------------------------------------------------------------------------
-- Access: service_role only
-- ---------------------------------------------------------------------------------------------

DO $$
DECLARE
  f record;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS sig
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname IN ('loyalty_balance', 'checkout_create', 'settings_publish')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
