import { randomUUID } from "node:crypto";

// Everything that must never reach a log line: credentials, sign-in cookies, tokens, passwords, Paystack signatures and bank details.
export const REDACT_PATHS = [
  "req.headers.cookie",
  "req.headers.authorization",
  'req.headers["x-paystack-signature"]',
  'res.headers["set-cookie"]',
  "*.password",
  "*.newPassword",
  "*.accountNumber",
  "*.access_token",
  "*.refresh_token",
  "*.licenceNumber",
];

export const loggerOptions = (isProd: boolean) => ({
  level: isProd ? "info" : "debug",
  redact: { paths: REDACT_PATHS, censor: "[redacted]" },
});

// A caller may supply x-request-id so a trace can span a proxy and the API, but only a short plain token is accepted.
// Anything else is replaced, so the header cannot be used to forge log lines.
const SAFE_ID = /^[A-Za-z0-9_-]{8,64}$/;
export function requestId(incoming: unknown): string {
  return typeof incoming === "string" && SAFE_ID.test(incoming) ? incoming : randomUUID();
}
