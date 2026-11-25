import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { auth, authenticate, requireRole } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";
import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";

const storeBody = z.object({ city: plainText(60).nullable().optional(), about: plainText(600).nullable().optional() });

export async function wholesalerRoutes(app: FastifyInstance) {
  // Slug is locked after choice, so only the public text fields can change. A field left out stays as it is.
  app.patch("/wholesaler/store", { preHandler: [authenticate, requireRole("wholesaler")] }, async (req) => {
    const body = storeBody.parse(req.body);
    const changes: { city?: string | null; about?: string | null } = {};
    if (body.city !== undefined) changes.city = body.city;
    if (body.about !== undefined) changes.about = body.about;
    if (Object.keys(changes).length) {
      unwrap(await supabase.from("wholesaler_profiles").update(changes).eq("user_id", auth(req).userId));
    }
    return { ok: true };
  });
}
