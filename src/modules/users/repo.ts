import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { UserRow } from "./types.js";

const COLUMNS = "id, email, full_name, phone, role, admin_role, status, profession, profession_other, created_at";

export async function findById(id: string): Promise<UserRow | null> {
  return unwrap(await supabase.from("users").select(COLUMNS).eq("id", id).maybeSingle<UserRow>());
}

export async function findByEmail(email: string): Promise<UserRow | null> {
  return unwrap(await supabase.from("users").select(COLUMNS).eq("email", email).maybeSingle<UserRow>());
}

type BuyerProfile = { pcn_number: string | null; business_name: string | null };
type WholesalerProfile = { business_name: string; slug: string; cac_number: string | null; premises_number: string | null; state: string | null; city: string | null; address: string | null; about: string | null; logo_key: string | null; cover_key: string | null; operating_as: "individual" | "business" | null };

// Whichever profile applies to the user, flattened. Fields for the other role are null.
export async function getProfile(id: string) {
  const [buyer, wholesaler] = await Promise.all([
    supabase.from("buyer_profiles").select("pcn_number, business_name").eq("user_id", id).maybeSingle<BuyerProfile>(),
    supabase.from("wholesaler_profiles").select("business_name, slug, cac_number, premises_number, state, city, address, about, logo_key, cover_key, operating_as").eq("user_id", id).maybeSingle<WholesalerProfile>(),
  ]);
  const b = unwrap(buyer);
  const w = unwrap(wholesaler);
  return {
    pcn_number: b?.pcn_number ?? null,
    buyer_business: b?.business_name ?? null,
    wholesaler_business: w?.business_name ?? null,
    slug: w?.slug ?? null,
    cac_number: w?.cac_number ?? null,
    premises_number: w?.premises_number ?? null,
    state: w?.state ?? null,
    city: w?.city ?? null,
    address: w?.address ?? null,
    about: w?.about ?? null,
    logo_key: w?.logo_key ?? null,
    cover_key: w?.cover_key ?? null,
    // How a seller operates, or null until they say. Always null for a buyer.
    operating_as: w?.operating_as ?? null,
  };
}
