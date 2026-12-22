// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {MockERC20} from "../utils/MockERC20.sol";
import {MarketRegistry} from "../../src/core/MarketRegistry.sol";
import {Treasury} from "../../src/core/Treasury.sol";
import {LeveragePool} from "../../src/core/LeveragePool.sol";
import {MarketFactory} from "../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../src/periphery/interfaces/IMarketFactory.sol";
import {RevenueDistributor} from "../../src/revenue/RevenueDistributor.sol";
import {CoinVault} from "../../src/coin/CoinVault.sol";

/// @notice Drives the RevenueDistributor through random sequences of trades (mints and redemptions with any
///         rebate recipient), membership stakes, claims, conversions, founder budgets and payments, reserve draws,
///         stray coin and sweeps, platform-fee changes, closes, takeovers and time. Per-trade properties are
///         recorded as ghost flags; reverts of individual actions are ignored (fail_on_revert = false).
contract RevenueHandler is Test {
    bytes32 internal constant ALLOCATED =
        keccak256("Allocated(address,address,address,uint256,uint256,uint256,uint256)");
    bytes32 internal constant REBATE = keccak256("RebateCredited(address,address,uint256)");
    bytes32 internal constant SKIPPED = keccak256("DistributionSkipped(address,uint256)");

    RevenueDistributor public dist;
    CoinVault public cv;
    MarketFactory public factory;
    MarketRegistry public registry;
    Treasury public treasury;
    MockBStock public stock;
    MockERC20 public coin;
    MockFeed public feed;
    address public timelock;
    address public guardian;
    address public pauser;
    address[2] public pools;
    address[] public actors;

    // ---- ghost flags (each must stay empty) ----
    string public violation;
    // ---- ghost totals ----
    uint256 public coinStaked;
    uint256 public coinUnstaked;
    uint256 public coinStray;
    uint256 public coinSwept;
    uint256 public converted;
    uint256 public trades;
    uint256 public rebates;
    uint256 public causeTrades;

    struct Env {
        RevenueDistributor dist;
        CoinVault cv;
        MarketFactory factory;
        MarketRegistry registry;
        Treasury treasury;
        MockBStock stock;
        MockERC20 coin;
        MockFeed feed;
        address timelock;
        address guardian;
        address pauser;
    }

    constructor(Env memory e, address[2] memory pools_, address[] memory actors_) {
        dist = e.dist;
        cv = e.cv;
        factory = e.factory;
        registry = e.registry;
        treasury = e.treasury;
        stock = e.stock;
        coin = e.coin;
        feed = e.feed;
        timelock = e.timelock;
        guardian = e.guardian;
        pauser = e.pauser;
        pools = pools_;
        actors = actors_;
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _fail(string memory why) internal {
        if (bytes(violation).length == 0) violation = why;
    }

    // ------------------------------------------------------------------
    // trades
    // ------------------------------------------------------------------

    function mint(uint256 who, uint256 poolSeed, uint256 amount, uint256 toSeed) public {
        address p = pools[poolSeed % 2];
        address a = _actor(who);
        amount = bound(amount, 1e15, 20e18);
        _trade(p, a, _actor(toSeed), true, abi.encodeCall(LeveragePool.mintLeverage, (amount, 0, _actor(toSeed))));
    }

    /// @dev A mint followed by a redemption of part of the holder's xSTOCK, to weight the sequences towards trades.
    function roundTrip(uint256 who, uint256 poolSeed, uint256 amount, uint256 toSeed) external {
        mint(who, poolSeed, amount, toSeed);
        redeem(toSeed, poolSeed, amount, who);
    }

    function redeem(uint256 who, uint256 poolSeed, uint256 part, uint256 toSeed) public {
        address p = pools[poolSeed % 2];
        address a = _actor(who);
        uint256 held = MockERC20(LeveragePool(p).leverageToken()).balanceOf(a);
        if (held == 0) return;
        uint256 xIn = bound(part, 1, held);
        _trade(p, a, _actor(toSeed), false, abi.encodeCall(LeveragePool.redeemLeverage, (xIn, 0, _actor(toSeed))));
    }

    /// @dev What the handler knows about one trade.
    struct Trade {
        IMarketFactory.Market m;
        address to;
        uint256 creditBefore;
        uint256 heldBefore;
        uint256 staker;
        uint256 other;
        uint256 creatorRate;
        uint256 pulled;
        uint256 rebate;
        uint256 eligible;
        uint256 commission;
        bool allocated;
    }

    /// @dev Runs one standalone trade and checks the split it produced.
    function _trade(address p, address a, address to, bool isMint, bytes memory call) internal {
        Trade memory t;
        t.m = factory.marketInfo(p);
        t.to = to;
        t.creditBefore = dist.claimable(t.m.creator, address(stock));
        t.heldBefore = stock.balanceOf(address(dist));
        (uint16 staker, uint16 other) = registry.tradeFee(p, isMint);
        (t.staker, t.other) = (staker, other);
        (, uint8 creatorRate) = registry.creatorFee(p);
        t.creatorRate = creatorRate;
        vm.recordLogs();
        vm.prank(a);
        (bool ok,) = p.call(call);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (!ok) return;
        ++trades;
        t.pulled = stock.balanceOf(address(dist)) - t.heldBefore;
        _parse(t, logs);
        if (!t.allocated) {
            if (t.pulled != 0) _fail("stock pulled without an allocation");
            return;
        }
        _check(t);
    }

    function _parse(Trade memory t, Vm.Log[] memory logs) internal {
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.topics[0] == SKIPPED) _fail("collect reverted (DistributionSkipped)");
            if (l.emitter != address(dist)) continue;
            if (l.topics[0] == REBATE) {
                if (address(uint160(uint256(l.topics[1]))) != t.to) {
                    _fail("rebate to someone other than the recipient");
                }
                t.rebate += abi.decode(l.data, (uint256));
            } else if (l.topics[0] == ALLOCATED) {
                t.allocated = true;
                uint256 retained;
                (t.commission,, retained,) = abi.decode(l.data, (uint256, uint256, uint256, uint256));
                t.eligible = retained + t.pulled;
            }
        }
    }

    function _check(Trade memory t) internal {
        if (t.rebate != 0) ++rebates;
        // Floors after rebates: the platform keeps >= 5 bp and the total fee stays >= 20 bp.
        uint256 platform = t.other - t.creatorRate;
        if (platform <= 5 || t.staker + t.other <= 20) {
            if (t.rebate != 0) _fail("rebate below a floor");
        } else {
            if (t.rebate * t.other > t.eligible * (platform - 5)) _fail("rebate breaks the 5 bp platform floor");
            if (t.rebate * t.other > t.eligible * (t.staker + t.other - 20)) _fail("rebate breaks the 20 bp floor");
        }
        // Closing for cause: the creator is never credited.
        if (t.m.state == IMarketFactory.State.Closing && t.m.reason != IMarketFactory.CloseReason.Creator) {
            ++causeTrades;
            uint256 expected = t.creditBefore + (t.m.creator == t.to ? t.rebate : 0);
            if (t.commission != 0 || dist.claimable(t.m.creator, address(stock)) != expected) {
                _fail("creator credited while closing for cause");
            }
        }
    }

    // ------------------------------------------------------------------
    // membership
    // ------------------------------------------------------------------

    function stakeMore(uint256 who, uint256 amount) external {
        address a = _actor(who);
        amount = bound(amount, 1, 6_000_000e18);
        coin.mint(a, amount);
        vm.startPrank(a);
        coin.approve(address(dist), amount);
        try dist.stakeMore(uint192(amount)) {
            coinStaked += amount;
        } catch {}
        coin.approve(address(dist), 0);
        vm.stopPrank();
    }

    function unstakeMore(uint256 who, uint256 amount) external {
        address a = _actor(who);
        (uint192 staked,) = dist.membership(a);
        if (staked == 0) return;
        amount = bound(amount, 1, staked);
        uint256 before = coin.balanceOf(a);
        vm.prank(a);
        dist.unstakeMore(uint192(amount));
        if (coin.balanceOf(a) != before + amount) _fail("unstake paid the wrong amount");
        coinUnstaked += amount;
    }

    // ------------------------------------------------------------------
    // payouts
    // ------------------------------------------------------------------

    function claim(uint256 who) external {
        address a = _actor(who);
        uint256 owed = dist.claimable(a, address(stock));
        if (owed == 0) return;
        uint256 before = stock.balanceOf(a);
        vm.prank(a);
        dist.claim(address(stock));
        if (stock.balanceOf(a) != before + owed) _fail("claim paid the wrong amount");
    }

    function convert(uint256 amount) external {
        uint256 pending = dist.pendingBuyback(address(stock));
        if (pending == 0) return;
        amount = bound(amount, 1, pending);
        vm.prank(pauser);
        try dist.convert(address(stock), amount, 1, block.timestamp) returns (uint256 got) {
            converted += got;
        } catch {}
    }

    function setBudget(uint256 limit, uint256 days_) external {
        limit = bound(limit, 0, 1e18);
        days_ = bound(days_, 1, 90);
        vm.prank(timelock);
        dist.setBudget(address(stock), limit, block.timestamp + days_ * 1 days);
    }

    function payFounder(uint256 slot) external {
        slot %= 2;
        uint256 due = dist.founderDue(address(stock), slot);
        if (due == 0) return;
        address to = dist.founders(slot);
        uint256 before = stock.balanceOf(to);
        dist.payFounder(address(stock), slot);
        if (stock.balanceOf(to) != before + due) _fail("founder paid the wrong amount");
    }

    function drawReserve(uint256 poolSeed, uint256 amount) external {
        uint256 r = dist.reserve(address(stock));
        if (r == 0) return;
        address p = pools[poolSeed % 2];
        amount = bound(amount, 1, r);
        uint256 before = LeveragePool(p).collateral();
        vm.prank(timelock);
        try dist.drawReserve(address(stock), p, amount, "incident") {
            if (LeveragePool(p).collateral() != before + amount) _fail("draw did not reach the pool");
        } catch {}
    }

    // ------------------------------------------------------------------
    // stray coin and sweeps
    // ------------------------------------------------------------------

    function strayCoin(uint256 amount) external {
        amount = bound(amount, 1, 1000e18);
        coin.mint(address(dist), amount);
        coinStray += amount;
    }

    function sweep() external {
        vm.prank(timelock);
        try dist.sweepCoin() returns (uint256 got) {
            coinSwept += got;
        } catch {}
    }

    // ------------------------------------------------------------------
    // governance, lifecycle and time
    // ------------------------------------------------------------------

    function setPlatformFee(uint256 poolSeed, uint256 fee) external {
        vm.prank(timelock);
        try registry.setPlatformFee(pools[poolSeed % 2], uint8(bound(fee, 5, 15))) {} catch {}
    }

    function setSplit(uint256 c, uint256 b, uint256 r) external {
        vm.prank(timelock);
        try dist.setSplit(uint16(bound(c, 0, 4000)), uint16(bound(b, 0, 5000)), uint16(bound(r, 0, 3000))) {} catch {}
    }

    function close(uint256 poolSeed, uint256 kind) external {
        address p = pools[poolSeed % 2];
        IMarketFactory.Market memory m = factory.marketInfo(p);
        // Rare, so most of a sequence trades on live markets: one call in eight closes, a quarter of those for cause.
        if (m.state != IMarketFactory.State.Live || kind % 8 != 0) return;
        if ((kind / 8) % 4 == 0) {
            vm.prank(guardian);
            factory.emergencyClose(p);
        } else {
            vm.prank(m.creator);
            factory.requestClose(p);
        }
    }

    function takeOver(uint256 poolSeed, uint256 who) external {
        address p = pools[poolSeed % 2];
        address a = _actor(who);
        vm.prank(a);
        try factory.takeOver(p) {} catch {}
    }

    /// @dev Rare (one call in eight), so a settled market does not end most sequences.
    function settle(uint256 poolSeed, uint256 seed) external {
        if (seed % 8 != 0) return;
        try factory.settle(pools[poolSeed % 2]) {} catch {}
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1, 2 days));
        (, int256 answer,,,) = feed.latestRoundData();
        feed.pushPrice(answer);
    }
}
