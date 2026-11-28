-- Phase 6: analytics rollups.
--
-- Three small tables (daily, monthly, yearly) hold counters per scope: 'platform' for the whole marketplace, or a
-- wholesaler's id (as text) for one store. Triggers on the source tables bump the counters in the same transaction as
-- the event, so a chart never reads the big tables and never disagrees with the money.
--
-- analytics_truth() recomputes the same numbers from the source tables. analytics_reconcile() compares it with the
-- rollups and corrects any drift by applying the difference (additive, so a payment landing mid-run is never lost).
-- The nightly job calls it for yesterday and the current month.
--
-- Days are Lagos days, like the wallet.

CREATE FUNCTION lagos_day(p_ts timestamptz) RETURNS date
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$ SELECT (p_ts AT TIME ZONE 'Africa/Lagos')::date $$;

CREATE TABLE analytics_daily (
  scope               text   NOT NULL CHECK (scope = 'platform' OR scope ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
  period_start        date   NOT NULL,
  signups             bigint NOT NULL DEFAULT 0,   -- buyers (platform)
  wholesaler_signups  bigint NOT NULL DEFAULT 0,   -- platform
  drugs_uploaded      bigint NOT NULL DEFAULT 0,
  orders              bigint NOT NULL DEFAULT 0,   -- paid orders
  sales_kobo          bigint NOT NULL DEFAULT 0,   -- value of paid orders (items only)
  accrued_kobo        bigint NOT NULL DEFAULT 0,   -- credited to a wholesaler's wallet, net of refunds and disputes
  withdrawn_kobo      bigint NOT NULL DEFAULT 0,   -- requested withdrawals, net of those returned
  buyer_fees_kobo     bigint NOT NULL DEFAULT 0,   -- platform
  withdrawal_fees_kobo bigint NOT NULL DEFAULT 0,  -- platform
  discount_kobo       bigint NOT NULL DEFAULT 0,   -- loyalty discounts given (platform)
  coins_redeemed      bigint NOT NULL DEFAULT 0,   -- platform
  delivery_fees_kobo  bigint NOT NULL DEFAULT 0,   -- delivery buyers paid (platform)
  delivery_waived_kobo bigint NOT NULL DEFAULT 0,  -- delivery waived by free delivery (platform)
  paid_kobo           bigint NOT NULL DEFAULT 0,   -- all money buyers paid in (platform)
  payments            bigint NOT NULL DEFAULT 0,   -- paid checkouts (platform)
  updated_at          timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (scope, period_start)
);
CREATE TABLE analytics_monthly (LIKE analytics_daily INCLUDING ALL);
CREATE TABLE analytics_yearly  (LIKE analytics_daily INCLUDING ALL);

ALTER TABLE analytics_daily   ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics_monthly ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics_yearly  ENABLE ROW LEVEL SECURITY;

-- Metric names, in one place. analytics_apply, analytics_zero and the reconcile all read it.
CREATE FUNCTION analytics_metrics() RETURNS text[]
LANGUAGE sql IMMUTABLE
AS $$ SELECT ARRAY['signups','wholesaler_signups','drugs_uploaded','orders','sales_kobo','accrued_kobo','withdrawn_kobo',
                   'buyer_fees_kobo','withdrawal_fees_kobo','discount_kobo','coins_redeemed','delivery_fees_kobo',
                   'delivery_waived_kobo','paid_kobo','payments'] $$;

-- A row of zeros, for periods where nothing happened.
CREATE FUNCTION analytics_zero() RETURNS jsonb
LANGUAGE sql IMMUTABLE
AS $$ SELECT jsonb_object_agg(m, 0) FROM unnest(analytics_metrics()) m $$;

-- Adds p_delta (a jsonb of metric -> amount, negatives allowed) to one row of one rollup table, creating it if needed.
CREATE FUNCTION analytics_apply(p_table text, p_scope text, p_period date, p_delta jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  c text;
  v_names text := '';
  v_vals text := '';
  v_set text := '';
BEGIN
  IF p_table NOT IN ('analytics_daily', 'analytics_monthly', 'analytics_yearly') THEN
    RAISE EXCEPTION 'unknown analytics table %', p_table;
  END IF;
  FOREACH c IN ARRAY analytics_metrics() LOOP
    v_names := v_names || ', ' || quote_ident(c);
    v_vals  := v_vals  || format(', COALESCE(($3->>%L)::bigint, 0)', c);
    v_set   := v_set   || format(', %1$I = a.%1$I + EXCLUDED.%1$I', c);
  END LOOP;
  EXECUTE format('INSERT INTO %I AS a (scope, period_start%s) VALUES ($1, $2%s) ON CONFLICT (scope, period_start) DO UPDATE SET updated_at = now()%s',
                 p_table, v_names, v_vals, v_set)
    USING p_scope, p_period, p_delta;
END $$;

-- Bumps the day, its month and its year together.
CREATE FUNCTION analytics_bump(p_scope text, p_day date, p_delta jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM analytics_apply('analytics_daily',   p_scope, p_day, p_delta);
  PERFORM analytics_apply('analytics_monthly', p_scope, date_trunc('month', p_day)::date, p_delta);
  PERFORM analytics_apply('analytics_yearly',  p_scope, date_trunc('year',  p_day)::date, p_delta);
END $$;

-- The day a wallet entry belongs to. Sales, refunds and disputes belong to the sales day they carry; withdrawals
-- belong to the day they were made.
CREATE FUNCTION analytics_ledger_day(p_type text, p_lagos_day date, p_created timestamptz) RETURNS date
LANGUAGE sql IMMUTABLE
AS $$ SELECT CASE WHEN p_type IN ('sale', 'refund', 'dispute') THEN COALESCE(p_lagos_day, lagos_day(p_created)) ELSE lagos_day(p_created) END $$;

-- ---------------------------------------------------------------------------------------------
-- Triggers: one per kind of event, same transaction as the event
-- ---------------------------------------------------------------------------------------------

CREATE FUNCTION analytics_on_user() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.role = 'customer' THEN
    PERFORM analytics_bump('platform', lagos_day(NEW.created_at), '{"signups":1}');
  ELSIF NEW.role = 'wholesaler' THEN
    PERFORM analytics_bump('platform', lagos_day(NEW.created_at), '{"wholesaler_signups":1}');
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER analytics_users AFTER INSERT ON users FOR EACH ROW EXECUTE FUNCTION analytics_on_user();

CREATE FUNCTION analytics_on_product() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM analytics_bump('platform', lagos_day(NEW.created_at), '{"drugs_uploaded":1}');
  PERFORM analytics_bump(NEW.wholesaler_id::text, lagos_day(NEW.created_at), '{"drugs_uploaded":1}');
  RETURN NEW;
END $$;
CREATE TRIGGER analytics_products AFTER INSERT ON products FOR EACH ROW EXECUTE FUNCTION analytics_on_product();

CREATE FUNCTION analytics_on_wallet_entry() RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_day date := analytics_ledger_day(NEW.type::text, NEW.lagos_day, NEW.created_at);
  v_fee bigint := 0;
BEGIN
  IF NEW.type = 'sale' THEN
    PERFORM analytics_bump(NEW.wholesaler_id::text, v_day, jsonb_build_object('orders', 1, 'sales_kobo', NEW.amount_kobo, 'accrued_kobo', NEW.amount_kobo));
    PERFORM analytics_bump('platform', v_day, jsonb_build_object('orders', 1, 'sales_kobo', NEW.amount_kobo));
  ELSIF NEW.type IN ('refund', 'dispute') THEN
    PERFORM analytics_bump(NEW.wholesaler_id::text, v_day, jsonb_build_object('accrued_kobo', NEW.amount_kobo));
  ELSIF NEW.type IN ('withdrawal', 'withdrawal_reversal') THEN
    SELECT COALESCE(fee_kobo, 0) INTO v_fee FROM withdrawals WHERE id = NEW.withdrawal_id;
    -- A withdrawal row is negative and its reversal positive, so withdrawn is the negated amount either way, and the
    -- fee is kept on the way out and given back on the way in.
    PERFORM analytics_bump(NEW.wholesaler_id::text, v_day, jsonb_build_object('withdrawn_kobo', -NEW.amount_kobo));
    PERFORM analytics_bump('platform', v_day, jsonb_build_object('withdrawn_kobo', -NEW.amount_kobo,
      'withdrawal_fees_kobo', CASE WHEN NEW.type = 'withdrawal' THEN v_fee ELSE -v_fee END));
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER analytics_wallet AFTER INSERT ON wallet_ledger FOR EACH ROW EXECUTE FUNCTION analytics_on_wallet_entry();

-- A payment counts the moment it is marked paid.
CREATE FUNCTION analytics_on_payment_paid() RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  c checkouts%ROWTYPE;
BEGIN
  SELECT * INTO c FROM checkouts WHERE id = NEW.checkout_id;
  PERFORM analytics_bump('platform', lagos_day(NEW.paid_at), jsonb_build_object(
    'payments', 1, 'paid_kobo', NEW.amount_kobo, 'buyer_fees_kobo', c.buyer_fee_kobo, 'discount_kobo', c.discount_kobo,
    'coins_redeemed', c.coins_redeemed, 'delivery_fees_kobo', c.delivery_kobo, 'delivery_waived_kobo', c.delivery_waived_kobo));
  RETURN NEW;
END $$;
CREATE TRIGGER analytics_payments AFTER UPDATE OF paid_at ON payments
  FOR EACH ROW WHEN (OLD.paid_at IS NULL AND NEW.paid_at IS NOT NULL) EXECUTE FUNCTION analytics_on_payment_paid();

-- ---------------------------------------------------------------------------------------------
-- The truth, from the source tables, in long form: one row per (scope, day, metric, amount)
-- ---------------------------------------------------------------------------------------------

CREATE FUNCTION analytics_truth(p_from date, p_to date) RETURNS TABLE (scope text, d date, metric text, v bigint)
LANGUAGE sql STABLE
AS $$
  SELECT 'platform', lagos_day(u.created_at), CASE u.role WHEN 'customer' THEN 'signups' ELSE 'wholesaler_signups' END, 1::bigint
    FROM users u WHERE u.role IN ('customer', 'wholesaler') AND lagos_day(u.created_at) BETWEEN p_from AND p_to
  UNION ALL
  SELECT s.scope, lagos_day(p.created_at), 'drugs_uploaded', 1::bigint
    FROM products p CROSS JOIN LATERAL (VALUES ('platform'), (p.wholesaler_id::text)) s(scope)
   WHERE lagos_day(p.created_at) BETWEEN p_from AND p_to
  UNION ALL
  SELECT s.scope, x.d, m.metric, m.v
    FROM (SELECT l.type::text AS type, l.wholesaler_id, l.amount_kobo, COALESCE(w.fee_kobo, 0) AS fee,
                 analytics_ledger_day(l.type::text, l.lagos_day, l.created_at) AS d
            FROM wallet_ledger l LEFT JOIN withdrawals w ON w.id = l.withdrawal_id) x
    CROSS JOIN LATERAL (VALUES ('platform'), (x.wholesaler_id::text)) s(scope)
    CROSS JOIN LATERAL (VALUES
        ('sale', 'orders', 1::bigint, true, true), ('sale', 'sales_kobo', x.amount_kobo, true, true),
        ('sale', 'accrued_kobo', x.amount_kobo, false, true),
        ('refund', 'accrued_kobo', x.amount_kobo, false, true), ('dispute', 'accrued_kobo', x.amount_kobo, false, true),
        ('withdrawal', 'withdrawn_kobo', -x.amount_kobo, true, true), ('withdrawal_reversal', 'withdrawn_kobo', -x.amount_kobo, true, true),
        ('withdrawal', 'withdrawal_fees_kobo', x.fee, true, false), ('withdrawal_reversal', 'withdrawal_fees_kobo', -x.fee, true, false)
      ) m(type, metric, v, on_platform, on_wholesaler)
   WHERE m.type = x.type AND x.d BETWEEN p_from AND p_to
     AND ((s.scope = 'platform' AND m.on_platform) OR (s.scope <> 'platform' AND m.on_wholesaler))
  UNION ALL
  SELECT 'platform', lagos_day(p.paid_at), m.metric, m.v
    FROM payments p JOIN checkouts c ON c.id = p.checkout_id
    CROSS JOIN LATERAL (VALUES ('payments', 1::bigint), ('paid_kobo', p.amount_kobo), ('buyer_fees_kobo', c.buyer_fee_kobo),
        ('discount_kobo', c.discount_kobo), ('coins_redeemed', c.coins_redeemed), ('delivery_fees_kobo', c.delivery_kobo),
        ('delivery_waived_kobo', c.delivery_waived_kobo)) m(metric, v)
   WHERE p.paid_at IS NOT NULL AND lagos_day(p.paid_at) BETWEEN p_from AND p_to
$$;

-- ---------------------------------------------------------------------------------------------
-- Reconcile: fix drift between the rollups and the truth. Returns how many cells were corrected.
-- ---------------------------------------------------------------------------------------------

CREATE FUNCTION analytics_reconcile(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  r record;
  v_cols text[] := analytics_metrics();
  v_daily int := 0;
  v_monthly int := 0;
  v_yearly int := 0;
  v_table text;
  v_trunc text;
BEGIN
  -- 1. Daily rows against the source tables. The difference goes through analytics_bump, so the month and the year
  --    follow. One statement reads both sides, so the comparison is of one moment.
  FOR r IN
    WITH truth AS (
      SELECT t.scope, t.d, jsonb_object_agg(t.metric, t.total) AS m
        FROM (SELECT scope, d, metric, sum(v)::bigint AS total FROM analytics_truth(p_from, p_to) GROUP BY 1, 2, 3) t
       GROUP BY 1, 2
    ), stored AS (
      SELECT a.scope, a.period_start AS d, to_jsonb(a) - 'scope' - 'period_start' - 'updated_at' AS m
        FROM analytics_daily a WHERE a.period_start BETWEEN p_from AND p_to
    )
    SELECT COALESCE(t.scope, s.scope) AS scope, COALESCE(t.d, s.d) AS d,
           (SELECT jsonb_object_agg(c, COALESCE((t.m->>c)::bigint, 0) - COALESCE((s.m->>c)::bigint, 0))
              FROM unnest(v_cols) c
             WHERE COALESCE((t.m->>c)::bigint, 0) <> COALESCE((s.m->>c)::bigint, 0)) AS delta
      FROM truth t FULL JOIN stored s ON s.scope = t.scope AND s.d = t.d
  LOOP
    IF r.delta IS NOT NULL THEN
      PERFORM analytics_bump(r.scope, r.d, r.delta);
      v_daily := v_daily + 1;
    END IF;
  END LOOP;

  -- 2 and 3. Monthly and yearly rows against the sum of their days, for every period the range touches. This also
  --    catches a month or a year that drifted on its own.
  FOREACH v_table IN ARRAY ARRAY['analytics_monthly', 'analytics_yearly'] LOOP
    v_trunc := CASE v_table WHEN 'analytics_monthly' THEN 'month' ELSE 'year' END;
    FOR r IN EXECUTE format($q$
      WITH sums AS (
        SELECT q.scope, q.p, jsonb_object_agg(q.k, q.total) AS m
          FROM (SELECT a.scope, date_trunc(%1$L, a.period_start)::date AS p, kv.key AS k, sum(kv.value::bigint) AS total
                  FROM analytics_daily a CROSS JOIN LATERAL jsonb_each_text(to_jsonb(a) - 'scope' - 'period_start' - 'updated_at') kv
                 WHERE date_trunc(%1$L, a.period_start)::date BETWEEN date_trunc(%1$L, $1::timestamp)::date AND $2
                 GROUP BY 1, 2, 3) q
         GROUP BY 1, 2
      ), stored AS (
        SELECT a.scope, a.period_start AS p, to_jsonb(a) - 'scope' - 'period_start' - 'updated_at' AS m
          FROM %2$I a WHERE a.period_start BETWEEN date_trunc(%1$L, $1::timestamp)::date AND $2
      )
      SELECT COALESCE(t.scope, s.scope) AS scope, COALESCE(t.p, s.p) AS p,
             (SELECT jsonb_object_agg(c, COALESCE((t.m->>c)::bigint, 0) - COALESCE((s.m->>c)::bigint, 0))
                FROM unnest($3) c
               WHERE COALESCE((t.m->>c)::bigint, 0) <> COALESCE((s.m->>c)::bigint, 0)) AS delta
        FROM sums t FULL JOIN stored s ON s.scope = t.scope AND s.p = t.p
    $q$, v_trunc, v_table) USING p_from, p_to, v_cols
    LOOP
      IF r.delta IS NOT NULL THEN
        PERFORM analytics_apply(v_table, r.scope, r.p, r.delta);
        IF v_table = 'analytics_monthly' THEN v_monthly := v_monthly + 1; ELSE v_yearly := v_yearly + 1; END IF;
      END IF;
    END LOOP;
  END LOOP;

  RETURN jsonb_build_object('daily', v_daily, 'monthly', v_monthly, 'yearly', v_yearly);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Reads: one ready-to-plot array per request, zero filled
-- ---------------------------------------------------------------------------------------------

-- p_grain is 'day' or 'month'. Months are given by their first day. Returns [{period, <metric>: n, ...}] oldest first.
CREATE FUNCTION analytics_series(p_scope text, p_grain text, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  v_step interval;
  v_table text;
  v_out jsonb;
BEGIN
  IF p_grain = 'day' THEN v_step := interval '1 day'; v_table := 'analytics_daily';
  ELSIF p_grain = 'month' THEN v_step := interval '1 month'; v_table := 'analytics_monthly';
  ELSE RAISE EXCEPTION 'unknown grain %', p_grain; END IF;
  IF p_to < p_from THEN RETURN '[]'::jsonb; END IF;
  IF p_grain = 'day' AND p_to - p_from > 400 THEN RAISE EXCEPTION 'range_too_long'; END IF;
  IF p_grain = 'month' AND p_to - p_from > 1500 THEN RAISE EXCEPTION 'range_too_long'; END IF;

  EXECUTE format($q$
    SELECT COALESCE(jsonb_agg(jsonb_build_object('period', to_char(g.p, 'YYYY-MM-DD'))
                              || (analytics_zero() || COALESCE(to_jsonb(a) - 'scope' - 'period_start' - 'updated_at', '{}'::jsonb))
                              ORDER BY g.p), '[]'::jsonb)
      FROM generate_series($1::timestamp, $2::timestamp, $3) g(p)
      LEFT JOIN %I a ON a.scope = $4 AND a.period_start = g.p::date
  $q$, v_table) INTO v_out USING p_from, p_to, v_step, p_scope;
  RETURN v_out;
END $$;

-- One period as the same shape as a series row. For comparing two days or two months.
CREATE FUNCTION analytics_point(p_scope text, p_grain text, p_period date) RETURNS jsonb
LANGUAGE sql STABLE
AS $$ SELECT analytics_series(p_scope, p_grain, p_period, p_period) -> 0 $$;

-- ---------------------------------------------------------------------------------------------
-- History: fill the rollups from what is already in the database
-- ---------------------------------------------------------------------------------------------

SELECT analytics_reconcile(DATE '2020-01-01', lagos_day(now()));

-- ---------------------------------------------------------------------------------------------
-- Access: service_role only
-- ---------------------------------------------------------------------------------------------

REVOKE ALL ON analytics_daily, analytics_monthly, analytics_yearly FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON analytics_daily, analytics_monthly, analytics_yearly TO service_role;

DO $$
DECLARE
  f record;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS sig
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND (p.proname LIKE 'analytics\_%' OR p.proname = 'lagos_day')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
