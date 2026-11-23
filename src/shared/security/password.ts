import { hash, verify } from "@node-rs/argon2";
import { createHash, randomBytes } from "node:crypto";

export const hashPassword = (plain: string) => hash(plain);
export const verifyPassword = (hashed: string, plain: string) => verify(hashed, plain);

export const sha256 = (value: string) => createHash("sha256").update(value).digest("hex");

export function newToken(): { raw: string; hash: string } {
  const raw = randomBytes(32).toString("base64url");
  return { raw, hash: sha256(raw) };
}
