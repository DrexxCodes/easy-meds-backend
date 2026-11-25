-- Read models for the API. supabase-js cannot express joins, lateral lookups or JSON aggregates,
-- so each shape the API reads is a view. Views are security_invoker, and nothing here is granted to
-- anon or authenticated, so they are reachable only with the service role key held by the API.

CREATE FUNCTION like_escape(p text) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$ SELECT replace(replace(replace(p, '\', '\\'), '%', '\%'), '_', '\_') $$;

-- A product with its category, seller and images. is_public is the one rule for "visible to buyers":
-- active, in date, and sold by a verified wholesaler.
CREATE VIEW product_listing_v WITH (security_invoker = true) AS
SELECT p.id, p.wholesaler_id, p.category_id, p.name, p.generic_name, p.description, p.pack_description,
       p.price_kobo, p.stock, p.expiry_date, p.drug_class, p.eligible_for_points, p.status, p.created_at, p.updated_at,
       c.name AS category_name, c.slug AS category_slug,
       w.business_name, w.slug AS store_slug, w.city,
       COALESCE((SELECT array_agg(i.storage_key ORDER BY i.position) FROM product_images i WHERE i.product_id = p.id), '{}') AS image_keys,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified') AS is_public
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE VIEW store_public_v WITH (security_invoker = true) AS
SELECT w.user_id, w.business_name, w.slug, w.city, w.about,
       (SELECT count(*) FROM product_listing_v l WHERE l.wholesaler_id = w.user_id AND l.is_public) AS product_count
  FROM wholesaler_profiles w
  JOIN users u ON u.id = w.user_id
 WHERE u.status = 'verified';

-- "purchasable" is the single rule for whether a line may stay in a cart or be bought.
CREATE VIEW cart_lines_v WITH (security_invoker = true) AS
SELECT ci.user_id, ci.product_id, ci.quantity, p.name, p.pack_description, p.price_kobo, p.stock, p.drug_class, p.eligible_for_points,
       p.wholesaler_id, w.business_name, w.slug AS store_slug,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified') AS purchasable,
       (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1) AS image_key
  FROM cart_items ci
  JOIN products p ON p.id = ci.product_id
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id;

-- One payment with its checkout, buyer and newest status. Every payment has an 'initialized' event from the
-- moment it exists, so the lateral join never drops a row.
CREATE VIEW payment_overview_v WITH (security_invoker = true) AS
SELECT p.id, p.checkout_id, p.ref, p.amount_kobo, p.access_code, p.authorization_url, p.paid_at, p.created_at,
       c.buyer_id, c.settings_version, u.email AS buyer_email, e.status
  FROM payments p
  JOIN checkouts c ON c.id = p.checkout_id
  JOIN users u ON u.id = c.buyer_id
  JOIN LATERAL (SELECT status FROM payment_events WHERE payment_id = p.id ORDER BY id DESC LIMIT 1) e ON true;

CREATE VIEW order_details_v WITH (security_invoker = true) AS
SELECT o.id, o.buyer_id, o.wholesaler_id, o.status, o.subtotal_kobo, o.delivery_fee_kobo, o.needs_prescription, o.created_at, o.checkout_id,
       w.business_name, w.slug AS store_slug, p.ref, p.id AS payment_id, e.status AS payment_status,
       c.delivery_address, c.delivery_city, c.delivery_phone,
       c.total_kobo, c.buyer_fee_kobo, c.subtotal_kobo AS checkout_subtotal_kobo, c.delivery_kobo AS checkout_delivery_kobo,
       b.full_name AS buyer_name, b.phone AS buyer_phone,
       COALESCE((SELECT json_agg(json_build_object('productId', i.product_id, 'name', i.name, 'packDescription', i.pack_description,
                  'unitPriceKobo', i.unit_price_kobo, 'quantity', i.quantity, 'lineTotalKobo', i.line_total_kobo) ORDER BY i.name)
                  FROM order_items i WHERE i.order_id = o.id), '[]'::json) AS items
  FROM orders o
  JOIN wholesaler_profiles w ON w.user_id = o.wholesaler_id
  JOIN checkouts c ON c.id = o.checkout_id
  JOIN payments p ON p.checkout_id = o.checkout_id
  JOIN users b ON b.id = o.buyer_id
  JOIN LATERAL (SELECT status FROM payment_events WHERE payment_id = p.id ORDER BY id DESC LIMIT 1) e ON true;

-- search_text lets the admin screen search several columns with one plain ILIKE, so user input never has to be
-- placed inside a PostgREST or() filter string.
CREATE VIEW admin_users_v WITH (security_invoker = true) AS
SELECT u.id, u.email, u.full_name, u.phone, u.role, u.admin_role, u.status, u.created_at,
       w.business_name, w.slug,
       (SELECT v.status FROM verification_submissions v WHERE v.user_id = u.id ORDER BY v.created_at DESC LIMIT 1) AS verification_status,
       lower(concat_ws(' ', u.email, u.full_name, w.business_name, w.slug)) AS search_text
  FROM users u
  LEFT JOIN wholesaler_profiles w ON w.user_id = u.id;

CREATE VIEW verification_queue_v WITH (security_invoker = true) AS
SELECT v.id, v.user_id, v.kind, v.number, v.document_key, v.status, v.reason, v.created_at,
       u.email, u.full_name, u.phone, u.role, w.business_name, w.slug
  FROM verification_submissions v
  JOIN users u ON u.id = v.user_id
  LEFT JOIN wholesaler_profiles w ON w.user_id = u.id;

CREATE VIEW admin_audit_v WITH (security_invoker = true) AS
SELECT a.id, a.action, a.target_type, a.target_id, a.details, a.created_at, u.email AS actor_email
  FROM admin_audit_log a
  JOIN users u ON u.id = a.actor_id;

REVOKE ALL ON product_listing_v, store_public_v, cart_lines_v, payment_overview_v, order_details_v,
              admin_users_v, verification_queue_v, admin_audit_v FROM PUBLIC, anon, authenticated;
GRANT SELECT ON product_listing_v, store_public_v, cart_lines_v, payment_overview_v, order_details_v,
                admin_users_v, verification_queue_v, admin_audit_v TO service_role;
REVOKE ALL ON FUNCTION like_escape(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION like_escape(text) TO service_role;
