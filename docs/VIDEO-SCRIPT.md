# Demo video script — InvoicePay (60–90 seconds)

**Format:** screen capture of the demo UI on Aevum testnet (chain 44005), with
voiceover. Record while doing the testnet flow in `docs/DEMO-GUIDE.md` section B.
No MetaMask popups are used in the automated recording — the wallet is an
EIP-1193 shim backed by real keys, so every transaction and signature is real;
the on-screen log ("signing EIP-3009 auth…", "signed — sending to relayer…")
is the proof the gasless step is real. The explorer shot is rendered locally
from LIVE explorer API data (explorer-test.qday.info/api/v2) because the
headless browser cannot reach the internet through the sandbox proxy — the
hash, block, status and Paid event shown are the explorer's real data.

**Amounts (updated 10/12):** the Discord faucet only gives 5 tUSD8 total, so the
original 25 + 10 tUSD8 do not fit. The recording uses **2.5 tUSD8 standard +
1 tUSD8 gasless = 3.5 tUSD8** (buyer funded with 4 tUSD8 from the deployer;
the money returns to the merchant = deployer).

| Time | On screen | Voiceover (say this) |
|---|---|---|
| 0:00–0:08 | UI, wallet connected to Aevum testnet. Merchant creates an invoice: payer, **2.5 tUSD8**, memo "Logo design — March". Invoice ID appears. | "Freelancers on Aevum bill clients in chat — no amount, no deadline, no receipt. InvoicePay fixes that. I create an invoice for two point five tUSD8." |
| 0:08–0:20 | Buyer view: look up the invoice, click **Pay standard**. Approve → pay. `Paid` receipt appears. | "The buyer pays the standard way — approve, then pay. One hundred thirty-seven thousand gas, and the receipt is the on-chain Paid event." |
| 0:20–0:35 | New invoice, **1 tUSD8**. Click **Pay gasless**. Sign EIP-3009 off-chain (log shows the signature step) → relayer submits. `Paid` receipt appears. Buyer's gas: zero. | "But the buyer usually has tUSD8 and no tQDAY for gas. So they just sign — free, off-chain — and our relayer submits. The buyer pays zero gas." |
| 0:35–0:50 | Explorer: the two payment transactions + the Paid events. Show the invoice status PAID and the merchant balance going up by 3.5 tUSD8. | "Same invoice system, same receipt. Two payments, three point five tUSD8 to the merchant, and the second one cost the buyer nothing." |
| 0:50–0:60 | README / repo on screen, contract address, test counts: 21 unit + 3 fork tests. | "InvoicePay: invoices payable in tUSD8 on Aevum — standard or gasless. Twenty-four tests green, Shanghai-safe, ready to use." |

**B-roll / captions (optional):** overlay the gas numbers (createInvoice 116k,
approve 55k, pay 81k, gasless 109k) and the words "buyer pays 0 gas" during the
gasless segment. Total runtime target: **60–75 seconds**.
