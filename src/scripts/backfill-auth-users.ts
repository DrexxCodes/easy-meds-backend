import { supabase } from "../shared/supabase/client.js";
import { unwrap } from "../shared/supabase/errors.js";

// One-off, for databases that had users before the move to Supabase Auth. Creates each missing login in Supabase Auth
// with the SAME id and the old argon2 password hash, so nobody has to reset their password. Safe to run twice.
// Afterwards, in the SQL editor:  ALTER TABLE users VALIDATE CONSTRAINT users_auth_fk;
const users = unwrap(
  await supabase.from("users").select("id, email, legacy_password_hash").not("legacy_password_hash", "is", null),
) as { id: string; email: string; legacy_password_hash: string }[];

let done = 0;
let failed = 0;
for (const u of users) {
  const { error } = await supabase.auth.admin.createUser({ id: u.id, email: u.email, password_hash: u.legacy_password_hash, email_confirm: true });
  if (error && error.code !== "email_exists" && error.code !== "user_already_exists") {
    console.error(`FAILED ${u.email}: ${error.message}`);
    failed++;
    continue;
  }
  unwrap(await supabase.from("users").update({ legacy_password_hash: null }).eq("id", u.id));
  done++;
}
console.log(`${done} users carried over, ${failed} failed, ${users.length} found`);
process.exit(failed ? 1 : 0);
