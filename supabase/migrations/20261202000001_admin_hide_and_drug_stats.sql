-- Super admins can hide a drug from buyers, and open a drug to see who bought it and how much it brought in.
--
-- Hiding is its own switch (products.admin_hidden), separate from the seller's status. A seller can still see, edit
-- and stock a hidden drug. Buyers cannot find it, open it, keep it in a cart or buy it: is_public and purchasable are
-- the two rules every read and the checkout already go through, so both learn about the switch here and nothing else
-- has to change.

ALTER TABLE products ADD COLUMN admin_hidden boolean NOT NULL DEFAULT false;

-- Stats read order_items by drug.
CREATE INDEX order_items_product_idx ON order_items (product_id);

-- Read models: new columns go at the end, which is what CREATE OR REPLACE VIEW allows. Existing grants stay.
CREATE OR REPLACE VIEW product_listing_v WITH (security_invoker = true) AS
SELECT p.id, p.wholesaler_id, p.category_id, p.name, p.generic_name, p.description, p.pack_description,
       p.price_kobo, p.stock, p.expiry_date, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.status, p.created_at, p.updated_at,
       c.name AS category_name, c.slug AS category_slug,
       w.business_name, w.slug AS store_slug, w.city,
       COALESCE((SELECT array_agg(i.storage_key ORDER BY i.position) FROM product_images i WHERE i.product_id = p.id), '{}') AS image_keys,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified' AND NOT p.admin_hidden) AS is_public,
       w.logo_key AS store_logo_key,
       w.state AS store_state,
       p.admin_hidden
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE OR REPLACE VIEW cart_lines_v WITH (security_invoker = true) AS
SELECT ci.user_id, ci.product_id, ci.quantity, p.name, p.pack_description, p.price_kobo, p.stock, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.wholesaler_id, w.business_name, w.slug AS store_slug,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified' AND NOT p.admin_hidden) AS purchasable,
       (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1) AS image_key
  FROM cart_items ci
  JOIN products p ON p.id = ci.product_id
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE OR REPLACE VIEW admin_products_v WITH (security_invoker = true) AS
SELECT p.id, p.name, p.generic_name, p.status, p.price_kobo, p.stock, p.created_at,
       p.category_id, c.name AS category_name, c.slug AS category_slug, c.loyalty_policy AS category_loyalty_policy,
       p.eligible_for_points AS loyalty_flag,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS loyalty_effective,
       w.business_name, w.slug AS store_slug,
       lower(concat_ws(' ', p.name, p.generic_name, w.business_name, w.slug)) AS search_text,
       p.admin_hidden
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id
 WHERE p.status <> 'archived';

-- Hide or show one drug, audited. A reason is kept in the audit log when it is given.
CREATE FUNCTION product_set_hidden(p_actor uuid, p_product uuid, p_hidden boolean, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE products SET admin_hidden = p_hidden, updated_at = now() WHERE id = p_product AND status <> 'archived';
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  PERFORM write_audit(p_actor, CASE WHEN p_hidden THEN 'product.hide' ELSE 'product.unhide' END, 'product', p_product::text, p_audit);
END $$;

-- Who bought one drug and what it brought in, in one round trip. A sale is a unit of this drug on an order that has been
-- paid (paid, dispatched or delivered), counted on the Lagos day the payment landed, like the wallet. Money is the
-- line total of this drug only, not the order. Every period is zero filled so a chart has no gaps:
-- the last p_days days, the last p_months months and the last five years. "buyers" counts each person once
-- inside the period, and the totals count each person once over all time.
CREATE FUNCTION admin_product_stats(p_product uuid, p_days integer DEFAULT 30, p_months integer DEFAULT 12) RETURNS jsonb
LANGUAGE sql STABLE
AS $$
  WITH sales AS (
    SELECT lagos_day(pay.paid_at) AS day, o.buyer_id, o.id AS order_id, i.quantity, i.line_total_kobo
      FROM order_items i
      JOIN orders o ON o.id = i.order_id
      JOIN payments pay ON pay.checkout_id = o.checkout_id
     WHERE i.product_id = p_product
       AND o.status IN ('paid', 'dispatched', 'delivered')
       AND pay.paid_at IS NOT NULL
  ),
  t AS (SELECT lagos_day(now()) AS today),
  days AS (SELECT (t.today - n)::date AS d FROM t, generate_series(0, GREATEST(p_days, 1) - 1) n),
  months AS (SELECT (date_trunc('month', t.today) - make_interval(months => n))::date AS m FROM t, generate_series(0, GREATEST(p_months, 1) - 1) n),
  years AS (SELECT (extract(year FROM t.today)::int - n) AS y FROM t, generate_series(0, 4) n),
  daily AS (
    SELECT d.d AS k, count(DISTINCT s.buyer_id) AS buyers, count(DISTINCT s.order_id) AS orders,
           COALESCE(sum(s.quantity), 0) AS units, COALESCE(sum(s.line_total_kobo), 0) AS kobo
      FROM days d LEFT JOIN sales s ON s.day = d.d GROUP BY d.d
  ),
  monthly AS (
    SELECT m.m AS k, count(DISTINCT s.buyer_id) AS buyers, count(DISTINCT s.order_id) AS orders,
           COALESCE(sum(s.quantity), 0) AS units, COALESCE(sum(s.line_total_kobo), 0) AS kobo
      FROM months m LEFT JOIN sales s ON date_trunc('month', s.day)::date = m.m GROUP BY m.m
  ),
  yearly AS (
    SELECT y.y AS k, count(DISTINCT s.buyer_id) AS buyers, count(DISTINCT s.order_id) AS orders,
           COALESCE(sum(s.quantity), 0) AS units, COALESCE(sum(s.line_total_kobo), 0) AS kobo
      FROM years y LEFT JOIN sales s ON extract(year FROM s.day)::int = y.y GROUP BY y.y
  )
  SELECT jsonb_build_object(
    'totals', (SELECT jsonb_build_object('buyers', count(DISTINCT buyer_id), 'orders', count(DISTINCT order_id),
                      'units', COALESCE(sum(quantity), 0)::bigint, 'revenueKobo', COALESCE(sum(line_total_kobo), 0)::bigint) FROM sales),
    'daily', COALESCE((SELECT jsonb_agg(jsonb_build_object('day', to_char(k, 'YYYY-MM-DD'), 'buyers', buyers, 'orders', orders, 'units', units::bigint, 'revenueKobo', kobo::bigint) ORDER BY k) FROM daily), '[]'::jsonb),
    'monthly', COALESCE((SELECT jsonb_agg(jsonb_build_object('month', to_char(k, 'YYYY-MM'), 'buyers', buyers, 'orders', orders, 'units', units::bigint, 'revenueKobo', kobo::bigint) ORDER BY k) FROM monthly), '[]'::jsonb),
    'yearly', COALESCE((SELECT jsonb_agg(jsonb_build_object('year', k, 'buyers', buyers, 'orders', orders, 'units', units::bigint, 'revenueKobo', kobo::bigint) ORDER BY k) FROM yearly), '[]'::jsonb)
  )
$$;

-- Access: service_role only, like every function in the project.
REVOKE ALL ON FUNCTION product_set_hidden(uuid, uuid, boolean, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION product_set_hidden(uuid, uuid, boolean, jsonb) TO service_role;
REVOKE ALL ON FUNCTION admin_product_stats(uuid, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_product_stats(uuid, integer, integer) TO service_role;
