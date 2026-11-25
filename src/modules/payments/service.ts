import { notFound } from "../../shared/errors/app-error.js";
import { verifyTransaction, type PaystackOutcome } from "../../shared/paystack/client.js";
import { mapAppCode } from "../../shared/supabase/errors.js";
import { addEvent, applyOutcomeAtomic, findByRef, listStale, releaseHoldsAtomic, type OutcomeInput, type PaymentStatus } from "./repo.js";

const SETTLED: PaymentStatus[] = ["success", "held", "payable", "withdrawn"];
const OPEN: PaymentStatus[] = ["initialized", "pending"];

export type Outcome = OutcomeInput;

// The one place a payment changes state. The rules live in the payment_apply_outcome SQL function, which runs in a
// single transaction under a row lock, so a webhook, the buyer's return visit and the background job can all call it
// for the same reference safely:
//  - success with the right amount: orders paid, each wholesaler credited in full, status held
//  - success with the wrong amount or currency: nothing credited, a failed event records both amounts
//  - success after the checkout was closed (late): accepted, stock retaken, event marked late
//  - failed or abandoned: only an open payment closes, and its stock goes back on the shelf
export async function applyOutcome(ref: string, outcome: Outcome): Promise<PaymentStatus> {
  try {
    return await applyOutcomeAtomic(ref, outcome);
  } catch (err) {
    return mapAppCode(err, { not_found: () => notFound("Payment not found") });
  }
}

const toOutcome = (o: PaystackOutcome): Outcome | null =>
  o.status === "success" ? { status: "success", amountKobo: o.amountKobo, currency: o.currency, paidAt: o.paidAt }
  : o.status === "failed" ? { status: "failed" }
  : o.status === "abandoned" ? { status: "abandoned" }
  : null;

// Asks Paystack what really happened, then applies it. Still-open payments stay open.
export async function verifyAndSettle(ref: string): Promise<PaymentStatus> {
  const payment = await findByRef(ref);
  if (!payment) throw notFound("Payment not found");
  const current = payment.status;
  if (SETTLED.includes(current)) return current;

  const outcome = toOutcome(await verifyTransaction(ref));
  // A failed or abandoned payment is closed for good unless Paystack now reports success (a late payment).
  if (!outcome || (outcome.status !== "success" && !OPEN.includes(current))) return current;
  return applyOutcome(ref, outcome);
}

export async function markPending(ref: string, details: Record<string, unknown>) {
  const payment = await findByRef(ref);
  if (payment) await addEvent(payment.id, "pending", details);
}

// Closes checkouts nobody finished. Paystack is asked first so a payment that did go through is never dropped.
export async function expireStalePayments(log: { info: (o: object, m: string) => void; error: (o: object, m: string) => void }) {
  const rows = await listStale(new Date(Date.now() - 30 * 60_000), 50);
  for (const { ref, status } of rows) {
    try {
      const outcome = status === "pending" ? toOutcome(await verifyTransaction(ref)) : null;
      const status2 = outcome?.status ?? "abandoned";
      await applyOutcome(ref, outcome ?? { status: "abandoned" });
      log.info({ ref, status: status2 }, "closed stale checkout");
    } catch (err) {
      log.error({ ref, err }, "could not close stale checkout");
    }
  }
}

// Runs the release in batches until nothing is left, with a cap so one run can never loop for long.
export async function releaseHolds(log: { info: (o: object, m: string) => void }) {
  let total = 0;
  for (let i = 0; i < 10; i++) {
    const n = await releaseHoldsAtomic(500);
    total += n;
    if (n < 500) break;
  }
  if (total > 0) log.info({ released: total }, "payments became payable");
}
