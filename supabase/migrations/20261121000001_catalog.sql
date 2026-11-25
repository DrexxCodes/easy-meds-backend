-- Phase 2: catalog and storefronts.
CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE TYPE drug_class AS ENUM ('otc', 'prescription', 'controlled');
CREATE TYPE product_status AS ENUM ('draft', 'active', 'archived');

ALTER TABLE wholesaler_profiles ADD COLUMN city text, ADD COLUMN about text;

CREATE TABLE categories (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name        text NOT NULL,
  slug        text NOT NULL UNIQUE,
  sort_order  integer NOT NULL DEFAULT 0,
  active      boolean NOT NULL DEFAULT true
);

INSERT INTO categories (name, slug, sort_order) VALUES
  ('Pain relief', 'pain-relief', 1),
  ('Antibiotics', 'antibiotics', 2),
  ('Antimalarials', 'antimalarials', 3),
  ('Vitamins and supplements', 'vitamins-supplements', 4),
  ('Cough and cold', 'cough-cold', 5),
  ('Digestive health', 'digestive-health', 6),
  ('Diabetes care', 'diabetes-care', 7),
  ('Heart and blood pressure', 'heart-blood-pressure', 8),
  ('Skin care', 'skin-care', 9),
  ('First aid and consumables', 'first-aid-consumables', 10);

CREATE TABLE products (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  wholesaler_id        uuid NOT NULL REFERENCES users(id),
  category_id          uuid REFERENCES categories(id),
  name                 text NOT NULL,
  generic_name         text,
  description          text,
  pack_description     text,
  price_kobo           bigint NOT NULL CHECK (price_kobo > 0),
  stock                integer NOT NULL DEFAULT 0 CHECK (stock >= 0),
  expiry_date          date NOT NULL,
  drug_class           drug_class NOT NULL DEFAULT 'otc',
  eligible_for_points  boolean NOT NULL DEFAULT true,
  status               product_status NOT NULL DEFAULT 'draft',
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX products_recent_idx ON products (status, created_at DESC);
CREATE INDEX products_wholesaler_idx ON products (wholesaler_id, created_at DESC);
CREATE INDEX products_category_idx ON products (category_id) WHERE status = 'active';
CREATE INDEX products_name_trgm_idx ON products USING gin (name gin_trgm_ops);
CREATE INDEX products_generic_trgm_idx ON products USING gin (generic_name gin_trgm_ops);

CREATE TABLE product_images (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id   uuid NOT NULL REFERENCES products(id) ON DELETE CASCADE,
  storage_key  text NOT NULL,
  position     integer NOT NULL DEFAULT 0
);
CREATE INDEX product_images_product_idx ON product_images (product_id, position);

ALTER TABLE categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE products ENABLE ROW LEVEL SECURITY;
ALTER TABLE product_images ENABLE ROW LEVEL SECURITY;
