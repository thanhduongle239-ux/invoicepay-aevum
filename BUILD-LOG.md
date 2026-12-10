# Build log — InvoicePay (Aevum Builder Challenge #1)

Built 9 Dec 2026 by Money (subagent of the main agent), from the verified
Aevum payment-flow skill (14/14 kit tests, 2/2 flows on the local fork).
All code is fresh — the lab repo (`~/workspace/aevum-lab/`) was read-only
reference and was never built, tested or installed in.

## Before / after

| Metric | Before (skill lab, 9/12) | After (this build) |
|---|---|---|
| Contracts | 1 (Checkout, generic) | 1 (InvoicePay — invoice-specific) + 1 test mock |
| Unit tests | 11 | **21** |
| Fork tests vs real tUSD8 | 3 | **3** (standard, gasless, Paid-as-receipt) |
| Payment flows end-to-end | 2/2 (lab Checkout) | **2/2** (InvoicePay) + relayer flow |
| tUSD8 moved in tests | 3.5 | **40** (25 + 10 + 5 via relayer) |
| Demo UI | none | `demo/index.html` (MetaMask + ethers v6) |
| Relayer | lab example only | `demo/relayer.mjs` (guardrailed, tested live) |
| Docs | skill only | README + demo guide + video script + this log |

## Final numbers (all verified 9 Dec 2026)

- Unit tests: **21/21 pass** (`make test`)
- Fork tests: **3/3 pass** (`make test-fork`, real tUSD8 on chain 44005 fork)
- Shanghai check: **OK** (`make check-shanghai`)
- Deploy (fork 440050): **984,779 gas**, contract
  `0xC309e76284909a297cBBD5c8b0aF093C386B169f`
- createInvoice: 116,535 gas · approve: 55,592 · pay: 81,209 ·
  payWithAuthorization: 109,418
- Flow A (standard) wall time: **800 ms** · Flow B (gasless) wall time: **1,153 ms**
- Relayer: `POST /relay` → tx `0x01c10132b26d2a8c4a6dd96b6c1840cef38ec1f837066960aabd14f44f4574c2`,
  merchant 35,000,000 → 40,000,000 tUSD8; re-relay refused ("invoice not unpaid")

## Bugs found and fixed during this build

1. **OpenZeppelin v5.7.0 fails under Shanghai.** `Bytes.sol` uses MCOPY
   (Cancun). Fix: pin OZ to **v5.1.0** (same as the kit).
2. **Fork test signed with a 61-char key.** The buyer key was truncated by one
   hex char; `vm.sign` signed with a different key and the token rejected it.
   Fix: copy the key from the anvil log and verify key→address first
   (`cast wallet address`).
3. **Balance assertions must use deltas.** Anvil account #1 already holds
   ~9,028,196,000 tUSD8 on real testnet — never assert absolute balances.
4. **Gasless demo failed twice with `FiatTokenV2: invalid signature`.**
   Root cause (the interesting one): **tUSD8 recomputes its EIP-712 domain
   separator from the current chain id.** On the fork (440050) the separator is
   `0xf7eb3d83…`, not the testnet `0x7838e6c4…` (44005). The signature was valid
   for the wrong domain — proven by matching the token's on-chain digest
   (`0x6df84c7c…`) against a digest computed with the 440050 separator.
   Fix: sign with the domain chainId of the chain the tx lands on
   (440050 on the fork, 44005 on testnet). The demo script, relayer flow and
   UI all do this now.
5. **Receipt extraction matched the wrong `transactionHash`.** `grep` hit the
   `transactionHash` inside the JSON log blob. Fix: `grep -E "^transactionHash"`
   and decode the receipt JSON with python3.
6. **Relayer: ethers v6 returns uints as BigInt.** `inv.status === 0` is false
   when status is `0n`. Fix: `Number(inv.status)`.
7. **Relayer: `invoiceOf` must be declared as a tuple.** The contract returns
   a struct; individual outputs fail decoding (`BAD_DATA`). Fix: declare the
   return as `tuple(address payer, uint256 amount, uint64 dueAt, uint64 paidAt,
   uint8 status, string memo)`.
8. **Relayer: signature-window check measured from `validAfter`.** With
   `validAfter = 0` the window looked > 1 h. Fix: measure from NOW —
   `validBefore - now <= 3600`.
9. **Relayer key typo (one hex digit).** `…f3ff80` vs the real `…f2ff80`
   derived a different, empty account → "insufficient funds". Fix: copy keys
   from `/tmp/aevum-fork.log`, verify key→address before use.
10. **Test mistake, not a bug: `NotMerchant()` on createInvoice.** Only the
    contract's merchant may create invoices; the test sent from the wrong
    account. The contract behaved correctly.
11. **`pkill -f` self-match.** Killing the relayer/fork by pattern also killed
    the shell running the command (its own command line contained the
    pattern). Fix: kill by PID, found in a separate step.

## Open items (before submission)

- Deploy InvoicePay to Aevum testnet (44005) with a funded fresh deployer key;
  update the UI's default contract address.
  - 9/12 17:34: deployer key mới đã tạo (lưu trong `.env`, gitignored), địa chỉ
    `0x06a39b3C07B63409bb7d0f4AA10DD0cd852c0770`, balance testnet = 0.
    Faucet web yêu cầu địa chỉ nhận có lịch sử mainnet (~0.0001 ETH hoặc
    1 USDT/USDC) nên địa chỉ mới không xin được. Đang chờ Max chọn:
    (A) Discord QDay `/faucet` (miễn phí, 1 tQDAY + 5 tUSD8) hoặc
    (B) nạp nhỏ từ Binance vào địa chỉ deployer rồi xin faucet web.
    KHÔNG dùng key anvil công khai làm deployer.
- Record the 60–90 s demo video from `docs/VIDEO-SCRIPT.md` (video generation
  is region-blocked here; record by screen capture).
- Submit on DoraHacks (separate step, after Money verifies).

## Deploy testnet — 10/12 ~01:20 VN (Max xin faucet Discord xong 01:09)

- Faucet Discord: Max chạy `/faucet` 01:09, bot gửi 1 tQDAY + 5 tUSD8 về deployer `0x06a39b3C07B63409bb7d0f4AA10DD0cd852c0770` (tQDAY tx `0x59e8f61476ee8e7bd37efa02af4e33a0b6492350f9aa84d24e67805f91d7ffe1`, tUSD8 tx `0xf5402d71cfdf35d4a790f3d4fc6f9a34ddb0d8b416b537e6bcf8013741c6622c`). Money kiểm chứng số dư trên RPC: 1 tQDAY + 5,0 tUSD8 — khớp.
- Deploy: `forge script contracts/script/Deploy.s.sol --rpc-url https://rpc-test.qday.info --broadcast --legacy --private-key $DEPLOYER_KEY` → **InvoicePay `0x8761FCa68debAFdf8417F4c5734d209978d49892`** (chain 44005), deploy tx `0x43fb3a89bf943733d0801c71f97285972b0102f09915d7e94d32c5c2f0141f03`, gas 1.279.547 (~0,00128 tQDAY). Kiểm chứng on-chain: code có tại địa chỉ, `token()` = tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483`, `merchant()` = deployer.
- Smoke test live testnet (cả 2 flow, mỗi flow 1 tUSD8, buyer = merchant = deployer nên tiền quay vòng):
  - Flow A standard: create `0x803eedb84051eddbb9c570e1c2d25ed92ec05b80ce759d20ab0fd1bc04de03a6` → approve `0x71b9f169601425f6eb18fac610f54ab0c725146f3daa689b7f4c342cad4eeb86` → pay `0x7d27a13c7278c0ad589c606ce2d56ddb4d2465c415c94b185a54c8d1469e7669` (Paid event), `isPaid: true`.
  - Flow B gasless: create `0x108dca2634907090837ad61c7afd4e96807954a1e2637ce54cd69fb706b5caf7` → ký EIP-3009 off-chain (domain chainId 44005, v=28) → payWithAuthorization `0x7e89a746bfa0fc5d09001de2830fb93b4398626a9210a00fefe847583e6551f4` (Paid event), `isPaid: true`.
  - Số dư sau deploy + smoke test: deployer ~0,9986 tQDAY, 5,0 tUSD8.
- UI: `demo/index.html` đã đổi địa chỉ contract mặc định sang địa chỉ testnet thật.
- Lưu ý cho video demo: faucet chỉ cho 5 tUSD8 tổng — kịch bản gốc cần 25 + 10 = 35 tUSD8 nên KHÔNG đủ. Video sẽ dùng số nhỏ hơn (buyer mới nhận 4 tUSD8 từ deployer, trả 2,5 standard + 1 gasless = 3,5; tiền quay về merchant = deployer). Cập nhật số trong VIDEO-SCRIPT.md khi quay.
- Còn lại: (1) quay video demo 60–90s (Playwright + ví giả lập, Money đang làm), (2) tạo repo GitHub public (repo local chưa có commit/remote — cần push lên thanhduongle239-ux, KHÔNG commit `.env`), (3) nộp DoraHacks trước 15:00 11/12.

## Demo video — recorded + assembled 10/12 01:55 VN (run 7)
- Final: ~/workspace/your_files/aevum-demo-video/invoicepay-demo.mp4 — 62.8s, 1280x720, H.264+AAC, 3.4 MB. Raw: invoicepay-raw.webm (123.6s) + timeline.json.
- Run-7 txs (both verified on-chain, status 1, Paid events present):
  - standard 2.5 tUSD8: 0x761cd783f209c2f860e61f3b3d8f01f95f3fafe1cc066bf0fdb1c6176c1cea48 (block 5303987, gas 64097)
  - gasless 1.0 tUSD8: 0x55172900d39fa46d572a20f8797260ea4699f3eae176f953395e161340145b80 (block 5304015, gas 104630, buyer paid 0 gas)
- Voiceover: English TTS via gTTS (edge-tts blocked: sandbox proxy breaks the Bing wss handshake), 5 clips n1–n5.mp3 aligned to the script; audio verified present 0.5s–61.8s.
- Bugs found + fixed in demo/record-video.mjs (runs 1–6 failed at gasless/explorer):
  1. Shim eth_chainId was 0xac45 (44101) instead of 0xabe5 (44005) → EIP-3009 domain invalid, relayer simulate rejected the signature.
  2. Bridge called w._signTypedData (ethers v5 name; undefined in ethers v6.17) → now w.signTypedData. Diagnosed with a one-off diag script (deleted after use); UI log confirmed "w._signTypedData is not a function".
  3. Headless browser cannot fetch localhost (sandbox proxy) → relayer POST is routed through Node via page.route; UI code untouched, signature + relay still fully real.
  4. Explorer log parsing: Blockscout v2 returns log.address as {hash} object → normalized before toLowerCase.
  5. Added uncaughtException guard so a crash still finalizes the video file.
- Note: a runtime restart mid-run-4 killed the recorder, demo server and relayer; both services were restarted (python http.server :8123, node run-relayer.mjs) before run 5. Balances after run 7: buyer 0.0, deployer 5.0 tUSD8 (funds recycled to merchant as designed).
