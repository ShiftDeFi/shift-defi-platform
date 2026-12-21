// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {console2 as console} from "forge-std/console2.sol";

import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {ContainerLocal} from "contracts/ContainerLocal.sol";
import {ContainerPrincipal} from "contracts/ContainerPrincipal.sol";
import {ReshufflingGateway} from "contracts/ReshufflingGateway.sol";
import {Vault} from "contracts/Vault.sol";

import {DevContainerSlotMoves} from "./migrations/DevContainerSlotMoves.sol";
import {StorageSlotMigrator} from "./migrations/StorageSlotMigrator.sol";

/**
 * @title UpgradeDevSuite
 * @notice Deploys the implementations for the dev suite on Ethereum and logs one `ProxyAdmin.upgradeAndCall`
 *         per proxy, in execution order, with the Safe that signs it.
 * @dev FOUNDRY_PROFILE=ethereum-dev forge script script/upgrade-proxy/UpgradeDevSuite.s.sol --rpc-url ethereum --broadcast
 *
 *      Order: the gateway and the containers first, the vault last, so the vault never calls
 *      `pendingCowOrderCount()` on a contract that does not have it yet.
 *
 *      ContainerLocal and the Arbitrum ContainerPrincipal go through `StorageSlotMigrator`, see
 *      `DevContainerSlotMoves`. Their moves are derived from the strategies and whitelisted tokens
 *      read when the script runs: regenerate the calls if either set changes before they execute.
 */
contract UpgradeDevSuite is Script {
    address internal constant VAULT = 0xB6Fa60AF402cd2810a68fC6b2F6Ce66C3d7233C4;
    address internal constant VAULT_PROXY_ADMIN = 0x110c5F95a68603b3fF5fA49014621B5385f8E848;
    address internal constant GATEWAY = 0x3B90634186FEf9A6Ea235A70C5654c0B7E1cef94;
    address internal constant GATEWAY_PROXY_ADMIN = 0x59F41c5324F0533E6eCe239D51eF4db6a418654B;
    address internal constant CONTAINER_LOCAL = 0x866AD6eD87C2A0AB43B498c3a92e383B466407fb;
    address internal constant CONTAINER_LOCAL_PROXY_ADMIN = 0xF4487e86DF78d01a84Db77829B8eF36f72202627;
    address internal constant PRINCIPAL_ARBITRUM = 0x760CAEc1c6fDFE48463f420E9539f3CF92D61D3C;
    address internal constant PRINCIPAL_ARBITRUM_PROXY_ADMIN = 0x047A918726e996BFC6061AF7d1de95E21046798C;
    address internal constant PRINCIPAL_MONAD = 0xa7bD36ddB5C26cB00f05E400d2585c6883A060A8;
    address internal constant PRINCIPAL_MONAD_PROXY_ADMIN = 0x3a85BE38d68E516A5e9012bE6774F9a9E4325E8F;

    /// @dev The implementations whose layout `DevContainerSlotMoves` describes. Anything else is refused.
    address internal constant CONTAINER_LOCAL_OLD_IMPLEMENTATION = 0xf6397f4C270faBf2c82C8Ed7a6Af2F44A53C4Fd8;
    address internal constant PRINCIPAL_ARBITRUM_OLD_IMPLEMENTATION = 0x0A8459D97965C7e7d018e6AE773acD0E7802Ebaf;

    /// @dev Every adapter the Arbitrum principal has enabled, from its `BridgeAdapterUpdated` events.
    address internal constant BRIDGE_ADAPTER_0 = 0xF59f926a6d634c4239A17AF4432E2E22eDfa525F;
    address internal constant BRIDGE_ADAPTER_1 = 0x4518c2B33B67d60B489b81f7C05D6D05529C051c;

    struct Implementations {
        address gateway;
        address containerLocal;
        address containerPrincipal;
        address vault;
        address migrator;
    }

    struct UpgradeCall {
        string name;
        address safe;
        address proxyAdmin;
        bytes data;
    }

    function run() external {
        vm.startBroadcast();
        Implementations memory implementations = deploy();
        vm.stopBroadcast();

        prepare(implementations);
    }

    /**
     * @notice Logs the upgrade calls for implementations already deployed, without deploying anything.
     * @dev forge script script/upgrade-proxy/UpgradeDevSuite.s.sol --rpc-url ethereum \
     *        --sig "prepare((address,address,address,address,address))" "(<gateway>,<local>,<principal>,<vault>,<migrator>)"
     *
     *      Each call is also logged as one `CALL|<safe>|<proxyAdmin>|<name>|<data>` line, for tooling.
     */
    function prepare(Implementations memory implementations) public view {
        console.log("ReshufflingGateway implementation:", implementations.gateway);
        console.log("ContainerLocal implementation:    ", implementations.containerLocal);
        console.log("ContainerPrincipal implementation:", implementations.containerPrincipal);
        console.log("Vault implementation:             ", implementations.vault);
        console.log("StorageSlotMigrator:              ", implementations.migrator);

        UpgradeCall[] memory calls = upgradeCalls(implementations);
        for (uint256 i = 0; i < calls.length; ++i) {
            console.log("");
            console.log(string.concat(vm.toString(i + 1), ". ", calls[i].name));
            console.log("   Safe: ", calls[i].safe);
            console.log("   To:   ", calls[i].proxyAdmin);
            console.log("   Data: ");
            console.logBytes(calls[i].data);
        }
        for (uint256 i = 0; i < calls.length; ++i) {
            console.log(
                string.concat(
                    "CALL|",
                    vm.toString(calls[i].safe),
                    "|",
                    vm.toString(calls[i].proxyAdmin),
                    "|",
                    calls[i].name,
                    "|",
                    vm.toString(calls[i].data)
                )
            );
        }
    }

    function deploy() public returns (Implementations memory implementations) {
        implementations.gateway = address(new ReshufflingGateway());
        implementations.containerLocal = address(new ContainerLocal());
        implementations.containerPrincipal = address(new ContainerPrincipal());
        implementations.vault = address(new Vault());
        implementations.migrator = address(new StorageSlotMigrator());
    }

    function upgradeCalls(Implementations memory implementations) public view returns (UpgradeCall[] memory calls) {
        require(_implementation(CONTAINER_LOCAL) == CONTAINER_LOCAL_OLD_IMPLEMENTATION, "ContainerLocal layout");
        require(_implementation(PRINCIPAL_ARBITRUM) == PRINCIPAL_ARBITRUM_OLD_IMPLEMENTATION, "principal layout");

        calls = new UpgradeCall[](5);
        calls[0] = _upgrade("ReshufflingGateway", GATEWAY, GATEWAY_PROXY_ADMIN, implementations.gateway, "");
        calls[1] = _upgrade(
            "ContainerLocal, migrating storage",
            CONTAINER_LOCAL,
            CONTAINER_LOCAL_PROXY_ADMIN,
            implementations.migrator,
            _migrateCall(
                DevContainerSlotMoves.containerLocal(ContainerLocal(CONTAINER_LOCAL).getStrategies()),
                implementations.containerLocal
            )
        );
        calls[2] = _upgrade(
            "ContainerPrincipal (Arbitrum), migrating storage",
            PRINCIPAL_ARBITRUM,
            PRINCIPAL_ARBITRUM_PROXY_ADMIN,
            implementations.migrator,
            _migrateCall(
                DevContainerSlotMoves.containerPrincipal(whitelistedTokens(PRINCIPAL_ARBITRUM), bridgeAdapters()),
                implementations.containerPrincipal
            )
        );
        calls[3] = _upgrade(
            "ContainerPrincipal (Monad)",
            PRINCIPAL_MONAD,
            PRINCIPAL_MONAD_PROXY_ADMIN,
            implementations.containerPrincipal,
            ""
        );
        calls[4] = _upgrade("Vault", VAULT, VAULT_PROXY_ADMIN, implementations.vault, "");
    }

    /// @dev `Container._whitelistedTokens` is an `EnumerableSet` at slot 3 in every layout, values at `keccak256(3)`.
    function whitelistedTokens(address container) public view returns (address[] memory tokens) {
        tokens = new address[](uint256(vm.load(container, bytes32(uint256(3)))));
        uint256 values = uint256(keccak256(abi.encode(uint256(3))));
        for (uint256 i = 0; i < tokens.length; ++i) {
            tokens[i] = address(uint160(uint256(vm.load(container, bytes32(values + i)))));
        }
    }

    function bridgeAdapters() public pure returns (address[] memory adapters) {
        adapters = new address[](2);
        adapters[0] = BRIDGE_ADAPTER_0;
        adapters[1] = BRIDGE_ADAPTER_1;
    }

    function _upgrade(
        string memory name,
        address proxy,
        address proxyAdmin,
        address implementation,
        bytes memory data
    ) internal view returns (UpgradeCall memory) {
        require(_admin(proxy) == proxyAdmin, string.concat(name, ": proxy admin"));
        return
            UpgradeCall({
                name: name,
                safe: ProxyAdmin(proxyAdmin).owner(),
                proxyAdmin: proxyAdmin,
                data: abi.encodeCall(
                    ProxyAdmin.upgradeAndCall,
                    (ITransparentUpgradeableProxy(proxy), implementation, data)
                )
            });
    }

    function _migrateCall(
        DevContainerSlotMoves.Moves memory moves,
        address nextImplementation
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(StorageSlotMigrator.migrate, (moves.from, moves.to, moves.clear, nextImplementation));
    }

    function _implementation(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
    }

    function _admin(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
    }
}
