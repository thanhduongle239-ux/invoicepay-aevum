// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {InvoicePay} from "../src/InvoicePay.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Deploy InvoicePay. Env: TOKEN (default: real tUSD8), MERCHANT (default: sender).
///         Aevum testnet: forge script script/Deploy.s.sol --rpc-url aevum --broadcast --legacy --account <name>
///         Local fork:    make deploy-fork   (throwaway deployer, impersonated by anvil)
contract Deploy is Script {
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external {
        address token = vm.envOr("TOKEN", TUSD8);
        address merchant = vm.envOr("MERCHANT", msg.sender);
        vm.broadcast();
        InvoicePay pay = new InvoicePay(IERC20(token), merchant);
        console.log("InvoicePay deployed at:", address(pay));
        console.log("token:              ", token);
        console.log("merchant:           ", merchant);
    }
}
