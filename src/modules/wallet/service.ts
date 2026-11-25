import { MIN_WITHDRAWAL_NET_KOBO } from "../../config/constants.js";
import type { AccountStatus } from "../../shared/permissions/roles.js";
import { toIso } from "../../shared/supabase/errors.js";
import { lagosMonth, monthBounds } from "../../shared/time/lagos.js";
import { getSettings } from "../settings/service.js";
import { priceWithdrawal } from "../withdrawals/pricing.js";
import { dayFor, daysBetween, summaryFor, transactionsFor } from "./repo.js";
import type { WalletDayRow, WalletTransactionRow } from "./types.js";

const iso = (v: string | null) => (v ? toIso(v) : null);

const toDay = (d: WalletDayRow) => ({
  day: d.lagos_day,
  status: d.status,
  accruedKobo: Number(d.accrued_kobo),
  // A refund that matured before its sale can make a day negative for a while. It never shows as less than zero.
  availableKobo: Math.max(Number(d.available_kobo), 0),
  pendingKobo: Number(d.pending_kobo),
  withdrawingKobo: Number(d.withdrawing_kobo),
  withdrawnKobo: Number(d.withdrawn_kobo),
  maturesAt: iso(d.matures_at),
});

const toTransaction = (t: WalletTransactionRow) => ({
  id: t.id,
  type: t.type,
  amountKobo: Number(t.amount_kobo),
  ref: t.ref,
  orderId: t.order_id,
  orderStatus: t.order_status,
  buyerName: t.buyer_name,
  itemCount: t.item_count,
  paidAt: iso(t.paid_at),
  matured: t.matured,
  maturesAt: t.matured ? null : iso(t.hold_until),
  withdrawalStatus: t.withdrawal_status,
});

export async function walletSummary(wholesalerId: string) {
  const [row, settings] = await Promise.all([summaryFor(wholesalerId), getSettings()]);
  return {
    accruedKobo: Number(row?.accrued_kobo ?? 0),
    pendingKobo: Number(row?.pending_kobo ?? 0),
    availableKobo: Number(row?.available_kobo ?? 0),
    withdrawingKobo: Number(row?.withdrawing_kobo ?? 0),
    withdrawnKobo: Number(row?.withdrawn_kobo ?? 0),
    nextMaturesAt: iso(row?.next_matures_at ?? null),
    holdHours: settings.holdHours,
  };
}

// Every day of the month that has any money activity, newest first. The screen leads with the payable ones.
export async function walletDays(wholesalerId: string, month: string | undefined) {
  const m = month ?? lagosMonth(new Date());
  const { start, end } = monthBounds(m);
  const rows = await daysBetween(wholesalerId, start, end);
  return { month: m, days: rows.map(toDay) };
}

// One day with its transactions and the figures a withdrawal of it would have. The fee shown is the one the
// wholesaler will be asked to confirm, and the withdraw call must send the same numbers back.
export async function walletDay(wholesalerId: string, accountStatus: AccountStatus, day: string) {
  const [row, transactions, settings] = await Promise.all([dayFor(wholesalerId, day), transactionsFor(wholesalerId, day), getSettings()]);
  const base = row ? toDay(row) : { day, status: "closed" as const, accruedKobo: 0, availableKobo: 0, pendingKobo: 0, withdrawingKobo: 0, withdrawnKobo: 0, maturesAt: null };
  const pricing = priceWithdrawal(base.availableKobo, settings, MIN_WITHDRAWAL_NET_KOBO);

  const blocker =
    accountStatus !== "verified" ? "frozen"
    : base.status === "withdrawing" ? "in_progress"
    : base.availableKobo <= 0 ? "nothing_payable"
    : pricing.tooSmall ? "too_small"
    : null;

  return { ...base, transactions: transactions.map(toTransaction), withdrawal: { ...pricing, canWithdraw: blocker === null, blocker } };
}
