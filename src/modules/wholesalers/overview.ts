import { z } from "zod";
import { assetUrl } from "../../shared/storage/product-images.js";
import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";

export const RANGES = { "7d": 7, "30d": 30, "90d": 90, "1y": 365 } as const;
export const overviewQuery = z.object({ range: z.enum(["7d", "30d", "90d", "1y"]).default("30d") });

export type Overview = {
  range: keyof typeof RANGES;
  products: { total: number; active: number; draft: number; outOfStock: number; lowStock: number; expiringSoon: number };
  orders: { toDispatch: number; dispatched: number; delivered: number };
  sales: {
    allTimeKobo: number;
    periodKobo: number;
    periodOrders: number;
    previousKobo: number;
    series: { day: string; salesKobo: number; orders: number }[];
  };
  topProducts: { productId: string; name: string; units: number; revenueKobo: number; imageUrl: string | null }[];
};

type Raw = Omit<Overview, "range" | "topProducts"> & {
  topProducts: { productId: string; name: string; units: number; revenueKobo: number; imageKey: string | null }[];
};

// One SQL function does all the counting (see wholesaler_overview in the Phase 6 migration). This only names the
// range and turns image keys into URLs.
export async function wholesalerOverview(wholesalerId: string, range: keyof typeof RANGES): Promise<Overview> {
  const raw = unwrap(await supabase.rpc("wholesaler_overview", { p_wholesaler: wholesalerId, p_days: RANGES[range] })) as Raw;
  return {
    range,
    products: raw.products,
    orders: raw.orders,
    sales: raw.sales,
    topProducts: raw.topProducts.map(({ imageKey, ...p }) => ({ ...p, imageUrl: imageKey ? assetUrl(imageKey) : null })),
  };
}
