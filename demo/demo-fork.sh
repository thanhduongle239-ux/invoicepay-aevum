#!/usr/bin/env bash
# InvoicePay end-to-end demo on the local fork (chain 440050). No wallet needed.
# Requires: `make fork` running, and a deployed InvoicePay (make deploy-fork).
# Usage: INVOICEPAY=0x... ./demo/demo-fork.sh
set -euo pipefail

RPC="${FORK_RPC:-http://127.0.0.1:8555}"
PAY="${INVOICEPAY:?set INVOICEPAY to the deployed InvoicePay address (see make deploy-fork)}"
TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
TUSD8_MM=0x4d4b7031D35B74215bebe33F6AF6e682Ea99d0b1
MERCHANT=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
BUYER=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
BUYER_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
RELAYER=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
NOW=$(date +%s)

echo "== InvoicePay demo on fork $RPC =="
echo "InvoicePay: $PAY"
echo "chain: $(cast chain-id --rpc-url "$RPC") (expect 440050)"
echo

# --- fund the buyer with 100 real tUSD8 (fork only: impersonate the master minter) ---
cast rpc anvil_setBalance "$BUYER" 0x8ac7230489e80000 --rpc-url "$RPC" > /dev/null
cast rpc anvil_impersonateAccount "$TUSD8_MM" --rpc-url "$RPC" > /dev/null
cast rpc anvil_setBalance "$TUSD8_MM" 0x56BC75E2D63100000 --rpc-url "$RPC" > /dev/null
cast send "$TUSD8" "configureMinter(address,uint256)" "$TUSD8_MM" 1000000000000000 \
  --from "$TUSD8_MM" --unlocked --rpc-url "$RPC" > /dev/null
cast send "$TUSD8" "mint(address,uint256)" "$BUYER" 100000000 \
  --from "$TUSD8_MM" --unlocked --rpc-url "$RPC" > /dev/null
echo "buyer tUSD8: $(cast call "$TUSD8" "balanceOf(address)(uint256)" "$BUYER" --rpc-url "$RPC")"

# --- FLOW A: standard (approve + pay), invoice 25 tUSD8 ---
ID1=$(cast keccak "demo-invoice-001")
DUE1=$((NOW + 604800))
echo
echo "== Flow A — standard: invoice 25 tUSD8 =="
T0=$(date +%s%3N)
cast send "$PAY" "createInvoice(bytes32,address,uint256,uint64,string)" "$ID1" "$BUYER" 25000000 "$DUE1" "Logo design - March" \
  --rpc-url "$RPC" --unlocked --from "$MERCHANT" --legacy > /tmp/demo-a-create.txt
grep -E "gasUsed|transactionHash" /tmp/demo-a-create.txt
cast send "$TUSD8" "approve(address,uint256)" "$PAY" 25000000 \
  --rpc-url "$RPC" --unlocked --from "$BUYER" --legacy > /tmp/demo-a-approve.txt
grep -E "gasUsed|transactionHash" /tmp/demo-a-approve.txt
cast send "$PAY" "pay(bytes32)" "$ID1" \
  --rpc-url "$RPC" --unlocked --from "$BUYER" --legacy > /tmp/demo-a-pay.txt
grep -E "gasUsed|transactionHash" /tmp/demo-a-pay.txt
T1=$(date +%s%3N)
echo "flow A wall time: $((T1 - T0)) ms"
echo "isPaid: $(cast call "$PAY" "isPaid(bytes32)(bool)" "$ID1" --rpc-url "$RPC")"
echo "merchant tUSD8: $(cast call "$TUSD8" "balanceOf(address)(uint256)" "$MERCHANT" --rpc-url "$RPC")"
echo "buyer tUSD8:    $(cast call "$TUSD8" "balanceOf(address)(uint256)" "$BUYER" --rpc-url "$RPC")"
echo "invoiceOf: $(cast call "$PAY" "invoiceOf(bytes32)" "$ID1" --rpc-url "$RPC")"

# --- FLOW B: gasless (EIP-3009), invoice 10 tUSD8 ---
ID2=$(cast keccak "demo-invoice-002")
echo
echo "== Flow B — gasless: invoice 10 tUSD8 =="
T0=$(date +%s%3N)
cast send "$PAY" "createInvoice(bytes32,address,uint256,uint64,string)" "$ID2" "$BUYER" 10000000 0 "Bug bounty report - review" \
  --rpc-url "$RPC" --unlocked --from "$MERCHANT" --legacy > /tmp/demo-b-create.txt
grep -E "gasUsed|transactionHash" /tmp/demo-b-create.txt
NONCE=$(cast call "$PAY" "authorizationNonce(bytes32)(bytes32)" "$ID2" --rpc-url "$RPC")
VALID_AFTER=0
VALID_BEFORE=$((NOW + 3600))
# NOTE: tUSD8's EIP-712 domain separator is CHAIN-AWARE — the token recomputes it
# from the current chain id (like OpenZeppelin's EIP712 cache). On the real testnet
# it commits to 44005; on this fork (chain 440050) it commits to 440050. Signing
# with the wrong chain id produces a valid-looking signature the token rejects
# ("FiatTokenV2: invalid signature"). So the domain chainId MUST be the chain
# the transaction will actually land on. Verified 9/12: signing with 44005 on
# the 440050 fork fails; signing with 440050 succeeds.
CHAIN_ID=$(cast chain-id --rpc-url "$RPC")
cat > /tmp/demo-typed.json <<JSON
{
  "types": {
    "EIP712Domain": [
      {"name": "name", "type": "string"},
      {"name": "version", "type": "string"},
      {"name": "chainId", "type": "uint256"},
      {"name": "verifyingContract", "type": "address"}
    ],
    "ReceiveWithAuthorization": [
      {"name": "from", "type": "address"},
      {"name": "to", "type": "address"},
      {"name": "value", "type": "uint256"},
      {"name": "validAfter", "type": "uint256"},
      {"name": "validBefore", "type": "uint256"},
      {"name": "nonce", "type": "bytes32"}
    ]
  },
  "primaryType": "ReceiveWithAuthorization",
  "domain": {"name": "tUSD8", "version": "2", "chainId": $CHAIN_ID, "verifyingContract": "$TUSD8"},
  "message": {
    "from": "$BUYER",
    "to": "$PAY",
    "value": 10000000,
    "validAfter": $VALID_AFTER,
    "validBefore": $VALID_BEFORE,
    "nonce": "$NONCE"
  }
}
JSON
SIG=$(cast wallet sign --data --from-file /tmp/demo-typed.json --private-key "$BUYER_KEY")
# signature = r (32B) || s (32B) || v (1B)
R="0x${SIG:2:64}"
S="0x${SIG:66:64}"
V=$((16#${SIG:130:2}))
echo "buyer signed (free, off-chain). v=$V"
cast send "$PAY" "payWithAuthorization(bytes32,uint256,uint256,uint8,bytes32,bytes32)" \
  "$ID2" "$VALID_AFTER" "$VALID_BEFORE" "$V" "$R" "$S" \
  --rpc-url "$RPC" --unlocked --from "$RELAYER" --legacy > /tmp/demo-b-pay.txt
grep -E "gasUsed|transactionHash" /tmp/demo-b-pay.txt
T1=$(date +%s%3N)
echo "flow B wall time: $((T1 - T0)) ms (sign + relay + receipt)"
echo "isPaid: $(cast call "$PAY" "isPaid(bytes32)(bool)" "$ID2" --rpc-url "$RPC")"
echo "merchant tUSD8: $(cast call "$TUSD8" "balanceOf(address)(uint256)" "$MERCHANT" --rpc-url "$RPC")"
echo "buyer tUSD8:    $(cast call "$TUSD8" "balanceOf(address)(uint256)" "$BUYER" --rpc-url "$RPC")"
echo
echo "== receipt: Paid event of the gasless payment =="
TX=$(grep -E "^transactionHash" /tmp/demo-b-pay.txt | awk '{print $2}')
echo "tx: $TX"
cast receipt "$TX" --rpc-url "$RPC" --json | python3 -c "
import json, sys
r = json.load(sys.stdin)
for log in r.get('logs', []):
    if log['topics'][0] == '0x389b97122d59b366a133286b560f6982c6e6f70443628a1038c1de9e1772e5c5':
        print('Paid event found in tx logs:')
        print('  invoiceId:', log['topics'][1])
        print('  payer:    ', '0x' + log['topics'][2][-40:])
        data = bytes.fromhex(log['data'][2:])
        print('  amount:   ', int.from_bytes(data[0:32], 'big'), '(= 10 tUSD8)')
        print('  paidAt:   ', int.from_bytes(data[32:64], 'big'))
"
echo
echo "demo done. totals: merchant received 35 tUSD8 (25 standard + 10 gasless)."
