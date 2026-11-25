// Timestamps are UTC in the database. Reporting days and months use Africa/Lagos (UTC+1, no DST).
const fmt = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Lagos", year: "numeric", month: "2-digit", day: "2-digit" });

export function lagosDate(d: Date): string {
  return fmt.format(d); // YYYY-MM-DD
}

// "2026-11" for the Lagos month that contains d.
export function lagosMonth(d: Date): string {
  return lagosDate(d).slice(0, 7);
}

// First day of the month and first day of the next month, as YYYY-MM-DD, for a half-open range query on a date column.
export function monthBounds(month: string): { start: string; end: string } {
  const [y, m] = month.split("-").map(Number) as [number, number];
  const next = m === 12 ? `${y + 1}-01` : `${y}-${String(m + 1).padStart(2, "0")}`;
  return { start: `${month}-01`, end: `${next}-01` };
}
