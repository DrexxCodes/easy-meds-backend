import { assetUrl } from "../../shared/storage/s3.js";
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
    expiryDate: typeof r.expiry_date === "string" ? r.expiry_date : new Date(r.expiry_date).toISOString().slice(0, 10),
    drugClass: r.drug_class,
    eligibleForPoints: r.eligible_for_points,
    status: r.status,
    category: r.category_id ? { id: r.category_id, name: r.category_name!, slug: r.category_slug! } : null,
    images: r.image_keys.map(assetUrl),
    imageKeys: r.image_keys,
    supplier: { name: r.business_name, slug: r.store_slug, city: r.city },
    createdAt: r.created_at.toISOString(),
  };
}
