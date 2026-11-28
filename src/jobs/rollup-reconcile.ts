import type { FastifyBaseLogger } from "fastify";
import { reconcile } from "../modules/analytics/repo.js";
import { lagosDate } from "../shared/time/lagos.js";
import { isDue, reconcileWindow } from "./rollup-window.js";
import { every } from "./runner.js";

export function startRollupReconcileJob(log: FastifyBaseLogger): () => void {
  let lastRunDay: string | null = null;
  return every("rollup-reconcile", 10 * 60_000, async () => {
    const now = new Date();
    if (!isDue(now, lastRunDay)) return;
    const { from, to } = reconcileWindow(lagosDate(now));
    const fixed = await reconcile(from, to);
    lastRunDay = lagosDate(now);
    // Anything other than zero means a trigger and the source disagreed. Worth a look, but the numbers are already repaired.
    if (fixed.daily + fixed.monthly + fixed.yearly > 0) log.warn({ fixed, from, to }, "analytics drift repaired");
    else log.info({ from, to }, "analytics reconciled, no drift");
  }, log);
}
