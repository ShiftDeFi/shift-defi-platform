# Shift DeFi Platform

## Toolchain

Foundry is pinned to **v1.8.3**. Revert matching in `vm.expectRevert` differs between
Foundry releases, so the test suite is only guaranteed under the pinned version.

```sh
foundryup --install v1.8.3
npm ci
```
