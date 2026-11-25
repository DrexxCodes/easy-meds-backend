import { BANK_LIST_TTL_MS } from "../../config/constants.js";
import { AppError } from "../errors/app-error.js";
import { call } from "./client.js";
import { PaystackRejectedError, PaystackUnreachableError } from "./errors.js";

export type Bank = { code: string; name: string };

export type TransferOutcome = {
  status: "success" | "failed" | "reversed" | "pending" | "not_found";
  transferCode?: string;
  reason?: string;
};

type Body = { status?: boolean; message?: string; data?: unknown; meta?: { next?: string | null } } | null;
type Reply = { ok: boolean; httpStatus: number; body: Body };

// Money calls use this instead of `call` directly. A 5xx, a 429, a timeout or a network error is "unreachable":
// the request may or may not have been processed. Any other refusal is "rejected": nothing happened.
async function money(path: string, init: RequestInit = {}): Promise<Reply> {
  let r: Awaited<ReturnType<typeof call>>;
  try {
    r = await call(path, init);
  } catch (err) {
    if (err instanceof AppError) throw err; // not configured
    throw new PaystackUnreachableError(err instanceof Error ? err.message : "network error");
  }
  if (r.httpStatus >= 500 || r.httpStatus === 429) throw new PaystackUnreachableError(`Paystack answered ${r.httpStatus}`);
  return r;
}

const rejected = (r: Reply, fallback: string) => new PaystackRejectedError(r.body?.message ?? fallback, r.httpStatus);

// ---- Banks -------------------------------------------------------------------------------------------------------

let cache: { at: number; banks: Bank[] } | null = null;

// Nigerian banks that can receive a transfer, sorted by name. Kept in memory for BANK_LIST_TTL_MS.
export async function listBanks(): Promise<Bank[]> {
  if (cache && Date.now() - cache.at < BANK_LIST_TTL_MS) return cache.banks;

  const seen = new Map<string, Bank>();
  for (let page = 1; page <= 10; page++) {
    const r = await money(`/bank?country=nigeria&currency=NGN&perPage=100&page=${page}`);
    if (!r.ok || !Array.isArray(r.body?.data)) throw new AppError(502, "banks_unavailable", "Could not load the bank list. Please try again.");
    const rows = r.body.data as { name?: string; code?: string; active?: boolean; type?: string; is_deleted?: boolean }[];
    for (const b of rows) {
      if (!b.code || !b.name || b.active === false || b.is_deleted === true) continue;
      if (b.type && b.type !== "nuban") continue; // account-number banks only
      if (!seen.has(b.code)) seen.set(b.code, { code: b.code, name: b.name });
    }
    if (rows.length < 100) break;
  }
  const banks = [...seen.values()].sort((a, b) => a.name.localeCompare(b.name));
  if (banks.length > 0) cache = { at: Date.now(), banks };
  return banks;
}

// For tests, and so a fresh list can be forced.
export function clearBankCache() {
  cache = null;
}

// ---- Accounts ----------------------------------------------------------------------------------------------------

// Asks the bank, through Paystack, who owns the account. The answer is what we store and pay, never the browser's.
export async function resolveAccount(bankCode: string, accountNumber: string): Promise<{ accountName: string }> {
  let r: Reply;
  try {
    r = await money(`/bank/resolve?account_number=${encodeURIComponent(accountNumber)}&bank_code=${encodeURIComponent(bankCode)}`);
  } catch (err) {
    if (err instanceof PaystackUnreachableError) throw new AppError(502, "paystack_unavailable", "Could not check the account right now. Please try again.");
    throw err;
  }
  const name = (r.body?.data as { account_name?: string } | undefined)?.account_name;
  if (!r.ok || !name) throw new AppError(422, "account_not_resolved", "We could not find that account. Check the bank and the account number.");
  return { accountName: name };
}

export async function createRecipient(p: { name: string; accountNumber: string; bankCode: string }): Promise<{ recipientCode: string }> {
  let r: Reply;
  try {
    r = await money("/transferrecipient", {
      method: "POST",
      body: JSON.stringify({ type: "nuban", name: p.name, account_number: p.accountNumber, bank_code: p.bankCode, currency: "NGN" }),
    });
  } catch (err) {
    if (err instanceof PaystackUnreachableError) throw new AppError(502, "paystack_unavailable", "Could not save the account right now. Please try again.");
    throw err;
  }
  const code = (r.body?.data as { recipient_code?: string } | undefined)?.recipient_code;
  if (!r.ok || !code) throw new AppError(422, "recipient_rejected", r.body?.message ?? "Paystack would not accept that account.");
  return { recipientCode: code };
}

// ---- Transfers ---------------------------------------------------------------------------------------------------

// Starts a payout from the platform's Paystack balance. Throws PaystackRejectedError when Paystack refuses (for
// example the balance is too low) and PaystackUnreachableError when the outcome is unknown. Never decides the final
// result: a webhook or the reconcile job confirms it through verifyTransfer.
export async function initiateTransfer(p: { amountKobo: number; recipientCode: string; reference: string; reason: string }) {
  const r = await money("/transfer", {
    method: "POST",
    body: JSON.stringify({ source: "balance", amount: p.amountKobo, recipient: p.recipientCode, reference: p.reference, reason: p.reason, currency: "NGN" }),
  });
  const d = r.body?.data as { status?: string; transfer_code?: string } | undefined;
  if (!r.ok || !d?.transfer_code) throw rejected(r, "Paystack would not start the transfer");
  const status = d.status === "success" ? "success" : d.status === "otp" ? "otp" : "pending";
  return { status, transferCode: d.transfer_code } as { status: "success" | "otp" | "pending"; transferCode: string };
}

// The source of truth for a transfer. A webhook only triggers this call, it never decides the outcome itself.
export async function verifyTransfer(reference: string): Promise<TransferOutcome> {
  const r = await money(`/transfer/verify/${encodeURIComponent(reference)}`);
  if (r.httpStatus === 404) return { status: "not_found" };
  const d = r.body?.data as { status?: string; transfer_code?: string; reason?: string; failures?: unknown } | undefined;
  if (!r.ok || !d) throw new PaystackUnreachableError(`Could not verify the transfer (${r.httpStatus})`);
  const status = d.status === "success" ? "success" : d.status === "failed" ? "failed" : d.status === "reversed" ? "reversed" : "pending";
  return { status, transferCode: d.transfer_code, reason: status === "failed" || status === "reversed" ? d.reason ?? status : undefined };
}
