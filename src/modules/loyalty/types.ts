export type TierRow = {
  id: string;
  percent_bps: number;
  coins_required: number;
  active: boolean;
  created_at: string;
  updated_at: string;
};

export type Tier = { id: string; percentBps: number; coinsRequired: number; active: boolean };

export type BalanceRow = { balance: number; earned: number; spent: number };

export type LedgerType = "earn" | "redeem" | "reverse" | "expire";

export type HistoryRow = {
  id: number;
  type: LedgerType;
  coins: number;
  reason: string;
  created_at: string;
  ref: string | null;
};

export type SummaryRow = {
  outstanding_coins: number;
  earned_coins: number;
  spent_coins: number;
  holders: number;
  discount_given_kobo: number;
};

// A tier as one buyer sees it for one cart.
export type TierOffer = Tier & {
  affordable: boolean;
  coinsShort: number;
  discountKobo: number;
  // Affordable and worth something on this cart. Only these can be chosen.
  selectable: boolean;
};

export type MarginSample = { subtotalKobo: number; marginKobo: number };
