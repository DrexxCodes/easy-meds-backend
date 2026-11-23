import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { createProductBody, ownListQuery, updateProductBody, uploadBody } from "./schema.js";
import { archiveProduct, createProduct, getOwn, imageUploadUrl, myProducts, updateProduct } from "./service.js";

export async function productRoutes(app: FastifyInstance) {
  const read = { preHandler: [authenticate, requireRole("wholesaler")] };
  // Writing needs a verified wholesaler. Reading your own list works while pending so the dashboard loads.
  const write = { preHandler: [authenticate, requireRole("wholesaler"), requireVerified] };

  app.get("/wholesaler/products", read, async (req) => {
    const { page, pageSize, ...filter } = ownListQuery.parse(req.query);
    return myProducts(auth(req).userId, filter, page, pageSize);
  });

  app.get("/wholesaler/products/:id", read, async (req) => getOwn(auth(req).userId, uuidParam.parse(req.params).id));

  app.post("/products", write, async (req, reply) => {
    const id = await createProduct(auth(req).userId, createProductBody.parse(req.body));
    return reply.status(201).send({ id });
  });

  app.patch("/products/:id", write, async (req) => {
    await updateProduct(auth(req).userId, uuidParam.parse(req.params).id, updateProductBody.parse(req.body));
    return { ok: true };
  });

  app.delete("/products/:id", write, async (req) => {
    await archiveProduct(auth(req).userId, uuidParam.parse(req.params).id);
    return { ok: true };
  });

  app.post("/uploads/product-image", write, async (req) => {
    const { contentType, size } = uploadBody.parse(req.body);
    return imageUploadUrl(auth(req).userId, contentType, size);
  });
}
