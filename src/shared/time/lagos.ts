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

// ---- Pure calendar helpers on YYYY-MM-DD strings. Lagos has no daylight saving, so a day is always a day. ----

const DAY_MS = 86_400_000;
const parse = (d: string) => Date.UTC(Number(d.slice(0, 4)), Number(d.slice(5, 7)) - 1, Number(d.slice(8, 10)));
const fromMs = (ms: number) => new Date(ms).toISOString().slice(0, 10);

export function addDays(day: string, n: number): string {
  return fromMs(parse(day) + n * DAY_MS);
}

export function monthStart(day: string): string {
  return `${day.slice(0, 7)}-01`;
}

// First day of the month n months after (or before, if negative) the month that contains `day`.
export function addMonths(day: string, n: number): string {
  const y = Number(day.slice(0, 4));
  const m = Number(day.slice(5, 7)) - 1 + n;
  const yy = y + Math.floor(m / 12);
  const mm = ((m % 12) + 12) % 12;
  return `${yy}-${String(mm + 1).padStart(2, "0")}-01`;
}

export function daysBetween(from: string, to: string): number {
  return Math.round((parse(to) - parse(from)) / DAY_MS);
}

// The hour (0-23) in Lagos for an instant.
export function lagosHour(d: Date): number {
  return Number(new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Lagos", hour: "2-digit", hour12: false }).format(d)) % 24;
}
