// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {PriceGuardLib} from "../../../src/libraries/PriceGuardLib.sol";

/// @notice Replays the Mini App backtest simulator's traces (`test/fixtures/backtest-trace.json`, written by
///         `flap-ui/scripts/backtest/make-trace.mjs` on SYNTHETIC price paths) against a real Range LeveragePool with
///         MockFeed, MockV2Router and a staked StabilityPool. At every step the keeper's `accrue()` runs, then the traced
///         `rebalance()` (or its traced revert), and the pool must hold the same collateral, reserve, sUSD supply, staked
///         deposits, funding rate and last DEX time as the simulator. After the last step, each traced xSTOCK redeem of the
///         opener must pay exactly the simulator's stock and retire its debt, or revert `DeleverLiquidityShort` with the
///         simulator's numbers (docs/BACKTEST.md sections 4 and 5).
/// @dev Tolerance: none. The simulator mirrors the contracts' integer rounding, so every amount, the funding rate and
///      the redeem output must be equal to the wei.
contract BacktestTraceTest is CoreFixture {
    uint256 internal constant BPS_ = 10_000;
    string internal json;

    struct Trace {
        uint8 lower;
        uint8 upper;
        uint8 target;
        uint8 strength;
        uint256 levStock;
        uint256 dolStock;
        uint256 staked;
        uint256 costBps;
        uint256 steps;
    }

    function setUp() public override {
        super.setUp();
        json = vm.readFile(string.concat(vm.projectRoot(), "/test/fixtures/backtest-trace.json"));
    }

    function test_trace_balanced() public {
        _replay(0);
    }

    function test_trace_advancedStrength() public {
        _replay(1);
    }

    function test_trace_conservativeTarget() public {
        _replay(2);
    }

    /// @dev A partial stakers' offset (300 sUSD staked) and a DEX chunk in the same call.
    function test_trace_spPartialThenDex() public {
        _replay(3);
    }

    /// @dev Buy zone without cash: every attempt reverts NoRebalanceRoute.
    function test_trace_buyNoCash() public {
        _replay(4);
    }

    /// @dev A 25% fall across the whole band: the guard pauses the first call, the confirmed price is acted on.
    function test_trace_jumpAcrossBand() public {
        _replay(5);
    }

    /// @dev A pending buy meets a price that leaves no equity: NoEquity.
    function test_trace_zeroEquity() public {
        _replay(6);
    }

    /// @dev DEX cost above the slippage limit: the swap reverts and so does the stakers' offset of the same call.
    function test_trace_dexLowRevertsOffset() public {
        _replay(7);
    }

    /// @dev Directional strength 80% on 1.80-2.10: a sale toward 1.86x, a buy blocked by the cooldown, then a buy to the
    ///      clamped 2.00x target.
    function test_trace_strengthCooldown() public {
        _replay(8);
    }

    /// @dev Redeems at the opening state: half the xSTOCK pays the stakers' discount on 2,000 sUSD of debt; all of it reverts.
    function test_trace_exitAtOpen() public {
        _replay(9);
    }

    /// @dev Thirty quiet years: the funding owed is capped at the equity, so the sUSD supply ends equal to the pool value.
    function test_trace_fundingCap() public {
        _replay(10);
        assertEq(sUSD.totalSupply(), pool.collateral() * 100, "sUSD supply equals the pool value at $100");
    }

    function test_traceCount() public view {
        assertEq(abi.decode(vm.parseJson(json, ".traces[*].name"), (string[])).length, 11, "every trace has a test");
        assertEq(_u(".nav"), NAV0, "the traces open at the fixture's NAV");
    }

    function _key(uint256 i, string memory field) internal pure returns (string memory) {
        return string.concat(".traces[", vm.toString(i), "].", field);
    }

    function _u(string memory key) internal view returns (uint256) {
        return vm.parseJsonUint(json, key);
    }

    function _load(uint256 i) internal view returns (Trace memory t) {
        t.lower = uint8(_u(_key(i, "lower")));
        t.upper = uint8(_u(_key(i, "upper")));
        t.target = uint8(_u(_key(i, "target")));
        t.strength = uint8(_u(_key(i, "strength")));
        t.levStock = _u(_key(i, "levStock"));
        t.dolStock = _u(_key(i, "dolStock"));
        t.staked = _u(_key(i, "staked"));
        t.costBps = _u(_key(i, "costBps"));
        t.steps = _count(i);
    }

    /// @dev Number of steps (the JSON array length).
    function _count(uint256 i) internal view returns (uint256 n) {
        n = _ints(i, "t").length;
    }

    /// @dev Opens the traced market exactly as the simulator assumes: a Range pool on the traced band, the DEX route and
    ///      reserve asset set, the traced deposits, and `staked` sUSD in the StabilityPool.
    function _open(uint256 i, Trace memory t) internal {
        vm.warp(_u(_key(i, "t0")));
        _price(_u(_key(i, "p0")));
        vm.startPrank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        risk.setDexRoute(
            address(stock),
            0,
            address(v2),
            address(0),
            0,
            0,
            uint16(_u(_key(i, "slippageBps"))),
            uint128(_u(_key(i, "chunkUsd"))),
            uint32(_u(_key(i, "cooldown")))
        );
        registry.setCreator(closer, true);
        vm.stopPrank();

        MarketParams memory p = MarketParams({
            stock: address(stock),
            tier: Tier.Range,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "BT",
            salt: bytes32("backtest"),
            extraRewardToken: address(usd)
        });
        vm.prank(closer);
        MarketAddresses memory m = registry.createConfigured(p, t.lower, t.upper, 0, 0, t.strength, t.target);
        pool = LeveragePool(m.pool);
        sp = StabilityPool(m.stabilityPool);
        sUSD = DollarToken(m.dollarToken);
        xT = LeverageToken(m.leverageToken);
        vm.prank(closer);
        pool.bind(address(0), address(0));
        stock.mint(closer, t.levStock + t.dolStock);
        vm.startPrank(closer);
        stock.approve(address(pool), t.levStock + t.dolStock);
        pool.seed(t.levStock, t.dolStock, alice, carol);
        vm.stopPrank();
        if (t.staked > 0) _stake(carol, t.staked);
        usd.mint(address(v2), 1e30);
        stock.mint(address(v2), 1e30);
    }

    /// @dev The DEX fills at the pool price less the traced cost, as the simulator's btSellRate / btBuyRate.
    function _rates(uint256 price, uint256 costBps) internal {
        v2.setRate(address(stock), address(usd), price * (BPS_ - costBps) / BPS_);
        v2.setRate(address(usd), address(stock), (1e36 / price) * (BPS_ - costBps) / BPS_);
    }

    /// @dev The traced steps, one array per field as the fixture stores them (per-step JSON reads would run out of gas).
    struct Steps {
        uint256[] t;
        uint256[] price;
        bool[] rebalance;
        uint256[] outcome;
        uint256[] collateral;
        uint256[] reserve;
        uint256[] dollarSupply;
        uint256[] deposits;
        uint256[] rate;
        uint256[] lastDex;
    }

    function _path(uint256 i, string memory field) internal pure returns (string memory) {
        return string.concat(".traces[", vm.toString(i), "].steps.", field);
    }

    function _ints(uint256 i, string memory field) internal view returns (uint256[] memory) {
        return vm.parseJsonUintArray(json, _path(i, field));
    }

    function _steps(uint256 i) internal view returns (Steps memory st) {
        st.t = _ints(i, "t");
        st.price = _ints(i, "price");
        st.rebalance = vm.parseJsonBoolArray(json, _path(i, "rebalance"));
        st.outcome = _ints(i, "outcome");
        st.collateral = _ints(i, "collateral");
        st.reserve = _ints(i, "reserve");
        st.dollarSupply = _ints(i, "dollarSupply");
        st.deposits = _ints(i, "deposits");
        st.rate = _ints(i, "rate");
        st.lastDex = _ints(i, "lastDex");
    }

    function _replay(uint256 i) internal {
        Trace memory t = _load(i);
        _open(i, t);
        assertGt(t.steps, 1, "trace has steps");
        (uint16 sb, uint16 tb) = registry.tradeFee(address(pool), false);
        assertEq(uint256(sb) + tb, _u(_key(i, "exitFeeBps")), "the traced exit fee is the market's redeem fee");
        Steps memory st = _steps(i);
        uint256 done;
        for (uint256 s; s < t.steps; s++) {
            vm.warp(st.t[s]);
            _price(st.price[s]);
            _rates(st.price[s], t.costBps);
            pool.accrue();
            if (st.rebalance[s]) {
                uint256 outcome = st.outcome[s];
                if (outcome == 1) {
                    pool.rebalance();
                    done++;
                } else if (outcome == 2) {
                    vm.expectRevert(ILeveragePool.InBand.selector);
                    pool.rebalance();
                } else if (outcome == 3) {
                    vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
                    pool.rebalance();
                } else if (outcome == 4) {
                    vm.expectRevert(PriceGuardLib.PriceJump.selector);
                    pool.rebalance();
                } else if (outcome == 5) {
                    vm.expectRevert(ILeveragePool.NoEquity.selector);
                    pool.rebalance();
                } else if (outcome == 6) {
                    // The router's output check fails inside the swap; the whole call, offset included, reverts.
                    vm.expectRevert();
                    pool.rebalance();
                } else {
                    revert("unknown traced outcome");
                }
            }
            _check(st, s);
        }
        assertEq(done, _u(_key(i, "summary.rebalances")), "rebalances");
        _exits(i);
    }

    /// @dev Each traced redeem from the last state, undone after the check so the next one starts from the same state.
    function _exits(uint256 i) internal {
        // A run that ends without equity has no exit to check (the simulator reports none).
        if (vm.parseJsonBool(json, _key(i, "summary.wiped"))) return;
        uint256 n =
            abi.decode(vm.parseJson(json, string.concat(".traces[", vm.toString(i), "].exits[*].xIn")), (uint256[]))
        .length;
        assertGt(n, 0, "exits are traced");
        for (uint256 k; k < n; k++) {
            string memory at = string.concat(".traces[", vm.toString(i), "].exits[", vm.toString(k), "].");
            uint256 xIn = _u(string.concat(at, "xIn"));
            uint256 snap = vm.snapshotState();
            if (vm.parseJsonBool(json, string.concat(at, "ok"))) {
                uint256 before = stock.balanceOf(alice);
                vm.prank(alice);
                (uint256 stockOut, uint256 debt) = pool.redeemLeverage(xIn, 0, alice);
                assertEq(stockOut, _u(string.concat(at, "out")), "redeem stock out");
                assertEq(stock.balanceOf(alice) - before, stockOut, "stock received");
                assertEq(debt, _u(string.concat(at, "dSp")), "debt retired through the stakers");
            } else {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        ILeveragePool.DeleverLiquidityShort.selector,
                        _u(string.concat(at, "debt")),
                        _u(string.concat(at, "avail"))
                    )
                );
                vm.prank(alice);
                pool.redeemLeverage(xIn, 0, alice);
            }
            vm.revertToState(snap);
        }
    }

    function _check(Steps memory st, uint256 s) internal view {
        string memory at = string.concat(" (step ", vm.toString(s), ")");
        assertEq(pool.collateral(), st.collateral[s], string.concat("collateral", at));
        assertEq(pool.reserveBalance(), st.reserve[s], string.concat("reserve", at));
        assertEq(sUSD.totalSupply(), st.dollarSupply[s], string.concat("sUSD supply", at));
        assertEq(sp.totalDeposits(), st.deposits[s], string.concat("staked", at));
        assertEq(pool.fundingRate(), st.rate[s], string.concat("funding rate", at));
        assertEq(pool.lastDexTime(), st.lastDex[s], string.concat("last DEX time", at));
    }
}
