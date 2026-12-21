// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

import {Test} from "forge-std/Test.sol";

import {ContainerLocal} from "contracts/ContainerLocal.sol";
import {ContainerPrincipal} from "contracts/ContainerPrincipal.sol";
import {ReshufflingGateway} from "contracts/ReshufflingGateway.sol";
import {Vault} from "contracts/Vault.sol";
import {ICowProtocolModule} from "contracts/interfaces/ICowProtocolModule.sol";
import {IReshufflingGateway} from "contracts/interfaces/IReshufflingGateway.sol";

import {DevContainerSlotMoves} from "script/upgrade-proxy/migrations/DevContainerSlotMoves.sol";
import {StorageSlotMigrator} from "script/upgrade-proxy/migrations/StorageSlotMigrator.sol";
import {UpgradeDevSuite} from "script/upgrade-proxy/UpgradeDevSuite.s.sol";

/**
 * @dev Upgrades the dev suite on an Ethereum fork, in the order the upgrade is executed on chain:
 *      the gateway and the containers first, the vault last. Every public getter of the five
 *      proxies is read as raw return data before the upgrade and compared after it, so a shifted
 *      storage slot shows up as a changed value.
 *
 *      ContainerLocal and the Arbitrum ContainerPrincipal run a layout without `Container`'s `__gap`,
 *      so they go through `StorageSlotMigrator`, which moves their storage and upgrades in one call.
 *      The upgrade itself replays the calls `UpgradeDevSuite` logs for signing.
 *
 *      FOUNDRY_PROFILE=ethereum-dev forge test --match-path test/fork/UpgradeDevSuite.t.sol
 *
 *      FORK_BLOCK pins the fork; unset, it runs against the latest block.
 *      USE_DEPLOYED=true upgrades to the implementations already on chain instead of fresh copies.
 */
contract UpgradeDevSuiteTest is Test {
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

    struct Probe {
        address target;
        bytes data;
        bytes result;
    }

    Probe[] internal probes;

    DevContainerSlotMoves.Moves internal localMoves;
    DevContainerSlotMoves.Moves internal principalMoves;

    function setUp() public {
        uint256 forkBlock = vm.envOr("FORK_BLOCK", uint256(0));
        if (forkBlock == 0) {
            vm.createSelectFork("ethereum");
        } else {
            vm.createSelectFork("ethereum", forkBlock);
        }

        _probeVault();
        _probeContainerLocal();
        _probePrincipal(PRINCIPAL_ARBITRUM);
        _probePrincipal(PRINCIPAL_MONAD);
        _probeGateway();

        UpgradeDevSuite script = new UpgradeDevSuite();
        localMoves = DevContainerSlotMoves.containerLocal(ContainerLocal(CONTAINER_LOCAL).getStrategies());
        principalMoves = DevContainerSlotMoves.containerPrincipal(
            script.whitelistedTokens(PRINCIPAL_ARBITRUM),
            script.bridgeAdapters()
        );
    }

    function test_Upgrade_PreservesState() public {
        _upgradeAll();

        uint256 mismatches;
        for (uint256 i = 0; i < probes.length; ++i) {
            (bool success, bytes memory result) = probes[i].target.staticcall(probes[i].data);
            if (!success || keccak256(result) != keccak256(probes[i].result)) {
                ++mismatches;
                emit log_named_string("changed", _label(i));
                emit log_named_bytes("  before", probes[i].result);
                emit log_named_bytes("  after", success ? result : bytes("reverted"));
            }
        }
        assertEq(mismatches, 0, "getters changed across the upgrade");
    }

    function test_Upgrade_MovesEverySlotAndClearsTheOldOnes() public {
        bytes32[] memory localValues = _loadAll(CONTAINER_LOCAL, localMoves.from);
        bytes32[] memory principalValues = _loadAll(PRINCIPAL_ARBITRUM, principalMoves.from);

        _upgradeAll();

        _assertMoved(CONTAINER_LOCAL, localMoves, localValues);
        _assertMoved(PRINCIPAL_ARBITRUM, principalMoves, principalValues);
    }

    function test_RevertIf_Migrate_NotCalledByProxyAdmin() public {
        StorageSlotMigrator migrator = new StorageSlotMigrator();
        bytes32[] memory none = new bytes32[](0);

        vm.expectRevert(StorageSlotMigrator.NotProxyAdmin.selector);
        migrator.migrate(none, none, none, address(0));
    }

    function test_Upgrade_PointsProxiesAtNewImplementations() public {
        address[5] memory implementations = _upgradeAll();
        address[5] memory proxies = [GATEWAY, CONTAINER_LOCAL, PRINCIPAL_ARBITRUM, PRINCIPAL_MONAD, VAULT];

        for (uint256 i = 0; i < proxies.length; ++i) {
            assertEq(_implementation(proxies[i]), implementations[i]);
        }
    }

    function test_Upgrade_CowModuleStartsUnset() public {
        _upgradeAll();

        address[4] memory owners = [GATEWAY, CONTAINER_LOCAL, PRINCIPAL_ARBITRUM, PRINCIPAL_MONAD];
        for (uint256 i = 0; i < owners.length; ++i) {
            assertEq(ICowProtocolModule(owners[i]).cowAdapter(), address(0));
            assertEq(ICowProtocolModule(owners[i]).pendingCowOrderCount(), 0);
        }
    }

    function test_Upgrade_ReshufflingModeRoundTrip() public {
        _upgradeAll();
        address manager = _vaultRoleHolder();

        vm.prank(manager);
        Vault(VAULT).enableReshufflingMode();
        assertTrue(Vault(VAULT).isReshuffling());

        vm.prank(manager);
        Vault(VAULT).disableReshufflingMode();
        assertFalse(Vault(VAULT).isReshuffling());
    }

    function test_Upgrade_AcceptsDeposit() public {
        _upgradeAll();

        address depositor = makeAddr("depositor");
        IERC20 notion = Vault(VAULT).notion();
        uint256 amount = Vault(VAULT).minDepositAmount();
        uint256 batchId = Vault(VAULT).depositBatchId();
        uint256 buffered = Vault(VAULT).bufferedDeposits();
        deal(address(notion), depositor, amount);

        vm.startPrank(depositor);
        notion.approve(VAULT, amount);
        Vault(VAULT).deposit(amount, depositor);
        vm.stopPrank();

        assertEq(Vault(VAULT).bufferedDeposits(), buffered + amount);
        assertEq(Vault(VAULT).pendingBatchDeposits(batchId, depositor), amount);
    }

    function test_RevertIf_EnableReshufflingMode_VaultUpgradedFirst() public {
        _upgrade(VAULT, VAULT_PROXY_ADMIN, address(new Vault()));
        address manager = _vaultRoleHolder();

        vm.prank(manager);
        vm.expectRevert();
        Vault(VAULT).enableReshufflingMode();
    }

    /// @dev Executes exactly the calls `UpgradeDevSuite` logs for signing, each from the Safe it names.
    function _upgradeAll() internal returns (address[5] memory implementations) {
        UpgradeDevSuite script = new UpgradeDevSuite();
        UpgradeDevSuite.Implementations memory deployed = vm.envOr("USE_DEPLOYED", false)
            ? _deployedImplementations()
            : script.deploy();
        UpgradeDevSuite.UpgradeCall[] memory calls = script.upgradeCalls(deployed);

        for (uint256 i = 0; i < calls.length; ++i) {
            assertEq(ProxyAdmin(calls[i].proxyAdmin).owner(), calls[i].safe, calls[i].name);
            vm.prank(calls[i].safe);
            (bool success, bytes memory reason) = calls[i].proxyAdmin.call(calls[i].data);
            if (!success) {
                assembly ("memory-safe") {
                    revert(add(reason, 0x20), mload(reason))
                }
            }
        }

        implementations = [
            deployed.gateway,
            deployed.containerLocal,
            deployed.containerPrincipal,
            deployed.containerPrincipal,
            deployed.vault
        ];
    }

    function _upgrade(address proxy, address proxyAdmin, address implementation) internal {
        assertEq(_admin(proxy), proxyAdmin, "proxy admin");
        vm.prank(ProxyAdmin(proxyAdmin).owner());
        ProxyAdmin(proxyAdmin).upgradeAndCall(ITransparentUpgradeableProxy(proxy), implementation, "");
    }

    function _assertMoved(
        address proxy,
        DevContainerSlotMoves.Moves memory moves,
        bytes32[] memory values
    ) internal view {
        for (uint256 i = 0; i < moves.to.length; ++i) {
            assertEq(vm.load(proxy, moves.to[i]), values[i], "moved value");
            assertEq(vm.load(proxy, moves.from[i]), bytes32(0), "vacated slot");
        }
        for (uint256 i = 0; i < moves.clear.length; ++i) {
            assertEq(vm.load(proxy, moves.clear[i]), bytes32(0), "cleared slot");
        }
    }

    function _loadAll(address proxy, bytes32[] memory slots) internal view returns (bytes32[] memory values) {
        values = new bytes32[](slots.length);
        for (uint256 i = 0; i < slots.length; ++i) {
            values[i] = vm.load(proxy, slots[i]);
        }
    }

    /// @dev The implementations `UpgradeDevSuite` deployed on 2026-12-21, block 26678833.
    function _deployedImplementations() internal pure returns (UpgradeDevSuite.Implementations memory) {
        return
            UpgradeDevSuite.Implementations({
                gateway: 0x7D857Cf249f604Ecb706640A6373fBd38ac45Ac0,
                containerLocal: 0x072648e8409d01c4a53E91fCfF1ac0d4d2D88eE3,
                containerPrincipal: 0xB4a524Fe9cf398C2184b4063A89B1b6F75BDb824,
                vault: 0x164C79223c916D9C5DD7122DE7b7b4F7c5340C30,
                migrator: 0x57e98d21A534385E9Ba1150295bda71c76842D5a
            });
    }

    /// @dev The account holding both reshuffling roles on the vault, which the round trip needs.
    function _vaultRoleHolder() internal view returns (address holder) {
        holder = ProxyAdmin(VAULT_PROXY_ADMIN).owner();
        assertTrue(Vault(VAULT).hasRole(keccak256("RESHUFFLING_MANAGER_ROLE"), holder), "manager role");
        assertTrue(Vault(VAULT).hasRole(keccak256("RESHUFFLING_EXECUTOR_ROLE"), holder), "executor role");
    }

    function _probeVault() internal {
        _probe(VAULT, "name()");
        _probe(VAULT, "symbol()");
        _probe(VAULT, "decimals()");
        _probe(VAULT, "totalSupply()");
        _probe(VAULT, "paused()");
        _probe(VAULT, "status()");
        _probe(VAULT, "notion()");
        _probe(VAULT, "maxDepositAmount()");
        _probe(VAULT, "minDepositAmount()");
        _probe(VAULT, "maxDepositBatchSize()");
        _probe(VAULT, "minDepositBatchSize()");
        _probe(VAULT, "minWithdrawBatchRatio()");
        _probe(VAULT, "depositBatchId()");
        _probe(VAULT, "lastResolvedDepositBatchId()");
        _probe(VAULT, "bufferedDeposits()");
        _probe(VAULT, "totalUnclaimedNotionRemainder()");
        _probe(VAULT, "withdrawBatchId()");
        _probe(VAULT, "lastResolvedWithdrawBatchId()");
        _probe(VAULT, "bufferedSharesToWithdraw()");
        _probe(VAULT, "totalUnclaimedNotionForWithdraw()");
        _probe(VAULT, "reshufflingGateway()");
        _probe(VAULT, "isReshuffling()");
        _probe(VAULT, "lastResolvedDepositBatchBlock()");
        _probe(VAULT, "lastResolvedWithdrawBatchBlock()");
        _probe(VAULT, "forcedDepositThreshold()");
        _probe(VAULT, "forcedWithdrawThreshold()");
        _probe(VAULT, "forcedBatchBlockLimit()");
        _probe(VAULT, "pendingBurnShares()");
        _probe(VAULT, "getContainers()");
        _probeCall(VAULT, abi.encodeWithSignature("containerByChainId(uint256)", block.chainid));

        (address[] memory containers, ) = Vault(VAULT).getContainers();
        for (uint256 i = 0; i < containers.length; ++i) {
            _probeCall(VAULT, abi.encodeWithSignature("isContainer(address)", containers[i]));
            _probeCall(VAULT, abi.encodeWithSignature("containerWeights(address)", containers[i]));
            _probeCall(VAULT, abi.encodeWithSignature("balanceOf(address)", containers[i]));
        }

        uint256 depositBatch = Vault(VAULT).lastResolvedDepositBatchId();
        _probeCall(VAULT, abi.encodeWithSignature("depositBatchTotalNotion(uint256)", depositBatch));
        _probeCall(VAULT, abi.encodeWithSignature("depositBatchTotalShares(uint256)", depositBatch));
        _probeCall(VAULT, abi.encodeWithSignature("batchNotionRemainder(uint256)", depositBatch));

        uint256 withdrawBatch = Vault(VAULT).lastResolvedWithdrawBatchId();
        _probeCall(VAULT, abi.encodeWithSignature("withdrawBatchTotalShares(uint256)", withdrawBatch));
        _probeCall(VAULT, abi.encodeWithSignature("withdrawBatchTotalNotion(uint256)", withdrawBatch));
    }

    function _probeContainerLocal() internal {
        _probeContainer(CONTAINER_LOCAL);
        _probe(CONTAINER_LOCAL, "reshufflingGateway()");
        _probe(CONTAINER_LOCAL, "treasury()");
        _probe(CONTAINER_LOCAL, "feePct()");
        _probe(CONTAINER_LOCAL, "priceOracle()");
        _probe(CONTAINER_LOCAL, "isReshuffling()");
        _probe(CONTAINER_LOCAL, "isResolvingEmergency()");
        _probe(CONTAINER_LOCAL, "getStrategies()");
        _probe(CONTAINER_LOCAL, "getStrategiesNumber()");
        _probe(CONTAINER_LOCAL, "getTotalNavs()");
        _probe(CONTAINER_LOCAL, "registeredWithdrawShareAmount()");

        address[] memory strategies = ContainerLocal(CONTAINER_LOCAL).getStrategies();
        for (uint256 i = 0; i < strategies.length; ++i) {
            _probeCall(CONTAINER_LOCAL, abi.encodeWithSignature("isStrategy(address)", strategies[i]));
        }
    }

    function _probePrincipal(address principal) internal {
        _probeContainer(principal);
        _probe(principal, "messageRouter()");
        _probe(principal, "peerContainer()");
        _probe(principal, "remoteChainId()");
        _probe(principal, "claimCounter()");
        _probe(principal, "nav0()");
        _probe(principal, "nav1()");
        _probe(principal, "registeredWithdrawShareAmount()");

        if (principal == PRINCIPAL_ARBITRUM) {
            address[] memory adapters = new UpgradeDevSuite().bridgeAdapters();
            for (uint256 i = 0; i < adapters.length; ++i) {
                _probeCall(principal, abi.encodeWithSignature("isBridgeAdapterSupported(address)", adapters[i]));
            }
        }
    }

    /// @dev Getters `Container` declares, shared by both container types.
    function _probeContainer(address container) internal {
        _probe(container, "vault()");
        _probe(container, "notion()");
        _probe(container, "swapRouter()");
        _probe(container, "containerType()");
        _probe(container, "status()");
        _probe(container, "paused()");

        address[] memory tokens = IReshufflingGateway(GATEWAY).getWhitelistedTokens();
        _probeCall(container, abi.encodeWithSignature("isTokenWhitelisted(address)", Vault(VAULT).notion()));
        for (uint256 i = 0; i < tokens.length; ++i) {
            _probeCall(container, abi.encodeWithSignature("isTokenWhitelisted(address)", tokens[i]));
        }
    }

    function _probeGateway() internal {
        _probe(GATEWAY, "vault()");
        _probe(GATEWAY, "swapRouter()");
        _probe(GATEWAY, "getWhitelistedTokens()");
    }

    function _probe(address target, string memory signature) internal {
        _probeCall(target, abi.encodeWithSignature(signature));
    }

    function _probeCall(address target, bytes memory data) internal {
        (bool success, bytes memory result) = target.staticcall(data);
        require(success, string.concat("probe reverted before upgrade: ", _describe(target, data)));
        probes.push(Probe({target: target, data: data, result: result}));
    }

    function _label(uint256 i) internal view returns (string memory) {
        return _describe(probes[i].target, probes[i].data);
    }

    function _describe(address target, bytes memory data) internal pure returns (string memory) {
        return string.concat(vm.toString(target), " ", vm.toString(data));
    }

    function _implementation(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
    }

    function _admin(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
    }
}
