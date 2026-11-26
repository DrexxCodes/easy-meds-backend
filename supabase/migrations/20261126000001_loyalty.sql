-- Phase 5: loyalty coins and discount tiers.
--
-- Design in one paragraph. Coins live in an append-only ledger and a balance is always the sum of a user's rows, so it
-- cannot drift. Every row is written inside the same transaction as the event that causes it:
--   checkout created   -> coins for the chosen tier are spent ('redeem')
--   payment failed     -> the spent coins come back ('reverse', reason redeem_returned)
--   payment succeeded  -> coins are earned on the cash paid for eligible items ('earn')
--   refund             -> earned coins are taken back and spent coins returned ('reverse')
-- A trigger on the ledger locks the user's row and refuses any row that would take the balance below zero, so two
-- checkouts racing for the same coins can never both win. The discount is paid by the platform: wholesalers are still
-- credited the full subtotal, which payment_apply_outcome already does.

CREATE TYPE loyalty_entry_type AS ENUM ('earn', 'redeem', 'reverse', 'expire');

-- ---------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------

-- Admin-defined tiers. percent_bps is capped at 50% so a discount can never swallow the whole order.
-- Editing a tier never rewrites past orders: each checkout copies the tier's percent and coin cost.
CREATE TABLE discount_tiers (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  percent_bps     integer NOT NULL CHECK (percent_bps BETWEEN 1 AND 5000),
  coins_required  bigint  NOT NULL CHECK (coins_required > 0),
  active          boolean NOT NULL DEFAULT true,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
-- Two live tiers with the same price would be a confusing choice.
CREATE UNIQUE INDEX discount_tiers_active_coins_idx ON discount_tiers (coins_required) WHERE active;

-- What the buyer chose at checkout. Earn rate and fees are already pinned by settings_version.
ALTER TABLE checkouts
  ADD COLUMN loyalty_tier_id   uuid REFERENCES discount_tiers(id),
  ADD COLUMN loyalty_tier_bps  integer,
  ADD COLUMN coins_redeemed    bigint NOT NULL DEFAULT 0 CHECK (coins_redeemed >= 0),
  ADD CONSTRAINT checkouts_loyalty_consistent CHECK (
    (loyalty_tier_id IS NULL AND loyalty_tier_bps IS NULL AND coins_redeemed = 0 AND discount_kobo = 0)
    OR (loyalty_tier_id IS NOT NULL AND loyalty_tier_bps IS NOT NULL AND coins_redeemed > 0 AND discount_kobo > 0)
  );

-- Signed coins: earn is positive, redeem and expire are negative, reverse takes either sign.
-- reason says why: checkout, payment, redeem_returned, late_payment, earn_reversed, redeem_refunded, expiry.
CREATE TABLE loyalty_ledger (
  id           bigserial PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES users(id),
  checkout_id  uuid REFERENCES checkouts(id),
  type         loyalty_entry_type NOT NULL,
  coins        bigint NOT NULL CHECK (coins <> 0),
  reason       text NOT NULL,
  details      jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at   timestamptz NOT NULL DEFAULT now(),
  CHECK (type <> 'earn' OR coins > 0),
  CHECK (type NOT IN ('redeem', 'expire') OR coins < 0)
);
CREATE INDEX loyalty_ledger_user_idx ON loyalty_ledger (user_id, id DESC);
CREATE INDEX loyalty_ledger_checkout_idx ON loyalty_ledger (checkout_id);
-- Each step of a checkout's coin story can happen once. A replayed webhook or a double call changes nothing.
CREATE UNIQUE INDEX loyalty_once_earn_idx            ON loyalty_ledger (checkout_id) WHERE type = 'earn' AND reason = 'payment';
CREATE UNIQUE INDEX loyalty_once_redeem_idx          ON loyalty_ledger (checkout_id) WHERE type = 'redeem' AND reason = 'checkout';
CREATE UNIQUE INDEX loyalty_once_returned_idx        ON loyalty_ledger (checkout_id) WHERE type = 'reverse' AND reason = 'redeem_returned';
CREATE UNIQUE INDEX loyalty_once_late_idx            ON loyalty_ledger (checkout_id) WHERE type = 'redeem' AND reason = 'late_payment';
CREATE UNIQUE INDEX loyalty_once_earn_reversed_idx   ON loyalty_ledger (checkout_id) WHERE type = 'reverse' AND reason = 'earn_reversed';
CREATE UNIQUE INDEX loyalty_once_redeem_refunded_idx ON loyalty_ledger (checkout_id) WHERE type = 'reverse' AND reason = 'redeem_refunded';

CREATE TRIGGER loyalty_ledger_no_update BEFORE UPDATE OR DELETE ON loyalty_ledger
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

-- The one rule that keeps a balance from going negative. It locks the owner's row first (NO KEY UPDATE, so foreign
-- key checks from other inserts are not blocked), which makes every coin write for one user run one at a time.
CREATE FUNCTION loyalty_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_balance bigint;
BEGIN
  PERFORM 1 FROM users WHERE id = NEW.user_id FOR NO KEY UPDATE;
  SELECT COALESCE(sum(coins), 0)::bigint INTO v_balance FROM loyalty_ledger WHERE user_id = NEW.user_id;
  IF v_balance + NEW.coins < 0 THEN
    PERFORM raise_app_error('insufficient_coins', jsonb_build_object('balance', v_balance, 'needed', -NEW.coins));
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER loyalty_ledger_guard BEFORE INSERT ON loyalty_ledger
  FOR EACH ROW EXECUTE FUNCTION loyalty_guard();

ALTER TABLE discount_tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE loyalty_ledger ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------------------------------
-- Read models
-- ---------------------------------------------------------------------------------------------

-- earned: coins ever earned. spent: coins redeemed and not given back.
CREATE VIEW loyalty_balances_v WITH (security_invoker = true) AS
SELECT user_id,
       sum(coins)::bigint AS balance,
       COALESCE(sum(coins) FILTER (WHERE type = 'earn'), 0)::bigint AS earned,
       COALESCE(-sum(coins) FILTER (WHERE type = 'redeem' OR (type = 'reverse' AND reason IN ('redeem_returned', 'redeem_refunded'))), 0)::bigint AS spent
  FROM loyalty_ledger
 GROUP BY user_id;

CREATE VIEW loyalty_history_v WITH (security_invoker = true) AS
SELECT l.id, l.user_id, l.checkout_id, l.type, l.coins, l.reason, l.created_at, p.ref
  FROM loyalty_ledger l
  LEFT JOIN payments p ON p.checkout_id = l.checkout_id;

-- One row for the admin overview. discount_given_kobo counts every paid checkout, refunded ones included.
CREATE VIEW loyalty_summary_v WITH (security_invoker = true) AS
SELECT
  COALESCE((SELECT sum(coins) FROM loyalty_ledger), 0)::bigint AS outstanding_coins,
  COALESCE((SELECT sum(coins) FROM loyalty_ledger WHERE type = 'earn'), 0)::bigint AS earned_coins,
  COALESCE((SELECT -sum(coins) FROM loyalty_ledger WHERE type = 'redeem' OR (type = 'reverse' AND reason IN ('redeem_returned', 'redeem_refunded'))), 0)::bigint AS spent_coins,
  (SELECT count(*) FROM loyalty_balances_v WHERE balance > 0)::int AS holders,
  COALESCE((SELECT sum(c.discount_kobo) FROM checkouts c JOIN payments p ON p.checkout_id = c.id WHERE p.paid_at IS NOT NULL), 0)::bigint AS discount_given_kobo;

-- Buyer order detail gains the discount and the coins of its checkout. New columns go at the end.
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
       COALESCE((SELECT sum(l.coins) FROM loyalty_ledger l WHERE l.checkout_id = o.checkout_id AND l.type = 'earn'), 0)::bigint AS coins_earned
  FROM orders o
  JOIN wholesaler_profiles w ON w.user_id = o.wholesaler_id
  JOIN checkouts c ON c.id = o.checkout_id
  JOIN payments p ON p.checkout_id = o.checkout_id
  JOIN users b ON b.id = o.buyer_id
  JOIN LATERAL (SELECT status FROM payment_events WHERE payment_id = p.id ORDER BY id DESC LIMIT 1) e ON true;

REVOKE ALL ON loyalty_balances_v, loyalty_history_v, loyalty_summary_v FROM PUBLIC, anon, authenticated;
GRANT SELECT ON loyalty_balances_v, loyalty_history_v, loyalty_summary_v TO service_role;
REVOKE ALL ON discount_tiers, loyalty_ledger FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON discount_tiers TO service_role;
GRANT SELECT, INSERT ON loyalty_ledger TO service_role;
GRANT USAGE, SELECT ON SEQUENCE loyalty_ledger_id_seq TO service_role;

-- ---------------------------------------------------------------------------------------------
-- Helpers used inside the money functions
-- ---------------------------------------------------------------------------------------------

-- Gives back the coins a checkout spent. Called when the checkout is released (payment failed or abandoned).
-- Once only: the unique index on redeem_returned means a second call does nothing.
CREATE FUNCTION loyalty_return_redeemed(p_checkout uuid) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
  v_user uuid;
  v_spent bigint;
BEGIN
  SELECT user_id, -coins INTO v_user, v_spent FROM loyalty_ledger WHERE checkout_id = p_checkout AND type = 'redeem' AND reason = 'checkout';
  IF v_user IS NULL THEN RETURN 0; END IF;
  INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason) VALUES (v_user, p_checkout, 'reverse', v_spent, 'redeem_returned')
  ON CONFLICT DO NOTHING;
  RETURN v_spent;
END $$;

-- A payment that arrives after its checkout was released was made at the discounted price, so the coins are spent
-- again. If the buyer has meanwhile spent them elsewhere, as many as they still have are taken and the shortfall is
-- recorded. The balance never goes below zero and the payment is never refused over coins.
CREATE FUNCTION loyalty_retake_redeemed(p_checkout uuid) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
  v_user uuid;
  v_spent bigint;
  v_balance bigint;
  v_take bigint;
BEGIN
  SELECT user_id, -coins INTO v_user, v_spent FROM loyalty_ledger WHERE checkout_id = p_checkout AND type = 'redeem' AND reason = 'checkout';
  IF v_user IS NULL THEN RETURN 0; END IF;
  -- Only when the coins were actually returned and not yet taken again.
  IF NOT EXISTS (SELECT 1 FROM loyalty_ledger WHERE checkout_id = p_checkout AND type = 'reverse' AND reason = 'redeem_returned') THEN RETURN 0; END IF;
  IF EXISTS (SELECT 1 FROM loyalty_ledger WHERE checkout_id = p_checkout AND type = 'redeem' AND reason = 'late_payment') THEN RETURN 0; END IF;

  PERFORM 1 FROM users WHERE id = v_user FOR NO KEY UPDATE;
  SELECT COALESCE(sum(coins), 0)::bigint INTO v_balance FROM loyalty_ledger WHERE user_id = v_user;
  v_take := LEAST(v_spent, v_balance);
  IF v_take <= 0 THEN RETURN 0; END IF;
  INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason, details)
  VALUES (v_user, p_checkout, 'redeem', -v_take, 'late_payment', jsonb_build_object('shortfall', v_spent - v_take))
  ON CONFLICT DO NOTHING;
  RETURN v_take;
END $$;

-- Coins earned on a paid checkout, using the earn rate of the settings version the checkout was made under.
-- Only items flagged eligible_for_points count, and only the cash the buyer really paid for them: the discount is
-- shared out across items in proportion to their value and taken off before the rate is applied.
--   cash  = eligible_total - round(discount * eligible_total / subtotal)
--   coins = floor(cash in naira * coins_per_naira)
-- Delivery and the buyer fee never earn coins. Once only per checkout.
CREATE FUNCTION loyalty_award(p_checkout uuid, p_version integer) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
  v_rate numeric;
  v_buyer uuid;
  v_sub bigint;
  v_disc bigint;
  v_elig bigint;
  v_cash bigint;
  v_coins bigint;
BEGIN
  SELECT coins_per_naira INTO v_rate FROM platform_settings WHERE version = p_version;
  IF COALESCE(v_rate, 0) <= 0 THEN RETURN 0; END IF;

  SELECT buyer_id, subtotal_kobo, discount_kobo INTO v_buyer, v_sub, v_disc FROM checkouts WHERE id = p_checkout;
  SELECT COALESCE(sum(oi.line_total_kobo), 0)::bigint INTO v_elig
    FROM order_items oi JOIN orders o ON o.id = oi.order_id
   WHERE o.checkout_id = p_checkout AND oi.eligible_for_points;
  IF v_elig <= 0 OR v_sub <= 0 THEN RETURN 0; END IF;

  v_cash := v_elig - round(v_disc::numeric * v_elig / v_sub)::bigint;
  v_coins := floor(v_cash::numeric / 100 * v_rate)::bigint;
  IF v_coins <= 0 THEN RETURN 0; END IF;

  INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason, details)
  VALUES (v_buyer, p_checkout, 'earn', v_coins, 'payment',
          jsonb_build_object('eligibleKobo', v_elig, 'cashKobo', v_cash, 'coinsPerNaira', v_rate))
  ON CONFLICT DO NOTHING;
  RETURN v_coins;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Admin: tiers
-- ---------------------------------------------------------------------------------------------

CREATE FUNCTION tier_create(p_actor uuid, p_percent_bps integer, p_coins bigint, p_audit jsonb) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO discount_tiers (percent_bps, coins_required) VALUES (p_percent_bps, p_coins) RETURNING id INTO v_id;
  PERFORM write_audit(p_actor, 'loyalty.tier_create', 'discount_tier', v_id::text, p_audit);
  RETURN v_id;
END $$;

-- Null arguments leave a field as it is. Past checkouts keep the percent and coin cost they were made with.
CREATE FUNCTION tier_update(p_actor uuid, p_id uuid, p_percent_bps integer, p_coins bigint, p_active boolean, p_audit jsonb) RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE discount_tiers
     SET percent_bps = COALESCE(p_percent_bps, percent_bps),
         coins_required = COALESCE(p_coins, coins_required),
         active = COALESCE(p_active, active),
         updated_at = now()
   WHERE id = p_id;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  PERFORM write_audit(p_actor, 'loyalty.tier_update', 'discount_tier', p_id::text, p_audit);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Admin: refund or cancellation of a paid checkout
-- ---------------------------------------------------------------------------------------------

-- Takes back the coins a paid checkout earned and, unless told otherwise, gives back the coins it spent.
-- The earned coins are taken only as far as the buyer still has them, so the balance never goes below zero. What could
-- not be taken is returned as shortfall and recorded in the audit log. Each half happens once per checkout.
-- Errors: not_found, payment_not_settled.
CREATE FUNCTION loyalty_reverse_checkout(p_actor uuid, p_ref text, p_reason text, p_return_redeemed boolean DEFAULT true) RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  v_pay payments%ROWTYPE;
  v_buyer uuid;
  v_status payment_status;
  v_earned bigint;
  v_reversed bigint;
  v_remaining bigint;
  v_balance bigint;
  v_take bigint := 0;
  v_redeemed bigint;
  v_returned bigint;
  v_give bigint := 0;
BEGIN
  SELECT * INTO v_pay FROM payments WHERE ref = p_ref FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  SELECT status INTO v_status FROM payment_events WHERE payment_id = v_pay.id ORDER BY id DESC LIMIT 1;
  IF v_status NOT IN ('success', 'held', 'payable', 'withdrawn') THEN PERFORM raise_app_error('payment_not_settled'); END IF;

  SELECT buyer_id INTO v_buyer FROM checkouts WHERE id = v_pay.checkout_id;
  PERFORM 1 FROM users WHERE id = v_buyer FOR NO KEY UPDATE;

  SELECT COALESCE(sum(coins) FILTER (WHERE type = 'earn'), 0),
         COALESCE(sum(coins) FILTER (WHERE type = 'reverse' AND reason = 'earn_reversed'), 0)
    INTO v_earned, v_reversed
    FROM loyalty_ledger WHERE checkout_id = v_pay.checkout_id;
  v_remaining := v_earned + v_reversed;

  IF v_remaining > 0 AND NOT EXISTS (SELECT 1 FROM loyalty_ledger WHERE checkout_id = v_pay.checkout_id AND reason = 'earn_reversed') THEN
    SELECT COALESCE(sum(coins), 0)::bigint INTO v_balance FROM loyalty_ledger WHERE user_id = v_buyer;
    v_take := LEAST(v_remaining, v_balance);
    IF v_take > 0 THEN
      INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason, details)
      VALUES (v_buyer, v_pay.checkout_id, 'reverse', -v_take, 'earn_reversed', jsonb_build_object('reason', p_reason));
    END IF;
  END IF;

  IF p_return_redeemed THEN
    SELECT COALESCE(-sum(coins) FILTER (WHERE type = 'redeem'), 0),
           COALESCE(sum(coins) FILTER (WHERE type = 'reverse' AND reason IN ('redeem_returned', 'redeem_refunded')), 0)
      INTO v_redeemed, v_returned
      FROM loyalty_ledger WHERE checkout_id = v_pay.checkout_id;
    v_give := v_redeemed - v_returned;
    IF v_give > 0 AND NOT EXISTS (SELECT 1 FROM loyalty_ledger WHERE checkout_id = v_pay.checkout_id AND reason = 'redeem_refunded') THEN
      INSERT INTO loyalty_ledger (user_id, checkout_id, type, coins, reason, details)
      VALUES (v_buyer, v_pay.checkout_id, 'reverse', v_give, 'redeem_refunded', jsonb_build_object('reason', p_reason));
    ELSE
      v_give := 0;
    END IF;
  END IF;

  PERFORM write_audit(p_actor, 'loyalty.reverse', 'payment', p_ref,
    jsonb_build_object('reason', p_reason, 'reversedCoins', v_take, 'shortfallCoins', GREATEST(v_remaining - v_take, 0), 'returnedCoins', v_give));
  RETURN jsonb_build_object('reversedCoins', v_take, 'shortfallCoins', GREATEST(v_remaining - v_take, 0), 'returnedCoins', v_give);
END $$;

-- ---------------------------------------------------------------------------------------------
-- checkout_create: now takes the discount tier
-- ---------------------------------------------------------------------------------------------

-- Same as before, plus p_tier. The API chooses the tier and quotes the discount in p_pricing. Under row locks this
-- function re-reads the tier and re-works the discount from the locked cart, and refuses if it no longer matches:
--   tier_unavailable (tier is gone or switched off), tier_changed (its percentage moved, or a discount came without a tier),
--   discount_too_small, and insufficient_coins (raised by the ledger guard when the buyer cannot afford it).
-- The coins are spent here, in the same transaction that creates the checkout.
DROP FUNCTION checkout_create(uuid, integer, jsonb, text, text, text, text);

CREATE FUNCTION checkout_create(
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

  INSERT INTO checkouts (buyer_id, settings_version, subtotal_kobo, discount_kobo, buyer_fee_kobo, delivery_kobo, total_kobo,
                         delivery_address, delivery_city, delivery_phone, loyalty_tier_id, loyalty_tier_bps, coins_redeemed)
  VALUES (p_buyer, p_settings_version, (p_pricing->>'subtotalKobo')::bigint, v_discount,
          (p_pricing->>'buyerFeeKobo')::bigint, (p_pricing->>'deliveryKobo')::bigint, (p_pricing->>'totalKobo')::bigint,
          p_address, p_city, p_phone, t.id, t.percent_bps, COALESCE(t.coins_required, 0))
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
-- release_checkout and payment_apply_outcome: coins follow the payment
-- ---------------------------------------------------------------------------------------------

-- Unchanged except for the last line: the coins the checkout spent go back.
CREATE OR REPLACE FUNCTION release_checkout(p_checkout uuid) RETURNS void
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

  PERFORM loyalty_return_redeemed(p_checkout);
END $$;

-- Unchanged except for two calls on the success path, marked LOYALTY: a late payment spends the coins again, and
-- every successful payment earns its coins. Both run in the same transaction as the wallet credit.
CREATE OR REPLACE FUNCTION payment_apply_outcome(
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

    -- LOYALTY: spend the coins again if they had been returned, then earn on the cash paid.
    IF v_late THEN PERFORM loyalty_retake_redeemed(v_pay.checkout_id); END IF;
    PERFORM loyalty_award(v_pay.checkout_id, v_version);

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
       AND p.proname IN ('loyalty_guard', 'loyalty_return_redeemed', 'loyalty_retake_redeemed', 'loyalty_award', 'tier_create',
                         'tier_update', 'loyalty_reverse_checkout', 'checkout_create', 'release_checkout', 'payment_apply_outcome')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
