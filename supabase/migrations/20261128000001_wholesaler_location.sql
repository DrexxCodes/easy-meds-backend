-- Phase 6b: a wholesaler's place is a state, a city and a street address (it used to be one optional city).
--
-- The three columns stay nullable because wholesalers who signed up earlier have no state or address. The API requires
-- all three at signup and whenever the store profile saves them, so every wholesaler is brought up to date the next
-- time they open their store profile. The list of valid states lives in the API (src/config/nigeria.ts).

ALTER TABLE wholesaler_profiles ADD COLUMN state text, ADD COLUMN address text;

-- register_account gains two trailing parameters. A new argument list is a different function, so the old one goes.
DROP FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text);

CREATE FUNCTION register_account(
  p_id uuid, p_email text, p_full_name text, p_phone text, p_role user_role,
  p_kind verification_kind, p_number text,
  p_business_name text DEFAULT NULL, p_slug text DEFAULT NULL, p_city text DEFAULT NULL,
  p_state text DEFAULT NULL, p_address text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_role NOT IN ('customer', 'wholesaler') THEN
    PERFORM raise_app_error('bad_role');
  END IF;

  INSERT INTO users (id, email, full_name, phone, role) VALUES (p_id, p_email, p_full_name, p_phone, p_role);

  IF p_role = 'customer' THEN
    INSERT INTO buyer_profiles (user_id, pcn_number, business_name) VALUES (p_id, p_number, p_business_name);
  ELSE
    INSERT INTO wholesaler_profiles (user_id, business_name, slug, cac_number, premises_number, city, state, address)
    VALUES (p_id, p_business_name, p_slug,
            CASE WHEN p_kind = 'cac' THEN p_number END,
            CASE WHEN p_kind = 'premises' THEN p_number END,
            p_city, p_state, p_address);
  END IF;

  INSERT INTO verification_submissions (user_id, kind, number) VALUES (p_id, p_kind, p_number);
END $$;

REVOKE ALL ON FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION register_account(uuid, text, text, text, user_role, verification_kind, text, text, text, text, text, text) TO service_role;

-- Read models: new columns go at the end, which is what CREATE OR REPLACE VIEW allows. Existing grants stay.
CREATE OR REPLACE VIEW product_listing_v WITH (security_invoker = true) AS
SELECT p.id, p.wholesaler_id, p.category_id, p.name, p.generic_name, p.description, p.pack_description,
       p.price_kobo, p.stock, p.expiry_date, p.drug_class,
       CASE c.loyalty_policy WHEN 'always_on' THEN true WHEN 'always_off' THEN false ELSE p.eligible_for_points END AS eligible_for_points,
       p.status, p.created_at, p.updated_at,
       c.name AS category_name, c.slug AS category_slug,
       w.business_name, w.slug AS store_slug, w.city,
       COALESCE((SELECT array_agg(i.storage_key ORDER BY i.position) FROM product_images i WHERE i.product_id = p.id), '{}') AS image_keys,
       (p.status = 'active' AND p.expiry_date > CURRENT_DATE AND u.status = 'verified') AS is_public,
       w.logo_key AS store_logo_key,
       w.state AS store_state
  FROM products p
  JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
  JOIN users u ON u.id = p.wholesaler_id
  LEFT JOIN categories c ON c.id = p.category_id;

CREATE OR REPLACE VIEW store_public_v WITH (security_invoker = true) AS
SELECT w.user_id, w.business_name, w.slug, w.city, w.about,
       (SELECT count(*) FROM product_listing_v l WHERE l.wholesaler_id = w.user_id AND l.is_public) AS product_count,
       w.logo_key, w.cover_key,
       w.state, w.address
  FROM wholesaler_profiles w
  JOIN users u ON u.id = w.user_id
 WHERE u.status = 'verified';
