import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { NIGERIAN_STATES } from "../../config/nigeria.js";
import { badRequest } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireRole } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";
import { IMAGE_TYPES, MAX_IMAGE_BYTES, presignStoreImage, STORE_IMAGE_KINDS, storeKeyPrefix, type StoreImageKind } from "../../shared/storage/product-images.js";
import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import { chooseOperatingAs, OPERATING_AS } from "./account-type.js";
import { overviewQuery, wholesalerOverview } from "./overview.js";

// state, city and address are required when given (a store always has a place). logoKey and coverKey are storage keys from POST /uploads/store-image. null removes the photo, which brings back the
// generated logo and the default cover.
const storeBody = z.object({
  state: z.enum(NIGERIAN_STATES, "Choose your state").optional(),
  city: plainText(60, 2).optional(),
  address: plainText(200, 5).optional(),
  about: plainText(600).nullable().optional(),
  logoKey: z.string().max(300).nullable().optional(),
  coverKey: z.string().max(300).nullable().optional(),
});

const uploadBody = z.object({
  kind: z.enum(STORE_IMAGE_KINDS),
  contentType: z.enum(IMAGE_TYPES),
  size: z.number().int().min(1).max(MAX_IMAGE_BYTES),
});

// A key is accepted only if it sits in this wholesaler's own folder and was issued for this kind of image.
function checkKey(userId: string, kind: StoreImageKind, key: string) {
  if (!key.startsWith(storeKeyPrefix(userId, kind)) || key.includes("..")) throw badRequest("Invalid image", "bad_image_key");
}

export async function wholesalerRoutes(app: FastifyInstance) {
  const seller = { preHandler: [authenticate, requireRole("wholesaler")] };

  // Slug is locked after choice, so only the public fields can change. A field left out stays as it is.
  // Branding works while the account is still pending, so a wholesaler can set the store up before approval.
  app.patch("/wholesaler/store", seller, async (req) => {
    const { userId } = auth(req);
    const body = storeBody.parse(req.body);
    const changes: { state?: string; city?: string; address?: string; about?: string | null; logo_key?: string | null; cover_key?: string | null } = {};
    if (body.state !== undefined) changes.state = body.state;
    if (body.city !== undefined) changes.city = body.city;
    if (body.address !== undefined) changes.address = body.address;
    if (body.about !== undefined) changes.about = body.about;
    if (body.logoKey !== undefined) {
      if (body.logoKey) checkKey(userId, "logo", body.logoKey);
      changes.logo_key = body.logoKey;
    }
    if (body.coverKey !== undefined) {
      if (body.coverKey) checkKey(userId, "cover", body.coverKey);
      changes.cover_key = body.coverKey;
    }
    if (Object.keys(changes).length) {
      unwrap(await supabase.from("wholesaler_profiles").update(changes).eq("user_id", userId));
    }
    return { ok: true };
  });

  // Individual or business. Asked once on the account page, and it decides which licence the seller uploads.
  app.patch("/wholesaler/account-type", seller, async (req) => {
    const { operatingAs } = z.object({ operatingAs: z.enum(OPERATING_AS) }).parse(req.body);
    await chooseOperatingAs(auth(req).userId, operatingAs);
    return { ok: true };
  });

  app.post("/uploads/store-image", seller, async (req) => {
    const { kind, contentType } = uploadBody.parse(req.body);
    return presignStoreImage(auth(req).userId, kind, contentType);
  });

  app.get("/wholesaler/overview", seller, async (req) => wholesalerOverview(auth(req).userId, overviewQuery.parse(req.query).range));
}
