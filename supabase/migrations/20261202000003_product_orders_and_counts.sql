-- 1. The Orders badge in a wholesaler's menu counts orders waiting to be dispatched. It used to read that number out of the
--    whole dashboard query (sales series, top drugs, every order the seller ever had). A partial index over just the
--    waiting orders makes the count cost the number of orders waiting, not the size of the seller's history.
CREATE INDEX orders_wholesaler_paid_idx ON orders (wholesaler_id) WHERE status = 'paid';

-- 2. The orders a wholesaler has on one of their own drugs, with filters, a page of rows and the totals of everything the
--    filters match, in one round trip. Only orders that were paid count (paid, dispatched, delivered), the same orders a
--    seller sees everywhere else. Dates are Lagos days of the order. p_limit is capped at 1000, which is also what the PDF
--    export asks for. Not the seller's drug: not_found.
CREATE FUNCTION wholesaler_product_orders(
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
             i.quantity, i.unit_price_kobo, i.line_total_kobo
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
                         'buyerName', buyer_name, 'quantity', quantity, 'unitPriceKobo', unit_price_kobo, 'lineTotalKobo', line_total_kobo)
                         ORDER BY created_at DESC, order_id) FROM page), '[]'::jsonb)
    )
  );
END $$;

REVOKE ALL ON FUNCTION wholesaler_product_orders(uuid, uuid, text, date, date, text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION wholesaler_product_orders(uuid, uuid, text, date, date, text, integer, integer) TO service_role;
