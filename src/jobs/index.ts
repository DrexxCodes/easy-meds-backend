import type { FastifyBaseLogger } from "fastify";
import { startExpireJob } from "./expire-payments.js";
import { startHoldReleaseJob } from "./hold-release.js";
import { startRollupReconcileJob } from "./rollup-reconcile.js";
import { startWithdrawalReconcileJob } from "./withdrawal-reconcile.js";

// Starts every background job. Returns one function that stops them all.
export function startJobs(log: FastifyBaseLogger): () => void {
  const stops = [startExpireJob(log), startHoldReleaseJob(log), startWithdrawalReconcileJob(log), startRollupReconcileJob(log)];
  return () => stops.forEach((stop) => stop());
}
