import { env } from "../config/env.js";
import { pool } from "../shared/db/pool.js";
import { hashPassword } from "../shared/security/password.js";

// Creates the first super admin. Safe to run twice: an existing email is left alone.
if (!env.SEED_ADMIN_EMAIL || !env.SEED_ADMIN_PASSWORD) {
  console.error("Set SEED_ADMIN_EMAIL and SEED_ADMIN_PASSWORD (10+ characters) in .env");
  process.exit(1);
}
const hash = await hashPassword(env.SEED_ADMIN_PASSWORD);
const res = await pool.query(
  `INSERT INTO users (email, password_hash, full_name, phone, role, admin_role, status)
   VALUES ($1,$2,'Super Admin','+2340000000000','admin','super_admin','verified')
   ON CONFLICT (email) DO NOTHING`,
  [env.SEED_ADMIN_EMAIL.toLowerCase(), hash],
);
console.log(res.rowCount ? "Super admin created" : "Admin already exists, nothing changed");
await pool.end();
