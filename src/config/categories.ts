// The starting list of categories wholesalers can sell in. `pnpm seed:categories` puts these in the database.
// After that the super admin owns the list (rename, reorder, switch off, add more) from /admin/categories, and the
// script never overwrites what they changed.
export const DEFAULT_CATEGORIES: readonly { name: string; slug: string; sortOrder: number }[] = [
  { name: "Pain relief", slug: "pain-relief", sortOrder: 1 },
  { name: "Antibiotics", slug: "antibiotics", sortOrder: 2 },
  { name: "Antimalarials", slug: "antimalarials", sortOrder: 3 },
  { name: "Vitamins and supplements", slug: "vitamins-supplements", sortOrder: 4 },
  { name: "Cough and cold", slug: "cough-cold", sortOrder: 5 },
  { name: "Digestive health", slug: "digestive-health", sortOrder: 6 },
  { name: "Diabetes care", slug: "diabetes-care", sortOrder: 7 },
  { name: "Heart and blood pressure", slug: "heart-blood-pressure", sortOrder: 8 },
  { name: "Skin care", slug: "skin-care", sortOrder: 9 },
  { name: "First aid and consumables", slug: "first-aid-consumables", sortOrder: 10 },
];
