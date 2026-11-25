-- Atomic units of work, called by the API with supabase.rpc().
-- supabase-js (PostgREST) cannot hold a transaction or a row lock across calls, so anything that must change
-- several rows together, or must lock a row first, is one function here. Each function is one transaction.
--
-- Rules the API keeps: it decides what is allowed (pricing, transition tables, validation) and these functions
-- re-check state under a lock, so two requests can never both win.
--
-- Errors: expected failures raise SQLSTATE P0001 with the message set to a machine code (for example
-- 'already_in_review'). Optional JSON in DETAIL carries extra facts. Unique violations surface as 23505.
--
-- Access: every function is callable by service_role only.

CREATE FUNCTION raise_app_error(p_code text, p_detail jsonb DEFAULT NULL) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  -- RAISE rejects a NULL DETAIL, so an empty one is passed as an empty string.
  RAISE EXCEPTION '%', p_code USING ERRCODE = 'P0001', DETAIL = COALESCE(p_detail::text, '');
END $$;

CREATE FUNCTION write_audit(p_actor uuid, p_action text, p_target_type text, p_target_id text, p_details jsonb DEFAULT '{}'::jsonb) RETURNS void
LANGUAGE sql
AS $$
  INSERT INTO admin_audit_log (actor_id, action, target_type, target_id, details)
  VALUES (p_actor, p_action, p_target_type, p_target_id, COALESCE(p_details, '{}'::jsonb))
$$;

-- ---------------------------------------------------------------------------------------------
-- Identity
-- ---------------------------------------------------------------------------------------------

-- Profile rows for a user that already exists in Supabase Auth. The first review submission is created with it.
-- Customers pass p_kind = 'pcn'. Wholesalers pass 'cac' or 'premises'.
CREATE FUNCTION register_account(
  p_id uuid, p_email text, p_full_name text, p_phone text, p_role user_role,
  p_kind verification_kind, p_number text,
  p_business_name text DEFAULT NULL, p_slug text DEFAULT NULL, p_city text DEFAULT NULL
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
    INSERT INTO wholesaler_profiles (user_id, business_name, slug, cac_number, premises_number, city)
    VALUES (p_id, p_business_name, p_slug,
            CASE WHEN p_kind = 'cac' THEN p_number END,
            CASE WHEN p_kind = 'premises' THEN p_number END,
            p_city);
  END IF;

  INSERT INTO verification_submissions (user_id, kind, number) VALUES (p_id, p_kind, p_number);
END $$;

CREATE FUNCTION verification_resubmit(p_user uuid, p_kind verification_kind, p_number text, p_document_key text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_latest verification_status;
BEGIN
  -- Serialises two quick submissions from the same user.
  PERFORM 1 FROM users WHERE id = p_user FOR UPDATE;

  SELECT status INTO v_latest FROM verification_submissions WHERE user_id = p_user ORDER BY created_at DESC LIMIT 1;
  IF v_latest IN ('submitted', 'under_review') THEN PERFORM raise_app_error('already_in_review'); END IF;
  IF v_latest = 'verified' THEN PERFORM raise_app_error('already_verified'); END IF;

  IF p_kind = 'pcn' THEN
    UPDATE buyer_profiles SET pcn_number = p_number WHERE user_id = p_user;
  ELSIF p_kind = 'cac' THEN
    UPDATE wholesaler_profiles SET cac_number = p_number WHERE user_id = p_user;
  ELSE
    UPDATE wholesaler_profiles SET premises_number = p_number WHERE user_id = p_user;
  END IF;

  INSERT INTO verification_submissions (user_id, kind, number, document_key) VALUES (p_user, p_kind, p_number, p_document_key);
END $$;

-- The API checks the transition table and passes the status it checked as p_expected. If the row moved in the
-- meantime the call fails instead of overwriting someone else's decision.
CREATE FUNCTION verification_decide(
  p_reviewer uuid, p_id uuid, p_expected verification_status, p_decision verification_status, p_reason text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_sub verification_submissions%ROWTYPE;
  v_user_status account_status;
BEGIN
  SELECT * INTO v_sub FROM verification_submissions WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  IF v_sub.status <> p_expected THEN PERFORM raise_app_error('state_changed'); END IF;

  UPDATE verification_submissions
     SET status = p_decision, reason = p_reason, reviewed_by = p_reviewer, reviewed_at = now()
   WHERE id = p_id;

  -- Account status follows verification, but never overrides a suspension or block.
  SELECT status INTO v_user_status FROM users WHERE id = v_sub.user_id FOR UPDATE;
  IF v_user_status = 'pending' AND p_decision = 'verified' THEN
    UPDATE users SET status = 'verified', updated_at = now() WHERE id = v_sub.user_id;
  ELSIF v_user_status = 'verified' AND p_decision IN ('rejected', 'revoked') THEN
    UPDATE users SET status = 'pending', updated_at = now() WHERE id = v_sub.user_id;
  END IF;

  PERFORM write_audit(p_reviewer, 'verification.' || p_decision::text, 'user', v_sub.user_id::text,
    jsonb_build_object('submissionId', v_sub.id, 'kind', v_sub.kind, 'reason', p_reason));
END $$;

-- Returns the status the account had before.
CREATE FUNCTION admin_set_status(p_actor uuid, p_target uuid, p_status account_status, p_reason text) RETURNS account_status
LANGUAGE plpgsql
AS $$
DECLARE
  v_user users%ROWTYPE;
  v_latest verification_status;
BEGIN
  SELECT * INTO v_user FROM users WHERE id = p_target FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  -- "Verified" can only be restored for someone whose verification is approved, never as a shortcut around review.
  IF p_status = 'verified' AND v_user.role <> 'admin' THEN
    SELECT status INTO v_latest FROM verification_submissions WHERE user_id = p_target ORDER BY created_at DESC LIMIT 1;
    IF v_latest IS DISTINCT FROM 'verified' THEN PERFORM raise_app_error('not_verified'); END IF;
  END IF;

  UPDATE users SET status = p_status, updated_at = now() WHERE id = p_target;
  PERFORM write_audit(p_actor, 'user.' || p_status::text, 'user', p_target::text,
    jsonb_build_object('from', v_user.status, 'reason', p_reason));
  RETURN v_user.status;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Settings and categories
-- ---------------------------------------------------------------------------------------------

-- Settings rows are never updated: each save is a new version. Two admins saving the same next version
-- collide on the unique version column (23505), which the API reports as a conflict.
CREATE FUNCTION settings_publish(p_actor uuid, p_version integer, p_settings jsonb, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO platform_settings
    (version, buyer_fee_bps, buyer_fee_flat_kobo, withdrawal_fee_bps, withdrawal_fee_flat_kobo,
     delivery_fee_kobo, hold_hours, coins_per_naira, reserved_slugs, changed_by)
  VALUES
    (p_version, (p_settings->>'buyer_fee_bps')::int, (p_settings->>'buyer_fee_flat_kobo')::bigint,
     (p_settings->>'withdrawal_fee_bps')::int, (p_settings->>'withdrawal_fee_flat_kobo')::bigint,
     (p_settings->>'delivery_fee_kobo')::bigint, (p_settings->>'hold_hours')::int, (p_settings->>'coins_per_naira')::numeric,
     ARRAY(SELECT jsonb_array_elements_text(p_settings->'reserved_slugs')), p_actor);
  PERFORM write_audit(p_actor, 'settings.update', 'platform_settings', p_version::text, p_audit);
END $$;

CREATE FUNCTION category_create(p_actor uuid, p_name text, p_slug text, p_sort integer, p_audit jsonb) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO categories (name, slug, sort_order) VALUES (p_name, p_slug, p_sort) RETURNING id INTO v_id;
  PERFORM write_audit(p_actor, 'category.create', 'category', v_id::text, p_audit);
  RETURN v_id;
END $$;

CREATE FUNCTION category_update(p_actor uuid, p_id uuid, p_name text, p_sort integer, p_active boolean, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE categories
     SET name = COALESCE(p_name, name), sort_order = COALESCE(p_sort, sort_order), active = COALESCE(p_active, active)
   WHERE id = p_id;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  PERFORM write_audit(p_actor, 'category.update', 'category', p_id::text, p_audit);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Catalog
-- ---------------------------------------------------------------------------------------------

CREATE FUNCTION product_create(p_wholesaler uuid, p_fields jsonb, p_image_keys text[]) RETURNS uuid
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
          (p_fields->>'eligible_for_points')::boolean, (p_fields->>'status')::product_status)
  RETURNING id INTO v_id;

  FOR i IN 1 .. COALESCE(array_length(p_image_keys, 1), 0) LOOP
    INSERT INTO product_images (product_id, storage_key, position) VALUES (v_id, p_image_keys[i], i - 1);
  END LOOP;
  RETURN v_id;
END $$;

-- p_fields holds only the keys to change (snake_case column names, null clears a nullable column).
-- p_image_keys = NULL leaves the images alone. Scoped by wholesaler, and an archived product cannot be edited.
CREATE FUNCTION product_update(p_wholesaler uuid, p_id uuid, p_fields jsonb, p_image_keys text[] DEFAULT NULL) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_cur products%ROWTYPE;
  v_new products%ROWTYPE;
  i integer;
BEGIN
  SELECT * INTO v_cur FROM products WHERE id = p_id AND wholesaler_id = p_wholesaler AND status <> 'archived' FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  v_new := jsonb_populate_record(v_cur, p_fields - ARRAY['id', 'wholesaler_id', 'created_at', 'updated_at']);
  UPDATE products
     SET name = v_new.name, generic_name = v_new.generic_name, description = v_new.description,
         pack_description = v_new.pack_description, category_id = v_new.category_id, price_kobo = v_new.price_kobo,
         stock = v_new.stock, expiry_date = v_new.expiry_date, drug_class = v_new.drug_class,
         eligible_for_points = v_new.eligible_for_points, status = v_new.status, updated_at = now()
   WHERE id = p_id;

  IF p_image_keys IS NOT NULL THEN
    DELETE FROM product_images WHERE product_id = p_id;
    FOR i IN 1 .. COALESCE(array_length(p_image_keys, 1), 0) LOOP
      INSERT INTO product_images (product_id, storage_key, position) VALUES (p_id, p_image_keys[i], i - 1);
    END LOOP;
  END IF;
END $$;

-- Public listing with typo-tolerant search. Returns { total, items } so one round trip gives a page and its count.
-- Without a search term the order is newest first. With one, best match first. A price sort overrides both.
CREATE FUNCTION catalog_search(
  p_q text, p_category text, p_store text, p_sort text, p_limit integer, p_offset integer
) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = public, extensions
AS $$
  WITH q AS (SELECT NULLIF(btrim(p_q), '') AS term),
  matched AS (
    SELECT v.*,
           CASE WHEN q.term IS NULL THEN 0
                ELSE GREATEST(similarity(v.name, q.term), similarity(COALESCE(v.generic_name, ''), q.term)) END AS rank
      FROM product_listing_v v, q
     WHERE v.is_public
       AND (p_category IS NULL OR v.category_slug = p_category)
       AND (p_store IS NULL OR v.store_slug = p_store)
       AND (q.term IS NULL
            OR v.name ILIKE '%' || like_escape(q.term) || '%'
            OR v.generic_name ILIKE '%' || like_escape(q.term) || '%'
            OR v.name % q.term
            OR v.generic_name % q.term)
  ),
  ordered AS (
    SELECT m.*, row_number() OVER (
             ORDER BY CASE WHEN p_sort = 'price_asc' THEN m.price_kobo END ASC,
                      CASE WHEN p_sort = 'price_desc' THEN m.price_kobo END DESC,
                      CASE WHEN p_sort NOT IN ('price_asc', 'price_desc') THEN m.rank END DESC,
                      m.created_at DESC, m.id) AS ord
      FROM matched m
  )
  SELECT jsonb_build_object(
    'total', (SELECT count(*) FROM matched),
    'items', COALESCE((SELECT jsonb_agg(to_jsonb(o) - 'rank' - 'ord' ORDER BY o.ord)
                         FROM ordered o WHERE o.ord > p_offset AND o.ord <= p_offset + p_limit), '[]'::jsonb))
$$;

-- ---------------------------------------------------------------------------------------------
-- Checkout and payments
-- ---------------------------------------------------------------------------------------------

-- Turns the buyer's cart into one checkout, one order per wholesaler and one payment, reserving stock.
-- The API prices the cart and passes the result in p_pricing:
--   { subtotalKobo, discountKobo, buyerFeeKobo, deliveryKobo, totalKobo, orders: [{ wholesalerId, subtotalKobo, deliveryFeeKobo }] }
-- Under row locks this function re-reads the cart, refuses if anything is unavailable or short on stock, and refuses
-- if the cart no longer adds up to the prices that were quoted ('cart_changed').
-- 'cart_invalid' carries { issues: [...] } in DETAIL. 'ref_collision' means the reference was taken: retry with a new one.
CREATE FUNCTION checkout_create(
  p_buyer uuid, p_settings_version integer, p_pricing jsonb, p_ref text,
  p_address text, p_city text, p_phone text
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

  INSERT INTO checkouts (buyer_id, settings_version, subtotal_kobo, discount_kobo, buyer_fee_kobo, delivery_kobo, total_kobo,
                         delivery_address, delivery_city, delivery_phone)
  VALUES (p_buyer, p_settings_version, (p_pricing->>'subtotalKobo')::bigint, (p_pricing->>'discountKobo')::bigint,
          (p_pricing->>'buyerFeeKobo')::bigint, (p_pricing->>'deliveryKobo')::bigint, (p_pricing->>'totalKobo')::bigint,
          p_address, p_city, p_phone)
  RETURNING id INTO v_checkout;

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

-- Cancels the unpaid orders of a checkout and puts their stock back. Internal helper for payment_apply_outcome.
CREATE FUNCTION release_checkout(p_checkout uuid) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_ids uuid[];
BEGIN
  WITH c AS (
    UPDATE orders SET status = 'cancelled', updated_at = now()
     WHERE checkout_id = p_checkout AND status = 'awaiting_payment' RETURNING id
  ) SELECT array_agg(id) INTO v_ids FROM c;

  IF v_ids IS NULL THEN RETURN; END IF;
  UPDATE products p SET stock = p.stock + s.qty
    FROM (SELECT oi.product_id, SUM(oi.quantity)::int AS qty FROM order_items oi WHERE oi.order_id = ANY (v_ids) GROUP BY oi.product_id) s
   WHERE p.id = s.product_id;
END $$;

-- The one place a payment changes state. Runs under a row lock on the payment, so a webhook, the buyer's return
-- visit and the background job can all call it for the same reference safely. Returns the resulting status.
--   p_status: 'success' | 'failed' | 'abandoned'. For 'success' the amount and currency Paystack reported are checked.
CREATE FUNCTION payment_apply_outcome(
  p_ref text, p_status text, p_amount_kobo bigint DEFAULT NULL, p_currency text DEFAULT NULL, p_paid_at timestamptz DEFAULT NULL
) RETURNS payment_status
LANGUAGE plpgsql
AS $$
DECLARE
  v_pay payments%ROWTYPE;
  v_version integer;
  v_current payment_status;
  v_late boolean;
  v_paid_at timestamptz;
  v_hold_hours integer;
  v_hold_until timestamptz;
  v_day date;
  v_orders jsonb;
  o jsonb;
BEGIN
  SELECT * INTO v_pay FROM payments WHERE ref = p_ref FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  SELECT settings_version INTO v_version FROM checkouts WHERE id = v_pay.checkout_id;

  SELECT status INTO v_current FROM payment_events WHERE payment_id = v_pay.id ORDER BY id DESC LIMIT 1;

  IF p_status = 'success' THEN
    IF v_current IN ('success', 'held', 'payable', 'withdrawn') THEN RETURN v_current; END IF;

    IF p_amount_kobo IS DISTINCT FROM v_pay.amount_kobo OR (p_currency IS NOT NULL AND p_currency <> 'NGN') THEN
      -- Money and order disagree: never credit. The event carries both amounts for the finance team.
      INSERT INTO payment_events (payment_id, status, details)
      VALUES (v_pay.id, 'failed', jsonb_build_object('reason', 'amount_mismatch', 'expectedKobo', v_pay.amount_kobo,
                                                     'paidKobo', p_amount_kobo, 'currency', p_currency));
      IF v_current IN ('initialized', 'pending') THEN PERFORM release_checkout(v_pay.checkout_id); END IF;
      RETURN 'failed';
    END IF;

    v_late := v_current NOT IN ('initialized', 'pending');
    v_paid_at := COALESCE(p_paid_at, now());
    INSERT INTO payment_events (payment_id, status, details) VALUES (v_pay.id, 'success', jsonb_build_object('late', v_late));
    UPDATE payments SET paid_at = v_paid_at WHERE id = v_pay.id;

    WITH prev AS (
      SELECT id, status FROM orders WHERE checkout_id = v_pay.checkout_id AND status IN ('awaiting_payment', 'cancelled') FOR UPDATE
    ), upd AS (
      UPDATE orders o SET status = 'paid', updated_at = now()
        FROM prev WHERE o.id = prev.id
      RETURNING o.id, o.wholesaler_id, o.subtotal_kobo, prev.status AS was
    ) SELECT COALESCE(jsonb_agg(to_jsonb(upd)), '[]'::jsonb) INTO v_orders FROM upd;

    -- A payment that lands after we gave up re-takes the stock, never below zero.
    IF v_late THEN
      UPDATE products p SET stock = GREATEST(p.stock - s.qty, 0)
        FROM (SELECT oi.product_id, SUM(oi.quantity)::int AS qty FROM order_items oi
               WHERE oi.order_id IN (SELECT (x->>'id')::uuid FROM jsonb_array_elements(v_orders) x WHERE x->>'was' = 'cancelled')
               GROUP BY oi.product_id) s
       WHERE p.id = s.product_id;
    END IF;

    SELECT hold_hours INTO v_hold_hours FROM platform_settings WHERE version = v_version;
    v_hold_until := v_paid_at + make_interval(hours => v_hold_hours);
    v_day := (v_paid_at AT TIME ZONE 'Africa/Lagos')::date;

    -- Each wholesaler is credited their subtotal in full. Buyer fee, delivery and any discount stay with the platform.
    FOR o IN SELECT * FROM jsonb_array_elements(v_orders) LOOP
      INSERT INTO wallet_ledger (wholesaler_id, order_id, payment_id, type, amount_kobo, hold_until, lagos_day)
      VALUES ((o->>'wholesaler_id')::uuid, (o->>'id')::uuid, v_pay.id, 'sale', (o->>'subtotal_kobo')::bigint, v_hold_until, v_day)
      ON CONFLICT DO NOTHING;
    END LOOP;

    INSERT INTO payment_events (payment_id, status, details)
    VALUES (v_pay.id, 'held', jsonb_build_object('holdUntil', to_char(v_hold_until AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'), 'lagosDay', v_day));
    RETURN 'held';
  END IF;

  -- failed or abandoned: only an open payment can be closed this way.
  IF v_current NOT IN ('initialized', 'pending') THEN RETURN v_current; END IF;
  INSERT INTO payment_events (payment_id, status) VALUES (v_pay.id, p_status::payment_status);
  PERFORM release_checkout(v_pay.checkout_id);
  RETURN p_status::payment_status;
END $$;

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
     WHERE n.nspname = 'public'
       AND p.proname IN ('raise_app_error', 'write_audit', 'register_account', 'verification_resubmit', 'verification_decide',
                         'admin_set_status', 'settings_publish', 'category_create', 'category_update', 'product_create',
                         'product_update', 'catalog_search', 'checkout_create', 'release_checkout', 'payment_apply_outcome')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
