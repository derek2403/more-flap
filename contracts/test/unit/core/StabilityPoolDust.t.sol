// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {MockPool} from "../../utils/MockPool.sol";

/// @notice Review fix (fees #1) for the other reward streams: once every staker has left after an offset, the
///         phantom wei left in `totalDeposits` must not absorb sUSD rewards, funding, bStock fees or extra-token
///         rewards. They are queued and reach the next real stakers.
contract StabilityPoolDustTest is CoreFixture {
    MockPool internal mp;
    StabilityPool internal s;
    DollarToken internal d;

    function setUp() public override {
        super.setUp();
        mp = new MockPool(address(risk), address(stock), vault);
        d = DollarToken(LibClone.clone(address(new DollarToken())));
        d.initialize(address(mp), "MORE Dollar T", "sUSD-T");
        s = StabilityPool(LibClone.clone(address(new StabilityPool())));
        s.initialize(address(mp), address(d), address(stock), address(usd));
        mp.wire(address(s), address(d));
        stock.mint(address(mp), 1_000_000e18);
    }

    function _dep(address who, uint256 amount) internal {
        mp.mintDollar(who, amount);
        vm.startPrank(who);
        d.approve(address(s), amount);
        s.deposit(amount);
        vm.stopPrank();
    }

    function _leave(address who) internal {
        vm.startPrank(who);
        s.withdraw(type(uint256).max, who);
        s.claim(who);
        vm.stopPrank();
    }

    /// @dev Three odd stakes, one offset, everybody leaves: only phantom wei stay staked.
    function _phantom() internal returns (uint256 dust) {
        _dep(alice, 3333e18 + 7);
        _dep(bob, 4444e18 + 13);
        _dep(carol, 2222e18 + 1);
        mp.doOffset(3333e18, 30e18);
        _leave(alice);
        _leave(bob);
        _leave(carol);
        dust = s.totalDeposits();
    }

    function _addEverything() internal {
        mp.mintDollar(keeper, 300e18);
        usd.mint(keeper, 30e18);
        vm.startPrank(keeper);
        d.approve(address(s), 300e18);
        s.addReward(300e18);
        usd.approve(address(s), 30e18);
        s.addExtraReward(30e18);
        vm.stopPrank();
        mp.fund(4e18);
        mp.fee(3e18);
    }

    function test_phantomDustDoesNotAbsorbStreams() public {
        uint256 dust = _phantom();
        assertGt(dust, 0, "the scenario leaves phantom dust");
        assertLt(dust, s.DUST_DEPOSITS());
        _addEverything();
        vm.warp(block.timestamp + 3 days);
        _dep(dave, 100e18); // releases the three days into the queue
        assertEq(s.streamOf(0).queued, 304e18, "sUSD rewards and funding are queued");
        assertEq(s.streamOf(1).queued, 3e18, "bStock fees are queued");
        assertEq(s.streamOf(2).queued, 30e18, "extra rewards are queued");
        vm.warp(block.timestamp + 1);
        vm.prank(dave);
        s.claim(dave); // restarts the queued amounts for Dave
        vm.warp(block.timestamp + 3 days);
        vm.prank(dave);
        (uint256 st, uint256 rw, uint256 ex) = s.claim(dave);
        // Dave holds all but `dust` of 100e18 staked: he gets everything but a share of order 1e-17.
        assertApproxEqAbs(rw, 304e18, 1e4);
        assertApproxEqAbs(st, 3e18, 1e4);
        assertApproxEqAbs(ex, 30e18, 1e4);
        assertLe(rw, 304e18);
    }

    /// A real stake below the threshold earns nothing; the rewards wait for a real staker.
    function test_belowThresholdQueues() public {
        uint256 dust = s.DUST_DEPOSITS();
        _dep(alice, dust - 1);
        mp.fund(5e18);
        assertEq(s.streamOf(0).queued, 5e18);
        (, uint256 rw,) = s.pendingOf(alice);
        assertEq(rw, 0);
        _dep(alice, 1);
        mp.fund(5e18);
        (, rw,) = s.pendingOf(alice);
        assertEq(rw, 5e18, "at the threshold funding is paid at once");
    }
}
