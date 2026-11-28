import { MARGIN_SAMPLE_SUBTOTALS_KOBO, PAYSTACK_FEE } from "../../config/constants.js";
import { bpsOf, feeKobo } from "../../shared/money/index.js";
import type { FreeDelivery, MarginSample, Tier, TierOffer } from "./types.js";

// Pure loyalty rules. The database applies the same arithmetic when it really spends and earns coins
// (checkout_create and loyalty_award), so what these functions show the buyer is what will happen.

// The discount is a percentage of the whole cart subtotal, rounded to the nearest kobo.
export const discountFor = (subtotalKobo: number, percentBps: number): number => bpsOf(subtotalKobo, percentBps);

export type EarnInput = {
  // Total of the items flagged eligible_for_points.
  eligibleKobo: number;
  subtotalKobo: number;
  discountKobo: number;
  coinsPerNaira: number;
};

// Coins earned on a paid checkout. Only eligible items count, and only the cash really paid for them: the discount is
// shared across items by value, so the eligible part loses its share before the rate is applied.
//   cash  = eligible - round(discount * eligible / subtotal)
//   coins = floor(cash in naira * coins per naira)
// BigInt keeps the arithmetic exact, so it always matches the database. The rate has at most 4 decimals.
export function coinsEarned({ eligibleKobo, subtotalKobo, discountKobo, coinsPerNaira }: EarnInput): number {
  if (eligibleKobo <= 0 || subtotalKobo <= 0 || coinsPerNaira <= 0) return 0;
  const elig = BigInt(eligibleKobo);
  const sub = BigInt(subtotalKobo);
  // Round half up, the same as Postgres round() on a positive number.
  const share = (2n * BigInt(discountKobo) * elig + sub) / (2n * sub);
  const cash = elig - share;
  const rate = BigInt(Math.round(coinsPerNaira * 10_000));
  return Number((cash * rate) / (100n * 10_000n));
}

// Free delivery. A buyer who holds at least thresholdCoins pays no delivery fee. Holding is what counts, nothing is
// spent on it. spendCoins is what the same checkout spends on a discount tier: it comes off first, so the balance that
// counts is the one the buyer will be left with. The database makes the same decision (checkout_create).
export function freeDeliveryFor(thresholdCoins: number | null, balanceCoins: number, spendCoins = 0): FreeDelivery {
  if (thresholdCoins === null) return { thresholdCoins: null, unlocked: false, coinsShort: 0 };
  const left = balanceCoins - spendCoins;
  return { thresholdCoins, unlocked: left >= thresholdCoins, coinsShort: Math.max(thresholdCoins - left, 0) };
}

// Every active tier as one buyer sees it for a cart, cheapest first.
export function offerTiers(tiers: Tier[], balanceCoins: number, subtotalKobo: number, freeDeliveryCoins: number | null = null): TierOffer[] {
  const rideFreeNow = freeDeliveryFor(freeDeliveryCoins, balanceCoins).unlocked;
  return tiers
    .filter((t) => t.active)
    .sort((a, b) => a.coinsRequired - b.coinsRequired)
    .map((t) => {
      const discountKobo = discountFor(subtotalKobo, t.percentBps);
      const affordable = balanceCoins >= t.coinsRequired;
      return {
        ...t, affordable, coinsShort: Math.max(t.coinsRequired - balanceCoins, 0), discountKobo, selectable: affordable && discountKobo > 0,
        costsFreeDelivery: rideFreeNow && !freeDeliveryFor(freeDeliveryCoins, balanceCoins, t.coinsRequired).unlocked,
      };
    });
}

export function paystackFeeKobo(amountKobo: number): number {
  const flat = amountKobo >= PAYSTACK_FEE.flatAppliesFromKobo ? PAYSTACK_FEE.flatKobo : 0;
  return Math.min(bpsOf(amountKobo, PAYSTACK_FEE.bps) + flat, PAYSTACK_FEE.capKobo);
}

export type MarginRates = { buyerFeeBps: number; buyerFeeFlatKobo: number; deliveryFeeKobo: number };

// What the platform keeps on a one-seller cart of each sample size when a tier is used:
//   margin = buyer fee - Paystack collection fee - discount
// The buyer's payment (and so Paystack's fee) is subtotal - discount + fee + delivery. A negative number means the
// platform loses money on that size of cart, which the admin screen warns about.
export function marginSamples(rates: MarginRates, percentBps: number, subtotals: readonly number[] = MARGIN_SAMPLE_SUBTOTALS_KOBO): MarginSample[] {
  return subtotals.map((subtotalKobo) => {
    const discount = discountFor(subtotalKobo, percentBps);
    const fee = feeKobo(subtotalKobo, rates.buyerFeeBps, rates.buyerFeeFlatKobo);
    const charged = subtotalKobo - discount + fee + rates.deliveryFeeKobo;
    return { subtotalKobo, marginKobo: fee - paystackFeeKobo(charged) - discount };
  });
}
