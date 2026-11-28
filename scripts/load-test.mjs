#!/usr/bin/env node
// A small load test with no dependencies. Run it against staging, never against live payments.
//   node scripts/load-test.mjs --base https://staging-api.easymeds.ng --seconds 60 --concurrency 30 --p95 800 --errors 1
// It hits the public read paths a busy day is mostly made of (catalogue, categories, product pages, stores) and /ready,
// then prints throughput, latency percentiles and the error rate. It exits 1 when p95 or the error rate is over the limit.
// Pass --product <uuid> and --store <slug> to include a product page and a store page.

const arg = (name, fallback) => {
  const i = process.argv.indexOf(`--${name}`);
  return i > -1 && process.argv[i + 1] ? process.argv[i + 1] : fallback;
};

const base = arg("base", "http://localhost:4000").replace(/\/$/, "");
const seconds = Number(arg("seconds", "30"));
const concurrency = Number(arg("concurrency", "20"));
const p95Limit = Number(arg("p95", "800"));
const errorLimit = Number(arg("errors", "1")); // percent
const product = arg("product", "");
const store = arg("store", "");

const paths = ["/ready", "/categories", "/products", "/products?q=para", "/products?page=2&pageSize=20"];
if (product) paths.push(`/products/${product}`);
if (store) paths.push(`/stores/${store}`, `/stores/${store}/products`);

export function percentile(sorted, p) {
  if (sorted.length === 0) return 0;
  return sorted[Math.min(sorted.length - 1, Math.ceil((p / 100) * sorted.length) - 1)];
}

const latencies = [];
const byStatus = new Map();
let errors = 0;
let rateLimited = 0;

async function worker(until) {
  while (Date.now() < until) {
    const path = paths[Math.floor(Math.random() * paths.length)];
    const started = performance.now();
    try {
      const res = await fetch(base + path, { headers: { "x-request-id": `load-${Math.random().toString(36).slice(2, 12)}` } });
      await res.arrayBuffer();
      latencies.push(performance.now() - started);
      byStatus.set(res.status, (byStatus.get(res.status) ?? 0) + 1);
      if (res.status === 429) rateLimited++;
      else if (res.status >= 500 || res.status === 404) errors++;
    } catch {
      errors++;
      byStatus.set("network", (byStatus.get("network") ?? 0) + 1);
    }
  }
}

console.log(`Load test: ${base}, ${concurrency} workers for ${seconds}s over ${paths.length} paths`);
const t0 = Date.now();
await Promise.all(Array.from({ length: concurrency }, () => worker(t0 + seconds * 1000)));
const elapsed = (Date.now() - t0) / 1000;

const sorted = latencies.sort((a, b) => a - b);
const total = sorted.length + (byStatus.get("network") ?? 0);
const errorRate = total === 0 ? 100 : (errors / total) * 100;
const p95 = percentile(sorted, 95);
console.log(`requests   ${total} (${(total / elapsed).toFixed(1)}/s)`);
console.log(`latency ms p50 ${percentile(sorted, 50).toFixed(0)}  p95 ${p95.toFixed(0)}  p99 ${percentile(sorted, 99).toFixed(0)}  max ${(sorted.at(-1) ?? 0).toFixed(0)}`);
console.log(`status     ${[...byStatus].map(([k, v]) => `${k}:${v}`).join("  ")}`);
console.log(`errors     ${errorRate.toFixed(2)}% (limit ${errorLimit}%), rate limited ${rateLimited}`);
if (rateLimited > total * 0.05) console.log("note: many 429s. The test is hitting the per-IP rate limit, so run it from several IPs or raise the limit on staging.");

const failed = p95 > p95Limit || errorRate > errorLimit;
console.log(failed ? `FAILED: p95 limit ${p95Limit}ms, error limit ${errorLimit}%` : "PASSED");
process.exit(failed ? 1 : 0);
