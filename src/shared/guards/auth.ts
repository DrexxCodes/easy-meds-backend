import type { FastifyReply, FastifyRequest } from "fastify";
import { ACCESS_COOKIE } from "../../config/constants.js";
import { forbidden, unauthorized } from "../errors/app-error.js";
import { adminCan, type AccountStatus, type AdminRole, type Permission, type UserRole } from "../permissions/roles.js";
import { supabase } from "../supabase/client.js";
import { unwrap } from "../supabase/errors.js";
import { userIdFromToken } from "../supabase/session.js";

export type AuthContext = {
  userId: string;
  role: UserRole;
  adminRole: AdminRole | null;
  status: AccountStatus;
};

declare module "fastify" {
  interface FastifyRequest {
    auth?: AuthContext;
  }
}

// Verifies the Supabase access token in the cookie, then reads the live account row so a suspension or block
// takes effect on the next request instead of waiting for the token to expire.
export async function authenticate(req: FastifyRequest, _reply: FastifyReply) {
  const token = req.cookies[ACCESS_COOKIE];
  const userId = token ? await userIdFromToken(token) : null;
  if (!userId) throw unauthorized();

  const row = unwrap(
    await supabase.from("users").select("role, admin_role, status").eq("id", userId).maybeSingle<{ role: UserRole; admin_role: AdminRole | null; status: AccountStatus }>(),
  );
  if (!row) throw unauthorized();
  if (row.status === "blocked") throw forbidden("This account is blocked", "account_blocked");
  req.auth = { userId, role: row.role, adminRole: row.admin_role, status: row.status };
}

export const requireRole = (...roles: UserRole[]) =>
  async (req: FastifyRequest) => {
    if (!req.auth || !roles.includes(req.auth.role)) throw forbidden();
  };

export const requireAdmin = (permission: Permission) =>
  async (req: FastifyRequest) => {
    if (!req.auth || req.auth.role !== "admin" || !adminCan(req.auth.adminRole, permission)) throw forbidden();
  };

export async function requireVerified(req: FastifyRequest) {
  if (req.auth?.status !== "verified") throw forbidden("Your account is not verified yet", "not_verified");
}

export function auth(req: FastifyRequest): AuthContext {
  if (!req.auth) throw unauthorized();
  return req.auth;
}
