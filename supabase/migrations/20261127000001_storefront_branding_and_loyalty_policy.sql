-- Phase 6: storefront branding, admin-owned loyalty visibility, and the wholesaler overview.
--
-- 1. Wholesalers can add a logo and a cover photo. Both are optional. The web app draws a generated logo and shows
--    a default cover when a key is null, so nothing here stores a default.
-- 2. Wholesalers no longer decide whether a drug earns loyalty coins. Every drug starts off. The super admin turns a
--    drug on or off, or sets a whole category permanently on or off (categories.loyalty_policy).
--    The rule lives in one place: the eligible_for_points column of product_listing_v and cart_lines_v is the
--    EFFECTIVE value. checkout_create copies it into order_items, and loyalty_award reads it from there, so the money
--    functions need no change.
-- 3. wholesaler_overview() feeds the wholesaler dashboard (counts, sales series, top products).

-- ---------------------------------------------------------------------------------------------
-- Branding
-- ---------------------------------------------------------------------------------------------

ALTER TABLE wholesaler_profiles ADD COLUMN logo_key text, ADD COLUMN cover_key text;

-- ---------------------------------------------------------------------------------------------
-- Loyalty policy
-- ---------------------------------------------------------------------------------------------

-- per_drug: each drug's own flag decides (default). always_on / always_off: the category decides for every drug in it.
ALTER TABLE categories
  ADD COLUMN loyalty_policy text NOT NULL DEFAULT 'per_drug' CHECK (loyalty_policy IN ('per_drug', 'always_on', 'always_off'));

-- Every drug is off until the super admin says otherwise. Existing drugs are reset too: the wholesaler used to set this
-- and most left the old default of true. Past orders keep the value they were bought with (order_items.eligible_for_points).
ALTER TABLE products ALTER COLUMN eligible_for_points SET DEFAULT false;
UPDATE products SET eligible_for_points = false WHERE eligible_for_points;

-- product_create can no longer insert NULL when the key is missing, so a missing key means "off".
CREATE OR REPLACE FUNCTION product_create(p_wholesaler uuid, p_fields jsonb, p_image_keys text[]) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_id uuid;
  i integer;
BEGIN
  INSERT INTO products (wholesaler_id, category_id, name, generic_name, description, pack_description,
                        price_kobo, stock, expiry_date, drug_class, eligible_for_points, status)
  VALUES (p_wholesaler, (p_fields->>'category_id')::uuid, p_fields->>'name', p_fields->>'generic_name',
          p_fields->>'description', p_fields->>'pack_description', (p_fields->>'price_kobo')::bigint,
          (p_fields->>'stock')::int, (p_fields->>'expiry_date')::date, (p_fields->>'drug_class')::drug_class,
          COALESCE((p_fields->>'eligible_for_points')::boolean, false), (p_fields->>'status')::product_status)
  RETURNING id INTO v_id;

  FOR i IN 1 .. COALESCE(array_length(p_image_keys, 1), 0) LOOP
    INSERT INTO product_images (product_id, storage_key, position) VALUES (v_id, p_image_keys[i], i - 1);
  END LOOP;
  RETURN v_id;
END $$;

-- The effective flag: the category's policy wins when it is not per_drug.
CREATE OR REPLACE VIEW product_listing_v WITH (security_invoker = true) AS
SELECT p.id, p.wholesaler_id, p.category_id, p.name, p.generic_name, p.description, p.pack_description,
       p.price_kobo, p.stock, p.expiry_date, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.status, p.created_at, p.updated_at,
       c.name AS category_name, c.slug AS category_slug,
       w.business_name, w.slug AS store_slug, w.city,
       COALESCE((SELECT array_agg(i.storage_key ORDER BY i.position) FROM product_images i WHERE i.product_id = p.id), '{}') AS image_keys,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified') AS is_public,
       w.logo_key AS store_logo_key
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE OR REPLACE VIEW cart_lines_v WITH (security_invoker = true) AS
SELECT ci.user_id, ci.product_id, ci.quantity, p.name, p.pack_description, p.price_kobo, p.stock, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.wholesaler_id, w.business_name, w.slug AS store_slug,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified') AS purchasable,
       (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1) AS image_key
  FROM cart_items ci
  JOIN products p ON p.id = ci.product_id
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE OR REPLACE VIEW store_public_v WITH (security_invoker = true) AS
SELECT w.user_id, w.business_name, w.slug, w.city, w.about,
       (SELECT count(*) FROM product_listing_v l WHERE l.wholesaler_id = w.user_id AND l.is_public) AS product_count,
       w.logo_key, w.cover_key
  FROM wholesaler_profiles w
  JOIN users u ON u.id = w.user_id
 WHERE u.status = 'verified';

-- Admin list of categories with how many drugs sit in each.
CREATE VIEW admin_categories_v WITH (security_invoker = true) AS
SELECT c.id, c.name, c.slug, c.sort_order, c.active, c.loyalty_policy,
       (SELECT count(*) FROM products p WHERE p.category_id = c.id AND p.status <> 'archived')::int AS product_count
  FROM categories c;

-- Admin list of drugs with their own loyalty flag next to the effective one. search_text keeps user input out of
-- PostgREST filter strings, like admin_users_v.
CREATE VIEW admin_products_v WITH (security_invoker = true) AS
SELECT p.id, p.name, p.generic_name, p.status, p.price_kobo, p.stock, p.created_at,
       p.category_id, c.name AS category_name, c.slug AS category_slug, c.loyalty_policy AS category_loyalty_policy,
       p.eligible_for_points AS loyalty_flag,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS loyalty_effective,
       w.business_name, w.slug AS store_slug,
       lower(concat_ws(' ', p.name, p.generic_name, w.business_name, w.slug)) AS search_text
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id
 WHERE p.status <> 'archived';

-- The loyalty policy of a category, audited. Changing it changes what every drug in the category earns from the next
-- checkout on. Orders already placed keep what they were bought with.
CREATE FUNCTION category_set_loyalty(p_actor uuid, p_id uuid, p_policy text, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_policy NOT IN ('per_drug', 'always_on', 'always_off') THEN PERFORM raise_app_error('bad_policy'); END IF;
  UPDATE categories SET loyalty_policy = p_policy WHERE id = p_id;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  PERFORM write_audit(p_actor, 'category.loyalty', 'category', p_id::text, p_audit);
END $$;

-- One drug's own flag, audited. It only matters while the drug's category is per_drug.
CREATE FUNCTION product_set_loyalty(p_actor uuid, p_product uuid, p_eligible boolean, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE products SET eligible_for_points = p_eligible, updated_at = now() WHERE id = p_product AND status <> 'archived';
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  PERFORM write_audit(p_actor, 'product.loyalty', 'product', p_product::text, p_audit);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Wholesaler overview
-- ---------------------------------------------------------------------------------------------

-- Everything the wholesaler dashboard shows, in one round trip. Sales are the subtotals of orders that are paid,
-- dispatched or delivered (what the wholesaler is credited), grouped by Lagos calendar day. p_days is the length of
-- the chart window, ending today. The window before it is compared against for the change figure.
CREATE FUNCTION wholesaler_overview(p_wholesaler uuid, p_days integer) RETURNS jsonb
LANGUAGE sql STABLE
AS $$
  WITH t AS (SELECT (now() AT TIME ZONE 'Africa/Lagos')::date AS today),
  live AS (
    SELECT o.id, o.subtotal_kobo, (o.created_at AT TIME ZONE 'Africa/Lagos')::date AS day
      FROM orders o
     WHERE o.wholesaler_id = p_wholesaler AND o.status IN ('paid', 'dispatched', 'delivered')
  ),
  series AS (
    SELECT g.day, COALESCE(sum(l.subtotal_kobo), 0)::bigint AS sales_kobo, count(l.id)::int AS orders
      FROM t, generate_series(t.today - (p_days - 1), t.today, interval '1 day') AS g(day)
      LEFT JOIN live l ON l.day = g.day::date
     GROUP BY g.day
  ),
  top AS (
    SELECT oi.product_id, (array_agg(oi.name ORDER BY o.created_at DESC))[1] AS name,
           sum(oi.quantity)::bigint AS units, sum(oi.line_total_kobo)::bigint AS revenue_kobo
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id, t
     WHERE o.wholesaler_id = p_wholesaler AND o.status IN ('paid', 'dispatched', 'delivered')
       AND (o.created_at AT TIME ZONE 'Africa/Lagos')::date > t.today - p_days
     GROUP BY oi.product_id
     ORDER BY revenue_kobo DESC, units DESC
     LIMIT 5
  )
  SELECT jsonb_build_object(
    'products', (SELECT jsonb_build_object(
        'total', count(*) FILTER (WHERE status <> 'archived'),
        'active', count(*) FILTER (WHERE status = 'active' AND expiry_date > CURRENT_DATE),
        'draft', count(*) FILTER (WHERE status = 'draft'),
        'outOfStock', count(*) FILTER (WHERE status = 'active' AND expiry_date > CURRENT_DATE AND stock = 0),
        'lowStock', count(*) FILTER (WHERE status = 'active' AND expiry_date > CURRENT_DATE AND stock BETWEEN 1 AND 10),
        'expiringSoon', count(*) FILTER (WHERE status = 'active' AND expiry_date > CURRENT_DATE AND expiry_date <= CURRENT_DATE + 90))
      FROM products WHERE wholesaler_id = p_wholesaler),
    'orders', (SELECT jsonb_build_object(
        'toDispatch', count(*) FILTER (WHERE status = 'paid'),
        'dispatched', count(*) FILTER (WHERE status = 'dispatched'),
        'delivered', count(*) FILTER (WHERE status = 'delivered'))
      FROM orders WHERE wholesaler_id = p_wholesaler),
    'sales', jsonb_build_object(
        'allTimeKobo', (SELECT COALESCE(sum(subtotal_kobo), 0)::bigint FROM live),
        'periodKobo', (SELECT COALESCE(sum(sales_kobo), 0)::bigint FROM series),
        'periodOrders', (SELECT COALESCE(sum(orders), 0)::int FROM series),
        'previousKobo', (SELECT COALESCE(sum(l.subtotal_kobo), 0)::bigint FROM live l, t
                          WHERE l.day <= t.today - p_days AND l.day > t.today - 2 * p_days),
        'series', COALESCE((SELECT jsonb_agg(jsonb_build_object('day', to_char(day, 'YYYY-MM-DD'), 'salesKobo', sales_kobo, 'orders', orders) ORDER BY day) FROM series), '[]'::jsonb)),
    'topProducts', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'productId', top.product_id, 'name', top.name, 'units', top.units, 'revenueKobo', top.revenue_kobo,
        'imageKey', (SELECT i.storage_key FROM product_images i WHERE i.product_id = top.product_id ORDER BY i.position LIMIT 1))
        ORDER BY top.revenue_kobo DESC, top.units DESC) FROM top), '[]'::jsonb)
  )
$$;

-- ---------------------------------------------------------------------------------------------
-- Access: service_role only
-- ---------------------------------------------------------------------------------------------

REVOKE ALL ON admin_categories_v, admin_products_v FROM PUBLIC, anon, authenticated;
GRANT SELECT ON admin_categories_v, admin_products_v TO service_role;

DO $$
DECLARE
  f record;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS sig
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('category_set_loyalty', 'product_set_loyalty', 'wholesaler_overview')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
