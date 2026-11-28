import { addDays, lagosDate, lagosHour, monthStart } from "../shared/time/lagos.js";

// The nightly check that the counters kept by triggers still match the source tables. It looks back to the start of the
// current month or yesterday, whichever is earlier, so a month-end gap and a late payment are both covered.
export function reconcileWindow(today: string): { from: string; to: string } {
  const yesterday = addDays(today, -1);
  const first = monthStart(today);
  return { from: first < yesterday ? first : yesterday, to: today };
}

// Due once per Lagos day, after 02:00, and not again until the next day.
export function isDue(now: Date, lastRunDay: string | null): boolean {
  return lagosHour(now) >= 2 && lagosDate(now) !== lastRunDay;
}
