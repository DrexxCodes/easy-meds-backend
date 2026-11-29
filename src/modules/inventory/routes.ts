import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { inventoryExportQuery, inventoryQuery, pricesBody, stockBody } from "./schema.js";
import { changePrices, changeStock, inventoryExport, inventoryItem, inventoryPage } from "./service.js";

export async function inventoryRoutes(app: FastifyInstance) {
  const read = { preHandler: [authenticate, requireRole("wholesaler")] };
  // Changing stock or prices needs a verified wholesaler, like every other write to the catalog.
  const write = { preHandler: [authenticate, requireRole("wholesaler"), requireVerified] };

  // The seller's drugs with stock, prices and sales, a page at a time, plus the totals of everything the filters match.
  app.get("/wholesaler/inventory", read, async (req) => {
    const { page, pageSize, ...filter } = inventoryQuery.parse(req.query);
    return inventoryPage(auth(req).userId, filter, page, pageSize);
  });

  // The same filters in one response (up to 1000 drugs) for the PDF.
  app.get("/wholesaler/inventory/export", read, async (req) => inventoryExport(auth(req).userId, inventoryExportQuery.parse(req.query)));

  // One drug with both audit trails, for the drawer.
  app.get("/wholesaler/inventory/:id", read, async (req) => inventoryItem(auth(req).userId, uuidParam.parse(req.params).id));

  app.post("/wholesaler/inventory/:id/stock", write, async (req) =>
    changeStock(auth(req).userId, uuidParam.parse(req.params).id, stockBody.parse(req.body)),
  );

  app.post("/wholesaler/inventory/:id/prices", write, async (req) =>
    changePrices(auth(req).userId, uuidParam.parse(req.params).id, pricesBody.parse(req.body)),
  );
}
