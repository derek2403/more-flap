// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {PriceGuardLib} from "../../../src/libraries/PriceGuardLib.sol";

/// @notice Replays the Mini App backtest simulator's traces (`test/fixtures/backtest-trace.json`, written by
///         `flap-ui/scripts/backtest/make-trace.mjs` on a SYNTHETIC price path) against a real Range LeveragePool with
///         MockFeed, MockV2Router and a staked StabilityPool. At every step the keeper's `accrue()` runs, then the traced
///         `rebalance()` (or its traced revert), and the pool must hold the same collateral, reserve, sUSD supply, staked
///         deposits, funding rate and last DEX time as the simulator (docs/BACKTEST.md section 5).
/// @dev Tolerance: the simulator mirrors the contracts' integer rounding, so equality is expected; amounts may differ
///      by at most `TOL` wei and the funding rate by at most `TOL` (WAD per year).
contract BacktestTraceTest is CoreFixture {
    uint256 internal constant TOL = 10;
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

    function _key(uint256 i, string memory field) internal pure returns (string memory) {
        return string.concat(".traces[", vm.toString(i), "].", field);
    }

    function _step(uint256 i, uint256 s, string memory field) internal pure returns (string memory) {
        return string.concat(".traces[", vm.toString(i), "].steps[", vm.toString(s), "].", field);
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
        bytes memory raw = vm.parseJson(json, string.concat(".traces[", vm.toString(i), "].steps[*].t"));
        n = abi.decode(raw, (uint256[])).length;
    }

    /// @dev Opens the traced market exactly as the simulator assumes: a Range pool on the traced band, the DEX route and
    ///      reserve asset set, the traced deposits, and `staked` sUSD in the StabilityPool.
    function _open(uint256 i, Trace memory t) internal {
        vm.warp(_u(".t0"));
        _price(_u(".p0"));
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

    function _replay(uint256 i) internal {
        Trace memory t = _load(i);
        _open(i, t);
        assertGt(t.steps, 10, "trace has steps");
        uint256 done;
        for (uint256 s; s < t.steps; s++) {
            uint256 price = _u(_step(i, s, "price"));
            vm.warp(_u(_step(i, s, "t")));
            _price(price);
            _rates(price, t.costBps);
            pool.accrue();
            if (vm.parseJsonBool(json, _step(i, s, "rebalance"))) {
                uint256 outcome = _u(_step(i, s, "outcome"));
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
                } else {
                    revert("unknown traced outcome");
                }
            }
            _check(i, s);
        }
        assertEq(done, _u(_key(i, "summary.rebalances")), "rebalances");
    }

    function _check(uint256 i, uint256 s) internal view {
        string memory at = string.concat(" (step ", vm.toString(s), ")");
        assertApproxEqAbs(pool.collateral(), _u(_step(i, s, "collateral")), TOL, string.concat("collateral", at));
        assertApproxEqAbs(pool.reserveBalance(), _u(_step(i, s, "reserve")), TOL, string.concat("reserve", at));
        assertApproxEqAbs(sUSD.totalSupply(), _u(_step(i, s, "dollarSupply")), TOL, string.concat("sUSD supply", at));
        assertApproxEqAbs(sp.totalDeposits(), _u(_step(i, s, "deposits")), TOL, string.concat("staked", at));
        assertApproxEqAbs(pool.fundingRate(), _u(_step(i, s, "rate")), TOL, string.concat("funding rate", at));
        assertEq(pool.lastDexTime(), _u(_step(i, s, "lastDex")), string.concat("last DEX time", at));
    }
}
