import { AppError, badRequest, conflict } from "../../shared/errors/app-error.js";
import { initializeTransaction } from "../../shared/paystack/client.js";
import { newPaymentRef } from "../../shared/refs/payment-ref.js";
import { supabase } from "../../shared/supabase/client.js";
import { appCode, appDetail, mapAppCode, unwrap } from "../../shared/supabase/errors.js";
import { env } from "../../config/env.js";
import { cartRows, type CartRow } from "../cart/repo.js";
import { getCurrentRow } from "../settings/repo.js";
import { toSettings } from "../settings/service.js";
import { saveAuthorization } from "../payments/repo.js";
import { applyOutcome, markPending } from "../payments/service.js";
import { priceCart, type CheckoutPricing } from "./pricing.js";
import type { CheckoutBody } from "./schema.js";

export type CartIssue = { productId: string; name: string; problem: "unavailable" | "insufficient_stock"; available?: number };

function findIssues(rows: CartRow[]): CartIssue[] {
  const issues: CartIssue[] = [];
  for (const r of rows) {
    if (!r.purchasable) issues.push({ productId: r.product_id, name: r.name, problem: "unavailable" });
    else if (r.quantity > r.stock) issues.push({ productId: r.product_id, name: r.name, problem: "insufficient_stock", available: r.stock });
  }
  return issues;
}

const toLines = (rows: CartRow[]) =>
  rows.map((r) => ({ wholesalerId: r.wholesaler_id, unitPriceKobo: Number(r.price_kobo), quantity: r.quantity }));

// What the checkout sheet shows before the buyer commits. Nothing is written.
export async function previewCheckout(userId: string): Promise<{ issues: CartIssue[]; pricing: CheckoutPricing | null }> {
  const rows = await cartRows(userId);
  if (rows.length === 0) return { issues: [], pricing: null };
  const issues = findIssues(rows);
  const settings = toSettings(await getCurrentRow());
  return { issues, pricing: issues.length ? null : priceCart(toLines(rows), settings) };
}

// Creates the checkout, its orders, the payment and the reserved stock in one SQL function (checkout_create).
// It re-reads the cart under row locks and refuses if anything changed since pricing. A taken reference is retried.
async function createAtomic(userId: string, pricing: CheckoutPricing, settingsVersion: number, body: CheckoutBody) {
  for (let attempt = 0; attempt < 5; attempt++) {
    const ref = newPaymentRef();
    try {
      const paymentId = unwrap(
        await supabase.rpc("checkout_create", {
          p_buyer: userId, p_settings_version: settingsVersion, p_pricing: pricing, p_ref: ref,
          p_address: body.deliveryAddress, p_city: body.deliveryCity, p_phone: body.deliveryPhone,
        }),
      ) as string;
      return { id: paymentId, ref };
    } catch (err) {
      if (appCode(err) === "ref_collision") continue;
      return mapAppCode(err, {
        cart_empty: () => badRequest("Your cart is empty", "cart_empty"),
        cart_invalid: (e) => conflict("Some items in your cart changed. Review your cart and try again.", "cart_invalid", { issues: appDetail<{ issues: CartIssue[] }>(e)?.issues ?? [] }),
        // Prices were quoted from a cart that has since changed. The same code makes the web app reload the cart.
        cart_changed: () => conflict("Your cart just changed. Review it and try again.", "cart_invalid", { issues: [] }),
      });
    }
  }
  throw new AppError(500, "ref_collision", "Could not create a payment reference");
}

export async function createCheckout(user: { id: string; email: string }, body: CheckoutBody) {
  if (!env.PAYSTACK_SECRET_KEY) throw new AppError(503, "payments_not_configured", "Payments are not available yet");

  // Read and price first, so the user gets a precise message. The SQL function checks it all again under locks.
  const rows = await cartRows(user.id);
  if (rows.length === 0) throw badRequest("Your cart is empty", "cart_empty");
  const issues = findIssues(rows);
  if (issues.length) throw conflict("Some items in your cart changed. Review your cart and try again.", "cart_invalid", { issues });
  const settingsRow = await getCurrentRow();
  const pricing = priceCart(toLines(rows), toSettings(settingsRow));

  const payment = await createAtomic(user.id, pricing, settingsRow.version, body);

  // The network call happens after the transaction so a slow Paystack never holds database locks.
  try {
    const tx = await initializeTransaction({
      email: user.email,
      amountKobo: pricing.totalKobo,
      ref: payment.ref,
      callbackUrl: `${env.WEB_ORIGIN.replace(/\/$/, "")}/checkout/callback`,
      metadata: { checkoutRef: payment.ref },
    });
    await saveAuthorization(payment.id, tx.accessCode, tx.authorizationUrl);
    await markPending(payment.ref, { accessCode: tx.accessCode });
    return { ref: payment.ref, authorizationUrl: tx.authorizationUrl, pricing };
  } catch (err) {
    // Could not open the transaction: close the payment so the reserved stock goes back on the shelf.
    await applyOutcome(payment.ref, { status: "failed" }).catch(() => null);
    throw err;
  }
}
