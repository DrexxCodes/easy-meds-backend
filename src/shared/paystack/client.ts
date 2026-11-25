import { env } from "../../config/env.js";
import { AppError } from "../errors/app-error.js";

export type PaystackOutcome = {
  status: "success" | "failed" | "abandoned" | "pending" | "not_found";
  amountKobo?: number;
  currency?: string;
  paidAt?: string;
};

export function assertPaystackConfigured(): void {
  secret();
}

function secret(): string {
  if (!env.PAYSTACK_SECRET_KEY) throw new AppError(503, "payments_not_configured", "Payments are not available yet");
  return env.PAYSTACK_SECRET_KEY;
}

export async function call(path: string, init: RequestInit = {}) {
  const res = await fetch(`${env.PAYSTACK_BASE_URL}${path}`, {
    ...init,
    headers: { authorization: `Bearer ${secret()}`, "content-type": "application/json" },
    signal: AbortSignal.timeout(15_000),
  });
  const body = (await res.json().catch(() => null)) as { status?: boolean; message?: string; data?: Record<string, unknown> } | null;
  return { ok: res.ok && body?.status === true, httpStatus: res.status, body };
}

export async function initializeTransaction(p: { email: string; amountKobo: number; ref: string; callbackUrl: string; metadata: Record<string, unknown> }) {
  const r = await call("/transaction/initialize", {
    method: "POST",
    body: JSON.stringify({ email: p.email, amount: p.amountKobo, reference: p.ref, callback_url: p.callbackUrl, currency: "NGN", metadata: p.metadata }),
  });
  const data = r.body?.data as { access_code?: string; authorization_url?: string } | undefined;
  if (!r.ok || !data?.access_code || !data.authorization_url) {
    throw new AppError(502, "paystack_unavailable", "Could not start the payment. Please try again.");
  }
  return { accessCode: data.access_code, authorizationUrl: data.authorization_url };
}

// Always the source of truth: a webhook or callback only triggers this call, it never decides the outcome itself.
export async function verifyTransaction(ref: string): Promise<PaystackOutcome> {
  const r = await call(`/transaction/verify/${encodeURIComponent(ref)}`);
  if (r.httpStatus === 404) return { status: "not_found" };
  if (!r.ok || !r.body?.data) throw new AppError(502, "paystack_unavailable", "Could not confirm the payment yet");
  const d = r.body.data as { status?: string; amount?: number; currency?: string; paid_at?: string };
  const status =
    d.status === "success" ? "success" : d.status === "failed" || d.status === "reversed" ? "failed" : d.status === "abandoned" ? "abandoned" : "pending";
  return { status, amountKobo: d.amount, currency: d.currency, paidAt: d.paid_at };
}
