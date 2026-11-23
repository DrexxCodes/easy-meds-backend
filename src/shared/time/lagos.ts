// Timestamps are UTC in the database. Reporting days and months use Africa/Lagos (UTC+1, no DST).
const fmt = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Lagos", year: "numeric", month: "2-digit", day: "2-digit" });

export function lagosDate(d: Date): string {
  return fmt.format(d); // YYYY-MM-DD
}
