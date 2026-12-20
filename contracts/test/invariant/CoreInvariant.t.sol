// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import "../utils/CoreFixture.sol";
import {CoreHandler} from "./CoreHandler.sol";
import {console2} from "forge-std/console2.sol";

/// @notice Core invariants (SPEC-CORE §3.12, §4.7; TEST-PLAN I-08, I-10, I-14) over random sequences of
///         mints, redeems, pair exits, rebalances, accruals, StabilityPool actions, price moves and time.
contract CoreInvariantTest is StdInvariant, CoreFixture {
    CoreHandler internal h;
    address[] internal actors;
    /// @dev The account that holds and trades xSTOCK in the handler (the vault in a v1 market).
    address internal xHolder;

    /// @dev Opens the market under test and returns the xSTOCK holder.
    function _openMarket() internal virtual returns (address) {
        _openCore(Tier.X2);
        return vault;
    }

    function setUp() public override {
        super.setUp();
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        xHolder = _openMarket();
        vm.prank(address(timelock));
        risk.setDexRoute(address(stock), 0, address(v2), address(0), 0, 0, 100, 2000e18, 300);
        v2.setRate(address(stock), address(usd), P0);
        v2.setRate(address(usd), address(stock), 1e36 / P0);
        usd.mint(address(v2), 1e30);
        stock.mint(address(v2), 1e30);

        actors.push(alice);
        actors.push(bob);
        actors.push(carol);
        actors.push(dave);
        h = new CoreHandler(pool, stock, usd, feed, v2, registry, risk, xHolder, multisig, address(timelock), actors);
        feed.setPusher(address(h), true);
        for (uint256 i; i < actors.length; ++i) {
            stock.mint(actors[i], 1e24);
            vm.prank(actors[i]);
            stock.approve(address(pool), type(uint256).max);
        }
        stock.mint(xHolder, 1e24);
        vm.prank(xHolder);
        stock.approve(address(pool), type(uint256).max);
        // Carol (the dollar side) stakes most of her sUSD, as at a Flap open
        _stake(carol, 8000e18);
        targetContract(address(h));
    }

    // §3.12 inv 1
    function invariant_balancesCoverAccounting() public view {
        assertGe(stock.balanceOf(address(pool)), pool.collateral());
        assertGe(usd.balanceOf(address(pool)), pool.reserveBalance());
    }

    // §3.12 inv 2
    function invariant_suppliesMatchState() public view {
        PoolState memory s = pool.state();
        assertEq(s.dollarSupply, sUSD.totalSupply());
        assertEq(s.leverageSupply, xT.totalSupply());
    }

    // §3.12 inv 3-7, 10, 14 and §4.7 inv 4, 5, 9 (recorded per action by the handler)
    function invariant_perActionProperties() public view {
        assertEq(h.lastViolation(), "");
        assertFalse(h.navDropped());
        assertFalse(h.mintDollarAboveSell());
        assertFalse(h.mintLeverageRaisedLeverage());
        assertFalse(h.equityLost());
        assertFalse(h.redeemAboveLimit());
        assertFalse(h.rebalanceOvershoot());
        assertFalse(h.fundingTooLarge());
        assertFalse(h.fundingWhileEmpty());
        assertFalse(h.minTotalBroken());
        assertFalse(h.scaleDecreased());
        assertFalse(h.donateWrong());
        assertFalse(h.jitEarned());
    }

    // §4.7 inv 1-3 and "sum of all claims never exceeds the StabilityPool's balances"
    function invariant_stabilityPoolSolvent() public view {
        uint256 deps;
        uint256 st;
        uint256 rw;
        uint256 ex;
        for (uint256 i; i < actors.length; ++i) {
            deps += sp.depositOf(actors[i]);
            (uint256 a, uint256 b, uint256 c) = sp.pendingOf(actors[i]);
            st += a;
            rw += b;
            ex += c;
        }
        assertLe(deps, sp.totalDeposits());
        assertGe(sUSD.balanceOf(address(sp)), sp.totalDeposits() + rw);
        assertGe(stock.balanceOf(address(sp)), st);
        assertGe(usd.balanceOf(address(sp)), ex);
    }

    // §4.7 inv 5
    function invariant_productPositive() public view {
        assertGt(sp.P(), 0);
        assertGe(sp.P(), sp.P_PRECISION() / sp.SCALE_FACTOR());
    }

    // §4.7 inv 7: released never exceeds added (sUSD and extra streams)
    function invariant_streamsBounded() public view {
        assertLe(sp.streamOf(2).remaining + sp.streamOf(2).queued, h.added(2));
    }

    // §3.12 inv 9: seed ran once, binder cleared
    function invariant_seededOnce() public view {
        assertTrue(pool.seeded());
        assertEq(pool.binder(), address(0));
    }

    // RiskConfig: the effective ceiling never exceeds the hard cap or drops below the floor
    function invariant_ceilingBounds() public view {
        uint64 c = risk.effectiveCeiling(address(stock));
        assertLe(c, 2.1e18);
        assertGe(c, 1.3e18);
    }

    /// @dev Prints how many handler actions actually succeeded (run with -vv).
    function afterInvariant() public view {
        bytes32[14] memory k = [
            bytes32("mintDollar"),
            "redeemDollar",
            "mintLeverage",
            "redeemLeverage",
            "redeemLeverageDelever",
            "redeemPair",
            "rebalance",
            "rebalanceDex",
            "deposit",
            "withdraw",
            "claim",
            "movePrice",
            "actorMintLeverage",
            "actorRedeemLeverage"
        ];
        for (uint256 i; i < k.length; ++i) {
            console2.log(string(abi.encodePacked(k[i])), h.succeeded(k[i]), h.calls(k[i]));
        }
    }
}
