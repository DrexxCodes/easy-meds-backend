import type { FastifyReply, FastifyRequest } from "fastify";
import { pool } from "../db/pool.js";
import { forbidden, unauthorized } from "../errors/app-error.js";
import { adminCan, type AccountStatus, type AdminRole, type Permission, type UserRole } from "../permissions/roles.js";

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

declare module "@fastify/jwt" {
  interface FastifyJWT {
    payload: { sub: string; role: UserRole };
    user: { sub: string; role: UserRole };
  }
}

// Verifies the cookie token, then reads the live account row so a suspension or block
// takes effect on the next request instead of waiting for the token to expire.
export async function authenticate(req: FastifyRequest, _reply: FastifyReply) {
  try {
    await req.jwtVerify({ onlyCookie: true });
  } catch {
    throw unauthorized();
  }
  const { rows } = await pool.query<{ role: UserRole; admin_role: AdminRole | null; status: AccountStatus }>(
    "SELECT role, admin_role, status FROM users WHERE id = $1",
    [req.user.sub],
  );
  const row = rows[0];
  if (!row) throw unauthorized();
  if (row.status === "blocked") throw forbidden("This account is blocked", "account_blocked");
  req.auth = { userId: req.user.sub, role: row.role, adminRole: row.admin_role, status: row.status };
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
