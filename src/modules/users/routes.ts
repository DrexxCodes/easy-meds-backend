import type { FastifyInstance } from "fastify";
import { authenticate, auth } from "../../shared/guards/auth.js";
import { ADMIN_PERMISSIONS } from "../../shared/permissions/roles.js";
import { pool } from "../../shared/db/pool.js";
import { notFound } from "../../shared/errors/app-error.js";
import { findById, getProfile } from "./repo.js";
import { latestForUser } from "../verification/repo.js";

export async function userRoutes(app: FastifyInstance) {
  app.get("/me", { preHandler: [authenticate] }, async (req) => {
    const { userId } = auth(req);
    const user = await findById(pool, userId);
    if (!user) throw notFound();
    const [profile, verification] = await Promise.all([getProfile(pool, userId), latestForUser(pool, userId)]);
    return {
      id: user.id,
      email: user.email,
      fullName: user.full_name,
      phone: user.phone,
      role: user.role,
      adminRole: user.admin_role,
      status: user.status,
      permissions: user.admin_role ? ADMIN_PERMISSIONS[user.admin_role] : [],
      profile,
      verification: verification ? { status: verification.status, reason: verification.reason, kind: verification.kind } : null,
    };
  });
}
