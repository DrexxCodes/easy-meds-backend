import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { Grain, Point } from "./ranges.js";

export const PLATFORM = "platform";

export async function series(scope: string, grain: Grain, from: string, to: string): Promise<Point[]> {
  return (unwrap(await supabase.rpc("analytics_series", { p_scope: scope, p_grain: grain, p_from: from, p_to: to })) ?? []) as Point[];
}

export async function reconcile(from: string, to: string): Promise<{ daily: number; monthly: number; yearly: number }> {
  return unwrap(await supabase.rpc("analytics_reconcile", { p_from: from, p_to: to })) as { daily: number; monthly: number; yearly: number };
}
