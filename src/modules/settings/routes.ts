import type { FastifyInstance } from "fastify";
import { authenticate, auth, requireAdmin } from "../../shared/guards/auth.js";
import { getSettings, updateSettings } from "./service.js";
import { updateSettingsBody } from "./schema.js";

export async function settingsRoutes(app: FastifyInstance) {
  app.get("/admin/settings", { preHandler: [authenticate, requireAdmin("settings.view")] }, () => getSettings());

  app.put("/admin/settings", { preHandler: [authenticate, requireAdmin("settings.edit")] }, async (req) =>
    updateSettings(auth(req).userId, updateSettingsBody.parse(req.body)),
  );
}
