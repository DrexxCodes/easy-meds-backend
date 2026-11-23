import { pool } from "../../shared/db/pool.js";
import { withTx, isUniqueViolation } from "../../shared/db/tx.js";
import { conflict } from "../../shared/errors/app-error.js";
import { writeAudit } from "../admin/audit.repo.js";
import { getCurrentRow, insertVersion } from "./repo.js";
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
  return toSettings(await getCurrentRow(pool));
}

export async function updateSettings(actorId: string, body: UpdateSettingsBody): Promise<Settings> {
  try {
    return await withTx(async (db) => {
      const current = await getCurrentRow(db);
      const next = current.version + 1;
      await insertVersion(db, next, body, actorId);
      await writeAudit(db, {
        actorId,
        action: "settings.update",
        targetType: "platform_settings",
        targetId: String(next),
        details: { from: toSettings(current), to: body },
      });
      return toSettings(await getCurrentRow(db));
    });
  } catch (err) {
    if (isUniqueViolation(err)) throw conflict("Settings changed while you were saving. Reload and try again.", "settings_conflict");
    throw err;
  }
}
