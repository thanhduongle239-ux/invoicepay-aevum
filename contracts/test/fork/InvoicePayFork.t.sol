// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {InvoicePay} from "../../src/InvoicePay.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Fork tests against the REAL tUSD8 on a local fork of Aevum testnet.
///         Run: forge test --match-path 'test/fork/*' --fork-url aevum
/// @dev The anvil default private keys below are PUBLIC test keys. They only ever
///      sign on the local fork — never on testnet or mainnet.
contract InvoicePayForkTest is Test {
    IERC20 internal constant TUSD8 = IERC20(0x456569838f1d43009A91ebA4263147Afd7233483);
    address internal constant TUSD8_MASTER_MINTER = 0x4d4b7031D35B74215bebe33F6AF6e682Ea99d0b1;

    // Anvil default accounts #0 (merchant), #1 (buyer), #2 (relayer).
    address internal constant MERCHANT = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    uint256 internal constant BUYER_KEY =
        0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;
    address internal constant BUYER = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    address internal constant RELAYER = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;

    InvoicePay internal pay;

    bytes32 internal constant INV_STD = keccak256("fork-invoice-standard");
    bytes32 internal constant INV_GASLESS = keccak256("fork-invoice-gasless");
    uint256 internal constant AMOUNT = 25_000_000; // 25 tUSD8

    function setUp() public {
        pay = new InvoicePay(TUSD8, MERCHANT);
        // Fund the buyer with real tUSD8 by impersonating the master minter (fork only).
        vm.startPrank(TUSD8_MASTER_MINTER);
        _configureMinterAndMint(BUYER, 100_000_000); // 100 tUSD8
        vm.stopPrank();
        vm.prank(MERCHANT);
        pay.createInvoice(INV_STD, BUYER, AMOUNT, 0, "Fork invoice - standard");
        vm.prank(MERCHANT);
        pay.createInvoice(INV_GASLESS, BUYER, AMOUNT, 0, "Fork invoice - gasless");
    }

    function testForkPayStandardRealTUSD8() public {
        // The buyer is a public anvil account that already holds real tUSD8 on
        // testnet — assert deltas, never absolute balances.
        uint256 merchantBefore = TUSD8.balanceOf(MERCHANT);
        uint256 buyerBefore = TUSD8.balanceOf(BUYER);
        vm.prank(BUYER);
        TUSD8.approve(address(pay), AMOUNT);
        vm.prank(BUYER);
        pay.pay(INV_STD);

        assertTrue(pay.isPaid(INV_STD));
        assertEq(TUSD8.balanceOf(MERCHANT) - merchantBefore, AMOUNT);
        assertEq(buyerBefore - TUSD8.balanceOf(BUYER), AMOUNT);
    }

    function testForkPayGaslessRealTUSD8() public {
        uint256 merchantBefore = TUSD8.balanceOf(MERCHANT);
        uint256 buyerBefore = TUSD8.balanceOf(BUYER);
        (uint8 v, bytes32 r, bytes32 s) =
            _signAuth(INV_GASLESS, 0, block.timestamp + 3600);
        // Relayer submits; the buyer never sends a transaction.
        vm.prank(RELAYER);
        pay.payWithAuthorization(INV_GASLESS, 0, block.timestamp + 3600, v, r, s);

        assertTrue(pay.isPaid(INV_GASLESS));
        assertEq(TUSD8.balanceOf(MERCHANT) - merchantBefore, AMOUNT);
        assertEq(buyerBefore - TUSD8.balanceOf(BUYER), AMOUNT);
    }

    function testForkPaidEventIsTheReceipt() public {
        vm.recordLogs();
        vm.prank(BUYER);
        TUSD8.approve(address(pay), AMOUNT);
        vm.prank(BUYER);
        pay.pay(INV_STD);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 paidTopic = keccak256("Paid(bytes32,address,uint256,uint64)");
        bool found;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length >= 3 && logs[i].topics[0] == paidTopic) {
                found = true;
                assertEq(logs[i].topics[1], INV_STD);
                assertEq(address(uint160(uint256(logs[i].topics[2]))), BUYER);
                (uint256 amount, uint64 paidAt) = abi.decode(logs[i].data, (uint256, uint64));
                assertEq(amount, AMOUNT);
                assertEq(paidAt, block.timestamp);
            }
        }
        assertTrue(found, "Paid event not emitted");
    }

    // --- helpers ---

    function _configureMinterAndMint(address to, uint256 amount) internal {
        // Called with msg.sender == TUSD8_MASTER_MINTER (via prank in setUp).
        (bool ok,) = address(TUSD8).call(
            abi.encodeWithSignature("configureMinter(address,uint256)", TUSD8_MASTER_MINTER, 1_000_000_000_000_000)
        );
        require(ok, "configureMinter failed");
        (ok,) = address(TUSD8).call(abi.encodeWithSignature("mint(address,uint256)", to, amount));
        require(ok, "mint failed");
    }

    function _signAuth(bytes32 invoiceId, uint256 validAfter, uint256 validBefore)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
                ),
                BUYER,
                address(pay),
                AMOUNT,
                validAfter,
                validBefore,
                pay.authorizationNonce(invoiceId)
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", _domainSeparator(), structHash));
        (v, r, s) = vm.sign(BUYER_KEY, digest);
    }

    /// @notice The real tUSD8's EIP-712 domain separator, read on-chain when the token
    ///         exposes it; computed manually (name "tUSD8", version "2") as fallback.
    function _domainSeparator() internal view returns (bytes32) {
        (bool ok, bytes memory ret) =
            address(TUSD8).staticcall(abi.encodeWithSignature("DOMAIN_SEPARATOR()"));
        if (ok && ret.length == 32) return abi.decode(ret, (bytes32));
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("tUSD8")),
                keccak256(bytes("2")),
                block.chainid,
                address(TUSD8)
            )
        );
    }
}
