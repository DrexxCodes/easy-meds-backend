import { conflict } from "../../shared/errors/app-error.js";
import { isUniqueViolation } from "../../shared/supabase/errors.js";
import { getCurrentRow, publishVersion } from "./repo.js";
import type { UpdateSettingsBody } from "./schema.js";
import type { Settings, SettingsRow } from "./types.js";

export function toSettings(r: SettingsRow): Settings {
  return {
    version: r.version,
    buyerFeeBps: r.buyer_fee_bps,
    buyerFeeFlatKobo: Number(r.buyer_fee_flat_kobo),
    withdrawalFeeBps: r.withdrawal_fee_bps,
    withdrawalFeeFlatKobo: Number(r.withdrawal_fee_flat_kobo),
    deliveryFeeKobo: Number(r.delivery_fee_kobo),
    holdHours: r.hold_hours,
    coinsPerNaira: Number(r.coins_per_naira),
    reservedSlugs: r.reserved_slugs,
  };
}

export async function getSettings(): Promise<Settings> {
  return toSettings(await getCurrentRow());
}

export async function updateSettings(actorId: string, body: UpdateSettingsBody): Promise<Settings> {
  const current = await getCurrentRow();
  try {
    await publishVersion(current.version + 1, body, actorId, { from: toSettings(current), to: body });
  } catch (err) {
    if (isUniqueViolation(err)) throw conflict("Settings changed while you were saving. Reload and try again.", "settings_conflict");
    throw err;
  }
  return getSettings();
}
