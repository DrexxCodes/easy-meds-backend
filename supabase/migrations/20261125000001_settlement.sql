-- Phase 4: settlement. Hold release, payable days, bank accounts, withdrawals.
--
-- Design in one paragraph. The wallet ledger stays the only record of money and stays append-only. A day's payable
-- money is never stored: it is worked out from the ledger rows of that Lagos day that have matured (hold_until has
-- passed) and are not already claimed by a withdrawal. A withdrawal claims rows through withdrawal_items and posts one
-- debit to the ledger. If the transfer fails the claim is released by the withdrawal's status and one reversal credit
-- is posted, so nothing is ever edited and nothing can be withdrawn twice.

CREATE TYPE withdrawal_status AS ENUM ('pending', 'processing', 'success', 'failed', 'reversed');

-- ---------------------------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------------------------

-- Set once, by payments_release_holds, when the hold on every sale of a payment has passed. It only exists so the
-- background job can find the payments still waiting without scanning all of them.
ALTER TABLE payments ADD COLUMN payable_at timestamptz;
CREATE INDEX payments_unreleased_idx ON payments (paid_at) WHERE paid_at IS NOT NULL AND payable_at IS NULL;

-- Saved payout accounts. The account name always comes from Paystack's resolve call, never from the browser.
-- A removed account is only hidden (active = false) because past withdrawals point at it.
CREATE TABLE bank_accounts (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  wholesaler_id  uuid NOT NULL REFERENCES users(id),
  bank_code      text NOT NULL,
  bank_name      text NOT NULL,
  account_number text NOT NULL CHECK (account_number ~ '^[0-9]{10}$'),
  account_name   text NOT NULL,
  recipient_code text,
  active         boolean NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX bank_accounts_unique_idx ON bank_accounts (wholesaler_id, bank_code, account_number);
CREATE INDEX bank_accounts_owner_idx ON bank_accounts (wholesaler_id) WHERE active;

-- One withdrawal is one whole Lagos day of one wholesaler. The bank details are copied so a later change to the saved
-- account never rewrites history. gross = what leaves the wallet, fee stays with the platform, net is what is sent.
CREATE TABLE withdrawals (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  wholesaler_id     uuid NOT NULL REFERENCES users(id),
  lagos_day         date NOT NULL,
  gross_kobo        bigint NOT NULL CHECK (gross_kobo > 0),
  fee_kobo          bigint NOT NULL CHECK (fee_kobo >= 0),
  net_kobo          bigint NOT NULL CHECK (net_kobo > 0),
  settings_version  integer NOT NULL REFERENCES platform_settings(version),
  bank_account_id   uuid NOT NULL REFERENCES bank_accounts(id),
  bank_code         text NOT NULL,
  bank_name         text NOT NULL,
  account_number    text NOT NULL,
  account_name      text NOT NULL,
  reference         text NOT NULL UNIQUE,
  transfer_code     text,
  status            withdrawal_status NOT NULL DEFAULT 'pending',
  failure_reason    text,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  completed_at      timestamptz,
  CHECK (net_kobo = gross_kobo - fee_kobo)
);
-- A day can have only one transfer in flight at a time.
CREATE UNIQUE INDEX withdrawals_one_open_idx ON withdrawals (wholesaler_id, lagos_day) WHERE status IN ('pending', 'processing');
CREATE INDEX withdrawals_owner_idx ON withdrawals (wholesaler_id, created_at DESC);
CREATE INDEX withdrawals_open_idx ON withdrawals (created_at) WHERE status IN ('pending', 'processing');

-- The ledger rows a withdrawal claims. Insert only.
CREATE TABLE withdrawal_items (
  withdrawal_id  uuid   NOT NULL REFERENCES withdrawals(id),
  ledger_id      bigint NOT NULL REFERENCES wallet_ledger(id),
  PRIMARY KEY (withdrawal_id, ledger_id)
);
CREATE INDEX withdrawal_items_ledger_idx ON withdrawal_items (ledger_id);
CREATE TRIGGER withdrawal_items_no_update BEFORE UPDATE OR DELETE ON withdrawal_items
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

-- Ties a debit or a reversal to its withdrawal, and lets the database guarantee one of each.
ALTER TABLE wallet_ledger ADD COLUMN withdrawal_id uuid REFERENCES withdrawals(id);
CREATE UNIQUE INDEX wallet_ledger_withdrawal_once_idx ON wallet_ledger (withdrawal_id, type) WHERE withdrawal_id IS NOT NULL;

ALTER TABLE bank_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE withdrawals ENABLE ROW LEVEL SECURITY;
ALTER TABLE withdrawal_items ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------------------------------
-- Read models
-- ---------------------------------------------------------------------------------------------

-- Every ledger row that counts toward a day's money (sales and adjustments), with whether its hold has passed and
-- which live withdrawal, if any, has claimed it. A failed or reversed withdrawal no longer claims anything.
CREATE VIEW wallet_entries_v WITH (security_invoker = true) AS
SELECT l.id, l.wholesaler_id, l.order_id, l.payment_id, l.type, l.amount_kobo, l.hold_until, l.lagos_day, l.created_at,
       (l.hold_until IS NULL OR l.hold_until <= now()) AS matured,
       a.id AS withdrawal_id, a.status AS withdrawal_status
  FROM wallet_ledger l
  LEFT JOIN LATERAL (
    SELECT w.id, w.status
      FROM withdrawal_items wi JOIN withdrawals w ON w.id = wi.withdrawal_id
     WHERE wi.ledger_id = l.id AND w.status IN ('pending', 'processing', 'success')
     ORDER BY w.created_at DESC LIMIT 1
  ) a ON true
 WHERE l.type IN ('sale', 'refund', 'dispute') AND l.lagos_day IS NOT NULL;

-- One row per wholesaler per Lagos day. accrued = pending + available + withdrawing + withdrawn.
-- status: withdrawing (a transfer is in flight), payable (matured money waiting), held (only unmatured money left),
-- withdrawn (paid out) or closed (nothing left, for example after a full refund).
CREATE VIEW wallet_days_v WITH (security_invoker = true) AS
SELECT wholesaler_id, lagos_day,
       sum(amount_kobo)::bigint AS accrued_kobo,
       COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status IS NULL AND matured), 0)::bigint AS available_kobo,
       COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status IS NULL AND NOT matured), 0)::bigint AS pending_kobo,
       COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status IN ('pending', 'processing')), 0)::bigint AS withdrawing_kobo,
       COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status = 'success'), 0)::bigint AS withdrawn_kobo,
       min(hold_until) FILTER (WHERE withdrawal_status IS NULL AND NOT matured) AS matures_at,
       CASE
         WHEN bool_or(withdrawal_status IN ('pending', 'processing')) THEN 'withdrawing'
         WHEN COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status IS NULL AND matured), 0) > 0 THEN 'payable'
         WHEN bool_or(withdrawal_status IS NULL AND NOT matured) THEN 'held'
         WHEN COALESCE(sum(amount_kobo) FILTER (WHERE withdrawal_status = 'success'), 0) > 0 THEN 'withdrawn'
         ELSE 'closed'
       END AS status
  FROM wallet_entries_v
 GROUP BY wholesaler_id, lagos_day;

-- The wholesaler's four wallet figures. A day with a net negative available amount (a refund that matured before the
-- sale it refunds) counts as zero, so one bad day can never make another day look smaller.
CREATE VIEW wallet_summary_v WITH (security_invoker = true) AS
SELECT wholesaler_id,
       sum(accrued_kobo)::bigint AS accrued_kobo,
       sum(pending_kobo)::bigint AS pending_kobo,
       sum(GREATEST(available_kobo, 0))::bigint AS available_kobo,
       sum(withdrawing_kobo)::bigint AS withdrawing_kobo,
       sum(withdrawn_kobo)::bigint AS withdrawn_kobo,
       min(matures_at) AS next_matures_at
  FROM wallet_days_v
 GROUP BY wholesaler_id;

-- The rows behind a day, for the day's bottom sheet.
CREATE VIEW wallet_transactions_v WITH (security_invoker = true) AS
SELECT e.id, e.wholesaler_id, e.lagos_day, e.type, e.amount_kobo, e.matured, e.hold_until, e.withdrawal_status, e.created_at,
       p.ref, p.paid_at, o.id AS order_id, o.status AS order_status, b.full_name AS buyer_name,
       (SELECT count(*) FROM order_items i WHERE i.order_id = o.id)::int AS item_count
  FROM wallet_entries_v e
  LEFT JOIN payments p ON p.id = e.payment_id
  LEFT JOIN orders o ON o.id = e.order_id
  LEFT JOIN users b ON b.id = o.buyer_id;

-- Admin list. search_text works like in admin_users_v so user input never goes inside a PostgREST filter string.
CREATE VIEW withdrawals_admin_v WITH (security_invoker = true) AS
SELECT w.id, w.wholesaler_id, w.lagos_day, w.gross_kobo, w.fee_kobo, w.net_kobo, w.status, w.reference, w.transfer_code,
       w.failure_reason, w.bank_account_id, w.bank_code, w.bank_name, w.account_number, w.account_name, w.settings_version,
       w.created_at, w.updated_at, w.completed_at,
       u.email, p.business_name,
       (SELECT count(*) FROM withdrawal_items i WHERE i.withdrawal_id = w.id)::int AS entry_count,
       lower(concat_ws(' ', w.reference, u.email, p.business_name, w.account_name, w.account_number)) AS search_text
  FROM withdrawals w
  JOIN users u ON u.id = w.wholesaler_id
  JOIN wholesaler_profiles p ON p.user_id = w.wholesaler_id;

REVOKE ALL ON wallet_entries_v, wallet_days_v, wallet_summary_v, wallet_transactions_v, withdrawals_admin_v FROM PUBLIC, anon, authenticated;
GRANT SELECT ON wallet_entries_v, wallet_days_v, wallet_summary_v, wallet_transactions_v, withdrawals_admin_v TO service_role;
REVOKE ALL ON bank_accounts, withdrawals, withdrawal_items FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON bank_accounts, withdrawals TO service_role;
GRANT SELECT, INSERT ON withdrawal_items TO service_role;

-- ---------------------------------------------------------------------------------------------
-- Functions (service_role only, like the Phase 1 to 3 functions)
-- ---------------------------------------------------------------------------------------------

-- Starts a withdrawal of one whole Lagos day. Everything is decided under a lock on the wholesaler's row, so two
-- requests for the same day can never both claim it.
--   p_expected_gross and p_expected_fee are what the wholesaler saw and confirmed. If the day moved in the meantime
--   (a sale matured, settings changed) the call fails with 'amount_changed' and changes nothing.
--   p_min_net is the smallest transfer worth sending.
-- Errors: not_found, withdrawals_frozen, bank_account_not_found, withdrawal_in_progress, nothing_to_withdraw,
--         amount_changed (DETAIL has the current grossKobo and feeKobo), amount_too_small (DETAIL has minNetKobo),
--         insufficient_balance. A taken reference surfaces as a unique violation on withdrawals_reference_key.
CREATE FUNCTION withdrawal_create(
  p_wholesaler uuid, p_day date, p_bank_account uuid, p_reference text,
  p_expected_gross bigint, p_expected_fee bigint, p_min_net bigint
) RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_status account_status;
  v_bank bank_accounts%ROWTYPE;
  v_set platform_settings%ROWTYPE;
  v_ids bigint[];
  v_gross bigint;
  v_fee bigint;
  v_net bigint;
  v_balance bigint;
  v_id uuid;
BEGIN
  SELECT status INTO v_status FROM users WHERE id = p_wholesaler AND role = 'wholesaler' FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;
  -- Suspended and blocked wholesalers cannot withdraw. A pending one has no verified sales to withdraw anyway.
  IF v_status <> 'verified' THEN PERFORM raise_app_error('withdrawals_frozen'); END IF;

  SELECT * INTO v_bank FROM bank_accounts WHERE id = p_bank_account AND wholesaler_id = p_wholesaler AND active;
  IF NOT FOUND OR v_bank.recipient_code IS NULL THEN PERFORM raise_app_error('bank_account_not_found'); END IF;

  IF EXISTS (SELECT 1 FROM withdrawals WHERE wholesaler_id = p_wholesaler AND lagos_day = p_day AND status IN ('pending', 'processing')) THEN
    PERFORM raise_app_error('withdrawal_in_progress');
  END IF;

  SELECT array_agg(id), COALESCE(sum(amount_kobo), 0)::bigint INTO v_ids, v_gross
    FROM wallet_entries_v
   WHERE wholesaler_id = p_wholesaler AND lagos_day = p_day AND withdrawal_status IS NULL AND matured;
  IF v_ids IS NULL OR v_gross <= 0 THEN PERFORM raise_app_error('nothing_to_withdraw'); END IF;

  SELECT * INTO v_set FROM platform_settings ORDER BY version DESC LIMIT 1;
  v_fee := round(v_gross * v_set.withdrawal_fee_bps / 10000.0)::bigint + v_set.withdrawal_fee_flat_kobo;
  v_net := v_gross - v_fee;

  IF p_expected_gross IS DISTINCT FROM v_gross OR p_expected_fee IS DISTINCT FROM v_fee THEN
    PERFORM raise_app_error('amount_changed', jsonb_build_object('grossKobo', v_gross, 'feeKobo', v_fee));
  END IF;
  IF v_net < GREATEST(p_min_net, 1) THEN
    PERFORM raise_app_error('amount_too_small', jsonb_build_object('minNetKobo', p_min_net, 'netKobo', v_net));
  END IF;

  -- A wallet can never go below zero inside the transaction that spends it.
  SELECT COALESCE(sum(amount_kobo), 0)::bigint INTO v_balance FROM wallet_ledger WHERE wholesaler_id = p_wholesaler;
  IF v_balance < v_gross THEN PERFORM raise_app_error('insufficient_balance'); END IF;

  INSERT INTO withdrawals (wholesaler_id, lagos_day, gross_kobo, fee_kobo, net_kobo, settings_version, bank_account_id,
                           bank_code, bank_name, account_number, account_name, reference)
  VALUES (p_wholesaler, p_day, v_gross, v_fee, v_net, v_set.version, v_bank.id,
          v_bank.bank_code, v_bank.bank_name, v_bank.account_number, v_bank.account_name, p_reference)
  RETURNING id INTO v_id;

  INSERT INTO withdrawal_items (withdrawal_id, ledger_id) SELECT v_id, unnest(v_ids);
  INSERT INTO wallet_ledger (wholesaler_id, withdrawal_id, type, amount_kobo, lagos_day)
  VALUES (p_wholesaler, v_id, 'withdrawal', -v_gross, p_day);

  RETURN v_id;
END $$;

-- Adds a 'withdrawn' event to every payment whose sale credits have all been paid out. A payment that is still
-- 'held' (the release job has not run yet) is moved to 'payable' first so the trail never skips a step.
CREATE FUNCTION withdrawal_mark_payments(p_withdrawal uuid) RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  r record;
  v_latest payment_status;
BEGIN
  FOR r IN
    SELECT DISTINCT l.payment_id
      FROM withdrawal_items wi JOIN wallet_ledger l ON l.id = wi.ledger_id
     WHERE wi.withdrawal_id = p_withdrawal AND l.type = 'sale' AND l.payment_id IS NOT NULL
     ORDER BY l.payment_id
  LOOP
    -- Another wholesaler in the same payment may not have withdrawn yet.
    IF EXISTS (
      SELECT 1 FROM wallet_ledger s
       WHERE s.payment_id = r.payment_id AND s.type = 'sale'
         AND NOT EXISTS (SELECT 1 FROM withdrawal_items i JOIN withdrawals w ON w.id = i.withdrawal_id
                          WHERE i.ledger_id = s.id AND w.status = 'success')
    ) THEN CONTINUE; END IF;

    SELECT status INTO v_latest FROM payment_events WHERE payment_id = r.payment_id ORDER BY id DESC LIMIT 1;
    IF v_latest = 'held' THEN
      INSERT INTO payment_events (payment_id, status, details) VALUES (r.payment_id, 'payable', jsonb_build_object('via', 'withdrawal'));
      UPDATE payments SET payable_at = COALESCE(payable_at, now()) WHERE id = r.payment_id;
      v_latest := 'payable';
    END IF;
    IF v_latest = 'payable' THEN
      INSERT INTO payment_events (payment_id, status, details) VALUES (r.payment_id, 'withdrawn', jsonb_build_object('withdrawalId', p_withdrawal));
    END IF;
  END LOOP;
END $$;

-- The one place a withdrawal changes state, under a row lock, so a webhook, the reconcile job and an admin recheck
-- can all report the same outcome safely. Returns the resulting status.
--   'processing'  pending -> processing (Paystack accepted the transfer)
--   'success'     pending or processing -> success; the payments it covered become 'withdrawn'
--   'failed'      pending or processing -> failed; the claimed money is released and credited back
--   'reversed'    success -> reversed (the bank sent the money back); credited back. From an open withdrawal it acts as 'failed'
-- A report that does not fit the current state changes nothing and returns the current status. In particular a
-- failed withdrawal never turns into a success: the API logs that case for the finance team.
CREATE FUNCTION withdrawal_apply_outcome(
  p_reference text, p_status text, p_transfer_code text DEFAULT NULL, p_reason text DEFAULT NULL
) RETURNS withdrawal_status
LANGUAGE plpgsql
AS $$
DECLARE
  w withdrawals%ROWTYPE;
BEGIN
  IF p_status NOT IN ('processing', 'success', 'failed', 'reversed') THEN PERFORM raise_app_error('bad_status'); END IF;

  SELECT * INTO w FROM withdrawals WHERE reference = p_reference FOR UPDATE;
  IF NOT FOUND THEN PERFORM raise_app_error('not_found'); END IF;

  IF p_status = 'processing' THEN
    IF w.status = 'pending' THEN
      UPDATE withdrawals SET status = 'processing', transfer_code = COALESCE(p_transfer_code, transfer_code), updated_at = now() WHERE id = w.id;
      RETURN 'processing';
    END IF;
    RETURN w.status;
  END IF;

  IF p_status = 'success' THEN
    IF w.status IN ('pending', 'processing') THEN
      UPDATE withdrawals
         SET status = 'success', transfer_code = COALESCE(p_transfer_code, transfer_code), failure_reason = NULL,
             completed_at = now(), updated_at = now()
       WHERE id = w.id;
      PERFORM withdrawal_mark_payments(w.id);
      RETURN 'success';
    END IF;
    RETURN w.status;
  END IF;

  -- failed, or reversed
  IF w.status IN ('pending', 'processing') OR (p_status = 'reversed' AND w.status = 'success') THEN
    UPDATE withdrawals
       SET status = CASE WHEN w.status = 'success' THEN 'reversed'::withdrawal_status ELSE 'failed'::withdrawal_status END,
           failure_reason = COALESCE(p_reason, failure_reason),
           transfer_code = COALESCE(p_transfer_code, transfer_code),
           completed_at = now(), updated_at = now()
     WHERE id = w.id;
    INSERT INTO wallet_ledger (wholesaler_id, withdrawal_id, type, amount_kobo, lagos_day)
    VALUES (w.wholesaler_id, w.id, 'withdrawal_reversal', w.gross_kobo, w.lagos_day);
    RETURN CASE WHEN w.status = 'success' THEN 'reversed'::withdrawal_status ELSE 'failed'::withdrawal_status END;
  END IF;
  RETURN w.status;
END $$;

-- Moves payments from 'held' to 'payable' once the hold on every sale credit of the payment has passed. This is
-- bookkeeping for the payment trail only: whether money can be withdrawn is always decided from the ledger, never
-- from this job. Returns how many payments were released.
CREATE FUNCTION payments_release_holds(p_limit integer DEFAULT 500) RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  r record;
  n integer := 0;
BEGIN
  FOR r IN
    SELECT p.id
      FROM payments p
     WHERE p.paid_at IS NOT NULL AND p.payable_at IS NULL
       AND EXISTS (SELECT 1 FROM wallet_ledger l WHERE l.payment_id = p.id AND l.type = 'sale')
       AND NOT EXISTS (SELECT 1 FROM wallet_ledger l WHERE l.payment_id = p.id AND l.type = 'sale' AND l.hold_until > now())
     ORDER BY p.paid_at
     LIMIT GREATEST(p_limit, 1)
       FOR UPDATE OF p SKIP LOCKED
  LOOP
    IF (SELECT status FROM payment_events WHERE payment_id = r.id ORDER BY id DESC LIMIT 1) = 'held' THEN
      INSERT INTO payment_events (payment_id, status, details) VALUES (r.id, 'payable', jsonb_build_object('via', 'hold_release'));
    END IF;
    UPDATE payments SET payable_at = now() WHERE id = r.id;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

DO $$
DECLARE
  f record;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS sig
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('withdrawal_create', 'withdrawal_mark_payments', 'withdrawal_apply_outcome', 'payments_release_holds')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);
  END LOOP;
END $$;
