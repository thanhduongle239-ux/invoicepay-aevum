# InvoicePay — Invoice Payments on Aevum testnet (Aevum Builder Challenge #1)
SHELL := /bin/bash
.DEFAULT_GOAL := help

export PATH := $(HOME)/.foundry/bin:$(PATH)

AEVUM_RPC   ?= https://rpc-test.qday.info
FORK_PORT   ?= 8555
FORK_RPC    ?= http://127.0.0.1:$(FORK_PORT)
FORK_CHAIN  := 440050
TUSD8       := 0x456569838f1d43009A91ebA4263147Afd7233483
TUSD8_MM    := 0x4d4b7031D35B74215bebe33F6AF6e682Ea99d0b1
ANVIL_0     := 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
AMOUNT      ?= 100

.PHONY: help build test test-fork check check-shanghai fork deploy-fork deal

help: ## Show this list
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36mmake %-14s\033[0m %s\n", $$1, $$2}'

build: ## Compile contracts (Shanghai EVM)
	forge build

test: ## Unit tests (local, no network)
	forge test --no-match-path 'contracts/test/fork/*'

test-fork: ## Fork tests against the real tUSD8 (needs network)
	forge test --match-path 'contracts/test/fork/*' --fork-url aevum

check-shanghai: build ## Fail if InvoicePay bytecode contains a Cancun-only opcode
	@BIN=$$(python3 -c "import json; b=bytes.fromhex(json.load(open('contracts/out/InvoicePay.sol/InvoicePay.json'))['deployedBytecode']['object'][2:]); n=int.from_bytes(b[-2:],'big'); print('0x'+b[:-n].hex())"); \
	if cast disassemble $$BIN | grep -Eq '(^| )(MCOPY|TSTORE|TLOAD|BLOBHASH|BLOBBASEFEE)( |$$)'; then \
		echo "FAIL: Cancun-only opcode found in InvoicePay"; exit 1; \
	else echo "OK: no Cancun opcodes in InvoicePay (Shanghai-safe, CBOR metadata stripped)"; fi

check: check-shanghai test test-fork ## Build + Shanghai check + all tests

fork: ## Local copy of Aevum testnet on 127.0.0.1:8555 (chain 440050)
	anvil --fork-url $(AEVUM_RPC) --hardfork shanghai --chain-id $(FORK_CHAIN) --port $(FORK_PORT)

# Deploy from a random address nobody has the key for (anvil impersonates it), not from a public
# anvil account. Otherwise the fork's contract address could be claimed on the real testnet by
# anyone holding that public key.
deploy-fork: ## Deploy InvoicePay (real tUSD8) to `make fork`
	@test "$$(cast chain-id --rpc-url $(FORK_RPC))" = "$(FORK_CHAIN)" || (echo "This only works on 'make fork'." && exit 1)
	@DEPLOYER=$$(cast to-check-sum-address 0x$$(openssl rand -hex 20)); \
	  cast rpc anvil_setBalance $$DEPLOYER 0x8ac7230489e80000 --rpc-url $(FORK_RPC) > /dev/null && \
	  cast rpc anvil_impersonateAccount $$DEPLOYER --rpc-url $(FORK_RPC) > /dev/null && \
	  echo "Deploying from throwaway address $$DEPLOYER (no private key exists for it)" && \
	  MERCHANT=$${MERCHANT:-$(ANVIL_0)} forge script contracts/script/Deploy.s.sol --rpc-url $(FORK_RPC) --broadcast --unlocked --sender $$DEPLOYER

deal: ## `make fork` only: give TO AMOUNT tUSD8 and 10 tQDAY for gas
	@test -n "$(TO)" || (echo "Usage: make deal TO=0x... [AMOUNT=100]" && exit 1)
	@test "$$(cast chain-id --rpc-url $(FORK_RPC))" = "$(FORK_CHAIN)" || (echo "This only works on 'make fork'." && exit 1)
	@cast rpc anvil_setBalance $(TO) 0x8ac7230489e80000 --rpc-url $(FORK_RPC) > /dev/null
	@cast rpc anvil_impersonateAccount $(TUSD8_MM) --rpc-url $(FORK_RPC) > /dev/null
	@cast rpc anvil_setBalance $(TUSD8_MM) 0x56BC75E2D63100000 --rpc-url $(FORK_RPC) > /dev/null
	@cast send $(TUSD8) "configureMinter(address,uint256)" $(TUSD8_MM) 1000000000000000 --from $(TUSD8_MM) --unlocked --rpc-url $(FORK_RPC) > /dev/null
	@cast send $(TUSD8) "mint(address,uint256)" $(TO) $$(cast parse-units $(AMOUNT) 6) --from $(TUSD8_MM) --unlocked --rpc-url $(FORK_RPC) > /dev/null
	@echo "tUSD8 balance of $(TO): $$(cast call $(TUSD8) 'balanceOf(address)(uint256)' $(TO) --rpc-url $(FORK_RPC))"
