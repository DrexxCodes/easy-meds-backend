-- Phase 3: cart, checkout, payments, orders, wallet credit.
-- Money is integer kobo. payment_events and wallet_ledger are append-only.

CREATE TYPE order_status AS ENUM ('awaiting_payment', 'paid', 'dispatched', 'delivered', 'cancelled');
CREATE TYPE payment_status AS ENUM ('initialized', 'pending', 'success', 'failed', 'abandoned', 'held', 'payable', 'withdrawn');
CREATE TYPE wallet_entry_type AS ENUM ('sale', 'refund', 'dispute', 'withdrawal', 'withdrawal_reversal');

CREATE TABLE cart_items (
  user_id     uuid NOT NULL REFERENCES users(id),
  product_id  uuid NOT NULL REFERENCES products(id),
  quantity    integer NOT NULL CHECK (quantity BETWEEN 1 AND 10000),
  added_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, product_id)
);

-- One checkout is one Paystack payment and one order per wholesaler.
-- settings_version points at the immutable platform_settings row used, so later changes never rewrite it.
CREATE TABLE checkouts (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  buyer_id          uuid NOT NULL REFERENCES users(id),
  settings_version  integer NOT NULL REFERENCES platform_settings(version),
  subtotal_kobo     bigint NOT NULL CHECK (subtotal_kobo > 0),
  discount_kobo     bigint NOT NULL DEFAULT 0 CHECK (discount_kobo >= 0),
  buyer_fee_kobo    bigint NOT NULL CHECK (buyer_fee_kobo >= 0),
  delivery_kobo     bigint NOT NULL CHECK (delivery_kobo >= 0),
  total_kobo        bigint NOT NULL CHECK (total_kobo > 0),
  delivery_address  text NOT NULL,
  delivery_city     text NOT NULL,
  delivery_phone    text NOT NULL,
  created_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX checkouts_buyer_idx ON checkouts (buyer_id, created_at DESC);

CREATE TABLE payments (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  checkout_id        uuid NOT NULL UNIQUE REFERENCES checkouts(id),
  ref                text NOT NULL UNIQUE,
  amount_kobo        bigint NOT NULL CHECK (amount_kobo > 0),
  access_code        text,
  authorization_url  text,
  paid_at            timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE payment_events (
  id          bigserial PRIMARY KEY,
  payment_id  uuid NOT NULL REFERENCES payments(id),
  status      payment_status NOT NULL,
  details     jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX payment_events_latest_idx ON payment_events (payment_id, id DESC);
CREATE TRIGGER payment_events_no_update BEFORE UPDATE OR DELETE ON payment_events
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

CREATE TABLE orders (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  checkout_id         uuid NOT NULL REFERENCES checkouts(id),
  buyer_id            uuid NOT NULL REFERENCES users(id),
  wholesaler_id       uuid NOT NULL REFERENCES users(id),
  subtotal_kobo       bigint NOT NULL CHECK (subtotal_kobo > 0),
  delivery_fee_kobo   bigint NOT NULL CHECK (delivery_fee_kobo >= 0),
  status              order_status NOT NULL DEFAULT 'awaiting_payment',
  needs_prescription  boolean NOT NULL DEFAULT false,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX orders_buyer_idx ON orders (buyer_id, created_at DESC);
CREATE INDEX orders_wholesaler_idx ON orders (wholesaler_id, created_at DESC) WHERE status <> 'awaiting_payment';
CREATE INDEX orders_checkout_idx ON orders (checkout_id);

-- Product details are copied at purchase time so later edits never change an order.
CREATE TABLE order_items (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id             uuid NOT NULL REFERENCES orders(id),
  product_id           uuid NOT NULL REFERENCES products(id),
  name                 text NOT NULL,
  pack_description     text,
  drug_class           drug_class NOT NULL,
  eligible_for_points  boolean NOT NULL,
  unit_price_kobo      bigint NOT NULL CHECK (unit_price_kobo > 0),
  quantity             integer NOT NULL CHECK (quantity > 0),
  line_total_kobo      bigint NOT NULL CHECK (line_total_kobo > 0)
);
CREATE INDEX order_items_order_idx ON order_items (order_id);

-- Credits are positive, debits negative. A sale is credited in full (delivery and buyer fee stay with the platform).
-- hold_until and lagos_day drive the settlement phase.
CREATE TABLE wallet_ledger (
  id             bigserial PRIMARY KEY,
  wholesaler_id  uuid NOT NULL REFERENCES users(id),
  order_id       uuid REFERENCES orders(id),
  payment_id     uuid REFERENCES payments(id),
  type           wallet_entry_type NOT NULL,
  amount_kobo    bigint NOT NULL CHECK (amount_kobo <> 0),
  hold_until     timestamptz,
  lagos_day      date,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX wallet_ledger_wholesaler_idx ON wallet_ledger (wholesaler_id, lagos_day);
CREATE UNIQUE INDEX wallet_ledger_sale_once_idx ON wallet_ledger (order_id) WHERE type = 'sale';
CREATE TRIGGER wallet_ledger_no_update BEFORE UPDATE OR DELETE ON wallet_ledger
  FOR EACH ROW EXECUTE FUNCTION reject_mutation();

ALTER TABLE cart_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE checkouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE payment_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE wallet_ledger ENABLE ROW LEVEL SECURITY;
