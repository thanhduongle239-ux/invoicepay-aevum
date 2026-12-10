// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice EIP-3009 (USDC-style) signed transfers. tUSD8 on Aevum implements this.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title InvoicePay
/// @notice Invoicing in stablecoin on Aevum testnet. A merchant issues an invoice for an
///         exact tUSD8 amount; the named payer settles it, either the standard way
///         (approve + pay, payer pays gas) or gasless (EIP-3009 signature, a relayer
///         submits). The `Paid` event is the receipt.
///
/// @dev Security, by construction:
///      - The amount is fixed by the invoice, never chosen by the caller. Nobody can
///        mark an invoice "paid" with a smaller payment (the classic `pay(orderId, 1)`
///        trick does not exist here: `pay` takes no amount at all).
///      - The payer is fixed by the invoice. A stranger cannot pay on someone else's
///        behalf and confuse the books; the receipt always names the real payer.
///      - Gasless signatures are bound to one invoice: the signed nonce must be
///        `authorizationNonce(invoiceId)`, so a signature cannot be replayed onto a
///        different invoice, and `receiveWithAuthorization` (not `transferWithAuthorization`)
///        is used, so only this contract can pull the funds — nobody can front-run the
///        signature into a plain transfer.
contract InvoicePay {
    using SafeERC20 for IERC20;

    enum Status {
        NONE, // invoice id never created
        UNPAID,
        PAID,
        CANCELLED
    }

    struct Invoice {
        address payer; // who must settle this invoice
        uint256 amount; // exact tUSD8 amount (6 decimals)
        uint64 dueAt; // 0 = no due date
        uint64 paidAt; // 0 until paid
        Status status;
        string memo; // human-readable note, e.g. "Logo design — March"
    }

    IERC20 public immutable token;
    address public immutable merchant;

    mapping(bytes32 invoiceId => Invoice) private _invoices;

    event InvoiceCreated(bytes32 indexed invoiceId, address indexed payer, uint256 amount, uint64 dueAt, string memo);
    event Paid(bytes32 indexed invoiceId, address indexed payer, uint256 amount, uint64 paidAt);
    event InvoiceCancelled(bytes32 indexed invoiceId);

    error NotMerchant();
    error InvoiceExists(bytes32 invoiceId);
    error InvoiceMissing(bytes32 invoiceId);
    error ZeroAmount();
    error ZeroPayer();
    error NotPayer(address caller, address payer);
    error NotUnpaid(bytes32 invoiceId);
    error AlreadyPaid(bytes32 invoiceId);
    error ZeroAddress();

    modifier onlyMerchant() {
        if (msg.sender != merchant) revert NotMerchant();
        _;
    }

    constructor(IERC20 token_, address merchant_) {
        if (address(token_) == address(0) || merchant_ == address(0)) revert ZeroAddress();
        token = token_;
        merchant = merchant_;
    }

    /// @notice Issue an invoice. Only the merchant. `invoiceId` must be fresh and
    ///         unpredictable (e.g. keccak256 of a random string) so nobody can guess
    ///         and pre-pay an id before it exists.
    function createInvoice(bytes32 invoiceId, address payer, uint256 amount, uint64 dueAt, string calldata memo)
        external
        onlyMerchant
    {
        if (_invoices[invoiceId].status != Status.NONE) revert InvoiceExists(invoiceId);
        if (payer == address(0)) revert ZeroPayer();
        if (amount == 0) revert ZeroAmount();
        _invoices[invoiceId] = Invoice({
            payer: payer,
            amount: amount,
            dueAt: dueAt,
            paidAt: 0,
            status: Status.UNPAID,
            memo: memo
        });
        emit InvoiceCreated(invoiceId, payer, amount, dueAt, memo);
    }

    /// @notice Cancel an unpaid invoice. Only the merchant. A cancelled invoice can
    ///         never be paid.
    function cancelInvoice(bytes32 invoiceId) external onlyMerchant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status == Status.NONE) revert InvoiceMissing(invoiceId);
        if (inv.status != Status.UNPAID) revert NotUnpaid(invoiceId);
        inv.status = Status.CANCELLED;
        emit InvoiceCancelled(invoiceId);
    }

    /// @notice Settle an invoice the standard way: the payer must have approved this
    ///         contract for at least `amount` first. The exact invoice amount moves
    ///         payer -> merchant; the caller pays gas.
    function pay(bytes32 invoiceId) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status == Status.NONE) revert InvoiceMissing(invoiceId);
        if (inv.status == Status.PAID) revert AlreadyPaid(invoiceId);
        if (inv.status != Status.UNPAID) revert NotUnpaid(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer(msg.sender, inv.payer);
        _settle(inv, invoiceId, inv.payer);
        token.safeTransferFrom(msg.sender, merchant, inv.amount);
    }

    /// @notice Settle an invoice gaslessly: the payer signed an EIP-3009
    ///         `ReceiveWithAuthorization` off-chain (free, no gas). Anyone — the
    ///         merchant's relayer, the payer themselves — can submit it. The signed
    ///         nonce must be `authorizationNonce(invoiceId)`.
    function payWithAuthorization(
        bytes32 invoiceId,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status == Status.NONE) revert InvoiceMissing(invoiceId);
        if (inv.status == Status.PAID) revert AlreadyPaid(invoiceId);
        if (inv.status != Status.UNPAID) revert NotUnpaid(invoiceId);
        _settle(inv, invoiceId, inv.payer);
        IERC3009(address(token)).receiveWithAuthorization(
            inv.payer, address(this), inv.amount, validAfter, validBefore, authorizationNonce(invoiceId), v, r, s
        );
        token.safeTransfer(merchant, inv.amount);
    }

    /// @notice The EIP-3009 nonce a payer must sign to settle `invoiceId` gaslessly.
    ///         Bound to this contract + this invoice, so the signature is useless
    ///         anywhere else.
    function authorizationNonce(bytes32 invoiceId) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), invoiceId));
    }

    function invoiceOf(bytes32 invoiceId) external view returns (Invoice memory) {
        return _invoices[invoiceId];
    }

    function isPaid(bytes32 invoiceId) external view returns (bool) {
        return _invoices[invoiceId].status == Status.PAID;
    }

    /// @notice True when the invoice is still unpaid past its due date (dueAt != 0).
    function isOverdue(bytes32 invoiceId) external view returns (bool) {
        Invoice storage inv = _invoices[invoiceId];
        return inv.status == Status.UNPAID && inv.dueAt != 0 && block.timestamp > inv.dueAt;
    }

    function _settle(Invoice storage inv, bytes32 invoiceId, address payer) private {
        inv.status = Status.PAID;
        // casting to 'uint64' is safe because block.timestamp fits in uint64 for centuries
        // forge-lint: disable-next-line(unsafe-typecast)
        inv.paidAt = uint64(block.timestamp);
        emit Paid(invoiceId, payer, inv.amount, inv.paidAt);
    }
}
