-- Phase 6: inventory.
--
-- 1. Cost price. A seller records what a drug cost them next to what they sell it for. It lives only on products and
--    order_items. No view the buyer side reads (product_listing_v, cart_lines_v, catalog_search) carries it, and the
--    seller's own reads fetch it through the inventory functions below.
-- 2. Stock ledger (stock_movements). Every change to products.stock writes one row, whoever made it: the seller from the
--    inventory screen, checkout reserving stock, a cancelled order returning it. It is done by a trigger so no code path
--    can change stock without leaving a trail, and the checkout and payment functions needed no change.
-- 3. Price history (product_price_history). Every change to the selling price or the cost price writes a row, by the same
--    trigger.
-- 4. Stock and prices change only through inventory_adjust_stock and inventory_set_prices. product_update no longer touches
--    stock, price or cost, so the drug form cannot bypass the audit trail.
-- 5. order_items.unit_cost_kobo: the cost of the drug when it was bought, copied at checkout like the price is, so profit on
--    an old order never moves when the seller changes the cost later.
-- 6. inventory_list and inventory_detail feed the inventory screen.

-- ---------------------------------------------------------------------------------------------
-- 1. Cost price
-- ---------------------------------------------------------------------------------------------

-- Nullable: drugs listed before this migration have no cost yet. The API requires one for every new drug.
ALTER TABLE products ADD COLUMN cost_price_kobo bigint CHECK (cost_price_kobo IS NULL OR cost_price_kobo > 0);
ALTER TABLE order_items ADD COLUMN unit_cost_kobo bigint CHECK (unit_cost_kobo IS NULL OR unit_cost_kobo > 0);

CREATE FUNCTION order_items_cost_snapshot() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.unit_cost_kobo IS NULL THEN
    SELECT cost_price_kobo INTO NEW.unit_cost_kobo FROM products WHERE id = NEW.product_id;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER order_items_cost_snapshot_trg BEFORE INSERT ON order_items
  FOR EACH ROW EXECUTE FUNCTION order_items_cost_snapshot();

-- ---------------------------------------------------------------------------------------------
-- 2 and 3. The two audit trails
-- ---------------------------------------------------------------------------------------------

-- kind: opening (stock when the drug was added, or when tracking began), restock (seller added units), writeoff (seller
-- removed units), set (seller set a new total), sale (checkout reserved units), order_release (an unpaid order was cancelled
-- and its units came back).
CREATE TABLE stock_movements (
  id             bigserial PRIMARY KEY,
  product_id     uuid NOT NULL REFERENCES products(id),
  wholesaler_id  uuid NOT NULL REFERENCES users(id),
  kind           text NOT NULL CHECK (kind IN ('opening', 'restock', 'writeoff', 'set', 'sale', 'order_release')),
  delta          integer NOT NULL,
  stock_before   integer NOT NULL CHECK (stock_before >= 0),
  stock_after    integer NOT NULL CHECK (stock_after >= 0),
  note           text,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX stock_movements_product_idx ON stock_movements (product_id, id DESC);
CREATE INDEX stock_movements_wholesaler_idx ON stock_movements (wholesaler_id, created_at DESC);
CREATE TRIGGER stock_movements_no_update BEFORE UPDATE OR DELETE ON stock_movements
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

CREATE TABLE product_price_history (
  id             bigserial PRIMARY KEY,
  product_id     uuid NOT NULL REFERENCES products(id),
  wholesaler_id  uuid NOT NULL REFERENCES users(id),
  kind           text NOT NULL CHECK (kind IN ('price', 'cost')),
  old_kobo       bigint,
  new_kobo       bigint NOT NULL CHECK (new_kobo > 0),
  note           text,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX product_price_history_product_idx ON product_price_history (product_id, id DESC);
CREATE TRIGGER product_price_history_no_update BEFORE UPDATE OR DELETE ON product_price_history
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

ALTER TABLE stock_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE product_price_history ENABLE ROW LEVEL SECURITY;

-- The inventory functions pass their reason and note to this trigger through two settings that last for one transaction
-- (app.stock_kind, app.audit_note). A change with no setting is the system's own: units leaving are a sale (checkout
-- reserving them), units coming back are an order release.
CREATE FUNCTION products_audit() RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_kind text := NULLIF(current_setting('app.stock_kind', true), '');
  v_note text := NULLIF(current_setting('app.audit_note', true), '');
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO stock_movements (product_id, wholesaler_id, kind, delta, stock_before, stock_after, note)
    VALUES (NEW.id, NEW.wholesaler_id, 'opening', NEW.stock, 0, NEW.stock, 'Opening stock');
    INSERT INTO product_price_history (product_id, wholesaler_id, kind, old_kobo, new_kobo, note)
    VALUES (NEW.id, NEW.wholesaler_id, 'price', NULL, NEW.price_kobo, 'Starting price');
    IF NEW.cost_price_kobo IS NOT NULL THEN
      INSERT INTO product_price_history (product_id, wholesaler_id, kind, old_kobo, new_kobo, note)
      VALUES (NEW.id, NEW.wholesaler_id, 'cost', NULL, NEW.cost_price_kobo, 'Starting cost');
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.stock IS DISTINCT FROM OLD.stock THEN
    INSERT INTO stock_movements (product_id, wholesaler_id, kind, delta, stock_before, stock_after, note)
    VALUES (NEW.id, NEW.wholesaler_id,
            COALESCE(v_kind, CASE WHEN NEW.stock < OLD.stock THEN 'sale' ELSE 'order_release' END),
            NEW.stock - OLD.stock, OLD.stock, NEW.stock, v_note);
  END IF;

  IF NEW.price_kobo IS DISTINCT FROM OLD.price_kobo THEN
    INSERT INTO product_price_history (product_id, wholesaler_id, kind, old_kobo, new_kobo, note)
    VALUES (NEW.id, NEW.wholesaler_id, 'price', OLD.price_kobo, NEW.price_kobo, v_note);
  END IF;

  IF NEW.cost_price_kobo IS DISTINCT FROM OLD.cost_price_kobo AND NEW.cost_price_kobo IS NOT NULL THEN
    INSERT INTO product_price_history (product_id, wholesaler_id, kind, old_kobo, new_kobo, note)
    VALUES (NEW.id, NEW.wholesaler_id, 'cost', OLD.cost_price_kobo, NEW.cost_price_kobo, v_note);
    -- The first time a cost is set, the orders that were placed without one take it, so profit can be worked out for them.
    IF OLD.cost_price_kobo IS NULL THEN
      UPDATE order_items SET unit_cost_kobo = NEW.cost_price_kobo WHERE product_id = NEW.id AND unit_cost_kobo IS NULL;
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER products_audit_insert_trg AFTER INSERT ON products
  FOR EACH ROW EXECUTE FUNCTION products_audit();
CREATE TRIGGER products_audit_update_trg AFTER UPDATE OF stock, price_kobo, cost_price_kobo ON products
  FOR EACH ROW EXECUTE FUNCTION products_audit();

-- Drugs that exist already get a first row in each trail, so every graph has a starting point.
INSERT INTO stock_movements (product_id, wholesaler_id, kind, delta, stock_before, stock_after, note)
SELECT id, wholesaler_id, 'opening', stock, 0, stock, 'Opening balance when inventory tracking began' FROM products;
INSERT INTO product_price_history (product_id, wholesaler_id, kind, old_kobo, new_kobo, note)
SELECT id, wholesaler_id, 'price', NULL, price_kobo, 'Price when inventory tracking began' FROM products;

-- ---------------------------------------------------------------------------------------------
-- 4. Creating and editing a drug
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION product_create(p_wholesaler uuid, p_fields jsonb, p_image_keys text[]) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_id uuid;
  i integer;
BEGIN
  INSERT INTO products (wholesaler_id, category_id, name, generic_name, description, pack_description,
                        price_kobo, cost_price_kobo, stock, expiry_date, drug_class, eligible_for_points, status)
  VALUES (p_wholesaler, (p_fields->>'category_id')::uuid, p_fields->>'name', p_fields->>'generic_name',
          p_fields->>'description', p_fields->>'pack_description', (p_fields->>'price_kobo')::bigint,
          (p_fields->>'cost_price_kobo')::bigint,
          (p_fields->>'stock')::int, (p_fields->>'expiry_date')::date, (p_fields->>'drug_class')::drug_class,
          COALESCE((p_fields->>'eligible_for_points')::boolean, false), (p_fields->>'status')::product_status)
  RETURNING id INTO v_id;

  FOR i IN 1 .. COALESCE(array_length(p_image_keys, 1), 0) LOOP
    INSERT INTO product_images (product_id, storage_key, position) VALUES (v_id, p_image_keys[i], i - 1);
  END LOOP;
  RETURN v_id;
END $$;

-- Same as before, except stock, price and cost are no longer changed here (they are not in the SET list, so a key for them
-- in p_fields is ignored). They change through inventory_adjust_stock and inventory_set_prices, which leave the audit trail.
CREATE OR REPLACE FUNCTION product_update(p_wholesaler uuid, p_id uuid, p_fields jsonb, p_image_keys text[] DEFAULT NULL) RETURNS void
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
         pack_description = v_new.pack_description, category_id = v_new.category_id,
         expiry_date = v_new.expiry_date, drug_class = v_new.drug_class,
         eligible_for_points = v_new.eligible_for_points, status = v_new.status, updated_at = now()
   WHERE id = p_id;

  IF p_image_keys IS NOT NULL THEN
    DELETE FROM product_images WHERE product_id = p_id;
    FOR i IN 1 .. COALESCE(array_length(p_image_keys, 1), 0) LOOP
      INSERT INTO product_images (product_id, storage_key, position) VALUES (p_id, p_image_keys[i], i - 1);
    END LOOP;
  END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Changing stock
-- ---------------------------------------------------------------------------------------------

-- p_mode 'add': p_quantity is added to what is on the shelf now (a negative number removes units, for damaged or expired
-- stock). p_mode 'set': p_quantity is the new total. The row is locked first, so a sale that lands at the same moment is
-- counted either before or after, never lost. Returns the stock before and after.
CREATE FUNCTION inventory_adjust_stock(p_wholesaler uuid, p_product uuid, p_mode text, p_quantity integer, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  v_cur integer;
  v_new integer;
  v_kind text;
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
BEGIN
  IF p_mode NOT IN ('add', 'set') THEN PERFORM raise_app_error('bad_mode'); END IF;
  IF p_quantity IS NULL THEN PERFORM raise_app_error('bad_quantity'); END IF;
  SELECT stock INTO v_cur FROM products WHERE id = p_product AND wholesaler_id = p_wholesaler AND status <> 'archived' FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  IF p_mode = 'add' THEN
    v_new := v_cur + p_quantity;
    v_kind := CASE WHEN p_quantity >= 0 THEN 'restock' ELSE 'writeoff' END;
  ELSE
    IF p_quantity < 0 THEN PERFORM raise_app_error('bad_quantity'); END IF;
    v_new := p_quantity;
    v_kind := 'set';
  END IF;

  IF v_new < 0 THEN PERFORM raise_app_error('stock_below_zero', jsonb_build_object('available', v_cur)); END IF;
  IF v_new > 10000000 THEN PERFORM raise_app_error('stock_too_high'); END IF;
  IF v_new = v_cur THEN PERFORM raise_app_error('no_change'); END IF;

  PERFORM set_config('app.stock_kind', v_kind, true);
  PERFORM set_config('app.audit_note', COALESCE(v_note, ''), true);
  UPDATE products SET stock = v_new, updated_at = now() WHERE id = p_product;
  -- Cleared straight away: these settings last for the whole transaction, and a caller may do more in it.
  PERFORM set_config('app.stock_kind', '', true);
  PERFORM set_config('app.audit_note', '', true);

  RETURN jsonb_build_object('before', v_cur, 'stock', v_new);
END $$;

-- Changes the selling price, the cost price or both. A null leaves that one alone. Cost may be set on a drug that has none.
CREATE FUNCTION inventory_set_prices(p_wholesaler uuid, p_product uuid, p_price_kobo bigint, p_cost_kobo bigint, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  v_price bigint;
  v_cost bigint;
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
BEGIN
  IF p_price_kobo IS NOT NULL AND (p_price_kobo < 100 OR p_price_kobo > 10000000000) THEN PERFORM raise_app_error('bad_price'); END IF;
  IF p_cost_kobo IS NOT NULL AND (p_cost_kobo < 1 OR p_cost_kobo > 10000000000) THEN PERFORM raise_app_error('bad_cost'); END IF;
  SELECT price_kobo, cost_price_kobo INTO v_price, v_cost
    FROM products WHERE id = p_product AND wholesaler_id = p_wholesaler AND status <> 'archived' FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  IF (p_price_kobo IS NULL OR p_price_kobo = v_price) AND (p_cost_kobo IS NULL OR p_cost_kobo IS NOT DISTINCT FROM v_cost) THEN
    PERFORM raise_app_error('no_change');
  END IF;

  PERFORM set_config('app.audit_note', COALESCE(v_note, ''), true);
  UPDATE products SET price_kobo = COALESCE(p_price_kobo, price_kobo), cost_price_kobo = COALESCE(p_cost_kobo, cost_price_kobo), updated_at = now()
   WHERE id = p_product;
  PERFORM set_config('app.audit_note', '', true);

  SELECT price_kobo, cost_price_kobo INTO v_price, v_cost FROM products WHERE id = p_product;
  RETURN jsonb_build_object('priceKobo', v_price, 'costKobo', v_cost);
END $$;

-- ---------------------------------------------------------------------------------------------
-- 6. Reads for the inventory screen
-- ---------------------------------------------------------------------------------------------

-- The seller's drugs with their stock, prices and what they have earned. Filters: p_q (name or generic name), p_category,
-- p_status (draft or active), p_level (in = more than 10 units, low = 1 to 10, out = none), p_expiry (expired, soon = within
-- 90 days, ok = later than that) and p_from / p_to, Lagos days that limit which paid orders count towards the sales figures.
-- Sales count paid, dispatched and delivered orders only, at the price and the cost they were bought at.
--
-- totals cover every drug the filters match, not just the page: the figures at the top of the screen and the PDF both use them.
--   units, stockCostKobo, stockRetailKobo, potentialProfitKobo   what is on the shelf now (cost known drugs only for cost and profit)
--   soldUnits, revenueKobo                                       all sales in the window
--   costOfSalesKobo, profitKobo, gainBps                         over the sales whose cost was known. gainBps = profit / cost, in basis points
--   uncostedRevenueKobo                                          sales with no cost on record, left out of profit and gain
--   missingCost                                                  drugs with no cost price yet
--   health                                                       counts by stock level and expiry
-- p_limit is capped at 1000 (the export asks for that many, the screen asks for a page).
CREATE FUNCTION inventory_list(
  p_wholesaler uuid, p_q text, p_category uuid, p_status text, p_level text, p_expiry text,
  p_from date, p_to date, p_sort text, p_limit integer, p_offset integer
) RETURNS jsonb
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 20), 1), 1000);
  v_offset integer := GREATEST(COALESCE(p_offset, 0), 0);
  v_q text := NULLIF(btrim(COALESCE(p_q, '')), '');
  v_today date := lagos_day(now());
BEGIN
  RETURN (
    WITH base AS (
      SELECT p.id, p.name, p.generic_name, p.pack_description, p.status::text AS status, p.stock, p.price_kobo, p.cost_price_kobo,
             p.expiry_date, p.created_at, p.admin_hidden, p.category_id, c.name AS category_name,
             (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1) AS image_key
        FROM products p
        LEFT JOIN categories c ON c.id = p.category_id
       WHERE p.wholesaler_id = p_wholesaler
         AND p.status <> 'archived'
         AND (p_status IS NULL OR p.status::text = p_status)
         AND (p_category IS NULL OR p.category_id = p_category)
         AND (v_q IS NULL OR p.name ILIKE '%' || like_escape(v_q) || '%' OR p.generic_name ILIKE '%' || like_escape(v_q) || '%')
         AND (p_level IS NULL OR (p_level = 'out' AND p.stock = 0) OR (p_level = 'low' AND p.stock BETWEEN 1 AND 10) OR (p_level = 'in' AND p.stock > 10))
         AND (p_expiry IS NULL
              OR (p_expiry = 'expired' AND p.expiry_date <= v_today)
              OR (p_expiry = 'soon' AND p.expiry_date > v_today AND p.expiry_date <= v_today + 90)
              OR (p_expiry = 'ok' AND p.expiry_date > v_today + 90))
    ), sales AS (
      SELECT i.product_id,
             sum(i.quantity)::bigint AS units,
             sum(i.line_total_kobo)::bigint AS revenue,
             COALESCE(sum(i.unit_cost_kobo * i.quantity) FILTER (WHERE i.unit_cost_kobo IS NOT NULL), 0)::bigint AS cost,
             COALESCE(sum(i.line_total_kobo - i.unit_cost_kobo * i.quantity) FILTER (WHERE i.unit_cost_kobo IS NOT NULL), 0)::bigint AS profit,
             COALESCE(sum(i.line_total_kobo) FILTER (WHERE i.unit_cost_kobo IS NULL), 0)::bigint AS uncosted
        FROM order_items i
        JOIN orders o ON o.id = i.order_id
       WHERE i.product_id IN (SELECT id FROM base)
         AND o.wholesaler_id = p_wholesaler
         AND o.status IN ('paid', 'dispatched', 'delivered')
         AND (p_from IS NULL OR lagos_day(o.created_at) >= p_from)
         AND (p_to IS NULL OR lagos_day(o.created_at) <= p_to)
       GROUP BY i.product_id
    ), joined AS (
      SELECT b.*, COALESCE(s.units, 0) AS sold_units, COALESCE(s.revenue, 0) AS revenue, COALESCE(s.cost, 0) AS cost,
             COALESCE(s.profit, 0) AS profit, COALESCE(s.uncosted, 0) AS uncosted
        FROM base b LEFT JOIN sales s ON s.product_id = b.id
    ), ordered AS (
      SELECT j.*, row_number() OVER (
               ORDER BY CASE WHEN p_sort = 'name' THEN lower(j.name) END ASC,
                        CASE WHEN p_sort = 'stock_asc' THEN j.stock END ASC,
                        CASE WHEN p_sort = 'stock_desc' THEN j.stock END DESC,
                        CASE WHEN p_sort = 'price_desc' THEN j.price_kobo END DESC,
                        CASE WHEN p_sort = 'profit_desc' THEN j.profit END DESC,
                        CASE WHEN p_sort = 'sold_desc' THEN j.sold_units END DESC,
                        CASE WHEN p_sort = 'expiry_asc' THEN j.expiry_date END ASC,
                        j.created_at DESC, j.id) AS ord
        FROM joined j
    )
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM joined),
      'totals', (SELECT jsonb_build_object(
          'products', count(*),
          'units', COALESCE(sum(stock), 0)::bigint,
          'stockCostKobo', COALESCE(sum(stock::bigint * cost_price_kobo), 0)::bigint,
          'stockRetailKobo', COALESCE(sum(stock::bigint * price_kobo), 0)::bigint,
          'potentialProfitKobo', COALESCE(sum(stock::bigint * (price_kobo - cost_price_kobo)) FILTER (WHERE cost_price_kobo IS NOT NULL), 0)::bigint,
          'soldUnits', COALESCE(sum(sold_units), 0)::bigint,
          'revenueKobo', COALESCE(sum(revenue), 0)::bigint,
          'costOfSalesKobo', COALESCE(sum(cost), 0)::bigint,
          'profitKobo', COALESCE(sum(profit), 0)::bigint,
          'gainBps', CASE WHEN COALESCE(sum(cost), 0) > 0 THEN round(sum(profit)::numeric * 10000 / sum(cost))::bigint END,
          'uncostedRevenueKobo', COALESCE(sum(uncosted), 0)::bigint,
          'missingCost', count(*) FILTER (WHERE cost_price_kobo IS NULL),
          'health', jsonb_build_object(
            'inStock', count(*) FILTER (WHERE stock > 10),
            'low', count(*) FILTER (WHERE stock BETWEEN 1 AND 10),
            'out', count(*) FILTER (WHERE stock = 0),
            'expiringSoon', count(*) FILTER (WHERE expiry_date > v_today AND expiry_date <= v_today + 90),
            'expired', count(*) FILTER (WHERE expiry_date <= v_today)))
          FROM joined),
      'items', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'id', o.id, 'name', o.name, 'genericName', o.generic_name, 'packDescription', o.pack_description,
          'status', o.status, 'hiddenByAdmin', o.admin_hidden, 'category', o.category_name, 'imageKey', o.image_key,
          'stock', o.stock, 'priceKobo', o.price_kobo, 'costKobo', o.cost_price_kobo, 'expiryDate', o.expiry_date,
          'soldUnits', o.sold_units, 'revenueKobo', o.revenue, 'costOfSalesKobo', o.cost, 'profitKobo', o.profit,
          'gainBps', CASE WHEN o.cost > 0 THEN round(o.profit::numeric * 10000 / o.cost)::bigint END,
          'uncostedRevenueKobo', o.uncosted) ORDER BY o.ord)
          FROM ordered o WHERE o.ord > v_offset AND o.ord <= v_offset + v_limit), '[]'::jsonb)
    )
  );
END $$;

-- One drug with its two audit trails, for the drawer. The newest p_limit rows of each, newest first, and the true counts.
-- not_found for a drug that is not the seller's or is archived.
CREATE FUNCTION inventory_detail(p_wholesaler uuid, p_product uuid, p_limit integer DEFAULT 200) RETURNS jsonb
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 200), 1), 500);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND wholesaler_id = p_wholesaler AND status <> 'archived') THEN
    PERFORM raise_app_error('not_found');
  END IF;

  RETURN (
    SELECT jsonb_build_object(
      'id', p.id, 'name', p.name, 'genericName', p.generic_name, 'packDescription', p.pack_description,
      'status', p.status::text, 'hiddenByAdmin', p.admin_hidden, 'category', c.name,
      'imageKey', (SELECT i.storage_key FROM product_images i WHERE i.product_id = p.id ORDER BY i.position LIMIT 1),
      'stock', p.stock, 'priceKobo', p.price_kobo, 'costKobo', p.cost_price_kobo, 'expiryDate', p.expiry_date,
      'sales', (SELECT jsonb_build_object(
          'units', COALESCE(sum(i.quantity), 0)::bigint,
          'revenueKobo', COALESCE(sum(i.line_total_kobo), 0)::bigint,
          'costOfSalesKobo', COALESCE(sum(i.unit_cost_kobo * i.quantity) FILTER (WHERE i.unit_cost_kobo IS NOT NULL), 0)::bigint,
          'profitKobo', COALESCE(sum(i.line_total_kobo - i.unit_cost_kobo * i.quantity) FILTER (WHERE i.unit_cost_kobo IS NOT NULL), 0)::bigint,
          'uncostedRevenueKobo', COALESCE(sum(i.line_total_kobo) FILTER (WHERE i.unit_cost_kobo IS NULL), 0)::bigint)
          FROM order_items i JOIN orders o ON o.id = i.order_id
         WHERE i.product_id = p.id AND o.status IN ('paid', 'dispatched', 'delivered')),
      'stockTotal', (SELECT count(*) FROM stock_movements m WHERE m.product_id = p.id),
      'stockMovements', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind, 'delta', m.delta,
          'before', m.stock_before, 'after', m.stock_after, 'note', m.note, 'at', m.created_at) ORDER BY m.id DESC)
          FROM (SELECT * FROM stock_movements WHERE product_id = p.id ORDER BY id DESC LIMIT v_limit) m), '[]'::jsonb),
      'priceTotal', (SELECT count(*) FROM product_price_history h WHERE h.product_id = p.id),
      'priceChanges', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'kind', h.kind, 'old', h.old_kobo,
          'new', h.new_kobo, 'note', h.note, 'at', h.created_at) ORDER BY h.id DESC)
          FROM (SELECT * FROM product_price_history WHERE product_id = p.id ORDER BY id DESC LIMIT v_limit) h), '[]'::jsonb)
    )
    FROM products p LEFT JOIN categories c ON c.id = p.category_id
   WHERE p.id = p_product
  );
END $$;

-- Browser roles never reach these (the lockdown migration does the same for everything that existed when it ran).
REVOKE ALL ON FUNCTION order_items_cost_snapshot(), products_audit(),
  inventory_adjust_stock(uuid, uuid, text, integer, text), inventory_set_prices(uuid, uuid, bigint, bigint, text),
  inventory_list(uuid, text, uuid, text, text, text, date, date, text, integer, integer), inventory_detail(uuid, uuid, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION order_items_cost_snapshot(), products_audit(),
  inventory_adjust_stock(uuid, uuid, text, integer, text), inventory_set_prices(uuid, uuid, bigint, bigint, text),
  inventory_list(uuid, text, uuid, text, text, text, date, date, text, integer, integer), inventory_detail(uuid, uuid, integer)
  TO service_role;
REVOKE ALL ON TABLE stock_movements, product_price_history FROM anon, authenticated;
REVOKE ALL ON SEQUENCE stock_movements_id_seq, product_price_history_id_seq FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON stock_movements, product_price_history TO service_role;
GRANT USAGE, SELECT ON SEQUENCE stock_movements_id_seq, product_price_history_id_seq TO service_role;
