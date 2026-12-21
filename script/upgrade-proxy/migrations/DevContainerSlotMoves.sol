// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title DevContainerSlotMoves
 * @notice The storage moves that bring the dev suite's ContainerLocal and Arbitrum ContainerPrincipal
 *         onto the current layout, for `StorageSlotMigrator.migrate`.
 * @dev Both proxies run implementations built before `Container` reserved its `uint256[50] __gap`, so
 *      every variable after `Container`'s own sits 50 slots below where the current code reads it.
 *      `Container`'s slots 0 to 5 are unchanged. A mapping entry lives at `keccak256(key, base)`, so
 *      moving a mapping's base means moving each entry by its key.
 *
 *      ContainerLocal, old to current:
 *        6..16   `_strategies` through `priceOracle` (with `isReshuffling`, `isResolvingEmergency`)  -> 56..66
 *        67..68  `status`, `registeredWithdrawShareAmount`                                          -> 117..118
 *        `_strategies` values at `keccak256(6) + i`, its positions and both nav mappings, by strategy
 *
 *      ContainerPrincipal, old to current:
 *        6..11   `messageRouter` through `_isBridgeAdapterSupported`                                 -> 56..61
 *        62..65  `status`, `nav0`, `nav1`, `registeredWithdrawShareAmount`                         -> 112..115
 *        `_expectedTokenAmounts` by token, `_isBridgeAdapterSupported` by adapter
 *        12..15  cleared: `status` to `registeredWithdrawShareAmount` of an earlier layout with no gaps,
 *                which an upgrade left behind and which now fall inside `Container`'s `__gap`
 */
library DevContainerSlotMoves {
    uint256 internal constant SHIFT = 50;

    struct Moves {
        bytes32[] from;
        bytes32[] to;
        bytes32[] clear;
    }

    function containerLocal(address[] memory strategies) internal pure returns (Moves memory moves) {
        uint256 count = 13 + strategies.length * 4;
        moves.from = new bytes32[](count);
        moves.to = new bytes32[](count);
        moves.clear = new bytes32[](0);

        uint256 n;
        for (uint256 slot = 6; slot <= 16; ++slot) {
            n = _push(moves, n, bytes32(slot), bytes32(slot + SHIFT));
        }
        for (uint256 slot = 67; slot <= 68; ++slot) {
            n = _push(moves, n, bytes32(slot), bytes32(slot + SHIFT));
        }

        uint256 oldValues = uint256(keccak256(abi.encode(uint256(6))));
        uint256 newValues = uint256(keccak256(abi.encode(uint256(6 + SHIFT))));
        for (uint256 i = 0; i < strategies.length; ++i) {
            n = _push(moves, n, bytes32(oldValues + i), bytes32(newValues + i));
            for (uint256 base = 7; base <= 9; ++base) {
                n = _push(moves, n, _entry(strategies[i], base), _entry(strategies[i], base + SHIFT));
            }
        }
    }

    function containerPrincipal(
        address[] memory tokens,
        address[] memory bridgeAdapters
    ) internal pure returns (Moves memory moves) {
        uint256 count = 10 + tokens.length + bridgeAdapters.length;
        moves.from = new bytes32[](count);
        moves.to = new bytes32[](count);

        uint256 n;
        for (uint256 slot = 6; slot <= 11; ++slot) {
            n = _push(moves, n, bytes32(slot), bytes32(slot + SHIFT));
        }
        for (uint256 slot = 62; slot <= 65; ++slot) {
            n = _push(moves, n, bytes32(slot), bytes32(slot + SHIFT));
        }
        for (uint256 i = 0; i < tokens.length; ++i) {
            n = _push(moves, n, _entry(tokens[i], 10), _entry(tokens[i], 10 + SHIFT));
        }
        for (uint256 i = 0; i < bridgeAdapters.length; ++i) {
            n = _push(moves, n, _entry(bridgeAdapters[i], 11), _entry(bridgeAdapters[i], 11 + SHIFT));
        }

        moves.clear = new bytes32[](4);
        for (uint256 i = 0; i < 4; ++i) {
            moves.clear[i] = bytes32(12 + i);
        }
    }

    function _push(Moves memory moves, uint256 n, bytes32 from, bytes32 to) private pure returns (uint256) {
        moves.from[n] = from;
        moves.to[n] = to;
        return n + 1;
    }

    function _entry(address key, uint256 base) private pure returns (bytes32) {
        return keccak256(abi.encode(key, base));
    }
}
