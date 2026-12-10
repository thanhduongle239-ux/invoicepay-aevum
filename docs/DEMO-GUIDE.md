# Demo guide — InvoicePay

Two ways to run the demo: **A. local fork** (no faucet, no real deploy — the
fast path, everything below already verified 9 Dec 2026) and **B. Aevum testnet**
(the real thing, needed before submission).

## A. Local fork (verified path)

Prerequisites: Foundry 1.10.1 (`~/.foundry/bin` on PATH), Node 24, pnpm.
All commands from `~/workspace/aevum-build/`.

```bash
export PATH="$HOME/.foundry/bin:$PATH"
make fork          # anvil fork of Aevum testnet on 127.0.0.1:8555, chain 440050
make deploy-fork   # deploys InvoicePay (prints the address — note it)
INVOICEPAY=0x<deployed> ./demo/demo-fork.sh
```

What the script does (both flows, ~5 s):
1. Flow A — standard: create invoice `demo-invoice-001` (25 tUSD8) → approve →
   pay. Prints gas per step, wall time, `isPaid: true`, merchant/buyer balances.
2. Flow B — gasless: create invoice `demo-invoice-002` (10 tUSD8) → buyer signs
   EIP-3009 off-chain (free) → relayer account submits `payWithAuthorization` →
   prints gas, wall time, `isPaid: true`, balances, and decodes the `Paid` event
   as the receipt.
3. Prints totals: merchant received 35 tUSD8.

Expected numbers (9 Dec 2026 run): createInvoice ~116.5k gas, approve 55,592,
pay 81,209, payWithAuthorization ~109k, flow A ~800 ms, flow B ~1,153 ms.

### Relayer (standalone)

```bash
# In one terminal (fork must be running):
RELAYER_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a \
INVOICEPAY=0x<deployed> RPC_URL=http://127.0.0.1:8555 PORT=8787 node demo/relayer.mjs
# RELAYER_KEY above is anvil account #2 — a PUBLIC test key, fork-only.
curl http://127.0.0.1:8787/health
```

Then create an invoice for 5 tUSD8, sign an EIP-3009 authorization with the
buyer key (anvil account #1, `0x59c6995e…`), and `POST /relay` — see
`BUILD-LOG.md` for the exact commands used in the verified run. The relayer
refuses: unknown contract, wrong amount, wrong payer, already-paid invoices,
signatures valid > 1 h, and (on real testnet) public anvil keys.

### UI (MetaMask)

```bash
# Serve the single file (any static server):
python3 -m http.server 8000 -d demo
# Open http://127.0.0.1:8000/index.html
```

Click **Add / switch to local fork (440050)**, connect MetaMask, paste the
deployed InvoicePay address, then: create an invoice → look it up → pay
standard or gasless (gasless needs the relayer running) → show receipt.

## B. Aevum testnet (before submission)

1. **Fund a deployer.** Get tQDAY from the Aevum faucet (or ask in the
   challenge channel) into a FRESH key — never reuse an anvil default key on
   a real network. ~1M gas for the deploy + ~300k for demo invoices.
2. **Deploy.**
   ```bash
   export PATH="$HOME/.foundry/bin:$PATH"
   forge script contracts/script/Deploy.s.sol:Deploy \
     --rpc-url https://rpc-test.qday.info --broadcast \
     --private-key $DEPLOYER_KEY --legacy
   ```
   Note the deployed address. (The Aevum explorer cannot verify contracts —
   submission uses the address + repo commit + tx hashes.)
3. **Fund the buyer.** The demo buyer needs tUSD8 on testnet. The fork tests
   used anvil account #1, which already holds ~9.1B tUSD8 on testnet — on the
   real testnet, use any account that holds tUSD8 (faucet / transfer).
4. **Fund the relayer** (only for the gasless demo): a fresh key with a little
   tQDAY, then:
   ```bash
   RELAYER_KEY=0x<fresh> INVOICEPAY=0x<deployed> \
   RPC_URL=https://rpc-test.qday.info PORT=8787 node demo/relayer.mjs
   ```
   The relayer REFUSES to start on testnet with a public anvil key.
5. **UI:** open `demo/index.html`, switch MetaMask to Aevum testnet (44005),
   paste the deployed address, run the same create → pay → receipt flow.
   The UI signs with the connected chain's id (44005) — see the chain-aware
   domain-separator note in the README.
6. **Record the video** from `docs/VIDEO-SCRIPT.md` while doing the testnet
   flow (screen capture; the buyer signs in MetaMask — the gasless step is
   the visual payoff).

## Troubleshooting

- **`FiatTokenV2: invalid signature`** — the typed data was signed with the
  wrong chain id. tUSD8's domain separator commits to the chain the tx lands
  on: 44005 on testnet, 440050 on the fork. Sign with the current chain id.
- **`NotMerchant()`** — only the contract's merchant can create invoices.
  The deploy sets merchant from `MERCHANT` env (default: deployer).
- **Relayer `invoice does not exist` / `invoice not unpaid`** — the invoice
  id is wrong, or it is already paid/cancelled.
- **Relayer `insufficient funds`** — the relayer key has no tQDAY on this
  chain. On the fork use an anvil account key from `/tmp/aevum-fork.log`
  (copy it exactly — one hex digit off gives a different, empty account).
- **Anvil fork not responding** — check `/tmp/aevum-fork.log` and restart
  with `make fork`.
