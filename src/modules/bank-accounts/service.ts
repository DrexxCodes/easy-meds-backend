import { MAX_SAVED_BANK_ACCOUNTS } from "../../config/constants.js";
import { AppError, conflict, notFound } from "../../shared/errors/app-error.js";
import { createRecipient, listBanks, resolveAccount } from "../../shared/paystack/transfers.js";
import { findAny, findOwned, hide, listActive, setRecipient, upsertAccount, type BankAccountRow } from "./repo.js";

export const toAccountDto = (a: BankAccountRow) => ({
  id: a.id,
  bankCode: a.bank_code,
  bankName: a.bank_name,
  accountNumber: a.account_number,
  accountName: a.account_name,
});

async function bankName(code: string): Promise<string> {
  const bank = (await listBanks()).find((b) => b.code === code);
  if (!bank) throw new AppError(422, "unknown_bank", "That bank is not supported for payouts.");
  return bank.name;
}

export async function banks() {
  return { banks: await listBanks() };
}

// Step one of adding an account: ask the bank who owns it, so the wholesaler can confirm the name before saving.
export async function resolve(bankCode: string, accountNumber: string) {
  const [name, resolved] = await Promise.all([bankName(bankCode), resolveAccount(bankCode, accountNumber)]);
  return { bankName: name, accountName: resolved.accountName };
}

// Step two: resolve again on the server (the browser's word is never trusted), register the account with Paystack
// as a transfer recipient, and keep it. Saving the same account again just returns it.
export async function save(wholesalerId: string, bankCode: string, accountNumber: string) {
  const [existing, active] = await Promise.all([findAny(wholesalerId, bankCode, accountNumber), listActive(wholesalerId)]);
  if (existing?.active && existing.recipient_code) return toAccountDto(existing);
  if (!existing?.active && active.length >= MAX_SAVED_BANK_ACCOUNTS) {
    throw conflict(`You can keep up to ${MAX_SAVED_BANK_ACCOUNTS} accounts. Remove one first.`, "too_many_accounts");
  }

  const { bankName: name, accountName } = await resolve(bankCode, accountNumber);
  const { recipientCode } = await createRecipient({ name: accountName, accountNumber, bankCode });
  return toAccountDto(await upsertAccount({ wholesalerId, bankCode, bankName: name, accountNumber, accountName, recipientCode }));
}

export async function list(wholesalerId: string) {
  return { accounts: (await listActive(wholesalerId)).map(toAccountDto) };
}

export async function remove(wholesalerId: string, id: string) {
  if (!(await hide(wholesalerId, id))) throw notFound("Bank account not found");
}

// An account saved without a recipient code (a Paystack outage while saving) is repaired the moment it is needed.
export async function ensureRecipient(wholesalerId: string, id: string): Promise<BankAccountRow> {
  const account = await findOwned(wholesalerId, id);
  if (!account) throw notFound("Bank account not found");
  if (account.recipient_code) return account;
  const { recipientCode } = await createRecipient({ name: account.account_name, accountNumber: account.account_number, bankCode: account.bank_code });
  await setRecipient(account.id, recipientCode);
  return { ...account, recipient_code: recipientCode };
}
