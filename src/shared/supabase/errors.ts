import { AppError } from "../errors/app-error.js";

type PgErrorLike = { message: string; code?: string; details?: string | null; hint?: string | null };

// What a failed Supabase database call becomes. Keeps the Postgres code so callers can tell
// a unique violation (23505) or an error raised by one of our SQL functions (P0001) from a real fault.
export class DbError extends Error {
  readonly code: string | undefined;
  readonly details: string | undefined;
  constructor(e: PgErrorLike) {
    super(e.message);
    this.code = e.code;
    this.details = e.details ?? undefined;
  }
}

// Unwraps { data, error } from supabase-js and throws on error.
export function unwrap<T>(res: { data: T; error: PgErrorLike | null }): T {
  if (res.error) throw new DbError(res.error);
  return res.data;
}

// A list query. PostgREST never returns null data without an error, but the types allow it.
export function unwrapRows<T>(res: { data: T[] | null; error: PgErrorLike | null }): T[] {
  return unwrap(res) ?? [];
}

// A query that must find exactly one row (.single()). Throws if it did not.
export function unwrapOne<T>(res: { data: T | null; error: PgErrorLike | null }): T {
  const row = unwrap(res);
  if (row === null) throw new DbError({ message: "Expected one row, found none" });
  return row;
}

export const isUniqueViolation = (err: unknown): err is DbError => err instanceof DbError && err.code === "23505";

// The constraint a unique violation names, for example "users_email_key".
export function violatedConstraint(err: unknown): string | undefined {
  return err instanceof DbError ? /unique constraint "([^"]+)"/.exec(err.message)?.[1] : undefined;
}

// Our SQL functions raise P0001 with a machine code as the message, for example "already_in_review".
export function appCode(err: unknown): string | undefined {
  return err instanceof DbError && err.code === "P0001" ? err.message : undefined;
}

// JSON a SQL function attached as DETAIL, or undefined.
export function appDetail<T = Record<string, unknown>>(err: unknown): T | undefined {
  if (!(err instanceof DbError) || err.code !== "P0001" || !err.details) return undefined;
  try {
    return JSON.parse(err.details) as T;
  } catch {
    return undefined;
  }
}

// Turns a known SQL error code into the AppError the API should answer with. Anything else is rethrown untouched.
export function mapAppCode(err: unknown, map: Record<string, (err: unknown) => AppError>): never {
  const code = appCode(err);
  const make = code ? map[code] : undefined;
  throw make ? make(err) : err;
}

export const toIso = (v: string | Date): string => new Date(v).toISOString();

// Wraps user text for a LIKE or ILIKE pattern so % and _ match themselves.
export const likeEscape = (s: string) => s.replace(/[\\%_]/g, "\\$&");
