import { addDays, addMonths, monthStart } from "../../shared/time/lagos.js";

export const RANGES = ["7d", "30d", "6m", "12m"] as const;
export type Range = (typeof RANGES)[number];
export type Grain = "day" | "month";

export type Window = { grain: Grain; from: string; to: string };

// The window a range covers, ending today (Lagos) and including today, plus the window of the same length right before it
// so the screen can compare. Month windows are whole calendar months, ending with the current (part) month.
export function windowFor(range: Range, today: string): { current: Window; previous: Window } {
  if (range === "7d" || range === "30d") {
    const n = range === "7d" ? 7 : 30;
    const from = addDays(today, -(n - 1));
    return { current: { grain: "day", from, to: today }, previous: { grain: "day", from: addDays(from, -n), to: addDays(from, -1) } };
  }
  const n = range === "6m" ? 6 : 12;
  const from = addMonths(today, -(n - 1));
  const prevFrom = addMonths(from, -n);
  return { current: { grain: "month", from, to: monthStart(today) }, previous: { grain: "month", from: prevFrom, to: addMonths(from, -1) } };
}

export type Point = Record<string, number | string>;
const SKIP = new Set(["period"]);

// Adds up every numeric metric across a series.
export function totals(points: Point[]): Record<string, number> {
  const out: Record<string, number> = {};
  for (const p of points) for (const [k, v] of Object.entries(p)) if (!SKIP.has(k)) out[k] = (out[k] ?? 0) + Number(v);
  return out;
}

// change is null when there was nothing before to compare with, so the screen shows "new" instead of an infinite percentage.
export function compare(current: Record<string, number>, previous: Record<string, number>) {
  const out: Record<string, { current: number; previous: number; change: number | null }> = {};
  for (const k of new Set([...Object.keys(current), ...Object.keys(previous)])) {
    const c = current[k] ?? 0;
    const p = previous[k] ?? 0;
    out[k] = { current: c, previous: p, change: p === 0 ? null : Math.round(((c - p) / p) * 1000) / 10 };
  }
  return out;
}

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

// Postgres sends snake_case metric names, the API speaks camelCase.
export function camelPoint(p: Point): Point {
  return Object.fromEntries(Object.entries(p).map(([k, v]) => [camel(k), v]));
}

// What a wholesaler is allowed to see. Platform fees and the platform's own revenue lines never go to a seller.
export const WHOLESALER_METRICS = ["drugsUploaded", "orders", "salesKobo", "accruedKobo", "withdrawnKobo"] as const;

export function pick(p: Point, keys: readonly string[]): Point {
  return Object.fromEntries(Object.entries(p).filter(([k]) => k === "period" || keys.includes(k)));
}
