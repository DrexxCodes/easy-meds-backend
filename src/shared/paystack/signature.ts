import { createHmac, timingSafeEqual } from "node:crypto";

// Paystack signs the raw request body with HMAC SHA512 using the secret key.
export function isValidSignature(rawBody: string, signature: string | undefined, secret: string): boolean {
  if (!signature) return false;
  const expected = createHmac("sha512", secret).update(rawBody).digest("hex");
  const a = Buffer.from(expected);
  const b = Buffer.from(signature);
  return a.length === b.length && timingSafeEqual(a, b);
}
