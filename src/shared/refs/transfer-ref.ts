import { randomInt } from "node:crypto";

// Paystack accepts only lower case letters, digits, "-" and "_" in a transfer reference, 16 to 50 characters.
// ezw-{unix ms}-{3 random lower-case letters}, for example ezw-1764000000000-kqa. Callers retry on a unique violation.
export function newTransferRef(now = Date.now()): string {
  let letters = "";
  for (let i = 0; i < 3; i++) letters += String.fromCharCode(97 + randomInt(26));
  return `ezw-${now}-${letters}`;
}

export const isTransferRef = (ref: string): boolean => /^ezw-\d{10,}-[a-z]{3}$/.test(ref);
