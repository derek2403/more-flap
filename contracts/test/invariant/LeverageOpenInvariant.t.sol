// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "./CoreInvariant.t.sol";

/// @notice The core invariants again on a v2 market (`leverageOpen`, no leverage minter, xSTOCK held directly),
///         plus the properties that only exist there: dead shares and balances that add up to the supplies.
contract LeverageOpenInvariantTest is CoreInvariantTest {
    uint256 internal constant DEAD_SHARES = 1000;
    address internal constant DEAD = address(0xdead);

    function _openMarket() internal override returns (address) {
        _openV2(Tier.X2, address(0), 100e18, 100e18, alice, carol);
        return alice;
    }

    /// xSTOCK supply never drops below the dead shares, and they stay locked.
    function invariant_deadSharesLocked() public view {
        assertEq(xT.balanceOf(DEAD), DEAD_SHARES);
        assertGe(xT.totalSupply(), DEAD_SHARES);
        assertGt(xT.totalSupply(), 0);
    }

    /// xSTOCK supply is the dead shares plus the actors' balances; sUSD supply is the actors, the StabilityPool
    /// and the fee recipient.
    function invariant_balancesSumToSupply() public view {
        uint256 xSum = xT.balanceOf(DEAD);
        uint256 sSum = sUSD.balanceOf(address(sp)) + sUSD.balanceOf(feeTo);
        for (uint256 i; i < actors.length; ++i) {
            xSum += xT.balanceOf(actors[i]);
            sSum += sUSD.balanceOf(actors[i]);
        }
        assertEq(xSum, xT.totalSupply());
        assertEq(sSum, sUSD.totalSupply());
    }

    /// No operator is set and no leverage minter exists.
    function invariant_noMinterNoOperator() public view {
        assertTrue(pool.leverageOpen());
        assertEq(pool.leverageMinter(), address(0));
        assertEq(pool.operator(), address(0));
    }
}
