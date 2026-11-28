#!/usr/bin/env node
// Runs the API's dev, build and start commands.
//
//   pnpm dev | build | start             reads .env if it exists (otherwise uses the host's environment variables)
//   pnpm dev --prod | build --prod | start --prod
//                                        reads .env.prod and nothing else
//
// In --prod mode the values in .env.prod win over anything already set in your shell, and any setting the API knows
// about (the keys in src/config/env.ts) that .env.prod does not define is removed from the environment, so it falls
// back to the code default instead of picking up a stray value from your terminal.
import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { constants } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { parseEnv } from "node:util";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const [command, ...rest] = process.argv.slice(2);
const prod = rest.includes("--prod");
const extra = rest.filter((a) => a !== "--prod");
const tag = prod ? `[${command} --prod]` : `[${command}]`;

// Run each tool's own script with node instead of the .bin shim. The shim is a .cmd file on Windows, which can only be
// started through a shell, and that is both deprecated in Node and fragile with arguments.
function binScript(pkg, name) {
  try {
    const { bin } = JSON.parse(readFileSync(join(root, "node_modules", pkg, "package.json"), "utf8"));
    return join(root, "node_modules", pkg, typeof bin === "string" ? bin : bin[name]);
  } catch {
    return fail(`${pkg} is not installed. Run pnpm install first.`);
  }
}
const COMMANDS = {
  dev: (envArgs) => [binScript("tsx", "tsx"), "watch", ...envArgs, "src/server.ts"],
  build: () => [binScript("typescript", "tsc"), "-p", "tsconfig.build.json"],
  start: (envArgs) => [...envArgs, "dist/server.js"],
};

function fail(message) {
  console.error(`${tag} ${message}`);
  process.exit(1);
}

if (typeof parseEnv !== "function") fail("This needs Node 20.12 or newer (node:util parseEnv).");
if (!COMMANDS[command]) fail(`Unknown command "${command ?? ""}". Use dev, build or start, optionally with --prod.`);

// Every setting the API reads, taken from the zod schema so this list cannot drift from it.
function schemaKeys() {
  try {
    const src = readFileSync(join(root, "src/config/env.ts"), "utf8");
    return [...src.matchAll(/^\s{2}([A-Z][A-Z0-9_]*):/gm)].map((m) => m[1]);
  } catch {
    return [];
  }
}

function loadProdEnv() {
  const file = join(root, ".env.prod");
  if (!existsSync(file)) fail(`.env.prod not found in ${root}. Copy .env.prod.example to .env.prod and fill it in.`);
  const text = readFileSync(file, "utf8");
  warnDuplicates(text);
  return parseEnv(text);
}

// When a key appears twice the last line wins, which is easy to miss in a long file.
function warnDuplicates(text) {
  const seen = new Map();
  text.split(/\r?\n/).forEach((line, i) => {
    const m = line.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_.]*)\s*=/);
    if (m) seen.set(m[1], [...(seen.get(m[1]) ?? []), i + 1]);
  });
  for (const [key, lines] of seen) {
    if (lines.length > 1) console.warn(`${tag} Warning: ${key} is set on lines ${lines.join(", ")} of .env.prod. The last one wins.`);
  }
}

// Checks .env.prod the way the server will, so a bad value fails the build instead of the first deploy.
async function checkProdEnv(vars) {
  const problems = [];
  if (vars.NODE_ENV && vars.NODE_ENV !== "production") problems.push(`NODE_ENV is "${vars.NODE_ENV}" in .env.prod; the live server must run with production`);
  for (const k of schemaKeys()) delete process.env[k];
  Object.assign(process.env, vars, { NODE_ENV: "production" });
  try {
    const { env } = await import(pathToFileURL(join(root, "dist/config/env.js")).href);
    const { productionProblems } = await import(pathToFileURL(join(root, "dist/config/production-checks.js")).href);
    if (!env.DEMO_MODE) problems.push(...productionProblems(env));
  } catch (err) {
    if (!Array.isArray(err?.issues)) throw err;
    problems.push(...err.issues.map((i) => `${i.path.join(".") || "env"}: ${i.message}`));
  }
  return problems;
}

let env = process.env;
// Locally the settings come from .env. On a host like Render there is no .env file, the platform injects the settings
// into the environment, and node exits with "not found" if we point --env-file at a file that is not there.
let envArgs = existsSync(join(root, ".env")) ? ["--env-file=.env"] : [];
if (envArgs.length === 0 && !prod) console.log(`${tag} No .env file found, using the environment as provided by the host.`);
let vars = {};
if (prod) {
  vars = loadProdEnv();
  env = { ...process.env };
  for (const k of schemaKeys()) delete env[k];
  Object.assign(env, vars);
  // `start --prod` runs the live server, so it runs in production mode unless the file says otherwise.
  if (command === "start" && !env.NODE_ENV) env.NODE_ENV = "production";
  envArgs = [];
  console.log(`${tag} Using .env.prod (${Object.keys(vars).length} variables). .env is not read.`);
  if (command === "dev") {
    console.warn(`${tag} Warning: this is your live configuration (real database, real payments).` + (vars.RUN_JOBS === "false" ? "" : " Background jobs will run too; set RUN_JOBS=false in .env.prod to stop that."));
  }
}

const child = spawn(process.execPath, [...COMMANDS[command](envArgs), ...extra], { cwd: root, env, stdio: "inherit" });

// The platform stops a deploy with SIGTERM. Pass it on so the server can finish in-flight requests (see src/server.ts).
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => child.kill(signal));

child.on("error", (err) => fail(`Could not start ${command}: ${err.message}`));
child.on("exit", async (code, signal) => {
  if (signal) process.exit(128 + (constants.signals[signal] ?? 1));
  if (code !== 0) process.exit(code ?? 1);
  if (prod && command === "build") {
    const problems = await checkProdEnv(vars);
    if (problems.length > 0) fail(`Built, but .env.prod is not ready for production:\n - ${problems.join("\n - ")}`);
    console.log(`${tag} .env.prod passes the production checks.`);
  }
  process.exit(0);
});
