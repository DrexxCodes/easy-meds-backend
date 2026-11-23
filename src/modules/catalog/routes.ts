import type { FastifyInstance } from "fastify";
import { uuidParam } from "../../shared/validation/parse.js";
import { listCategories } from "../categories/repo.js";
import { pool } from "../../shared/db/pool.js";
import { listQuery, slugParam } from "./schema.js";
import { getProduct, getStore, searchProducts } from "./service.js";

export async function catalogRoutes(app: FastifyInstance) {
  app.get("/categories", async () => ({ items: await listCategories(pool) }));

  app.get("/products", async (req) => searchProducts(listQuery.parse(req.query)));

  app.get("/products/:id", async (req) => getProduct(uuidParam.parse(req.params).id));

  app.get("/stores/:slug", async (req) => getStore(slugParam.parse(req.params).slug));

  // The API resolves the slug itself, so every store query is scoped server-side.
  app.get("/stores/:slug/products", async (req) => {
    const { slug } = slugParam.parse(req.params);
    await getStore(slug);
    return searchProducts(listQuery.parse(req.query), slug);
  });
}
