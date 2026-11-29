// What the SQL functions inventory_list and inventory_detail return (see 20261204000001_inventory.sql).

export type InventoryItemRaw = {
  id: string;
  name: string;
  genericName: string | null;
  packDescription: string | null;
  status: "draft" | "active";
  hiddenByAdmin: boolean;
  category: string | null;
  imageKey: string | null;
  stock: number;
  priceKobo: number;
  costKobo: number | null;
  expiryDate: string;
  soldUnits: number;
  revenueKobo: number;
  costOfSalesKobo: number;
  profitKobo: number;
  // Profit over cost, in basis points (6842 is 68.42%). null when no sale has a known cost.
  gainBps: number | null;
  uncostedRevenueKobo: number;
};

export type InventoryTotals = {
  products: number;
  units: number;
  stockCostKobo: number;
  stockRetailKobo: number;
  potentialProfitKobo: number;
  soldUnits: number;
  revenueKobo: number;
  costOfSalesKobo: number;
  profitKobo: number;
  gainBps: number | null;
  uncostedRevenueKobo: number;
  missingCost: number;
  health: { inStock: number; low: number; out: number; expiringSoon: number; expired: number };
};

export type InventoryListRaw = { total: number; totals: InventoryTotals; items: InventoryItemRaw[] };

export type StockMovementRaw = {
  id: number;
  kind: "opening" | "restock" | "writeoff" | "set" | "sale" | "order_release";
  delta: number;
  before: number;
  after: number;
  note: string | null;
  at: string;
};

export type PriceChangeRaw = { id: number; kind: "price" | "cost"; old: number | null; new: number; note: string | null; at: string };

export type InventoryDetailRaw = Omit<InventoryItemRaw, "soldUnits" | "revenueKobo" | "costOfSalesKobo" | "profitKobo" | "gainBps" | "uncostedRevenueKobo"> & {
  sales: { units: number; revenueKobo: number; costOfSalesKobo: number; profitKobo: number; uncostedRevenueKobo: number };
  stockTotal: number;
  stockMovements: StockMovementRaw[];
  priceTotal: number;
  priceChanges: PriceChangeRaw[];
};
