import { conflict, notFound } from "../../shared/errors/app-error.js";
import { appCode, isUniqueViolation, mapAppCode, toIso, violatedConstraint } from "../../shared/supabase/errors.js";
import { getCurrentRow } from "../settings/repo.js";
import { toSettings } from "../settings/service.js";
import { activeTiers, allTiers, balanceFor, createTierRow, historyFor, holdersWithAtLeast, reverseCheckoutCoins, summary, updateTierRow } from "./repo.js";
import { freeDeliveryFor, marginSamples, offerTiers } from "./rules.js";
import type { CreateTierBody, ReverseBody, UpdateTierBody } from "./schema.js";
import type { Tier, TierOffer, TierRow } from "./types.js";

const toTier = (r: TierRow): Tier => ({ id: r.id, percentBps: r.percent_bps, coinsRequired: Number(r.coins_required), active: r.active });

async function balances(userId: string) {
  const row = await balanceFor(userId);
  return { balanceCoins: Number(row?.balance ?? 0), earnedCoins: Number(row?.earned ?? 0), spentCoins: Number(row?.spent ?? 0) };
}

// ---------------------------------------------------------------------------------------------
// Buyer
// ---------------------------------------------------------------------------------------------

export async function myBalance(userId: string) {
  const [b, settings] = await Promise.all([balances(userId), getCurrentRow().then(toSettings)]);
  // Free delivery progress for the account and coins pages. savesKobo is what each order's delivery would have cost.
  const freeDelivery = { ...freeDeliveryFor(settings.freeDeliveryCoins, b.balanceCoins), deliveryFeeKobo: settings.deliveryFeeKobo };
  return { ...b, coinsPerNaira: settings.coinsPerNaira, freeDelivery };
}

// The live tiers with what the buyer can afford and, for the next one up, how far they are from it.
export async function myTiers(userId: string) {
  const [b, tiers] = await Promise.all([balances(userId), activeTiers()]);
  const sorted = tiers.map(toTier).sort((x, y) => x.coinsRequired - y.coinsRequired);
  const items = sorted.map((t) => ({ ...t, affordable: b.balanceCoins >= t.coinsRequired, coinsShort: Math.max(t.coinsRequired - b.balanceCoins, 0) }));
  return { balanceCoins: b.balanceCoins, tiers: items, nextTierId: items.find((t) => !t.affordable)?.id ?? null };
}

const REASON_NOTE: Record<string, string> = {
  payment: "Earned on a paid order",
  checkout: "Spent on a discount",
  redeem_returned: "Returned, the payment did not go through",
  late_payment: "Spent on a discount (payment confirmed late)",
  earn_reversed: "Taken back, the order was refunded",
  redeem_refunded: "Returned, the order was refunded",
  expiry: "Expired",
};

export async function myHistory(userId: string, page: number, pageSize: number) {
  const { rows, total } = await historyFor(userId, pageSize, (page - 1) * pageSize);
  const items = rows.map((r) => ({ id: r.id, type: r.type, coins: Number(r.coins), note: REASON_NOTE[r.reason] ?? "Adjustment", ref: r.ref, at: toIso(r.created_at) }));
  return { items, total, page, pageSize };
}

// The tiers as this buyer sees them for a cart with this subtotal. Used by the checkout sheet and by checkout itself,
// so what is shown is what is applied.
export async function offersForCart(
  userId: string, subtotalKobo: number, freeDeliveryCoins: number | null = null,
): Promise<{ balanceCoins: number; offers: TierOffer[] }> {
  const [b, tiers] = await Promise.all([balances(userId), activeTiers()]);
  return { balanceCoins: b.balanceCoins, offers: offerTiers(tiers.map(toTier), b.balanceCoins, subtotalKobo, freeDeliveryCoins) };
}

// ---------------------------------------------------------------------------------------------
// Admin
// ---------------------------------------------------------------------------------------------

// All tiers (switched off ones too), each with the platform's margin at a few cart sizes so a loss-making discount
// is visible before it is offered. The earn rate stays in settings, where it is versioned.
export async function adminOverview() {
  const [rows, settings, s] = await Promise.all([allTiers(), getCurrentRow().then(toSettings), summary()]);
  const eligibleHolders = settings.freeDeliveryCoins === null ? 0 : await holdersWithAtLeast(settings.freeDeliveryCoins);
  const tiers = rows.map((r) => {
    const t = toTier(r);
    const margin = marginSamples(settings, t.percentBps);
    return { ...t, margin, losesMoney: margin.some((m) => m.marginKobo < 0) };
  });
  return {
    coinsPerNaira: settings.coinsPerNaira,
    settingsVersion: settings.version,
    // Free delivery is set in Settings (it is versioned there). The numbers show what it is costing the platform.
    freeDelivery: {
      thresholdCoins: settings.freeDeliveryCoins,
      deliveryFeeKobo: settings.deliveryFeeKobo,
      eligibleHolders,
      waivedKobo: Number(s.delivery_waived_kobo),
      checkouts: Number(s.free_delivery_checkouts),
    },
    tiers,
    summary: {
      outstandingCoins: Number(s.outstanding_coins),
      earnedCoins: Number(s.earned_coins),
      spentCoins: Number(s.spent_coins),
      holders: Number(s.holders),
      discountGivenKobo: Number(s.discount_given_kobo),
    },
  };
}

const priceTaken = () => conflict("Another active tier already costs that many coins. Pick a different price.", "tier_price_taken");

export async function createTier(actorId: string, body: CreateTierBody) {
  try {
    const id = await createTierRow(actorId, body.percentBps, body.coinsRequired, { percentBps: body.percentBps, coinsRequired: body.coinsRequired });
    return { id };
  } catch (err) {
    if (isUniqueViolation(err) && violatedConstraint(err) === "discount_tiers_active_coins_idx") throw priceTaken();
    throw err;
  }
}

export async function updateTier(actorId: string, id: string, body: UpdateTierBody) {
  const before = (await allTiers()).find((t) => t.id === id);
  if (!before) throw notFound("Tier not found");
  try {
    await updateTierRow(actorId, id, body, { from: toTier(before), to: body });
  } catch (err) {
    if (isUniqueViolation(err) && violatedConstraint(err) === "discount_tiers_active_coins_idx") throw priceTaken();
    if (appCode(err) === "not_found") throw notFound("Tier not found");
    throw err;
  }
}

// The hook for refunds and cancellations of paid orders: takes back the coins the order earned and, by default,
// gives back the coins it spent. Refunds themselves are not built yet, so finance calls this by hand for now.
export async function reverseCoins(actorId: string, body: ReverseBody) {
  try {
    return await reverseCheckoutCoins(actorId, body.ref, body.reason, body.returnRedeemed);
  } catch (err) {
    return mapAppCode(err, {
      not_found: () => notFound("Payment not found"),
      payment_not_settled: () => conflict("Only a paid order can have its coins reversed", "payment_not_settled"),
    });
  }
}
