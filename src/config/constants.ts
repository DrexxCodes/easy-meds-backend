export const ACCESS_COOKIE = "em_at";
export const REFRESH_COOKIE = "em_rt";
// How long the browser keeps the refresh cookie. Supabase decides when the session itself ends.
export const REFRESH_COOKIE_DAYS = 30;
export const DEFAULT_PAGE_SIZE = 25;
export const MAX_PAGE_SIZE = 100;

// Slugs nobody may claim, merged with the admin-editable list in settings.
export const BASE_RESERVED_SLUGS = ["www", "api", "admin", "app", "mail", "stores", "easymeds"];

// Settlement (Phase 4)
// Smallest transfer worth sending, after the withdrawal fee. Paystack also has its own minimum.
export const MIN_WITHDRAWAL_NET_KOBO = 10_000;
export const MAX_SAVED_BANK_ACCOUNTS = 5;
// Paystack's bank list changes rarely, so it is kept in memory.
export const BANK_LIST_TTL_MS = 12 * 60 * 60_000;
// The reconcile job leaves a transfer alone this long, to give the webhook the first go.
export const TRANSFER_RECONCILE_AFTER_MS = 2 * 60_000;
// A transfer Paystack has never heard of is given up on (and the money returned) after this long.
export const TRANSFER_NOT_FOUND_GRACE_MS = 10 * 60_000;
