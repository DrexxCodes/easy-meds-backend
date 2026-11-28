import { buildApp } from "./app.js";
import { env } from "./config/env.js";
import { productionProblems } from "./config/production-checks.js";
import { startJobs } from "./jobs/index.js";

const problems = productionProblems(env);
if (problems.length > 0) {
  if (env.DEMO_MODE) {
    console.warn(`DEMO_MODE is on, starting anyway. These would block a real launch:\n - ${problems.join("\n - ")}`);
  } else {
    console.error(`Refusing to start in production:\n - ${problems.join("\n - ")}`);
    process.exit(1);
  }
}

const app = await buildApp();
const stopJobs = env.RUN_JOBS ? startJobs(app.log) : () => {};
await app.listen({ port: env.PORT, host: "0.0.0.0" });

// On a deploy the platform sends SIGTERM. Stop the jobs, let in-flight requests (a checkout, a payout) finish, then exit.
// If that takes longer than 15 seconds something is stuck, so leave anyway; every job and money step is safe to repeat.
let closing = false;
async function shutdown(signal: string) {
  if (closing) return;
  closing = true;
  app.log.info({ signal }, "shutting down");
  const force = setTimeout(() => process.exit(1), 15_000);
  force.unref();
  stopJobs();
  try {
    await app.close();
    process.exit(0);
  } catch (err) {
    app.log.error({ err }, "error while closing");
    process.exit(1);
  }
}
process.on("SIGTERM", () => void shutdown("SIGTERM"));
process.on("SIGINT", () => void shutdown("SIGINT"));
