// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @notice Test-only stand-in for tUSD8 on Aevum: a 6-decimal ERC20 with EIP-3009
///         `receiveWithAuthorization`, same EIP-712 domain (name "tUSD8", version "2")
///         as the real token, so the same signing code works in unit tests and on the
///         fork. NEVER deploy this to a real network.
contract MockUSD8 is ERC20, EIP712 {
    bytes32 private constant RECEIVE_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    mapping(bytes32 nonce => bool used) public authorizationUsed;

    error AuthorizationUsed(bytes32 nonce);
    error AuthorizationExpired(uint256 validAfter, uint256 validBefore);
    error BadSignature(address recovered, address from);

    constructor() ERC20("tUSD8", "tUSD8") EIP712("tUSD8", "2") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @notice Exposed so tests (and tooling) can build the exact EIP-712 digest
    ///         the signer must sign, without re-deriving the domain separator.
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @notice EIP-3009 signed transfer. The signature authorizes THIS contract to
    ///         move `value` from `from` to `to`, once, inside [validAfter, validBefore).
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
    ) external {
        if (authorizationUsed[nonce]) revert AuthorizationUsed(nonce);
        if (validAfter > block.timestamp || block.timestamp >= validBefore) {
            revert AuthorizationExpired(validAfter, validBefore);
        }
        bytes32 structHash =
            keccak256(abi.encode(RECEIVE_TYPEHASH, from, to, value, validAfter, validBefore, nonce));
        address signer = ECDSA.recover(_hashTypedDataV4(structHash), v, r, s);
        if (signer != from) revert BadSignature(signer, from);
        authorizationUsed[nonce] = true;
        _transfer(from, to, value);
    }
}
