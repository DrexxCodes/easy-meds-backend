import { buildApp } from "./app.js";
import { env } from "./config/env.js";
import { startJobs } from "./jobs/index.js";

const app = await buildApp();
if (env.RUN_JOBS) startJobs(app.log);
await app.listen({ port: env.PORT, host: "0.0.0.0" });
