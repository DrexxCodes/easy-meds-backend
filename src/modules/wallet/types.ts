export type DayStatus = "payable" | "held" | "withdrawing" | "withdrawn" | "closed";

export type WalletSummaryRow = {
  accrued_kobo: number;
  pending_kobo: number;
  available_kobo: number;
  withdrawing_kobo: number;
  withdrawn_kobo: number;
  next_matures_at: string | null;
};

export type WalletDayRow = {
  lagos_day: string;
  accrued_kobo: number;
  available_kobo: number;
  pending_kobo: number;
  withdrawing_kobo: number;
  withdrawn_kobo: number;
  matures_at: string | null;
  status: DayStatus;
};

export type WalletTransactionRow = {
  id: number;
  type: "sale" | "refund" | "dispute";
  amount_kobo: number;
  matured: boolean;
  hold_until: string | null;
  withdrawal_status: "pending" | "processing" | "success" | null;
  created_at: string;
  ref: string | null;
  paid_at: string | null;
  order_id: string | null;
  order_status: string | null;
  buyer_name: string | null;
  item_count: number | null;
};
