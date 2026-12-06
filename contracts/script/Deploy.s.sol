// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {HashCommitmentVault} from "../src/HashCommitmentVault.sol";

/// Usage:
///   forge script script/Deploy.s.sol --rpc-url robinhood --broadcast --account <keystore-name>
contract Deploy is Script {
    function run() external returns (HashCommitmentVault vault) {
        vm.startBroadcast();
        vault = new HashCommitmentVault();
        vm.stopBroadcast();
        console2.log("HashCommitmentVault deployed at", address(vault));
        console2.log("chain id", block.chainid);
    }
}
