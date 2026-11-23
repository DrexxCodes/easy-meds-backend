import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { pool } from "../../shared/db/pool.js";
import { auth, authenticate, requireRole } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";

const storeBody = z.object({ city: plainText(60).nullable().optional(), about: plainText(600).nullable().optional() });

export async function wholesalerRoutes(app: FastifyInstance) {
  // Slug is locked after choice, so only the public text fields can change.
  app.patch("/wholesaler/store", { preHandler: [authenticate, requireRole("wholesaler")] }, async (req) => {
    const body = storeBody.parse(req.body);
    await pool.query(
      `UPDATE wholesaler_profiles SET city = CASE WHEN $2::boolean THEN $3 ELSE city END,
                                      about = CASE WHEN $4::boolean THEN $5 ELSE about END WHERE user_id = $1`,
      [auth(req).userId, body.city !== undefined, body.city ?? null, body.about !== undefined, body.about ?? null],
    );
    return { ok: true };
  });
}
