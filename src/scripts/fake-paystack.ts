import { createHmac } from "node:crypto";
import { createServer } from "node:http";

// Local stand-in for Paystack so checkout can be developed without keys or internet.
// Point the API at it: PAYSTACK_BASE_URL=http://localhost:4100 and any PAYSTACK_SECRET_KEY.
// Open the authorization_url it returns to "pay", fail or close, like the real hosted page.
const PORT = Number(process.env.FAKE_PAYSTACK_PORT ?? 4100);
const SECRET = process.env.PAYSTACK_SECRET_KEY ?? "sk_test_fake";
const WEBHOOK = process.env.FAKE_WEBHOOK_URL ?? "http://localhost:4000/webhooks/paystack";
const BASE = `http://localhost:${PORT}`;

type Tx = { amount: number; email: string; callback: string; status: "ongoing" | "success" | "failed" | "abandoned"; paidAt?: string };
const txs = new Map<string, Tx>();

const json = (res: import("node:http").ServerResponse, code: number, body: unknown) => {
  res.writeHead(code, { "content-type": "application/json" });
  res.end(JSON.stringify(body));
};

async function body(req: import("node:http").IncomingMessage): Promise<Record<string, unknown>> {
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  try { return JSON.parse(Buffer.concat(chunks).toString() || "{}"); } catch { return {}; }
}

async function sendWebhook(ref: string) {
  const payload = JSON.stringify({ event: "charge.success", data: { reference: ref } });
  const signature = createHmac("sha512", SECRET).update(payload).digest("hex");
  await fetch(WEBHOOK, { method: "POST", headers: { "content-type": "application/json", "x-paystack-signature": signature }, body: payload }).catch(() => null);
}

// ---- Transfers (Phase 4) ----
// Test helpers: /_transfer/:ref/:status?webhook=1 settles a transfer (success, failed, reversed). /_mode/:mode makes
// POST /transfer answer "balance" (insufficient balance, a refusal), "down" (HTTP 503) or "ok".
type Transfer = { amount: number; recipient: string; status: "pending" | "success" | "failed" | "reversed"; code: string; reason?: string };
const transfers = new Map<string, Transfer>();
let mode: "ok" | "balance" | "down" = "ok";
const BANKS = [
  { name: "Access Bank", code: "044" }, { name: "GTBank", code: "058" }, { name: "First Bank of Nigeria", code: "011" },
  { name: "Zenith Bank", code: "057" }, { name: "Kuda Microfinance Bank", code: "50211" },
].map((b, id) => ({ ...b, id, slug: b.name.toLowerCase().replace(/\W+/g, "-"), active: true, type: "nuban", country: "Nigeria", currency: "NGN" }));

async function sendTransferWebhook(ref: string, event: string) {
  const payload = JSON.stringify({ event, data: { reference: ref } });
  const signature = createHmac("sha512", SECRET).update(payload).digest("hex");
  await fetch(WEBHOOK, { method: "POST", headers: { "content-type": "application/json", "x-paystack-signature": signature }, body: payload }).catch(() => null);
}

createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", BASE);
  const parts = url.pathname.split("/").filter(Boolean);

  if (req.method === "GET" && url.pathname === "/bank") {
    const perPage = Number(url.searchParams.get("perPage") ?? 50);
    const page = Number(url.searchParams.get("page") ?? 1);
    return json(res, 200, { status: true, data: BANKS.slice((page - 1) * perPage, page * perPage) });
  }
  if (req.method === "GET" && url.pathname === "/bank/resolve") {
    const n = url.searchParams.get("account_number") ?? "";
    // Accounts ending in 000 do not exist, like a mistyped number at a real bank.
    if (!/^\d{10}$/.test(n) || n.endsWith("000")) return json(res, 422, { status: false, message: "Could not resolve account name. Check parameters or try again." });
    return json(res, 200, { status: true, data: { account_number: n, account_name: `TEST ACCOUNT ${n.slice(-4)}` } });
  }
  if (req.method === "POST" && url.pathname === "/transferrecipient") {
    const b = await body(req);
    return json(res, 201, { status: true, data: { recipient_code: `RCP_${b.bank_code}_${b.account_number}`, details: { account_name: b.name } } });
  }
  if (req.method === "POST" && url.pathname === "/transfer") {
    if (mode === "down") return json(res, 503, { status: false, message: "Service unavailable" });
    const b = await body(req);
    if (mode === "balance") return json(res, 400, { status: false, message: "Your balance is not enough to fulfil this request" });
    const ref = String(b.reference);
    if (transfers.has(ref)) return json(res, 400, { status: false, message: "Transfer with this reference already exists" });
    const t: Transfer = { amount: Number(b.amount), recipient: String(b.recipient), status: "pending", code: `TRF_${ref}` };
    transfers.set(ref, t);
    return json(res, 200, { status: true, message: "Transfer has been queued", data: { reference: ref, transfer_code: t.code, status: "pending", amount: t.amount } });
  }
  if (req.method === "GET" && parts[0] === "transfer" && parts[1] === "verify") {
    const t = transfers.get(decodeURIComponent(parts[2] ?? ""));
    if (!t) return json(res, 404, { status: false, message: "Transfer not found" });
    return json(res, 200, { status: true, data: { status: t.status, transfer_code: t.code, amount: t.amount, reason: t.reason } });
  }
  if (parts[0] === "_mode" && parts[1]) { mode = parts[1] as typeof mode; return json(res, 200, { mode }); }
  if (parts[0] === "_transfer" && parts[1] && parts[2]) {
    const t = transfers.get(parts[1]);
    if (!t) return json(res, 404, { status: false });
    t.status = parts[2] as Transfer["status"];
    if (t.status !== "success") t.reason = "Test failure";
    if (url.searchParams.get("webhook")) await sendTransferWebhook(parts[1], `transfer.${t.status}`);
    return json(res, 200, { ok: true });
  }

  if (req.method === "POST" && url.pathname === "/transaction/initialize") {
    const b = await body(req);
    const ref = String(b.reference);
    txs.set(ref, { amount: Number(b.amount), email: String(b.email), callback: String(b.callback_url), status: "ongoing" });
    return json(res, 200, { status: true, message: "ok", data: { access_code: `ac_${ref}`, authorization_url: `${BASE}/pay/${ref}`, reference: ref } });
  }

  if (req.method === "GET" && parts[0] === "transaction" && parts[1] === "verify") {
    const tx = txs.get(decodeURIComponent(parts[2] ?? ""));
    if (!tx) return json(res, 404, { status: false, message: "Transaction reference not found" });
    return json(res, 200, { status: true, data: { status: tx.status, amount: tx.amount, currency: "NGN", paid_at: tx.paidAt } });
  }

  // Test helper: /_set/:ref/:status changes a transaction without a redirect (add ?webhook=1 to also send the webhook).
  if (parts[0] === "_set" && parts[1] && parts[2]) {
    const tx = txs.get(parts[1]);
    if (!tx) return json(res, 404, { status: false });
    tx.status = parts[2] as Tx["status"];
    if (tx.status === "success") tx.paidAt = new Date().toISOString();
    if (url.searchParams.get("amount")) tx.amount = Number(url.searchParams.get("amount"));
    if (url.searchParams.get("webhook")) await sendWebhook(parts[1]);
    return json(res, 200, { ok: true });
  }

  if (parts[0] === "pay" && parts[1]) {
    const ref = parts[1];
    const tx = txs.get(ref);
    if (!tx) { res.writeHead(404); return res.end("Unknown transaction"); }
    const outcome = parts[2];
    if (!outcome) {
      res.writeHead(200, { "content-type": "text/html" });
      return res.end(`<body style="font-family:sans-serif;max-width:420px;margin:60px auto"><h2>Fake Paystack</h2><p>${tx.email}<br><b>NGN ${(tx.amount / 100).toLocaleString()}</b><br><small>${ref}</small></p>
        <p><a href="/pay/${ref}/success">Pay successfully</a></p><p><a href="/pay/${ref}/failed">Fail the payment</a></p><p><a href="/pay/${ref}/abandoned">Close without paying</a></p></body>`);
    }
    tx.status = outcome as Tx["status"];
    if (tx.status === "success") { tx.paidAt = new Date().toISOString(); await sendWebhook(ref); }
    res.writeHead(302, { location: `${tx.callback}?reference=${encodeURIComponent(ref)}&trxref=${encodeURIComponent(ref)}` });
    return res.end();
  }

  json(res, 404, { status: false, message: "Not found" });
}).listen(PORT, () => console.log(`Fake Paystack on ${BASE}`));
