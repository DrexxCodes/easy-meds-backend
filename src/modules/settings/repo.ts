import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapOne } from "../../shared/supabase/errors.js";
import type { SettingsToPublish } from "./schema.js";
import type { SettingsRow } from "./types.js";

export async function getCurrentRow(): Promise<SettingsRow> {
  return unwrapOne(await supabase.from("platform_settings").select("*").order("version", { ascending: false }).limit(1).single<SettingsRow>());
}

// Settings rows are never updated: each save is a new version. The row and its audit entry commit together.
// A concurrent save of the same version fails with a unique violation on the version column.
export async function publishVersion(version: number, s: SettingsToPublish, changedBy: string, audit: Record<string, unknown>) {
  unwrap(
    await supabase.rpc("settings_publish", {
      p_actor: changedBy,
      p_version: version,
      p_settings: {
        buyer_fee_bps: s.buyerFeeBps, buyer_fee_flat_kobo: s.buyerFeeFlatKobo,
        withdrawal_fee_bps: s.withdrawalFeeBps, withdrawal_fee_flat_kobo: s.withdrawalFeeFlatKobo,
        delivery_fee_kobo: s.deliveryFeeKobo, hold_hours: s.holdHours, coins_per_naira: s.coinsPerNaira,
        reserved_slugs: s.reservedSlugs, free_delivery_coins: s.freeDeliveryCoins,
      },
      p_audit: audit,
    }),
  );
}
