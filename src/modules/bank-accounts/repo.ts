import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapOne, unwrapRows } from "../../shared/supabase/errors.js";

export type BankAccountRow = {
  id: string;
  wholesaler_id: string;
  bank_code: string;
  bank_name: string;
  account_number: string;
  account_name: string;
  recipient_code: string | null;
  active: boolean;
  created_at: string;
};

const COLUMNS = "id, wholesaler_id, bank_code, bank_name, account_number, account_name, recipient_code, active, created_at";

export async function listActive(wholesalerId: string): Promise<BankAccountRow[]> {
  return unwrapRows(await supabase.from("bank_accounts").select(COLUMNS).eq("wholesaler_id", wholesalerId).eq("active", true).order("created_at", { ascending: false })) as BankAccountRow[];
}

// Scoped by owner, so one wholesaler can never touch another's account.
export async function findOwned(wholesalerId: string, id: string): Promise<BankAccountRow | null> {
  return unwrap(await supabase.from("bank_accounts").select(COLUMNS).eq("id", id).eq("wholesaler_id", wholesalerId).eq("active", true).maybeSingle<BankAccountRow>());
}

export async function findAny(wholesalerId: string, bankCode: string, accountNumber: string): Promise<BankAccountRow | null> {
  return unwrap(
    await supabase.from("bank_accounts").select(COLUMNS).eq("wholesaler_id", wholesalerId).eq("bank_code", bankCode).eq("account_number", accountNumber).maybeSingle<BankAccountRow>(),
  );
}

// A removed account that is saved again is brought back rather than duplicated.
export async function upsertAccount(a: {
  wholesalerId: string; bankCode: string; bankName: string; accountNumber: string; accountName: string; recipientCode: string;
}): Promise<BankAccountRow> {
  return unwrapOne(
    await supabase
      .from("bank_accounts")
      .upsert(
        { wholesaler_id: a.wholesalerId, bank_code: a.bankCode, bank_name: a.bankName, account_number: a.accountNumber, account_name: a.accountName, recipient_code: a.recipientCode, active: true },
        { onConflict: "wholesaler_id,bank_code,account_number" },
      )
      .select(COLUMNS)
      .single<BankAccountRow>(),
  );
}

export async function setRecipient(id: string, recipientCode: string) {
  unwrap(await supabase.from("bank_accounts").update({ recipient_code: recipientCode }).eq("id", id));
}

export async function hide(wholesalerId: string, id: string): Promise<boolean> {
  const rows = unwrapRows(await supabase.from("bank_accounts").update({ active: false }).eq("id", id).eq("wholesaler_id", wholesalerId).eq("active", true).select("id"));
  return rows.length > 0;
}
