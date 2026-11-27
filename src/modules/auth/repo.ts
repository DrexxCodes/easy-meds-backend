import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { UserRole } from "../../shared/permissions/roles.js";

export type NewAccount = {
  id: string;
  email: string;
  fullName: string;
  phone: string;
  role: Exclude<UserRole, "admin">;
  profession: string;
  professionOther?: string;
  businessName?: string;
  slug?: string;
  city?: string;
  state?: string;
  address?: string;
};

// Creates the user row and the profile in one transaction (no review row: documents come later), for a user that already exists in Supabase Auth.
export async function createAccountRows(a: NewAccount): Promise<void> {
  unwrap(
    await supabase.rpc("register_account", {
      p_id: a.id,
      p_email: a.email,
      p_full_name: a.fullName,
      p_phone: a.phone,
      p_role: a.role,
      p_business_name: a.businessName ?? null,
      p_slug: a.slug ?? null,
      p_city: a.city ?? null,
      p_state: a.state ?? null,
      p_address: a.address ?? null,
      p_profession: a.profession,
      p_profession_other: a.professionOther ?? null,
    }),
  );
}
