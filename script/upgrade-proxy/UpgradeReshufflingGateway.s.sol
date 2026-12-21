// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {console2 as console} from "forge-std/console2.sol";

import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {ReshufflingGateway} from "contracts/ReshufflingGateway.sol";

contract UpgradeReshufflingGateway is Script {
    address private reshufflingGatewayProxy = vm.envAddress("RESHUFFLING_GATEWAY_PROXY");
    address private reshufflingGatewayProxyAdmin = vm.envAddress("RESHUFFLING_GATEWAY_PROXY_ADMIN");

    function run() public {
        bytes memory data = "";

        vm.startBroadcast();
        address newImplementation = address(new ReshufflingGateway());
        vm.stopBroadcast();

        bytes memory dataToSign = abi.encodeCall(
            ProxyAdmin.upgradeAndCall,
            (ITransparentUpgradeableProxy(reshufflingGatewayProxy), newImplementation, data)
        );

        console.log("Data to sign:");
        console.logBytes(dataToSign);
    }
}
