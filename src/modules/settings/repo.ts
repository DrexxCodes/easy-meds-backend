import type { Db } from "../../shared/db/pool.js";
import type { SettingsRow } from "./types.js";
import type { UpdateSettingsBody } from "./schema.js";

export async function getCurrentRow(db: Db): Promise<SettingsRow> {
  const { rows } = await db.query<SettingsRow>("SELECT * FROM platform_settings ORDER BY version DESC LIMIT 1");
  return rows[0]!;
}

// Settings rows are never updated: each save is a new version.
export async function insertVersion(db: Db, version: number, s: UpdateSettingsBody, changedBy: string) {
  await db.query(
    `INSERT INTO platform_settings
      (version, buyer_fee_bps, buyer_fee_flat_kobo, withdrawal_fee_bps, withdrawal_fee_flat_kobo,
       delivery_fee_kobo, hold_hours, coins_per_naira, reserved_slugs, changed_by)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
    [version, s.buyerFeeBps, s.buyerFeeFlatKobo, s.withdrawalFeeBps, s.withdrawalFeeFlatKobo,
     s.deliveryFeeKobo, s.holdHours, s.coinsPerNaira, s.reservedSlugs, changedBy],
  );
}
