import { AppError, badRequest, conflict } from "../../shared/errors/app-error.js";
import { initializeTransaction } from "../../shared/paystack/client.js";
import { newPaymentRef } from "../../shared/refs/payment-ref.js";
import { supabase } from "../../shared/supabase/client.js";
import { appCode, appDetail, mapAppCode, unwrap } from "../../shared/supabase/errors.js";
import { env } from "../../config/env.js";
import { cartRows, type CartRow } from "../cart/repo.js";
import { getCurrentRow } from "../settings/repo.js";
import { toSettings } from "../settings/service.js";
import { coinsEarned, freeDeliveryFor } from "../loyalty/rules.js";
import { offersForCart } from "../loyalty/service.js";
import type { FreeDelivery, TierOffer } from "../loyalty/types.js";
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

const eligibleKobo = (rows: CartRow[]) => rows.filter((r) => r.eligible_for_points).reduce((n, r) => n + Number(r.price_kobo) * r.quantity, 0);

export type CheckoutLoyalty = {
  balanceCoins: number;
  coinsPerNaira: number;
  offers: TierOffer[];
  selectedTierId: string | null;
  // What the buyer will earn if they pay now. The real amount is worked out by the database when the payment lands.
  coinsToEarn: number;
  // Free delivery for this checkout. unlocked already counts the coins the picked tier would spend. savesKobo is the
  // delivery the buyer is not paying (or would save by reaching the threshold).
  freeDelivery: FreeDelivery & { savesKobo: number };
};

// What the checkout sheet shows before the buyer commits. Nothing is written.
// tierId is the tier the buyer has picked. One they cannot use (not enough coins, switched off) is ignored and the
// answer says which tier is really applied in selectedTierId.
export async function previewCheckout(
  userId: string,
  tierId?: string,
): Promise<{ issues: CartIssue[]; pricing: CheckoutPricing | null; loyalty: CheckoutLoyalty | null }> {
  const rows = await cartRows(userId);
  if (rows.length === 0) return { issues: [], pricing: null, loyalty: null };
  const issues = findIssues(rows);
  if (issues.length) return { issues, pricing: null, loyalty: null };

  const settings = toSettings(await getCurrentRow());
  const base = priceCart(toLines(rows), settings);
  const { balanceCoins, offers } = await offersForCart(userId, base.subtotalKobo, settings.freeDeliveryCoins);
  const chosen = offers.find((o) => o.id === tierId && o.selectable) ?? null;
  const free = freeDeliveryFor(settings.freeDeliveryCoins, balanceCoins, chosen?.coinsRequired ?? 0);
  const pricing = priceCart(toLines(rows), settings, chosen?.discountKobo ?? 0, free.unlocked);
  const coinsToEarn = coinsEarned({
    eligibleKobo: eligibleKobo(rows), subtotalKobo: pricing.subtotalKobo, discountKobo: pricing.discountKobo, coinsPerNaira: settings.coinsPerNaira,
  });
  const savesKobo = settings.deliveryFeeKobo * pricing.orders.length;
  return {
    issues, pricing,
    loyalty: { balanceCoins, coinsPerNaira: settings.coinsPerNaira, offers, selectedTierId: chosen?.id ?? null, coinsToEarn, freeDelivery: { ...free, savesKobo } },
  };
}

// Creates the checkout, its orders, the payment and the reserved stock in one SQL function (checkout_create).
// It re-reads the cart under row locks and refuses if anything changed since pricing. A taken reference is retried.
async function createAtomic(userId: string, pricing: CheckoutPricing, settingsVersion: number, body: CheckoutBody, tierId: string | null) {
  for (let attempt = 0; attempt < 5; attempt++) {
    const ref = newPaymentRef();
    try {
      const paymentId = unwrap(
        await supabase.rpc("checkout_create", {
          p_buyer: userId, p_settings_version: settingsVersion, p_pricing: pricing, p_ref: ref,
          p_address: body.deliveryAddress, p_city: body.deliveryCity, p_phone: body.deliveryPhone, p_tier: tierId,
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
        // The coins or the tier changed between the quote and the lock. The checkout sheet reloads its offers on these codes.
        insufficient_coins: () => conflict("You do not have enough coins for that discount.", "insufficient_coins"),
        tier_unavailable: () => conflict("That discount is no longer available.", "tier_unavailable"),
        tier_changed: () => conflict("That discount just changed. Review the total and try again.", "tier_changed"),
        discount_too_small: () => badRequest("That discount is too small for this cart.", "discount_too_small"),
        // The coins the buyer holds moved across the free delivery line between the quote and the lock. The sheet reloads its totals.
        delivery_changed: () => conflict("Your delivery fee just changed. Review the total and try again.", "delivery_changed"),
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
  const settings = toSettings(settingsRow);

  // The discount comes from the tier the buyer chose, worked out here from the same offers the sheet showed. The SQL
  // function checks the tier, the discount and the coin balance again under locks and spends the coins in the same
  // transaction that creates the checkout.
  let tierId: string | null = null;
  let discountKobo = 0;
  let tierCoins = 0;
  const { balanceCoins, offers } = await offersForCart(user.id, priceCart(toLines(rows), settings).subtotalKobo, settings.freeDeliveryCoins);
  if (body.tierId) {
    const offer = offers.find((o) => o.id === body.tierId);
    if (!offer) throw conflict("That discount is no longer available.", "tier_unavailable");
    if (!offer.affordable) throw conflict("You do not have enough coins for that discount.", "insufficient_coins", { coinsShort: offer.coinsShort });
    if (!offer.selectable) throw badRequest("That discount is too small for this cart.", "discount_too_small");
    tierId = offer.id;
    discountKobo = offer.discountKobo;
    tierCoins = offer.coinsRequired;
  }
  // Free delivery follows the coins the buyer will have left. The SQL function decides it again under the buyer's lock.
  const free = freeDeliveryFor(settings.freeDeliveryCoins, balanceCoins, tierCoins);
  const pricing = priceCart(toLines(rows), settings, discountKobo, free.unlocked);

  const payment = await createAtomic(user.id, pricing, settingsRow.version, body, tierId);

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
