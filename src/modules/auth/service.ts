import type { Session } from "@supabase/supabase-js";
import { BASE_RESERVED_SLUGS } from "../../config/constants.js";
import { env } from "../../config/env.js";
import { AppError, badRequest, conflict, forbidden, unauthorized } from "../../shared/errors/app-error.js";
import { normaliseRegNumber } from "../../shared/security/normalise.js";
import { authClient, supabase } from "../../shared/supabase/client.js";
import { isUniqueViolation, violatedConstraint } from "../../shared/supabase/errors.js";
import { getCurrentRow } from "../settings/repo.js";
import { findByEmail, findById } from "../users/repo.js";
import type { SessionTokens } from "./cookies.js";
import { createAccountRows, type NewAccount } from "./repo.js";
import type { RegisterBody } from "./schema.js";

const uniqueMessages: Record<string, [string, string]> = {
  users_email_key: ["email_taken", "An account with this email already exists"],
  buyer_profiles_pcn_number_key: ["reg_number_taken", "That PCN number is already used by another account"],
  wholesaler_profiles_slug_key: ["slug_taken", "That store name is taken"],
  wholesaler_profiles_cac_number_key: ["reg_number_taken", "That CAC number is already used by another account"],
  wholesaler_profiles_premises_number_key: ["reg_number_taken", "That Premises number is already used by another account"],
};

const toTokens = (s: Session): SessionTokens => ({ accessToken: s.access_token, refreshToken: s.refresh_token, expiresIn: s.expires_in });

function toAccount(id: string, body: RegisterBody): NewAccount {
  const common = { id, email: body.email, fullName: body.fullName, phone: body.phone };
  if (body.role === "customer") {
    return { ...common, role: "customer", kind: "pcn", number: normaliseRegNumber(body.pcnNumber), businessName: body.businessName };
  }
  return {
    ...common, role: "wholesaler", kind: body.registrationKind, number: normaliseRegNumber(body.registrationNumber),
    businessName: body.businessName, slug: body.slug, city: body.city, state: body.state, address: body.address,
  };
}

// Two steps that cannot share a transaction: the login in Supabase Auth, then our profile rows. If the second fails the
// first is deleted again, so a failed signup never leaves an account that can sign in but has no profile.
export async function register(body: RegisterBody): Promise<string> {
  if (body.role === "wholesaler") {
    const settings = await getCurrentRow();
    const reserved = new Set([...BASE_RESERVED_SLUGS, ...settings.reserved_slugs]);
    if (reserved.has(body.slug)) throw badRequest("That store name is reserved", "slug_reserved");
  }

  // Auto-confirmed: the regulatory number review is the gate, not the inbox. Turn email confirmation on later if needed.
  const { data, error } = await supabase.auth.admin.createUser({
    email: body.email, password: body.password, email_confirm: true, user_metadata: { full_name: body.fullName },
  });
  if (error || !data.user) {
    if (error?.code === "email_exists") throw conflict("An account with this email already exists", "email_taken");
    if (error?.code === "weak_password") throw badRequest("Choose a stronger password", "weak_password");
    throw error ?? new Error("Supabase did not return a user");
  }
  const id = data.user.id;

  try {
    await createAccountRows(toAccount(id, body));
  } catch (err) {
    await supabase.auth.admin.deleteUser(id).catch(() => null);
    const constraint = violatedConstraint(err);
    if (isUniqueViolation(err) && constraint && uniqueMessages[constraint]) {
      const [code, message] = uniqueMessages[constraint]!;
      throw conflict(message, code);
    }
    throw err;
  }
  return id;
}

export async function login(email: string, password: string) {
  const { data, error } = await authClient().auth.signInWithPassword({ email, password });
  if (error || !data.session) {
    if (error?.code === "user_banned") throw forbidden("This account is blocked", "account_blocked");
    if (!error || error.code === "invalid_credentials" || error.code === "email_not_confirmed") {
      throw unauthorized("Wrong email or password", "bad_credentials");
    }
    throw error;
  }
  // A Supabase login without a profile row (made by hand in the dashboard) is not an Easy Meds account.
  const user = await findById(data.user.id);
  if (!user) throw unauthorized("Wrong email or password", "bad_credentials");
  if (user.status === "blocked") throw forbidden("This account is blocked", "account_blocked");
  return { user, tokens: toTokens(data.session) };
}

// Supabase rotates the refresh token. A reused or expired token is simply rejected.
export async function rotateSession(refreshToken: string) {
  const { data, error } = await authClient().auth.refreshSession({ refresh_token: refreshToken });
  if (error || !data.session || !data.user) throw unauthorized("Session expired", "session_expired");
  const user = await findById(data.user.id);
  if (!user || user.status === "blocked") throw unauthorized("Session expired", "session_expired");
  return { user, tokens: toTokens(data.session) };
}

// Ends this browser's session. If the access token already expired, a refresh gets a usable one first, otherwise the
// refresh token would stay valid after logout.
export async function endSession(accessToken?: string, refreshToken?: string) {
  if (accessToken && !(await supabase.auth.admin.signOut(accessToken, "local")).error) return;
  if (!refreshToken) return;
  const { data } = await authClient().auth.refreshSession({ refresh_token: refreshToken });
  if (data.session) await supabase.auth.admin.signOut(data.session.access_token, "local");
}

// Supabase sends the email, using the "Reset password" template and the SMTP settings of the project.
export async function sendResetEmail(email: string): Promise<string | null> {
  const { error } = await authClient().auth.resetPasswordForEmail(email, { redirectTo: `${env.WEB_ORIGIN.replace(/\/$/, "")}/reset-password` });
  return error ? error.message : null;
}

// Returns a failure message for the log, never to the caller, so the endpoint cannot reveal which emails exist.
export async function requestReset(email: string): Promise<string | null> {
  const user = await findByEmail(email);
  if (user?.status === "blocked") return null;
  return sendResetEmail(email);
}

export async function adminSendReset(email: string): Promise<void> {
  const failure = await sendResetEmail(email);
  if (failure) throw new AppError(502, "email_failed", "The reset email could not be sent. Check the email settings in Supabase.");
}

export async function confirmReset(tokenHash: string, newPassword: string) {
  const { data, error } = await authClient().auth.verifyOtp({ type: "recovery", token_hash: tokenHash });
  if (error && (error.status ?? 400) >= 500) throw error;
  if (error || !data.user || !data.session) throw badRequest("This reset link is invalid or expired", "reset_invalid");

  const updated = await supabase.auth.admin.updateUserById(data.user.id, { password: newPassword });
  if (updated.error) {
    if (updated.error.code === "weak_password") throw badRequest("Choose a stronger password", "weak_password");
    throw updated.error;
  }
  // Signs out every session of this user, including the one the reset itself just opened.
  await supabase.auth.admin.signOut(data.session.access_token, "global");
}
