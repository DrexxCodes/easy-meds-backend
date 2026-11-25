import type { FastifyBaseLogger } from "fastify";

// Runs `task` every `everyMs` inside the API process, never two at once and never crashing the server.
// One API instance is enough because every task is idempotent and takes row locks. Returns a stop function.
export function every(name: string, everyMs: number, task: () => Promise<unknown>, log: FastifyBaseLogger): () => void {
  let running = false;
  const timer = setInterval(async () => {
    if (running) return;
    running = true;
    try {
      await task();
    } catch (err) {
      log.error({ err, job: name }, "background job failed");
    } finally {
      running = false;
    }
  }, everyMs);
  timer.unref();
  return () => clearInterval(timer);
}
