// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier} from "../../src/core/MoreTypes.sol";
import {RevenueBase} from "../unit/periphery/RevenueBase.sol";
import {RevenueHandler} from "./RevenueHandler.sol";
import {console2} from "forge-std/console2.sol";

/// @notice Review fix R10: stateful fuzzing of the RevenueDistributor. Every collect pulls at most the eligible fee
///         and never reverts, rebates respect both fee floors, the creator is never paid while its market closes for
///         cause, the stock books always balance, every credit is backed, and staked MORE only leaves by unstaking.
/// forge-config: default.invariant.runs = 128
/// forge-config: default.invariant.depth = 128
contract RevenueInvariantTest is RevenueBase {
    RevenueHandler internal h;
    address[2] internal markets;
    address[] internal actors;

    function setUp() public override {
        super.setUp();
        markets[0] = p;
        vm.prank(bob);
        markets[1] = factory.createWithFees(asset, Tier.X1_5, 100e18, 25e18, 0, 8, 6, 10, 20);
        actors.push(alice);
        actors.push(bob);
        actors.push(carol);
        actors.push(dave);
        RevenueHandler.Env memory e = RevenueHandler.Env({
            dist: dist,
            cv: cv,
            factory: factory,
            registry: registry,
            treasury: treasury,
            stock: stock,
            coin: stakeCoin,
            feed: feed,
            timelock: address(timelock),
            guardian: guardian,
            pauser: multisig
        });
        h = new RevenueHandler(e, markets, actors);
        feed.setPusher(address(h), true);
        for (uint256 i; i < actors.length; ++i) {
            stock.mint(actors[i], 1e24);
            vm.startPrank(actors[i]);
            stock.approve(markets[0], type(uint256).max);
            stock.approve(markets[1], type(uint256).max);
            vm.stopPrank();
        }
        // Two aged members (top tier and a middle tier), so many trades carry a rebate from the start.
        h.stakeMore(2, 5_000_000e18);
        h.stakeMore(3, 100_000e18);
        h.warp(1 days);
        targetContract(address(h));
    }

    function invariant_perTradeProperties() public view {
        assertEq(h.violation(), "");
    }

    /// @dev Stock held = creator and rebate credits + founder dues + pending buyback + reserve, exactly.
    function invariant_stockBooksBalance() public view {
        assertEq(
            stock.balanceOf(address(dist)),
            dist.outstanding(asset) + dist.founderDue(asset, 0) + dist.founderDue(asset, 1) + dist.pendingBuyback(asset)
                + dist.reserve(asset)
        );
    }

    /// @dev Every credit belongs to a known account, so the sum of credits equals `outstanding` (<= balance).
    function invariant_creditsAreBacked() public view {
        uint256 sum;
        for (uint256 i; i < actors.length; ++i) {
            sum += dist.claimable(actors[i], asset);
        }
        assertEq(sum, dist.outstanding(asset));
        assertLe(sum, stock.balanceOf(address(dist)));
    }

    /// @dev MORE enters by stake or by mistake and leaves only by unstake or by the sweep of the surplus.
    function invariant_stakedCoinOnlyLeavesByUnstake() public view {
        uint256 sum;
        for (uint256 i; i < actors.length; ++i) {
            (uint192 amount,) = dist.membership(actors[i]);
            sum += amount;
        }
        assertEq(sum, dist.totalMembership());
        assertEq(h.coinStaked() - h.coinUnstaked(), dist.totalMembership());
        uint256 held = stakeCoin.balanceOf(address(dist));
        assertEq(held, h.coinStaked() - h.coinUnstaked() + h.coinStray() - h.coinSwept());
        assertGe(held, dist.totalMembership());
    }

    /// @dev Converted stock and donations reach the market buyback budget in full, and no approval is left behind.
    function invariant_conversionsAndAllowances() public view {
        assertEq(cv.marketBudget(), h.converted() + h.donated() - h.spentMarket());
        assertEq(cv.marketBuybackBnb(), h.converted() + h.donated());
        assertEq(stock.allowance(address(dist), address(router)), 0);
        for (uint256 i; i < 2; ++i) {
            address q = h.poolAt(i);
            assertEq(stock.allowance(q, address(dist)), 0);
            assertEq(stock.allowance(address(dist), q), 0);
        }
    }

    /// @dev A donation through fundBuyback is never booked or split as tax: only the BNB sent as tax is, and the
    ///      vault's BNB is exactly its books.
    function invariant_donationsAreNotTax() public view {
        assertEq(cv.taxInfo().bnbReceived + cv.unbookedBnb(), h.taxed());
        assertEq(
            address(cv).balance,
            cv.marketBudget() + cv.unsplitBnb() + cv.taxInfo().parked + cv.taxInfo().buybackBudget + cv.unbookedBnb()
        );
    }

    function afterInvariant() external view {
        console2.log("trades", h.trades(), "with rebate", h.rebates());
        console2.log("closing-for-cause trades", h.causeTrades(), "converted", h.converted());
        console2.log("swept", h.coinSwept(), "staked", dist.totalMembership());
        console2.log("trade attempts", h.attempts(), "reopened", h.reopened());
        console2.log("creator-credited trades", h.creatorTrades(), "platform-creator trades", h.platformTrades());
        console2.log("rotations", h.rotations(), "donated", h.donated());
        console2.log("reserve draws", h.draws());
    }
}
