import { lagosDate } from "../../shared/time/lagos.js";
import { walletSummary } from "../wallet/service.js";
import { PLATFORM, series } from "./repo.js";
import { camelPoint, compare, pick, totals, windowFor, WHOLESALER_METRICS, type Point, type Range } from "./ranges.js";

async function build(scope: string, range: Range, allow: readonly string[] | null) {
  const { current, previous } = windowFor(range, lagosDate(new Date()));
  const [cur, prev] = await Promise.all([
    series(scope, current.grain, current.from, current.to),
    series(scope, previous.grain, previous.from, previous.to),
  ]);
  const shape = (rows: Point[]) => rows.map(camelPoint).map((p) => (allow ? pick(p, allow) : p));
  const points = shape(cur);
  const t = totals(points);
  return {
    range,
    grain: current.grain,
    from: current.from,
    to: current.to,
    points,
    totals: t,
    comparison: { from: previous.from, to: previous.to, metrics: compare(t, totals(shape(prev))) },
  };
}

// The scope is always the signed-in wholesaler's own id, never taken from the request, so one seller cannot read another's numbers.
// "Waiting to mature" is a live balance, not a day count, so it comes from the wallet and is added beside the series.
export async function wholesalerAnalytics(wholesalerId: string, range: Range) {
  const [data, wallet] = await Promise.all([build(wholesalerId, range, WHOLESALER_METRICS), walletSummary(wholesalerId)]);
  return { ...data, wallet: { pendingKobo: wallet.pendingKobo, availableKobo: wallet.availableKobo, withdrawingKobo: wallet.withdrawingKobo } };
}

export const platformAnalytics = (range: Range) => build(PLATFORM, range, null);
