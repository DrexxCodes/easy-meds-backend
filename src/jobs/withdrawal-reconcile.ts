import type { FastifyBaseLogger } from "fastify";
import { reconcileWithdrawals } from "../modules/withdrawals/service.js";
import { every } from "./runner.js";

// Asks Paystack about transfers that are still open after a couple of minutes, so a missed webhook never leaves
// a withdrawal hanging and a transfer that never reached Paystack gives the money back.
export const startWithdrawalReconcileJob = (log: FastifyBaseLogger) => every("withdrawal-reconcile", 2 * 60_000, () => reconcileWithdrawals(log), log);
