import { pool } from "../../shared/db/pool.js";
import { isUniqueViolation, withTx } from "../../shared/db/tx.js";
import { badRequest, conflict, forbidden, unauthorized } from "../../shared/errors/app-error.js";
import { hashPassword, newToken, sha256, verifyPassword } from "../../shared/security/password.js";
import { normaliseRegNumber } from "../../shared/security/normalise.js";
import { BASE_RESERVED_SLUGS, REFRESH_TOKEN_TTL_DAYS, RESET_TOKEN_TTL_MINUTES } from "../../config/constants.js";
import { getCurrentRow } from "../settings/repo.js";
import { findByEmail, findById } from "../users/repo.js";
import { insertSubmission } from "../verification/repo.js";
import {
  consumeRefresh, consumeReset, insertBuyerProfile, insertRefresh, insertReset, insertUser,
  insertWholesalerProfile, revokeAllRefresh, revokeRefreshByHash, updatePassword,
} from "./repo.js";
import type { RegisterBody } from "./schema.js";

const days = (n: number) => new Date(Date.now() + n * 86_400_000);
const minutes = (n: number) => new Date(Date.now() + n * 60_000);

// Compared against when the email is unknown so response time does not reveal which emails exist.
const DUMMY_HASH = await hashPassword("not-a-real-password");

const uniqueMessages: Record<string, [string, string]> = {
  users_email_key: ["email_taken", "An account with this email already exists"],
  buyer_profiles_pcn_number_key: ["reg_number_taken", "That PCN number is already used by another account"],
  wholesaler_profiles_slug_key: ["slug_taken", "That store name is taken"],
  wholesaler_profiles_cac_number_key: ["reg_number_taken", "That CAC number is already used by another account"],
  wholesaler_profiles_premises_number_key: ["reg_number_taken", "That Premises number is already used by another account"],
};

export async function register(body: RegisterBody) {
  if (body.role === "wholesaler") {
    const settings = await getCurrentRow(pool);
    const reserved = new Set([...BASE_RESERVED_SLUGS, ...settings.reserved_slugs]);
    if (reserved.has(body.slug)) throw badRequest("That store name is reserved", "slug_reserved");
  }
  const passwordHash = await hashPassword(body.password);
  try {
    const userId = await withTx(async (db) => {
      const id = await insertUser(db, { email: body.email, passwordHash, fullName: body.fullName, phone: body.phone, role: body.role });
      if (body.role === "customer") {
        const pcn = normaliseRegNumber(body.pcnNumber);
        await insertBuyerProfile(db, id, pcn, body.businessName);
        await insertSubmission(db, { userId: id, kind: "pcn", number: pcn });
      } else {
        const number = normaliseRegNumber(body.registrationNumber);
        const cac = body.registrationKind === "cac" ? number : null;
        const premises = body.registrationKind === "premises" ? number : null;
        await insertWholesalerProfile(db, { userId: id, businessName: body.businessName, slug: body.slug, cac, premises, city: body.city });
        await insertSubmission(db, { userId: id, kind: body.registrationKind, number });
      }
      return id;
    });
    return userId;
  } catch (err) {
    if (isUniqueViolation(err) && err.constraint && uniqueMessages[err.constraint]) {
      const [code, message] = uniqueMessages[err.constraint]!;
      throw conflict(message, code);
    }
    throw err;
  }
}

export async function login(email: string, password: string) {
  const user = await findByEmail(pool, email);
  const ok = await verifyPassword(user?.password_hash ?? DUMMY_HASH, password).catch(() => false);
  if (!user || !ok) throw unauthorized("Wrong email or password", "bad_credentials");
  if (user.status === "blocked") throw forbidden("This account is blocked", "account_blocked");
  return user;
}

export async function startSession(userId: string) {
  const t = newToken();
  await insertRefresh(pool, userId, t.hash, days(REFRESH_TOKEN_TTL_DAYS));
  return t.raw;
}

// Rotates the refresh token. A reused or expired token is simply rejected.
export async function rotateSession(rawToken: string) {
  const userId = await consumeRefresh(pool, sha256(rawToken));
  if (!userId) throw unauthorized("Session expired", "session_expired");
  const user = await findById(pool, userId);
  if (!user || user.status === "blocked") throw unauthorized("Session expired", "session_expired");
  return { user, refreshToken: await startSession(userId) };
}

export const endSession = (rawToken: string) => revokeRefreshByHash(pool, sha256(rawToken));

// Returns the raw token only so the caller can deliver it. Email delivery arrives with the notifications phase.
export async function createResetToken(userId: string): Promise<string> {
  const t = newToken();
  await insertReset(pool, userId, t.hash, minutes(RESET_TOKEN_TTL_MINUTES));
  return t.raw;
}

export async function requestReset(email: string): Promise<{ userId: string; token: string } | null> {
  const user = await findByEmail(pool, email);
  if (!user || user.status === "blocked") return null;
  return { userId: user.id, token: await createResetToken(user.id) };
}

export async function confirmReset(rawToken: string, newPassword: string) {
  const passwordHash = await hashPassword(newPassword);
  await withTx(async (db) => {
    const userId = await consumeReset(db, sha256(rawToken));
    if (!userId) throw badRequest("This reset link is invalid or expired", "reset_invalid");
    await updatePassword(db, userId, passwordHash);
    await revokeAllRefresh(db, userId);
  });
}
