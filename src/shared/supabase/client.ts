import { createClient } from "@supabase/supabase-js";
import { env } from "../../config/env.js";

const options = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } } as const;

// Service role client: database, storage and the Auth admin API. It bypasses RLS, so every query the API
// makes through it must be scoped in code (by user_id or wholesaler_id) and guarded by a role check.
// Never call signIn or verifyOtp on this client: a user session would replace the service key on later requests.
export const supabase = createClient(env.SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, options);

// A throwaway client for calls that act as a user (sign in, refresh, reset email, verify a reset token).
// One per call, so a session created by one request can never leak into another.
export const authClient = () => createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, options);
