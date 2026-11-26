import { DEFAULT_CATEGORIES } from "../config/categories.js";
import { supabase } from "../shared/supabase/client.js";
import { unwrap } from "../shared/supabase/errors.js";

// Puts the starting categories in the database. Safe to run any number of times: a category whose slug already exists
// is left exactly as it is, so anything the super admin renamed, reordered or switched off stays that way.
const existing = new Set((unwrap(await supabase.from("categories").select("slug")) ?? []).map((r: { slug: string }) => r.slug));
const missing = DEFAULT_CATEGORIES.filter((c) => !existing.has(c.slug));

if (missing.length === 0) {
  console.log(`All ${DEFAULT_CATEGORIES.length} categories already exist, nothing changed`);
  process.exit(0);
}

unwrap(
  await supabase.from("categories").upsert(
    missing.map((c) => ({ name: c.name, slug: c.slug, sort_order: c.sortOrder, active: true })),
    { onConflict: "slug", ignoreDuplicates: true },
  ),
);
console.log(`Added ${missing.length} categories: ${missing.map((c) => c.name).join(", ")}`);
console.log(`${DEFAULT_CATEGORIES.length - missing.length} already existed and were left alone`);
