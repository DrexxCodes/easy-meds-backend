// A row of product_listing_v.
export type ProductRow = {
  id: string;
  name: string;
  generic_name: string | null;
  description: string | null;
  pack_description: string | null;
  price_kobo: number;
  stock: number;
  expiry_date: string;
  drug_class: "otc" | "prescription" | "controlled";
  eligible_for_points: boolean;
  status: "draft" | "active" | "archived";
  created_at: string;
  updated_at: string;
  category_id: string | null;
  category_name: string | null;
  category_slug: string | null;
  wholesaler_id: string;
  business_name: string;
  store_slug: string;
  city: string | null;
  store_state: string | null;
  image_keys: string[];
  is_public: boolean;
  store_logo_key: string | null;
  admin_hidden: boolean;
};

export type ProductDto = {
  id: string;
  name: string;
  genericName: string | null;
  description: string | null;
  packDescription: string | null;
  priceKobo: number;
  stock: number;
  expiryDate: string;
  drugClass: ProductRow["drug_class"];
  eligibleForPoints: boolean;
  status: ProductRow["status"];
  category: { id: string; name: string; slug: string } | null;
  images: string[];
  imageKeys: string[];
  supplier: { name: string; slug: string; city: string | null; state: string | null; logoUrl: string | null };
  // True when Easy Meds has hidden the drug from buyers. Only a seller looking at their own drug ever sees true.
  hiddenByAdmin: boolean;
  createdAt: string;
};
