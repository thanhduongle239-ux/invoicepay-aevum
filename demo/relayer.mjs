// InvoicePay gasless relayer — submits EIP-3009 `payWithAuthorization` for buyers
// who only signed off-chain. The buyer needs no tQDAY; the relayer pays gas.
//
// Guardrails (from the Aevum payment-flow skill — a relayer without them burns
// its own gas on other people's junk):
//   1. Only relays to the ONE InvoicePay address configured in INVOICEPAY.
//   2. Only the exact amount the invoice states (read on-chain, never trusted
//      from the request body) — a stranger cannot burn our gas with a 0.000001
//      tUSD8 payment.
//   3. Only unpaid invoices, only the invoice's own payer as `from`.
//   4. Signature window at most 1 hour; refuses expired / not-yet-valid auths.
//   5. Simulates (eth_call) before sending, so a bad signature fails free.
//   6. Skips an invoice already paid or already being relayed.
//   7. Rate-limit: max 10 relays per payer per hour (in-memory; move to Redis/DB
//      for multi-server deployments).
//   8. REFUSES to run on the real testnet (chain 44005) with a public anvil
//      default key — those keys are public, anyone could drain the relayer.
//   9. Sends legacy (type 0) transactions, as Aevum requires.
//
// Run:  RELAYER_KEY=0x... INVOICEPAY=0x... RPC_URL=http://127.0.0.1:8555 node demo/relayer.mjs
//       (on the fork, RELAYER_KEY can be an anvil default key, e.g. account #2;
//        on testnet, fund a FRESH throwaway key with faucet tQDAY first.)
// API:  GET  /health -> { ok, chainId, invoicePay, relayer }
//       POST /relay  { invoicePay, invoiceId, from, amount, validAfter, validBefore, v, r, s }
//                    -> { ok, txHash } | { ok:false, error }
import http from "node:http";
import { ethers } from "ethers";

const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8555";
const INVOICEPAY = (process.env.INVOICEPAY || "").toLowerCase();
const RELAYER_KEY = process.env.RELAYER_KEY || "";
const PORT = Number(process.env.PORT || 8787);

// The 10 public anvil default accounts — never acceptable on a real network.
const ANVIL_ACCOUNTS = new Set(
  [
    "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266",
    "0x70997970c51812dc3a010c7d01b50e0d17dc79c8",
    "0x3c44cdddb6a900fa2b585dd299e03d12fa4293bc",
    "0x90f79bf6eb2c4f870365e785982e1f101e93b906",
    "0x15d34aaf54267db7d7c367839aaf71a00a2c6a65",
    "0x9965507d1a55bcc2695c58ba16fb37d819b0a4dc",
    "0x976ea74026e726554db657fa54763abd0c3a0aa9",
    "0x14dc79964da2c08b23698b3d3cc7ca32193d9955",
    "0x23618e81e3f5cdf7f54c3d65f7fbc0a9f7fb32",
    "0xa0ee7a142d267c1f36714e4a8f75612f20a79720",
  ].map((a) => a.toLowerCase())
);

const INVOICEPAY_ABI = [
  // invoiceOf returns a STRUCT — declare it as a tuple, or ethers v6 fails to
  // decode the result (BAD_DATA). Individual outputs do not match the encoding.
  "function invoiceOf(bytes32) view returns (tuple(address payer, uint256 amount, uint64 dueAt, uint64 paidAt, uint8 status, string memo))",
  "function payWithAuthorization(bytes32 invoiceId, uint256 validAfter, uint256 validBefore, uint8 v, bytes32 r, bytes32 s)",
  "function authorizationNonce(bytes32) view returns (bytes32)",
];

const provider = new ethers.JsonRpcProvider(RPC_URL);
const wallet = new ethers.Wallet(RELAYER_KEY, provider);
const pay = new ethers.Contract(INVOICEPAY, INVOICEPAY_ABI, provider);

// Chain id, resolved once at startup (with retries — the egress proxy
// occasionally 403s/EPROTOs and must never kill the process). /health
// serves this cached value and makes NO rpc call, so health polls can
// never crash the relayer. Falls back to the known Aevum testnet id.
let cachedChainId = Number(process.env.CHAIN_ID || 44005);
async function resolveChainId() {
  for (let attempt = 1; attempt <= 5; attempt++) {
    try {
      cachedChainId = Number((await provider.getNetwork()).chainId);
      return;
    } catch (err) {
      console.error(`getNetwork attempt ${attempt}/5 failed: ${err?.code || err?.message || err}`);
      await new Promise((r) => setTimeout(r, 2000));
    }
  }
  console.error(`getNetwork failed after 5 attempts — using cached chainId ${cachedChainId}`);
}

// Belt and braces: one bad RPC must never kill the process again. Log
// and keep serving; the /relay handler already returns 500 on RPC errors.
process.on("unhandledRejection", (err) => {
  console.error("unhandledRejection (ignored, staying up):", err?.message || err);
});
process.on("uncaughtException", (err) => {
  console.error("uncaughtException (ignored, staying up):", err?.message || err);
});

const inflight = new Set(); // invoiceIds currently being relayed
const perPayer = new Map(); // payer -> [timestamps of relays in the last hour]

function rateLimited(payer) {
  const now = Date.now();
  const list = (perPayer.get(payer) || []).filter((t) => now - t < 3600_000);
  if (list.length >= 10) return true;
  list.push(now);
  perPayer.set(payer, list);
  return false;
}

function sendJson(res, code, obj) {
  res.writeHead(code, { "Content-Type": "application/json" });
  res.end(JSON.stringify(obj));
}

const server = http.createServer(async (req, res) => {
  if (req.method === "GET" && req.url === "/health") {
    // No RPC call here on purpose — serves the cached chain id so a
    // transient proxy/RPC failure can never crash the relayer.
    return sendJson(res, 200, {
      ok: true,
      chainId: cachedChainId,
      invoicePay: INVOICEPAY,
      relayer: wallet.address,
    });
  }
  if (req.method !== "POST" || req.url !== "/relay") {
    return sendJson(res, 404, { ok: false, error: "not found (use POST /relay or GET /health)" });
  }

  let body;
  try {
    body = JSON.parse(await new Promise((resolve, reject) => {
      let data = "";
      req.on("data", (c) => (data += c));
      req.on("end", () => resolve(data));
      req.on("error", reject);
    }));
  } catch {
    return sendJson(res, 400, { ok: false, error: "invalid JSON" });
  }

  const { invoicePay, invoiceId, from, amount, validAfter, validBefore, v, r, s } = body;
  try {
    // Guardrail 1: only our own InvoicePay.
    if (!invoicePay || invoicePay.toLowerCase() !== INVOICEPAY) {
      return sendJson(res, 400, { ok: false, error: "unknown invoicePay contract" });
    }
    // Guardrail 2+3: read the invoice on-chain; amount/payer come from the
    // contract, never from the request.
    const inv = await pay.invoiceOf(invoiceId);
    // ethers v6 returns uints as BigInt — compare as numbers, never `=== 0`.
    const status = Number(inv.status);
    if (status === 0) return sendJson(res, 400, { ok: false, error: "invoice does not exist" });
    if (status !== 1) return sendJson(res, 400, { ok: false, error: "invoice not unpaid" });
    if (inv.payer.toLowerCase() !== String(from).toLowerCase()) {
      return sendJson(res, 400, { ok: false, error: "from is not the invoice payer" });
    }
    if (BigInt(amount) !== inv.amount) {
      return sendJson(res, 400, { ok: false, error: "amount does not match the invoice" });
    }
    // Guardrail 4: signature window at most 1 hour, currently valid.
    // (The window is measured from NOW, not from validAfter — validAfter is
    // usually 0, which would make `validBefore - validAfter` meaningless.
    // What matters is the signature must not stay usable for > 1 hour.)
    const nowSec = Math.floor(Date.now() / 1000);
    if (Number(validBefore) - nowSec > 3600) {
      return sendJson(res, 400, { ok: false, error: "signature valid for over 1 hour" });
    }
    if (!(Number(validAfter) <= nowSec && nowSec < Number(validBefore))) {
      return sendJson(res, 400, { ok: false, error: "signature not currently valid" });
    }
    // Guardrail 6: one relay per invoice at a time.
    const key = String(invoiceId).toLowerCase();
    if (inflight.has(key)) return sendJson(res, 409, { ok: false, error: "already relaying this invoice" });
    // Guardrail 7: rate limit.
    if (rateLimited(String(from).toLowerCase())) {
      return sendJson(res, 429, { ok: false, error: "rate limited: max 10 relays/payer/hour" });
    }
    inflight.add(key);
    try {
      const tx = await pay
        .connect(wallet)
        .payWithAuthorization.staticCall(invoiceId, validAfter, validBefore, v, r, s)
        .then(
          async () => {
            // Guardrail 5 passed (simulate OK) — send the real legacy tx.
            const sent = await pay
              .connect(wallet)
              .payWithAuthorization(invoiceId, validAfter, validBefore, v, r, s, { type: 0 });
            return sent;
          },
          (err) => {
            throw new Error("simulate failed: " + (err?.reason || err?.message || err));
          }
        );
      const receipt = await tx.wait();
      return sendJson(res, 200, { ok: true, txHash: receipt.hash });
    } finally {
      inflight.delete(key);
    }
  } catch (err) {
    return sendJson(res, 500, { ok: false, error: String(err?.reason || err?.message || err) });
  }
});

await resolveChainId();
const chainId = cachedChainId;
// Guardrail 8: never run on the real testnet with a public anvil key.
if (chainId === 44005 && ANVIL_ACCOUNTS.has(wallet.address.toLowerCase())) {
  console.error(`REFUSED: relayer key ${wallet.address} is a public anvil account; not allowed on testnet.`);
  process.exit(1);
}
if (!INVOICEPAY) {
  console.error("REFUSED: set INVOICEPAY to the deployed InvoicePay address.");
  process.exit(1);
}
server.listen(PORT, () => {
  console.log(`InvoicePay relayer on :${PORT} — chain ${chainId}, InvoicePay ${INVOICEPAY}, relayer ${wallet.address}`);
});
