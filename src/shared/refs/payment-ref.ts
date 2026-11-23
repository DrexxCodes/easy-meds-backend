import { randomInt } from "node:crypto";

// ezm-{unix ms}-{3 random upper-case letters}. Callers retry on a unique violation.
export function newPaymentRef(now = Date.now()): string {
  let letters = "";
  for (let i = 0; i < 3; i++) letters += String.fromCharCode(65 + randomInt(26));
  return `ezm-${now}-${letters}`;
}
