import { assetUrl } from "../../shared/storage/product-images.js";
import { toIso } from "../../shared/supabase/errors.js";
import type { ProductDto, ProductRow } from "./types.js";

export function toProductDto(r: ProductRow): ProductDto {
  return {
    id: r.id,
    name: r.name,
    genericName: r.generic_name,
    description: r.description,
    packDescription: r.pack_description,
    priceKobo: Number(r.price_kobo),
    stock: r.stock,
    expiryDate: r.expiry_date,
    drugClass: r.drug_class,
    eligibleForPoints: r.eligible_for_points,
    status: r.status,
    category: r.category_id ? { id: r.category_id, name: r.category_name!, slug: r.category_slug! } : null,
    images: r.image_keys.map(assetUrl),
    imageKeys: r.image_keys,
    supplier: { name: r.business_name, slug: r.store_slug, city: r.city, state: r.store_state, logoUrl: r.store_logo_key ? assetUrl(r.store_logo_key) : null },
    hiddenByAdmin: Boolean(r.admin_hidden),
    createdAt: toIso(r.created_at),
  };
}
