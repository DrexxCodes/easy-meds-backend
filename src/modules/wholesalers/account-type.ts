import { conflict } from "../../shared/errors/app-error.js";
import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import { documentsForUser } from "../verification/repo.js";
import { ACTIVE, operatingAsFor, type OperatingAs } from "./account-type-rules.js";

export { checkSellerDocument, licenceKindFor, OPERATING_AS, type OperatingAs } from "./account-type-rules.js";

export async function getOperatingAs(userId: string): Promise<OperatingAs | null> {
  const row = unwrap(await supabase.from("wholesaler_profiles").select("operating_as").eq("user_id", userId).maybeSingle<{ operating_as: OperatingAs | null }>());
  return row?.operating_as ?? null;
}

// The seller picks (or changes) how they operate. Once a licence is waiting or approved it fixes the answer, because the
// licence is what that answer asked for. After a rejection or a withdrawal they can switch and upload the other kind.
export async function chooseOperatingAs(userId: string, choice: OperatingAs): Promise<void> {
  const licence = (await documentsForUser(userId)).find((d) => d.kind === "premises" || d.kind === "practice");
  if (licence && ACTIVE.includes(licence.status)) {
    const fixed = operatingAsFor(licence.kind as "premises" | "practice");
    if (fixed !== choice) {
      throw conflict(
        fixed === "business"
          ? "Your Premises Licence is already on file, so this account sells as a business."
          : "Your Practice Licence is already on file, so this account sells as an individual.",
        "account_type_locked",
      );
    }
  }
  unwrap(await supabase.from("wholesaler_profiles").update({ operating_as: choice }).eq("user_id", userId));
}
