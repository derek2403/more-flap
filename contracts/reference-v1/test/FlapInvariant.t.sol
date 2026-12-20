// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import "../utils/LaunchFixture.sol";
import {VaultState} from "../../src/launch/interfaces/IMarketVault.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";

/// @notice Random vault traffic on an opened F2X market: mints, redeems, sUSD deposits, pair exits, revenue,
///         cycles, small price moves and time.
contract FlapHandler is Test {
    LaunchFixture internal f;
    MarketVault internal mv;
    StubTaxToken internal nvda;
    MockBStock internal stock;
    MockFeed internal feed;
    MockFeed internal bnbFeed;
    address[3] internal actors;
    uint256 public calls;
    uint256 public ok;

    constructor(
        MarketVault mv_,
        StubTaxToken nvda_,
        MockBStock stock_,
        MockFeed feed_,
        MockFeed bnb_,
        address[3] memory a
    ) {
        (mv, nvda, stock, feed, bnbFeed, actors) = (mv_, nvda_, stock_, feed_, bnb_, a);
    }

    function _actor(uint256 s) internal view returns (address) {
        return actors[s % 3];
    }

    function depositLeverage(uint256 s, uint256 amt) external {
        calls++;
        address a = _actor(s);
        amt = bound(amt, 1e16, 20e18);
        stock.mint(a, amt);
        vm.startPrank(a);
        stock.approve(address(mv), amt);
        try mv.depositLeverage(amt, 0) {
            ok++;
        } catch {}
        vm.stopPrank();
    }

    function redeemLeverage(uint256 s, uint256 amt) external {
        calls++;
        address a = _actor(s);
        uint256 bal = nvda.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        vm.startPrank(a);
        nvda.approve(address(mv), amt);
        try mv.redeemLeverage(amt, 0) {
            ok++;
        } catch {}
        vm.stopPrank();
    }

    function depositDollar(uint256 s, uint256 amt) external {
        calls++;
        address a = _actor(s);
        amt = bound(amt, 1e16, 20e18);
        stock.mint(a, amt);
        vm.startPrank(a);
        stock.approve(address(mv), amt);
        try mv.depositDollar(amt, 0) {
            ok++;
        } catch {}
        vm.stopPrank();
    }

    function pairExit(uint256 s, uint256 amt) external {
        calls++;
        address a = _actor(s);
        uint256 bal = nvda.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        vm.startPrank(a);
        nvda.approve(address(mv), amt);
        try mv.pairExit(amt, 0, 0) {
            ok++;
        } catch {}
        vm.stopPrank();
    }

    function revenueAndCycle(uint256 amt) external {
        calls++;
        amt = bound(amt, 0, 5 ether);
        vm.deal(address(this), amt);
        (bool sent,) = nvda.taxProcessor().call{value: amt}("");
        sent;
        try mv.cycle() {
            ok++;
        } catch {}
    }

    function move(uint256 dt, uint256 bps, bool up) external {
        calls++;
        dt = bound(dt, 0, 2 hours);
        bps = bound(bps, 0, 800);
        vm.warp(block.timestamp + dt);
        (, int256 p,,,) = feed.latestRoundData();
        uint256 np = up ? uint256(p) * (10_000 + bps) / 10_000 : uint256(p) * (10_000 - bps) / 10_000;
        feed.pushPrice(int256(np));
        bnbFeed.pushPrice(450e8);
    }

    receive() external payable {}
}

/// @notice Flap-side invariants (TEST-PLAN I-01, I-02, I-03, I-07, I-10 subset).
contract FlapInvariantTest is LaunchFixture {
    FlapHandler internal h;
    uint256 internal supply0;

    function setUp() public override {
        super.setUp();
        _openF2X();
        _settleAll();
        _looseGuard();
        address[3] memory a = [alice, bob, dave];
        h = new FlapHandler(mv, nvda, stock, feed, bnbFeed, a);
        stock.transferOwnership(address(h));
        feed.setPusher(address(h), true);
        bnbFeed.setPusher(address(h), true);
        supply0 = nvda.totalSupply();
        targetContract(address(h));
    }

    function invariant_I01_oneToOneBacking() public view {
        assertEq(mv.inventory() + xT.totalSupply(), nvda.totalSupply(), "inventory + X = supply");
        assertEq(xT.balanceOf(address(mv)), xT.totalSupply(), "vault holds all xSTOCK");
    }

    function invariant_I02_supplyFixed() public view {
        assertEq(nvda.totalSupply(), supply0, "market token supply never changes");
    }

    function invariant_I03_inventoryHeld() public view {
        assertGe(StubDock(DOCK).balanceOf(address(nvda), address(mv)), mv.inventory(), "dock >= inventory");
    }

    function invariant_I07_I10_quoteBaseline() public view {
        VaultState memory s = mv.accounting();
        assertLe(s.accountedQuote, address(mv).balance, "baseline <= balance");
        assertGe(
            s.accountedQuote,
            s.unsplitQuote + s.pendingMoreQuote + s.pendingStakerQuote + s.pendingCushionQuote,
            "baseline covers every quote bucket"
        );
        assertEq(s.pendingMoreQuote, 0, "MORE share 0 (model A)");
        assertGe(stock.balanceOf(address(mv)), s.pendingStakerStock + s.pendingCushionStock, "pending bStock held");
    }

    function invariant_callSummary() public view {
        assertGe(h.calls(), h.ok());
    }

    function afterInvariant() external {
        emit log_named_uint("handler calls", h.calls());
        emit log_named_uint("successful actions", h.ok());
    }
}
