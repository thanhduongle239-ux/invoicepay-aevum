// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {InvoicePay} from "../src/InvoicePay.sol";
import {MockUSD8} from "../src/mocks/MockUSD8.sol";

contract InvoicePayTest is Test {
    MockUSD8 internal token;
    InvoicePay internal pay;

    address internal merchant = makeAddr("merchant");
    uint256 internal payerKey = 0xA11CE;
    address internal payer = vm.addr(payerKey);
    address internal relayer = makeAddr("relayer");
    address internal stranger = makeAddr("stranger");

    bytes32 internal constant INV1 = keccak256("invoice-001");
    uint256 internal constant AMOUNT = 25_000_000; // 25 tUSD8 (6 decimals)
    uint256 internal constant BUYER_FUNDS = 1_000_000_000; // 1000 tUSD8

    function setUp() public {
        token = new MockUSD8();
        pay = new InvoicePay(token, merchant);
        token.mint(payer, BUYER_FUNDS);
        vm.prank(merchant);
        pay.createInvoice(INV1, payer, AMOUNT, uint64(block.timestamp + 7 days), "Logo design - March");
    }

    // --- createInvoice ---

    function testCreateInvoiceStoresFields() public view {
        InvoicePay.Invoice memory inv = pay.invoiceOf(INV1);
        assertEq(inv.payer, payer);
        assertEq(inv.amount, AMOUNT);
        assertEq(uint256(inv.status), uint256(InvoicePay.Status.UNPAID));
        assertEq(inv.paidAt, 0);
        assertEq(inv.memo, "Logo design - March");
        assertFalse(pay.isPaid(INV1));
    }

    function testCreateInvoiceEmitsEvent() public {
        bytes32 id = keccak256("invoice-002");
        vm.expectEmit(true, true, false, true, address(pay));
        emit InvoicePay.InvoiceCreated(id, payer, AMOUNT, 0, "Second invoice");
        vm.prank(merchant);
        pay.createInvoice(id, payer, AMOUNT, 0, "Second invoice");
    }

    function testCreateInvoiceOnlyMerchant() public {
        vm.prank(stranger);
        vm.expectRevert(InvoicePay.NotMerchant.selector);
        pay.createInvoice(keccak256("invoice-x"), payer, AMOUNT, 0, "nope");
    }

    function testCreateInvoiceDuplicateReverts() public {
        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.InvoiceExists.selector, INV1));
        pay.createInvoice(INV1, payer, AMOUNT, 0, "dup");
    }

    function testCreateInvoiceZeroAmountReverts() public {
        vm.prank(merchant);
        vm.expectRevert(InvoicePay.ZeroAmount.selector);
        pay.createInvoice(keccak256("invoice-x"), payer, 0, 0, "free?");
    }

    function testCreateInvoiceZeroPayerReverts() public {
        vm.prank(merchant);
        vm.expectRevert(InvoicePay.ZeroPayer.selector);
        pay.createInvoice(keccak256("invoice-x"), address(0), AMOUNT, 0, "nobody");
    }

    // --- pay (standard) ---

    function testPayStandard() public {
        vm.prank(payer);
        token.approve(address(pay), AMOUNT);
        vm.prank(payer);
        pay.pay(INV1);

        assertTrue(pay.isPaid(INV1));
        assertEq(token.balanceOf(merchant), AMOUNT);
        assertEq(token.balanceOf(payer), BUYER_FUNDS - AMOUNT);
        assertEq(pay.invoiceOf(INV1).paidAt, block.timestamp);
    }

    function testPayTwiceReverts() public {
        _payStandard(INV1);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.AlreadyPaid.selector, INV1));
        pay.pay(INV1);
    }

    function testPayWrongPayerReverts() public {
        vm.prank(stranger);
        token.approve(address(pay), AMOUNT);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.NotPayer.selector, stranger, payer));
        pay.pay(INV1);
    }

    function testPayWithoutApprovalReverts() public {
        vm.prank(payer);
        vm.expectRevert();
        pay.pay(INV1);
    }

    function testPayMissingInvoiceReverts() public {
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.InvoiceMissing.selector, keccak256("nope")));
        pay.pay(keccak256("nope"));
    }

    // --- cancel ---

    function testCancelInvoice() public {
        vm.prank(merchant);
        pay.cancelInvoice(INV1);
        assertEq(uint256(pay.invoiceOf(INV1).status), uint256(InvoicePay.Status.CANCELLED));
    }

    function testCancelOnlyMerchant() public {
        vm.prank(stranger);
        vm.expectRevert(InvoicePay.NotMerchant.selector);
        pay.cancelInvoice(INV1);
    }

    function testPayCancelledReverts() public {
        vm.prank(merchant);
        pay.cancelInvoice(INV1);
        vm.prank(payer);
        token.approve(address(pay), AMOUNT);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.NotUnpaid.selector, INV1));
        pay.pay(INV1);
    }

    function testCancelPaidReverts() public {
        _payStandard(INV1);
        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.NotUnpaid.selector, INV1));
        pay.cancelInvoice(INV1);
    }

    // --- payWithAuthorization (gasless) ---

    function testPayGasless() public {
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(INV1, 0, block.timestamp + 3600);
        // The relayer — a third party, not the payer — submits. The payer never touches the chain.
        vm.prank(relayer);
        pay.payWithAuthorization(INV1, 0, block.timestamp + 3600, v, r, s);

        assertTrue(pay.isPaid(INV1));
        assertEq(token.balanceOf(merchant), AMOUNT);
        assertEq(token.balanceOf(payer), BUYER_FUNDS - AMOUNT);
    }

    function testPayGaslessWrongNonceReverts() public {
        // Signed for a DIFFERENT invoice id: the nonce will not match this invoice.
        bytes32 otherNonce = pay.authorizationNonce(keccak256("invoice-other"));
        (uint8 v, bytes32 r, bytes32 s) = _signAuthWithNonce(otherNonce, 0, block.timestamp + 3600);
        vm.prank(relayer);
        vm.expectRevert();
        pay.payWithAuthorization(INV1, 0, block.timestamp + 3600, v, r, s);
        assertFalse(pay.isPaid(INV1));
    }

    function testPayGaslessReplayReverts() public {
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(INV1, 0, block.timestamp + 3600);
        vm.prank(relayer);
        pay.payWithAuthorization(INV1, 0, block.timestamp + 3600, v, r, s);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(InvoicePay.AlreadyPaid.selector, INV1));
        pay.payWithAuthorization(INV1, 0, block.timestamp + 3600, v, r, s);
    }

    function testPayGaslessExpiredReverts() public {
        (uint8 v, bytes32 r, bytes32 s) = _signAuth(INV1, 0, block.timestamp); // validBefore == now
        vm.prank(relayer);
        vm.expectRevert();
        pay.payWithAuthorization(INV1, 0, block.timestamp, v, r, s);
        assertFalse(pay.isPaid(INV1));
    }

    function testAuthorizationNonceDiffersPerInvoice() public view {
        bytes32 a = pay.authorizationNonce(keccak256("invoice-001"));
        bytes32 b = pay.authorizationNonce(keccak256("invoice-002"));
        assertTrue(a != b);
        assertEq(a, keccak256(abi.encode(address(pay), keccak256("invoice-001"))));
    }

    function testIsOverdue() public {
        assertFalse(pay.isOverdue(INV1));
        vm.warp(block.timestamp + 8 days);
        assertTrue(pay.isOverdue(INV1));
    }

    // --- helpers ---

    function _payStandard(bytes32 invoiceId) internal {
        vm.prank(payer);
        token.approve(address(pay), AMOUNT);
        vm.prank(payer);
        pay.pay(invoiceId);
    }

    function _signAuth(bytes32 invoiceId, uint256 validAfter, uint256 validBefore)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        return _signAuthWithNonce(pay.authorizationNonce(invoiceId), validAfter, validBefore);
    }

    function _signAuthWithNonce(bytes32 nonce, uint256 validAfter, uint256 validBefore)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
                ),
                payer,
                address(pay),
                AMOUNT,
                validAfter,
                validBefore,
                nonce
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.domainSeparator(), structHash));
        (v, r, s) = vm.sign(payerKey, digest);
    }
}
