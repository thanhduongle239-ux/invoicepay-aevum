// record-video.mjs — records the InvoicePay demo video on Aevum testnet.
// Drives the demo UI in headless Chromium with an EIP-1193 shim backed by
// real keys (merchant = deployer, buyer = fresh funded key). Every tx and
// signature is real; there are no MetaMask popups because the shim signs in
// Node — the on-screen log is the proof of the gasless step.
// Usage: node demo/record-video.mjs
// Output: ~/workspace/your_files/aevum-demo-video/invoicepay-raw.webm + timeline.json
import { chromium } from "playwright";
import { ethers } from "ethers";
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";

const RPC = "https://rpc-test.qday.info";
const PAY = "0x8761FCa68debAFdf8417F4c5734d209978d49892";
const TUSD8 = "0x456569838f1d43009A91ebA4263147Afd7233483";
const UI = "http://127.0.0.1:8123/index.html";
const OUT_DIR = "/home/hatch/workspace/your_files/aevum-demo-video";
mkdirSync(OUT_DIR, { recursive: true });

// ---- keys (never printed, never sent to the page) ----
const env = Object.fromEntries(
  readFileSync("/home/hatch/workspace/aevum-build/.env", "utf8")
    .split("\n")
    .filter((l) => l.includes("="))
    .map((l) => {
      const i = l.indexOf("=");
      return [l.slice(0, i).trim(), l.slice(i + 1).trim()];
    })
);
const localKeys = JSON.parse(
  readFileSync("/home/hatch/workspace/aevum-build/.keys.local.json", "utf8")
);
const provider = new ethers.JsonRpcProvider(RPC);
const wallets = new Map();
for (const key of [env.DEPLOYER_KEY, localKeys.buyer.key]) {
  const w = new ethers.Wallet(key, provider);
  wallets.set(w.address.toLowerCase(), w);
}
const DEPLOYER = new ethers.Wallet(env.DEPLOYER_KEY, provider).address;
const BUYER = localKeys.buyer.address;
let active = DEPLOYER.toLowerCase();

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const timeline = [];
const t0 = Date.now();
const mark = (label) => {
  const t = (Date.now() - t0) / 1000;
  timeline.push({ t: +t.toFixed(2), label });
  console.log(`[${t.toFixed(1)}s] ${label}`);
};

const proxy = ""; // headless Chromium cannot tunnel through the sandbox egress
// proxy (ERR_TUNNEL_CONNECTION_FAILED), so the browser stays offline:
// - the ethers CDN bundle is served locally via page.route (vendor/ethers.min.js)
// - the explorer shot is rendered locally from LIVE explorer API data
//   (explorer-test.qday.info/api/v2, fetched by Node), because the real
//   explorer page cannot load in this browser. All data shown is real.
const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1280, height: 720 },
  recordVideo: { dir: OUT_DIR, size: { width: 1280, height: 720 } },
});
const page = await context.newPage();
page.on("pageerror", (e) => console.log("PAGE ERROR:", e.message));
page.on("console", (m) => {
  if (m.type() === "error") console.log("CONSOLE ERROR:", m.text().slice(0, 300));
});
// Serve the ethers browser bundle locally (the CDN is unreachable from the
// headless browser); index.html itself is untouched.
await page.route(
  "https://cdn.jsdelivr.net/npm/ethers@6.13.2/dist/ethers.min.js",
  (route) =>
    route.fulfill({
      path: "/home/hatch/workspace/aevum-build/demo/vendor/ethers.min.js",
      contentType: "text/javascript",
    })
);

// The headless browser cannot fetch localhost either (sandbox egress proxy
// intercepts it — probe: fetch to 127.0.0.1:8787 fails "Failed to fetch").
// Route the relayer POST through Node instead: the UI code is untouched,
// the signature and the relay submission are still 100% real — only the
// transport of the POST is bridged, same pattern as the ethers bundle above.
await page.route("http://127.0.0.1:8787/relay", async (route) => {
  const res = await fetch("http://127.0.0.1:8787/relay", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: route.request().postData(),
  });
  await route.fulfill({
    status: res.status,
    contentType: "application/json",
    body: await res.text(),
  });
});

// If any step throws, still close the browser so Playwright finalizes the
// video file instead of leaving a truncated webm.
let __closed = false;
const __closeBrowser = async () => {
  if (__closed) return;
  __closed = true;
  try { await context.close(); } catch {}
  try { await browser.close(); } catch {}
};
process.on("uncaughtException", async (e) => {
  console.error("FATAL:", e.message);
  await __closeBrowser();
  process.exit(1);
});

// ---- Node-side wallet bridge ----
await context.exposeFunction("__rpc", (method, params) => provider.send(method, params));
await context.exposeFunction("__setActive", (addr) => {
  active = addr.toLowerCase();
  return active;
});
await context.exposeFunction("__sendTx", async (tx) => {
  const w = wallets.get(active);
  if (!w) throw new Error("no wallet for active account");
  const req = { to: tx.to, data: tx.data, value: tx.value ?? 0, type: 0, chainId: 44005 };
  if (tx.gasLimit) req.gasLimit = tx.gasLimit;
  if (tx.gasPrice) req.gasPrice = tx.gasPrice;
  if (tx.nonce !== undefined && tx.nonce !== null) req.nonce = tx.nonce;
  const sent = await w.sendTransaction(req);
  return sent.hash;
});
await context.exposeFunction("__signTypedData", async (_addr, dataJson) => {
  const w = wallets.get(active);
  if (!w) throw new Error("no wallet for active account");
  const data = JSON.parse(dataJson);
  const types = { ...data.types };
  delete types.EIP712Domain;
  return w.signTypedData(data.domain, types, data.message); // ethers v6: _signTypedData does not exist (v5 name) — was the gasless failure in runs 1–5
});

// ---- EIP-1193 shim (runs before page scripts) ----
await context.addInitScript((deployerAddr) => {
  window.__activeAddress = deployerAddr;
  window.ethereum = {
    isMetaMask: true,
    async request({ method, params = [] }) {
      const active = () => window.__activeAddress;
      switch (method) {
        case "eth_requestAccounts":
        case "eth_accounts":
          return [active()];
        case "eth_chainId":
          return "0xabe5"; // 44005 — was 0xac45 (44101): wrong chainId made the
          // EIP-3009 domain invalid, so the relayer's simulate rejected every
          // gasless signature and the UI timed out waiting for #payResult.
        case "net_version":
          return "44005";
        case "wallet_switchEthereumChain":
        case "wallet_addEthereumChain":
          return null;
        case "eth_sendTransaction":
          return window.__sendTx(params[0]);
        case "eth_signTypedData_v4":
        case "eth_signTypedData":
          return window.__signTypedData(params[0], params[1]);
        default:
          return window.__rpc(method, params);
      }
    },
    on() {},
    removeListener() {},
    removeAllListeners() {},
  };
}, DEPLOYER);

const setActive = async (addr) => {
  await page.evaluate((a) => {
    window.__activeAddress = a;
  }, addr);
  await page.evaluate((a) => window.__setActive(a), addr);
  mark("active account -> " + addr.slice(0, 10) + "…");
};

const scrollTo = async (selector) => {
  await page.evaluate((sel) => {
    document.querySelector(sel)?.scrollIntoView({ behavior: "smooth", block: "center" });
  }, selector);
  await page.waitForTimeout(900);
};
const waitText = (selector, needle, timeout = 90000) =>
  page.waitForFunction(
    ({ sel, n }) => document.querySelector(sel)?.textContent?.includes(n),
    { sel: selector, n: needle },
    { timeout }
  );
// Clear a result field before the action that fills it, so waitText cannot
// return immediately on the previous step's stale text.
const clearText = (selector) =>
  page.evaluate((sel) => {
    const el = document.querySelector(sel);
    if (el) el.textContent = "";
  }, selector);

mark("goto UI");
await page.goto(UI, { waitUntil: "networkidle", timeout: 60000 });
await page.waitForTimeout(1500);

// --- Shot 1: merchant creates invoice 1 (2.5 tUSD8) ---
await page.click("#addTestnet");
await waitText("#log", "switched to Aevum", 30000);
await page.click("#connect");
await waitText("#account", DEPLOYER.slice(0, 10), 30000);
mark("connected as merchant (deployer)");
await page.fill("#payer", BUYER);
await page.fill("#amount", "2.5");
await page.fill("#memo", "Logo design — March");
await scrollTo("#create");
await clearText("#created");
await page.click("#create");
await waitText("#created", "Invoice ID:", 90000);
const created1 = await page.textContent("#created");
const inv1 = created1.match(/Invoice ID: (0x[0-9a-fA-F]{64})/)[1];
mark("invoice 1 created: " + inv1.slice(0, 18) + "…");
await scrollTo("#created");
await page.waitForTimeout(2500);

// --- Shot 2: buyer pays standard ---
await setActive(BUYER);
await page.click("#connect");
await waitText("#account", BUYER.slice(0, 10), 30000);
mark("connected as buyer");
await scrollTo("#lookupId");
await page.fill("#lookupId", inv1);
await clearText("#invoice");
await page.click("#lookup");
await waitText("#invoice", "UNPAID", 60000);
await scrollTo("#payStd");
await clearText("#payResult");
await page.click("#payStd");
await waitText("#payResult", "Paid (standard)", 90000);
const payRes1 = await page.textContent("#payResult");
const payTx1 = payRes1.match(/tx (0x[0-9a-fA-F]{64})/)[1];
mark("paid standard, tx " + payTx1.slice(0, 18) + "…");
await scrollTo("#payResult");
await page.waitForTimeout(2500);

// --- Shot 3: merchant creates invoice 2 (1 tUSD8) ---
await setActive(DEPLOYER);
await page.click("#connect");
await waitText("#account", DEPLOYER.slice(0, 10), 30000);
await scrollTo("#payer");
await page.fill("#payer", BUYER);
await page.fill("#amount", "1");
await page.fill("#memo", "Logo design — March");
await scrollTo("#create");
await clearText("#created");
await page.click("#create");
await waitText("#created", "Invoice ID:", 90000);
const created2 = await page.textContent("#created");
const inv2 = created2.match(/Invoice ID: (0x[0-9a-fA-F]{64})/)[1];
if (inv2 === inv1) throw new Error("invoice 2 id equals invoice 1 — stale #created text");
mark("invoice 2 created: " + inv2.slice(0, 18) + "…");
await scrollTo("#created");
await page.waitForTimeout(2000);

// --- Shot 4: buyer pays gasless ---
await setActive(BUYER);
await page.click("#connect");
await waitText("#account", BUYER.slice(0, 10), 30000);
await scrollTo("#lookupId");
await page.fill("#lookupId", inv2);
await clearText("#invoice");
await page.click("#lookup");
await waitText("#invoice", "UNPAID", 60000);
await scrollTo("#payGasless");
await clearText("#payResult");
await page.click("#payGasless");
await waitText("#payResult", "Paid (gasless)", 90000);
const payRes2 = await page.textContent("#payResult");
const payTx2 = payRes2.match(/tx (0x[0-9a-fA-F]{64})/)[1];
mark("paid gasless, tx " + payTx2.slice(0, 18) + "…");
await scrollTo("#payResult");
await page.waitForTimeout(2500);

// --- Shot 5: receipt ---
await scrollTo("#receipt");
await clearText("#receiptOut");
await page.click("#receipt");
await waitText("#receiptOut", "RECEIPT", 90000);
mark("receipt shown");
await scrollTo("#receiptOut");
await page.waitForTimeout(2500);

// --- Shot 6: explorer data, fetched LIVE from the Blockscout API and
// rendered locally — the real explorer page cannot load in this offline
// headless browser (proxy tunnel fails), so its real data is shown here
// instead. Nothing is invented: hash, block, status and the Paid event
// all come from explorer-test.qday.info/api/v2. ---
const PAID_TOPIC = ethers.id("Paid(bytes32,address,uint256,uint64)");
async function explorerTx(tx, label, method) {
  const api = `https://explorer-test.qday.info/api/v2/transactions/${tx}`;
  let d = {};
  try { d = await (await fetch(api)).json(); } catch { d = {}; }
  let logs = [];
  try {
    const lj = await (await fetch(api + "/logs")).json();
    logs = lj.items || [];
  } catch { /* logs optional */ }
  const paid = logs.find(
    (l) => (typeof l.address === "string" ? l.address : l.address?.hash || "").toLowerCase() === PAY.toLowerCase() && l.topics?.[0] === PAID_TOPIC
  ); // Blockscout v2 returns log.address as {hash} object, not a string — was the run-6 crash
  const rc = await provider.getTransactionReceipt(tx).catch(() => null);
  const amount = paid
    ? ethers.formatUnits(BigInt("0x" + paid.data.slice(2, 66)), 6)
    : "";
  return {
    label, method, hash: tx,
    status: d.result || (rc?.status === 1 ? "success" : "?"),
    block: d.block_number ?? rc?.blockNumber ?? "?",
    from: d.from?.hash || d.from || "",
    to: d.to?.hash || d.to || "",
    gasUsed: d.gas_used ?? rc?.gasUsed?.toString() ?? "",
    paid: paid ? `Paid event — invoice ${String(paid.topics[1]).slice(0, 14)}…, ${amount} tUSD8` : "",
  };
}
const txCards = [
  await explorerTx(payTx1, "Payment 1 — standard · approve + pay", "pay"),
  await explorerTx(payTx2, "Payment 2 — gasless · payWithAuthorization", "payWithAuthorization"),
];
const cardHtml = (c) => `
  <div class="card">
    <div class="title">${c.label}</div>
    <div class="row"><span>Tx hash</span><code>explorer-test.qday.info/tx/${c.hash}</code></div>
    <div class="row"><span>Status</span><b class="ok">${c.status}</b> &nbsp;·&nbsp; Block ${c.block} &nbsp;·&nbsp; Gas used ${c.gasUsed}</div>
    <div class="row"><span>Method</span><code>${c.method}</code></div>
    <div class="row"><span>From → To</span><code>${String(c.from).slice(0, 12)}… → ${String(c.to).slice(0, 12)}…</code></div>
    <div class="row"><span>Receipt</span><code>${c.paid}</code></div>
  </div>`;
writeFileSync(
  "/home/hatch/workspace/aevum-build/demo/explorer.html",
  `<!DOCTYPE html><html><head><meta charset="utf-8"><title>Aevum Explorer — InvoicePay payments</title>
  <style>body{margin:0;background:#0f172a;color:#f1f5f9;font-family:system-ui,sans-serif;padding:2rem 3rem}
  h1{font-size:1.6rem;margin:0 0 .3rem} .sub{color:#94a3b8;margin-bottom:1.5rem}
  .card{background:#1e293b;border-radius:.75rem;padding:1.2rem 1.4rem;margin-bottom:1.2rem}
  .title{font-size:1.2rem;font-weight:700;margin-bottom:.7rem}
  .row{margin:.35rem 0;font-size:1rem} .row span{color:#94a3b8;display:inline-block;width:7.5rem}
  code{font-size:.92rem;background:#0f172a;padding:.15rem .4rem;border-radius:.3rem} .ok{color:#4ade80}
  .foot{color:#64748b;font-size:.85rem;margin-top:1rem}</style></head><body>
  <h1>Aevum Testnet Explorer</h1>
  <div class="sub">Two InvoicePay payments — live data from explorer-test.qday.info</div>
  ${txCards.map(cardHtml).join("\n")}
  <div class="foot">Contract 0x8761FCa68debAFdf8417F4c5734d209978d49892 · tUSD8 0x4565…33483 · chain 44005</div>
  </body></html>`
);
await page.goto("http://127.0.0.1:8123/explorer.html", { waitUntil: "networkidle" });
await page.waitForTimeout(6000);
mark("explorer data shown");

// --- Shot 7: closing card ---
await page.goto("http://127.0.0.1:8123/closing.html", { waitUntil: "networkidle" });
await page.waitForTimeout(4000);
mark("closing card");

const videoPath = await page.video().path();
await context.close();
await browser.close();

const fs = await import("node:fs");
fs.renameSync(videoPath, OUT_DIR + "/invoicepay-raw.webm");
const result = {
  rawVideo: OUT_DIR + "/invoicepay-raw.webm",
  invoice1: inv1,
  invoice2: inv2,
  payTxStandard: payTx1,
  payTxGasless: payTx2,
  timeline,
};
writeFileSync(OUT_DIR + "/timeline.json", JSON.stringify(result, null, 2));
console.log(JSON.stringify(result, null, 2));
