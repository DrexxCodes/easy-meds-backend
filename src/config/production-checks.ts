// Settings that are fine on a laptop and dangerous live. The server refuses to start in production when any is wrong,
// so a missing key shows up at deploy time instead of at the first customer payment.
type Env = { NODE_ENV: string; PAYSTACK_SECRET_KEY?: string | undefined; WEB_ORIGIN: string; COOKIE_DOMAIN?: string | undefined; PAYSTACK_BASE_URL: string; RUN_JOBS: boolean };

export function productionProblems(e: Env): string[] {
  if (e.NODE_ENV !== "production") return [];
  const out: string[] = [];
  if (!e.PAYSTACK_SECRET_KEY) out.push("PAYSTACK_SECRET_KEY is not set, so payments and payouts cannot work");
  else if (e.PAYSTACK_SECRET_KEY.startsWith("sk_test_")) out.push("PAYSTACK_SECRET_KEY is a test key");
  if (!e.WEB_ORIGIN.startsWith("https://")) out.push("WEB_ORIGIN must be an https address");
  if (/localhost|127\.0\.0\.1/.test(e.WEB_ORIGIN)) out.push("WEB_ORIGIN points at localhost");
  if (!e.COOKIE_DOMAIN) out.push("COOKIE_DOMAIN is not set, so sign-in cookies will not be shared between the app and the API");
  if (e.PAYSTACK_BASE_URL !== "https://api.paystack.co") out.push("PAYSTACK_BASE_URL is not the live Paystack address (is the fake Paystack still configured?)");
  return out;
}
