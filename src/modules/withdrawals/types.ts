export type WithdrawalStatus = "pending" | "processing" | "success" | "failed" | "reversed";
export type OutcomeStatus = "processing" | "success" | "failed" | "reversed";

export type WithdrawalRow = {
  id: string;
  wholesaler_id: string;
  lagos_day: string;
  gross_kobo: number;
  fee_kobo: number;
  net_kobo: number;
  settings_version: number;
  bank_account_id: string;
  bank_code: string;
  bank_name: string;
  account_number: string;
  account_name: string;
  reference: string;
  transfer_code: string | null;
  status: WithdrawalStatus;
  failure_reason: string | null;
  created_at: string;
  updated_at: string;
  completed_at: string | null;
};

// A row of withdrawals_admin_v: the withdrawal with the wholesaler's name and email.
export type AdminWithdrawalRow = WithdrawalRow & { email: string; business_name: string; entry_count: number };

export type Log = { info: (o: object, m: string) => void; error: (o: object, m: string) => void; warn: (o: object, m: string) => void };
