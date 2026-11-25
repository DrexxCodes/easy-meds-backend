import { MIN_WITHDRAWAL_NET_KOBO, TRANSFER_NOT_FOUND_GRACE_MS, TRANSFER_RECONCILE_AFTER_MS } from "../../config/constants.js";
import { AppError, conflict, forbidden, notFound } from "../../shared/errors/app-error.js";
import { assertPaystackConfigured } from "../../shared/paystack/client.js";
import { PaystackRejectedError, PaystackUnreachableError } from "../../shared/paystack/errors.js";
import { initiateTransfer, verifyTransfer } from "../../shared/paystack/transfers.js";
import { isTransferRef, newTransferRef } from "../../shared/refs/transfer-ref.js";
import { appDetail, isUniqueViolation, mapAppCode, toIso, violatedConstraint } from "../../shared/supabase/errors.js";
import { writeAudit } from "../admin/audit.repo.js";
import { ensureRecipient } from "../bank-accounts/service.js";
import { applyOutcomeAtomic, claimedEntries, createAtomic, findAdmin, findById, findByReference, findOwned, listForAdmin, listForWholesaler, listOpenBefore } from "./repo.js";
import type { WithdrawBody } from "./schema.js";
import type { AdminWithdrawalRow, Log, OutcomeStatus, WithdrawalRow, WithdrawalStatus } from "./types.js";

const OPEN: WithdrawalStatus[] = ["pending", "processing"];
const isOpen = (s: WithdrawalStatus) => OPEN.includes(s);
const iso = (v: string | null) => (v ? toIso(v) : null);

const UNAVAILABLE = "Withdrawals are temporarily unavailable. Nothing was taken from your wallet. Please try again later.";

// ---- DTOs --------------------------------------------------------------------------------------------------------

export const toDto = (w: WithdrawalRow) => ({
  id: w.id,
  day: w.lagos_day,
  status: w.status,
  grossKobo: Number(w.gross_kobo),
  feeKobo: Number(w.fee_kobo),
  netKobo: Number(w.net_kobo),
  bankName: w.bank_name,
  accountLast4: w.account_number.slice(-4),
  accountName: w.account_name,
  reference: w.reference,
  failureReason: w.failure_reason,
  createdAt: toIso(w.created_at),
  completedAt: iso(w.completed_at),
});

const toAdminDto = (w: AdminWithdrawalRow) => ({
  id: w.id,
  day: w.lagos_day,
  status: w.status,
  grossKobo: Number(w.gross_kobo),
  feeKobo: Number(w.fee_kobo),
  netKobo: Number(w.net_kobo),
  reference: w.reference,
  transferCode: w.transfer_code,
  failureReason: w.failure_reason,
  settingsVersion: w.settings_version,
  wholesaler: { id: w.wholesaler_id, businessName: w.business_name, email: w.email },
  bank: { name: w.bank_name, accountNumber: w.account_number, accountName: w.account_name },
  entryCount: w.entry_count,
  createdAt: toIso(w.created_at),
  updatedAt: toIso(w.updated_at),
  completedAt: iso(w.completed_at),
});

// ---- State changes -----------------------------------------------------------------------------------------------

// Reports an outcome to the database, which decides whether it fits the withdrawal's current state.
// A transfer that Paystack says went through, but that we had already failed and credited back, is the one case a
// human must look at: the money has left the platform account while the wholesaler's wallet shows it again.
export async function applyOutcome(
  reference: string, status: OutcomeStatus, extra: { transferCode?: string; reason?: string } = {}, log?: Log,
): Promise<WithdrawalStatus> {
  let result: WithdrawalStatus;
  try {
    result = await applyOutcomeAtomic(reference, status, extra.transferCode, extra.reason);
  } catch (err) {
    return mapAppCode(err, { not_found: () => notFound("Withdrawal not found") });
  }
  if (status === "success" && (result === "failed" || result === "reversed")) {
    log?.error({ reference, result }, "ATTENTION: Paystack reports a transfer as paid but the withdrawal was already returned to the wallet");
  }
  if (status === "failed" || status === "reversed") log?.warn({ reference, status, result, reason: extra.reason }, "withdrawal did not complete");
  return result;
}

// Asks Paystack what really happened to a transfer, then applies it. Called by the webhook, the reconcile job and
// the admin recheck. A webhook only says "look at this reference": the verify call decides.
export async function verifyAndApply(reference: string, log?: Log): Promise<WithdrawalRow | null> {
  const w = await findByReference(reference);
  if (!w) return null;

  const v = await verifyTransfer(reference);
  if (v.status === "success") {
    if (w.status !== "success") await applyOutcome(reference, "success", { transferCode: v.transferCode }, log);
  } else if (v.status === "failed" || v.status === "reversed") {
    if (isOpen(w.status) || (w.status === "success" && v.status === "reversed")) {
      await applyOutcome(reference, v.status, { transferCode: v.transferCode, reason: v.reason }, log);
    }
  } else if (v.status === "pending") {
    if (w.status === "pending") await applyOutcome(reference, "processing", { transferCode: v.transferCode }, log);
  } else if (w.status === "pending" && Date.now() - new Date(w.created_at).getTime() > TRANSFER_NOT_FOUND_GRACE_MS) {
    // Paystack has never heard of it and enough time has passed: the request never arrived. Give the money back.
    await applyOutcome(reference, "failed", { reason: "The transfer was never received by Paystack" }, log);
  }
  return findByReference(reference);
}

// ---- Wholesaler requests -----------------------------------------------------------------------------------------

async function claim(userId: string, body: WithdrawBody, reference: string): Promise<string> {
  try {
    return await createAtomic({
      wholesalerId: userId, day: body.day, bankAccountId: body.bankAccountId, reference,
      expectedGrossKobo: body.expectedGrossKobo, expectedFeeKobo: body.expectedFeeKobo, minNetKobo: MIN_WITHDRAWAL_NET_KOBO,
    });
  } catch (err) {
    if (isUniqueViolation(err) && violatedConstraint(err) === "withdrawals_one_open_idx") {
      throw conflict("A withdrawal for this day is already in progress.", "withdrawal_in_progress");
    }
    return mapAppCode(err, {
      not_found: () => notFound("Wholesaler not found"),
      withdrawals_frozen: () => forbidden("Your account cannot withdraw right now. Contact support.", "withdrawals_frozen"),
      bank_account_not_found: () => notFound("Choose one of your saved bank accounts."),
      withdrawal_in_progress: () => conflict("A withdrawal for this day is already in progress.", "withdrawal_in_progress"),
      nothing_to_withdraw: () => conflict("Nothing from this day is ready to withdraw.", "nothing_to_withdraw"),
      amount_changed: (e) => conflict("The amount for this day changed. Review it and confirm again.", "amount_changed", appDetail(e)),
      amount_too_small: () => conflict("After fees this amount is below the smallest withdrawal. Wait for more sales on this day.", "amount_too_small", { minNetKobo: MIN_WITHDRAWAL_NET_KOBO }),
      insufficient_balance: () => conflict("Your wallet balance does not cover this withdrawal. Contact support.", "insufficient_balance"),
    });
  }
}

// Whole day, one transfer. Order of events, chosen so a crash at any point loses nothing:
//  1. withdrawal_create claims the day and debits the wallet (one transaction). The withdrawal is "pending".
//  2. Paystack is asked to send the money. A clear refusal returns the money at once. A silence (timeout, 5xx) leaves
//     it "pending" and the reconcile job asks Paystack later, because the transfer may exist.
//  3. Paystack accepts: "processing". The webhook or the reconcile job then reports success, failure or reversal.
export async function requestWithdrawal(userId: string, body: WithdrawBody, log: Log) {
  assertPaystackConfigured();
  const account = await ensureRecipient(userId, body.bankAccountId);

  let reference = "";
  let id = "";
  for (let attempt = 0; attempt < 3 && !id; attempt++) {
    reference = newTransferRef();
    try {
      id = await claim(userId, body, reference);
    } catch (err) {
      // A taken reference is retried with a new one.
      if (isUniqueViolation(err) && violatedConstraint(err) === "withdrawals_reference_key") continue;
      throw err;
    }
  }
  if (!id) throw new AppError(503, "try_again", "Could not start the withdrawal. Please try again.");

  // The database only accepted the claim because these figures matched the day exactly.
  const net = body.expectedGrossKobo - body.expectedFeeKobo;

  try {
    const t = await initiateTransfer({ amountKobo: net, recipientCode: account.recipient_code as string, reference, reason: `Easy Meds payout for ${body.day}` });
    if (t.status === "otp") {
      await applyOutcome(reference, "failed", { transferCode: t.transferCode, reason: "Paystack asked for an OTP: turn OTP off for transfers in the Paystack dashboard" }, log);
      log.error({ reference }, "ATTENTION: Paystack transfers need OTP confirmation. Disable it in the dashboard (Settings, Preferences)");
      throw new AppError(502, "withdrawals_unavailable", UNAVAILABLE);
    }
    await applyOutcome(reference, t.status === "success" ? "success" : "processing", { transferCode: t.transferCode }, log);
  } catch (err) {
    if (err instanceof PaystackRejectedError) {
      await applyOutcome(reference, "failed", { reason: err.message }, log);
      // Most often the platform's Paystack balance is too low. The finance team needs to hear about it.
      log.error({ reference, reason: err.message, httpStatus: err.httpStatus }, "ATTENTION: Paystack refused a transfer");
      throw new AppError(502, "withdrawals_unavailable", UNAVAILABLE);
    }
    if (!(err instanceof PaystackUnreachableError)) throw err;
    log.warn({ reference }, "Paystack did not answer the transfer request, the reconcile job will check it");
  }

  const w = await findById(id);
  return { withdrawal: toDto(w as WithdrawalRow) };
}

export async function myWithdrawals(userId: string, page: number, pageSize: number) {
  const { rows, total } = await listForWholesaler(userId, pageSize, (page - 1) * pageSize);
  return { items: rows.map(toDto), total, page, pageSize };
}

export async function myWithdrawal(userId: string, id: string) {
  const w = await findOwned(userId, id);
  if (!w) throw notFound("Withdrawal not found");
  return toDto(w);
}

// ---- Webhook and background work ---------------------------------------------------------------------------------

// Called for every transfer.* webhook. Returns quietly for a reference that is not ours.
export async function handleTransferWebhook(reference: string, log: Log): Promise<void> {
  if (!isTransferRef(reference)) return;
  await verifyAndApply(reference, log);
}

// Settles transfers whose webhook never came. Each one is asked about and brought up to date.
export async function reconcileWithdrawals(log: Log) {
  const rows = await listOpenBefore(new Date(Date.now() - TRANSFER_RECONCILE_AFTER_MS), 50);
  for (const w of rows) {
    try {
      const after = await verifyAndApply(w.reference, log);
      if (after && after.status !== w.status) log.info({ reference: w.reference, from: w.status, to: after.status }, "reconciled withdrawal");
    } catch (err) {
      log.error({ reference: w.reference, err }, "could not reconcile withdrawal");
    }
  }
}

// ---- Admin -------------------------------------------------------------------------------------------------------

export async function adminList(f: { q?: string; status?: string }, page: number, pageSize: number) {
  const { rows, total } = await listForAdmin(f, pageSize, (page - 1) * pageSize);
  return { items: rows.map(toAdminDto), total, page, pageSize };
}

export async function adminDetail(id: string) {
  const w = await findAdmin(id);
  if (!w) throw notFound("Withdrawal not found");
  const entries = await claimedEntries(id);
  return {
    ...toAdminDto(w),
    entries: entries.map((e) => ({ id: e.id, type: e.type, amountKobo: Number(e.amount_kobo), ref: e.ref, paidAt: iso(e.paid_at), buyerName: e.buyer_name })),
  };
}

// Finance can ask Paystack again about a stuck transfer. Safe to repeat: it only reports what Paystack says.
export async function adminRecheck(actorId: string, id: string, log: Log) {
  const w = await findById(id);
  if (!w) throw notFound("Withdrawal not found");
  const after = await verifyAndApply(w.reference, log);
  await writeAudit({ actorId, action: "withdrawal.recheck", targetType: "withdrawal", targetId: id, details: { reference: w.reference, from: w.status, to: after?.status ?? w.status } });
  return adminDetail(id);
}
