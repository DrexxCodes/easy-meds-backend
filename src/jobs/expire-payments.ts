import type { FastifyBaseLogger } from "fastify";
import { expireStalePayments } from "../modules/payments/service.js";
import { every } from "./runner.js";

// Closes checkouts nobody finished. Closing a payment is idempotent and row-locked.
export const startExpireJob = (log: FastifyBaseLogger) => every("expire-payments", 5 * 60_000, () => expireStalePayments(log), log);
