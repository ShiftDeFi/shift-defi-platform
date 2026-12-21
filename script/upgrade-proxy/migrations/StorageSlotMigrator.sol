// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

/**
 * @title StorageSlotMigrator
 * @notice A one-off implementation that relocates a proxy's storage and hands the proxy on to its
 *         next implementation in the same call.
 * @dev Used as `ProxyAdmin.upgradeAndCall(proxy, migrator, abi.encodeCall(migrate, (...)))`. The
 *      proxy never rests on this implementation: `migrate` ends by upgrading to `nextImplementation`,
 *      so no transaction can reach the proxy between the move and the final upgrade.
 *
 *      Every source value is read before anything is written, then every source and cleared slot is
 *      zeroed, then every destination is written. Overlapping sources and destinations are therefore
 *      safe in any order.
 */
contract StorageSlotMigrator {
    error NotProxyAdmin();
    error LengthMismatch();

    /**
     * @notice Moves `from[i]` to `to[i]` for every `i`, zeroes `clear`, then upgrades to `nextImplementation`.
     * @param from The slots to read and zero.
     * @param to The slots to write, one per source.
     * @param clear Further slots to zero, holding values no layout reads.
     * @param nextImplementation The implementation the proxy ends on.
     */
    function migrate(
        bytes32[] calldata from,
        bytes32[] calldata to,
        bytes32[] calldata clear,
        address nextImplementation
    ) external {
        require(msg.sender == ERC1967Utils.getAdmin(), NotProxyAdmin());
        require(from.length == to.length, LengthMismatch());

        uint256[] memory values = new uint256[](from.length);
        for (uint256 i = 0; i < from.length; ++i) {
            bytes32 slot = from[i];
            uint256 value;
            assembly ("memory-safe") {
                value := sload(slot)
            }
            values[i] = value;
        }
        for (uint256 i = 0; i < from.length; ++i) {
            _zero(from[i]);
        }
        for (uint256 i = 0; i < clear.length; ++i) {
            _zero(clear[i]);
        }
        for (uint256 i = 0; i < to.length; ++i) {
            bytes32 slot = to[i];
            uint256 value = values[i];
            assembly ("memory-safe") {
                sstore(slot, value)
            }
        }

        ERC1967Utils.upgradeToAndCall(nextImplementation, "");
    }

    function _zero(bytes32 slot) private {
        assembly ("memory-safe") {
            sstore(slot, 0)
        }
    }
}
