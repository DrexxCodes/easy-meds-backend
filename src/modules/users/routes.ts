import type { FastifyInstance } from "fastify";
import { authenticate, auth } from "../../shared/guards/auth.js";
import { ADMIN_PERMISSIONS } from "../../shared/permissions/roles.js";
import { notFound } from "../../shared/errors/app-error.js";
import { findById, getProfile } from "./repo.js";
import { getMine } from "../verification/service.js";
import { assetUrl } from "../../shared/storage/product-images.js";

export async function userRoutes(app: FastifyInstance) {
  app.get("/me", { preHandler: [authenticate] }, async (req) => {
    const { userId } = auth(req);
    const user = await findById(userId);
    if (!user) throw notFound();
    const [profile, documents] = await Promise.all([getProfile(userId), user.role === "admin" ? [] : getMine(userId)]);
    const { logo_key, cover_key, ...rest } = profile;
    return {
      id: user.id,
      email: user.email,
      fullName: user.full_name,
      phone: user.phone,
      role: user.role,
      adminRole: user.admin_role,
      status: user.status,
      profession: user.profession,
      professionOther: user.profession_other,
      permissions: user.admin_role ? ADMIN_PERMISSIONS[user.admin_role] : [],
      profile: { ...rest, logo_url: logo_key ? assetUrl(logo_key) : null, cover_url: cover_key ? assetUrl(cover_key) : null },
      // Uploaded licence documents with their review status. A rejected one carries the reviewer's reason.
      documents,
    };
  });
}
