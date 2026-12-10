# InvoicePay — invoices payable in tUSD8 on Aevum

**Aevum Builder Challenge #1** · Track: **Invoice Payments** · $1,500 USDT (1st $800 / 2nd $500 / 3rd $200)
Submit by **15:00 VN, 11 Dec 2026** at [dorahacks.io/hackathon/qday](https://dorahacks.io/hackathon/qday).

## The problem

Freelancers and small merchants on Aevum have no simple way to bill a client in
stablecoin: they either paste a wallet address in a chat (no amount, no deadline, no
receipt) or build a full checkout. And the buyer usually holds tUSD8 but **no tQDAY
for gas** — so they cannot pay at all.

## What InvoicePay does

A merchant creates an **invoice** (payer, exact amount, optional due date, memo).
The buyer settles it in **tUSD8** (6 decimals) on Aevum testnet (chain 44005), two ways:

1. **Standard** — `approve` + `pay` (~137k gas total).
2. **Gasless** — the buyer signs an EIP-3009 `ReceiveWithAuthorization` off-chain
   (free, in MetaMask) and a **relayer** submits it. The buyer pays **0 gas**.

The **receipt is the on-chain `Paid` event** — read back in ≤1,000-block chunks
(Aevum's `getLogs` limit). The amount is fixed by the invoice, so there is no
amount parameter to tamper with: the pay-1-wei underpay attack is impossible by
construction.

## Architecture

```
merchant ──createInvoice(id, payer, amount, dueAt, memo)──▶ InvoicePay
buyer    ──approve + pay(id)──────────────────────────────▶ InvoicePay ──▶ tUSD8.transfer(merchant)
buyer    ──sign EIP-3009 (free)──▶ relayer ──payWithAuthorization──▶ InvoicePay ──▶ tUSD8.receiveWithAuthorization
anyone   ──queryFilter(Paid, invoiceId)──────────────────▶ receipt
```

| Piece | File |
|---|---|
| Contract | `contracts/src/InvoicePay.sol` |
| Test-only mock token (ERC20 + EIP-3009) | `contracts/src/mocks/MockUSD8.sol` |
| Unit tests (21) | `contracts/test/InvoicePay.t.sol` |
| Fork tests vs real tUSD8 (3) | `contracts/test/fork/InvoicePayFork.t.sol` |
| Deploy script | `contracts/script/Deploy.s.sol` |
| Demo UI (MetaMask + ethers v6, single file) | `demo/index.html` |
| Gasless relayer (Node + ethers, guardrailed) | `demo/relayer.mjs` |
| CLI demo (both flows on the fork) | `demo/demo-fork.sh` |

Contract details:
- `invoiceId` is any `bytes32` (the UI hashes a short name with keccak256).
- Gasless nonce is `keccak256(abi.encode(address(this), invoiceId))` — one nonce per
  invoice, so a signature is locked to exactly one invoice and cannot be replayed
  on another contract or invoice.
- EIP-712 domain: name `"tUSD8"`, version `"2"`, chainId = the chain the tx lands
  on, verifyingContract = tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483`.
- Solidity 0.8.24, `evm_version = "shanghai"` (Aevum has no Cancun opcodes),
  OpenZeppelin v5.1.0 (v5.7.0 fails to compile under Shanghai — its `Bytes.sol`
  uses MCOPY).

## Key finding: tUSD8's domain separator is chain-aware

While debugging the gasless demo, a `cast`-signed authorization kept reverting with
`FiatTokenV2: invalid signature` even though the signature verified correctly
offline. The cause: **tUSD8 recomputes its EIP-712 domain separator from the
current chain id** (like OpenZeppelin's EIP712 cache). On the anvil fork
(chain 440050) `DOMAIN_SEPARATOR()` returns `0xf7eb3d83…`, not the testnet value
`0x7838e6c4…` (chain 44005). Signing with the testnet chain id on the fork
produces a signature that is valid for the wrong domain. **Rule: the typed-data
domain chainId must equal the chain the transaction will actually land on.**
The demo script, the relayer flow and the UI all do this (the UI reads the
chain id from the connected wallet).

## Test results (9 Dec 2026, all green)

| Suite | Result |
|---|---|
| Unit tests (`make test`) | **21/21 pass** — create/pay/cancel/gasless + every revert case (wrong nonce, replay, expired auth, wrong payer, double-pay) |
| Fork tests vs real tUSD8 (`make test-fork`) | **3/3 pass** — standard pay, gasless pay, Paid-event-as-receipt |
| Shanghai check (`make check-shanghai`) | **OK** — no Cancun opcodes in the bytecode |

End-to-end on the local fork (chain 440050, contract `0xC309e76284909a297cBBD5c8b0aF093C386B169f`):

| Step | Gas | Wall time |
|---|---|---|
| Deploy InvoicePay | 984,779 | — |
| createInvoice | 116,535 | — |
| approve (tUSD8) | 55,592 | — |
| pay (standard) | 81,209 | 800 ms (flow A total) |
| payWithAuthorization (gasless) | 109,418 | 1,153 ms (flow B total, sign + relay + receipt) |

tUSD8 moved on the fork: **40** (25 standard + 10 gasless + 5 via relayer).
Relayer live test: `POST /relay` → tx `0x01c10132…4574c2`, `isPaid: true`, merchant
balance 35,000,000 → 40,000,000; re-relay of the same invoice refused
("invoice not unpaid").

## How to run the demo

See [`docs/DEMO-GUIDE.md`](docs/DEMO-GUIDE.md) — fork path (2 commands) and testnet
path (faucet tQDAY + deploy + UI). Video script (60–90 s, script only — no video):
[`docs/VIDEO-SCRIPT.md`](docs/VIDEO-SCRIPT.md). Build log with before/after numbers
and every bug found: [`BUILD-LOG.md`](BUILD-LOG.md).

## Submission checklist

- [x] Contract + tests (24/24 pass) + Shanghai-safe
- [x] Demo UI + relayer + CLI demo, both payment flows end-to-end
- [x] README + demo guide + video script
- [x] **Deploy InvoicePay to Aevum testnet (44005)** — DONE 10/12 ~01:20 VN: InvoicePay `0x8761FCa68debAFdf8417F4c5734d209978d49892`, deploy tx `0x43fb3a89bf943733d0801c71f97285972b0102f09915d7e94d32c5c2f0141f03`; both flows verified live on testnet (standard pay tx `0x7d27a13c7278c0ad589c606ce2d56ddb4d2465c415c94b185a54c8d1469e7669`, gasless payWithAuthorization tx `0x7e89a746bfa0fc5d09001de2830fb93b4398626a9210a00fefe847583e6551f4`, both `isPaid: true`). UI default contract address updated. Deployer balance after deploy+smoke test: ~0.9986 tQDAY, 5.0 tUSD8 (funds recycle: merchant = deployer).
- [ ] **Record the 60–90 s demo video** from `docs/VIDEO-SCRIPT.md` (video
      generation is region-blocked here; record on a phone or screen capture)
- [ ] Submit on DoraHacks: repo link + deployed address + demo video + tx hashes
      (do NOT submit until Money verifies — submission is a separate step)
