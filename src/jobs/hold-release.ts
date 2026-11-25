import type { FastifyBaseLogger } from "fastify";
import { releaseHolds } from "../modules/payments/service.js";
import { every } from "./runner.js";

// Moves payments from held to payable once their hold period has passed. Bookkeeping for the status trail only:
// what a wholesaler can withdraw is always worked out from the ledger, so a late run never delays a payout.
export const startHoldReleaseJob = (log: FastifyBaseLogger) => every("hold-release", 5 * 60_000, () => releaseHolds(log), log);
