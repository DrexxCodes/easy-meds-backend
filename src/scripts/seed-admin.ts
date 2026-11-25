import { env } from "../config/env.js";
import { supabase } from "../shared/supabase/client.js";
import { unwrap } from "../shared/supabase/errors.js";

// Creates the first super admin in Supabase Auth and in the users table. Safe to run twice: an existing admin is left alone.
if (!env.SEED_ADMIN_EMAIL || !env.SEED_ADMIN_PASSWORD) {
  console.error("Set SEED_ADMIN_EMAIL and SEED_ADMIN_PASSWORD (10+ characters) in .env");
  process.exit(1);
}
const email = env.SEED_ADMIN_EMAIL.toLowerCase();

const existing = unwrap(await supabase.from("users").select("id").eq("email", email).maybeSingle());
if (existing) {
  console.log("Admin already exists, nothing changed");
  process.exit(0);
}

async function findAuthUserId(): Promise<string | undefined> {
  for (let page = 1; page < 50; page++) {
    const { data, error } = await supabase.auth.admin.listUsers({ page, perPage: 200 });
    if (error) throw error;
    const hit = data.users.find((u) => u.email?.toLowerCase() === email);
    if (hit) return hit.id;
    if (data.users.length < 200) return undefined;
  }
}

const created = await supabase.auth.admin.createUser({ email, password: env.SEED_ADMIN_PASSWORD, email_confirm: true });
let id = created.data.user?.id;
if (created.error) {
  // A previous run may have created the login but failed before the profile row.
  if (created.error.code !== "email_exists") throw created.error;
  id = await findAuthUserId();
}
if (!id) throw new Error("Could not find or create the Supabase Auth user");

unwrap(
  await supabase.from("users").insert({ id, email, full_name: "Super Admin", phone: "+2340000000000", role: "admin", admin_role: "super_admin", status: "verified" }),
);
console.log("Super admin created");
