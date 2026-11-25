import { MIN_WITHDRAWAL_NET_KOBO } from "../../config/constants.js";
import { feeKobo } from "../../shared/money/index.js";

export type WithdrawalRates = { withdrawalFeeBps: number; withdrawalFeeFlatKobo: number };

export type WithdrawalPricing = {
  grossKobo: number; // what leaves the wallet
  feeKobo: number; // kept by the platform
  netKobo: number; // what reaches the bank
  minNetKobo: number;
  tooSmall: boolean; // net is below the smallest transfer worth sending
};

// Same rule as the SQL function withdrawal_create, which re-checks it under a lock. The wholesaler confirms these
// exact figures, and the function refuses if the day moved before the confirmation arrived.
export function priceWithdrawal(grossKobo: number, rates: WithdrawalRates, minNetKobo = MIN_WITHDRAWAL_NET_KOBO): WithdrawalPricing {
  const fee = grossKobo > 0 ? feeKobo(grossKobo, rates.withdrawalFeeBps, rates.withdrawalFeeFlatKobo) : 0;
  const net = grossKobo - fee;
  return { grossKobo, feeKobo: fee, netKobo: net, minNetKobo, tooSmall: net < Math.max(minNetKobo, 1) };
}
