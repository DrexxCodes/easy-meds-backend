import { feeKobo } from "../../shared/money/index.js";

export type PricingLine = { wholesalerId: string; unitPriceKobo: number; quantity: number };
export type PricingRates = { buyerFeeBps: number; buyerFeeFlatKobo: number; deliveryFeeKobo: number };

export type OrderPricing = { wholesalerId: string; subtotalKobo: number; deliveryFeeKobo: number };
export type CheckoutPricing = {
  orders: OrderPricing[];
  subtotalKobo: number;
  discountKobo: number;
  buyerFeeKobo: number;
  deliveryKobo: number;
  // Delivery fees the buyer did not pay because they hold enough coins for free delivery.
  deliveryWaivedKobo: number;
  totalKobo: number;
};

// Buyer pays S - D + F + delivery. Every wholesaler is credited S for their own items, whatever D is.
// The delivery fee is one uniform amount per order (one order per wholesaler) set by the admin. A buyer with enough
// loyalty coins (freeDelivery) pays none of it, on any order of the checkout; the waived amount is kept for reporting.
export function priceCart(lines: PricingLine[], rates: PricingRates, discountKobo = 0, freeDelivery = false): CheckoutPricing {
  const perWholesaler = new Map<string, number>();
  for (const l of lines) {
    perWholesaler.set(l.wholesalerId, (perWholesaler.get(l.wholesalerId) ?? 0) + l.unitPriceKobo * l.quantity);
  }
  const orders = [...perWholesaler].map(([wholesalerId, subtotalKobo]) => ({
    wholesalerId,
    subtotalKobo,
    deliveryFeeKobo: freeDelivery ? 0 : rates.deliveryFeeKobo,
  }));
  const subtotalKobo = orders.reduce((n, o) => n + o.subtotalKobo, 0);
  const buyerFeeKobo = subtotalKobo > 0 ? feeKobo(subtotalKobo, rates.buyerFeeBps, rates.buyerFeeFlatKobo) : 0;
  const deliveryKobo = orders.reduce((n, o) => n + o.deliveryFeeKobo, 0);
  const deliveryWaivedKobo = freeDelivery ? rates.deliveryFeeKobo * orders.length : 0;
  return { orders, subtotalKobo, discountKobo, buyerFeeKobo, deliveryKobo, deliveryWaivedKobo, totalKobo: subtotalKobo - discountKobo + buyerFeeKobo + deliveryKobo };
}
