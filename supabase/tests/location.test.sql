-- Behaviour tests for Phase 6b: state and address on wholesaler profiles. Runs after the other SQL tests (see run.sh).

DO $$
DECLARE
  seller uuid := '00000000-0000-0000-0000-00000000cc01';
  old_seller uuid := '00000000-0000-0000-0000-00000000cc02';
  admin uuid := '00000000-0000-0000-0000-00000000cc03';
  cat uuid; sub uuid; pid uuid; j jsonb;
BEGIN
  INSERT INTO auth.users (id, email) VALUES (seller,'lseller@c.ng'),(old_seller,'old@c.ng'),(admin,'cadmin@c.ng');
  INSERT INTO users (id,email,full_name,phone,role,admin_role,status) VALUES (admin,'cadmin@c.ng','Admin','+2340000000001','admin','super_admin','verified');

  -- A new wholesaler keeps state and address; one registered the old way (no state or address) still works.
  PERFORM register_account(seller,'lseller@c.ng','Seller C','+2348000000031','wholesaler','cac','CAC-C1','Seller C Ltd','seller-c','Port Harcourt','Rivers','12 Aba Road');
  PERFORM register_account(old_seller,'old@c.ng','Seller Old','+2348000000032','wholesaler','cac','CAC-C2','Old Ltd','old-seller','Lagos');
  ASSERT (SELECT state FROM wholesaler_profiles WHERE user_id = seller) = 'Rivers', 'state is stored';
  ASSERT (SELECT address FROM wholesaler_profiles WHERE user_id = seller) = '12 Aba Road', 'address is stored';
  ASSERT (SELECT state FROM wholesaler_profiles WHERE user_id = old_seller) IS NULL, 'an older signup has no state';

  FOR sub IN SELECT id FROM verification_submissions WHERE user_id IN (seller, old_seller) AND status = 'submitted' LOOP
    PERFORM verification_decide(admin, sub, 'submitted', 'verified');
  END LOOP;

  -- The storefront view carries state and address, and the product listing carries the store's state.
  ASSERT (SELECT state FROM store_public_v WHERE slug = 'seller-c') = 'Rivers', 'storefront shows the state';
  ASSERT (SELECT address FROM store_public_v WHERE slug = 'seller-c') = '12 Aba Road', 'storefront has the address';

  cat := category_create(admin, 'Location cat', 'location-cat', 95, '{}'::jsonb);
  pid := product_create(seller, jsonb_build_object('name','Located','price_kobo',100000,'stock',10,'expiry_date',(current_date + 400)::text,
        'drug_class','otc','status','active','category_id',cat), ARRAY[]::text[]);
  ASSERT (SELECT store_state FROM product_listing_v WHERE id = pid) = 'Rivers', 'listing rows carry the store state';
  j := catalog_search(NULL, NULL, 'seller-c', 'recent', 10, 0);
  ASSERT j->'items'->0->>'store_state' = 'Rivers', 'search results carry the store state';

  RAISE NOTICE 'all location expectations held';
END $$;
