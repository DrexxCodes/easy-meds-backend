import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { UserRole } from "../../shared/permissions/roles.js";
import type { VerificationKind } from "../verification/types.js";

export type NewAccount = {
  id: string;
  email: string;
  fullName: string;
  phone: string;
  role: Exclude<UserRole, "admin">;
  kind: VerificationKind;
  number: string;
  businessName?: string;
  slug?: string;
  city?: string;
  state?: string;
  address?: string;
};

// Creates the profile rows and the first review submission in one transaction, for a user that already exists in Supabase Auth.
export async function createAccountRows(a: NewAccount): Promise<void> {
  unwrap(
    await supabase.rpc("register_account", {
      p_id: a.id,
      p_email: a.email,
      p_full_name: a.fullName,
      p_phone: a.phone,
      p_role: a.role,
      p_kind: a.kind,
      p_number: a.number,
      p_business_name: a.businessName ?? null,
      p_slug: a.slug ?? null,
      p_city: a.city ?? null,
      p_state: a.state ?? null,
      p_address: a.address ?? null,
    }),
  );
}
