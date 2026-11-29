import { z } from "zod";
import { conflict, notFound } from "../../shared/errors/app-error.js";
import { mapAppCode, toIso } from "../../shared/supabase/errors.js";
import { timeline } from "../payments/repo.js";
import { advanceStatus, countToDispatch, findForAdmin, findForBuyer, findForWholesaler, listForBuyer, listForWholesaler, orderedProducts, pageForWholesaler, type OrderRow } from "./repo.js";
import { isUnfiltered, type WholesalerOrdersFilter } from "./schema.js";

export const statusBody = z.object({ status: z.enum(["dispatched", "delivered"]) });

const toDto = (r: OrderRow, audience: "buyer" | "wholesaler") => ({
  id: r.id,
  ref: r.ref,
  status: r.status,
  paymentStatus: r.payment_status,
  subtotalKobo: Number(r.subtotal_kobo),
  deliveryFeeKobo: Number(r.delivery_fee_kobo),
  needsPrescription: r.needs_prescription,
  createdAt: toIso(r.created_at),
  items: r.items,
  ...(audience === "buyer"
    ? {
        wholesaler: { name: r.business_name, slug: r.store_slug },
        // The checkout total covers every order in the same payment, so it can be larger than this order.
        checkout: {
          totalKobo: Number(r.total_kobo), buyerFeeKobo: Number(r.buyer_fee_kobo), subtotalKobo: Number(r.checkout_subtotal_kobo), deliveryKobo: Number(r.checkout_delivery_kobo),
          // The loyalty discount covers the whole checkout, like the total. Wholesalers never see it: they are credited in full.
          discountKobo: Number(r.checkout_discount_kobo), coinsRedeemed: Number(r.coins_redeemed), coinsEarned: Number(r.coins_earned),
          // Free delivery earned by holding coins, and the delivery fee it saved (all orders of the checkout).
          freeDelivery: r.checkout_free_delivery, deliveryWaivedKobo: Number(r.checkout_delivery_waived_kobo),
        },
      }
    : { buyer: { name: r.buyer_name, phone: r.buyer_phone }, delivery: { address: r.delivery_address, city: r.delivery_city, phone: r.delivery_phone } }),
});

export async function buyerOrders(userId: string, page: number, pageSize: number) {
  const { rows, total } = await listForBuyer(userId, pageSize, (page - 1) * pageSize);
  return { items: rows.map((r) => toDto(r, "buyer")), total, page, pageSize };
}

export async function buyerOrder(userId: string, id: string) {
  const row = await findForBuyer(userId, id);
  if (!row) throw notFound("Order not found");
  return { ...toDto(row, "buyer"), timeline: await timeline(row.payment_id) };
}

// With no filter this is the plain list, which skips the count on a first page that is not full (the dashboard asks for
// five on every load). With a filter, one SQL function returns the page and the total the filters match.
export async function wholesalerOrders(userId: string, filter: WholesalerOrdersFilter, page: number, pageSize: number) {
  const offset = (page - 1) * pageSize;
  if (isUnfiltered(filter)) {
    const { rows, total } = await listForWholesaler(userId, pageSize, offset);
    return { items: rows.map((r) => toDto(r, "wholesaler")), total, page, pageSize };
  }
  try {
    const { rows, total } = await pageForWholesaler(userId, filter, pageSize, offset);
    return { items: rows.map((r) => toDto(r, "wholesaler")), total, page, pageSize };
  } catch (err) {
    return mapAppCode(err, { not_found: () => notFound("Product not found") });
  }
}

export const wholesalerOrderedProducts = (userId: string) => orderedProducts(userId);

export async function wholesalerOrder(userId: string, id: string) {
  const row = await findForWholesaler(userId, id);
  if (!row) throw notFound("Order not found");
  return toDto(row, "wholesaler");
}

export async function orderCounts(wholesalerId: string) {
  return { toDispatch: await countToDispatch(wholesalerId) };
}

// Everything an admin needs about one order: both sides, the money, and the payment trail with its internal steps.
export async function adminOrder(id: string) {
  const found = await findForAdmin(id);
  if (!found) throw notFound("Order not found");
  const { row, buyerEmail } = found;
  const buyerSide = toDto(row, "buyer");
  return {
    ...buyerSide,
    buyer: { name: row.buyer_name, phone: row.buyer_phone, email: buyerEmail },
    delivery: { address: row.delivery_address, city: row.delivery_city, phone: row.delivery_phone },
    // The wholesaler is credited the items in full. Delivery and the buyer fee stay with the platform.
    sellerCreditKobo: Number(row.subtotal_kobo),
    timeline: await timeline(row.payment_id),
  };
}

const NEXT = { dispatched: "paid", delivered: "dispatched" } as const;

// paid -> dispatched -> delivered, one step at a time and only by the wholesaler who owns the order.
export async function moveOrder(userId: string, id: string, to: "dispatched" | "delivered") {
  if (!(await advanceStatus(userId, id, NEXT[to], to))) {
    throw conflict(`This order cannot be marked ${to} right now`, "invalid_transition");
  }
}
