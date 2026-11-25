import { supabase } from "./client.js";

// Checks an access token's signature and expiry and returns the user id it was issued to, or null.
// Projects with asymmetric signing keys verify locally against the cached JWKS. Projects still on the legacy
// shared secret make one call to Supabase Auth per check, which is slower but equally safe.
export async function userIdFromToken(token: string): Promise<string | null> {
  const { data, error } = await supabase.auth.getClaims(token);
  if (error || !data) return null;
  const { sub, role } = data.claims;
  return typeof sub === "string" && role === "authenticated" ? sub : null;
}
