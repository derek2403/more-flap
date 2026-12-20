// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import "../../src/core/MoreTypes.sol";
import {LeveragePool} from "../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../src/core/StabilityPool.sol";
import {DollarToken} from "../../src/core/DollarToken.sol";
import {LeverageToken} from "../../src/core/LeverageToken.sol";
import {MarketRegistry} from "../../src/core/MarketRegistry.sol";
import {RiskConfig} from "../../src/core/RiskConfig.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {MockERC20} from "../utils/MockERC20.sol";
import {MockV2Router} from "../utils/MockRouters.sol";

/// @notice Drives one market through random sequences (TEST-PLAN §5) and records per-action violations
///         as ghost flags (handler reverts are ignored with fail_on_revert = false).
contract CoreHandler is Test {
    uint256 internal constant TOL = 1e12;

    LeveragePool public pool;
    StabilityPool public sp;
    DollarToken public sUSD;
    LeverageToken public xT;
    MockBStock public stock;
    MockERC20 public usd;
    MockFeed public feed;
    MockV2Router public router;
    MarketRegistry public registry;
    RiskConfig public risk;
    address public vault;
    address public pauser;
    address public timelock;
    address[] public actors;

    // ---- ghost flags (each must stay false) ----
    bool public navDropped; // §3.12 inv 3 and 6
    bool public mintDollarAboveSell; // inv 4
    bool public mintLeverageRaisedLeverage; // a leverage mint never lifts leverage above max(before, 1.0)
    bool public equityLost; // a successful op never turns non-negative equity negative
    bool public redeemAboveLimit; // inv 5
    bool public rebalanceOvershoot; // inv 7
    bool public fundingTooLarge; // inv 10
    bool public fundingWhileEmpty; // inv 10
    bool public minTotalBroken; // §4.7 inv 4
    bool public scaleDecreased; // §4.7 inv 5
    bool public donateWrong; // inv 14
    bool public jitEarned; // §4.7 inv 9 / I-14
    string public lastViolation;

    uint256 public lastScale;
    uint256[3] public added; // streamed sUSD rewards, bStock fees, extra rewards added
    mapping(bytes32 => uint256) public calls;
    mapping(bytes32 => uint256) public succeeded;

    constructor(
        LeveragePool pool_,
        MockBStock stock_,
        MockERC20 usd_,
        MockFeed feed_,
        MockV2Router router_,
        MarketRegistry registry_,
        RiskConfig risk_,
        address vault_,
        address pauser_,
        address timelock_,
        address[] memory actors_
    ) {
        pool = pool_;
        sp = StabilityPool(pool_.stabilityPool());
        sUSD = DollarToken(pool_.dollarToken());
        xT = LeverageToken(pool_.leverageToken());
        stock = stock_;
        usd = usd_;
        feed = feed_;
        router = router_;
        registry = registry_;
        risk = risk_;
        vault = vault_;
        pauser = pauser_;
        timelock = timelock_;
        actors = actors_;
    }

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _price() internal view returns (uint256 p) {
        (, int256 a,,,) = feed.latestRoundData();
        p = uint256(a);
    }

    function _flag(bool cond, string memory what) internal {
        if (cond) lastViolation = what;
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    // ------------------------------------------------------------------
    // market actions
    // ------------------------------------------------------------------

    function mintDollar(uint256 seed, uint256 amt, bool stake) external {
        address a = _actor(seed);
        amt = bound(amt, 1e15, 5e18);
        calls["mintDollar"]++;
        PoolState memory before_ = pool.state();
        vm.prank(a);
        bool ok;
        if (stake) {
            try pool.mintDollarAndStake(amt, 0, a) {
                ok = true;
                succeeded["mintDollar"]++;
            } catch {}
        } else {
            try pool.mintDollar(amt, 0, a) {
                ok = true;
                succeeded["mintDollar"]++;
            } catch {}
        }
        if (ok && pool.state().leverage > pool.effectiveBand().sell) {
            mintDollarAboveSell = true;
            _flag(true, "mintDollar above sell");
        }
        if (ok) _checkEquity(before_, pool.state(), "mintDollar lost equity");
    }

    function redeemDollar(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        uint256 bal = sUSD.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        calls["redeemDollar"]++;
        vm.prank(a);
        try pool.redeemDollar(amt, 0, 0, a) {
            succeeded["redeemDollar"]++;
        } catch {}
    }

    function mintLeverage(uint256 amt) external {
        amt = bound(amt, 1e15, 10e18);
        pool.accrue();
        PoolState memory b = pool.state();
        calls["mintLeverage"]++;
        vm.prank(vault);
        try pool.mintLeverage(amt, 0, vault) {
            succeeded["mintLeverage"]++;
            PoolState memory s = pool.state();
            if (s.nav + 1 < b.nav) {
                navDropped = true;
                _flag(true, "mintLeverage lowered NAV");
            }
            if (s.leverage > _max(b.leverage, WAD) + TOL) {
                mintLeverageRaisedLeverage = true;
                _flag(true, "mintLeverage raised leverage");
            }
            _checkEquity(b, s, "mintLeverage lost equity");
        } catch {}
    }

    /// @dev Open markets only: any actor mints xSTOCK to itself.
    function actorMintLeverage(uint256 seed, uint256 amt) external {
        if (!pool.leverageOpen()) return;
        address a = _actor(seed);
        amt = bound(amt, 1e15, 10e18);
        pool.accrue();
        PoolState memory b = pool.state();
        calls["actorMintLeverage"]++;
        vm.prank(a);
        try pool.mintLeverage(amt, 0, a) {
            succeeded["actorMintLeverage"]++;
            PoolState memory s = pool.state();
            if (s.nav + 1 < b.nav) {
                navDropped = true;
                _flag(true, "actor mintLeverage lowered NAV");
            }
            if (s.leverage > _max(b.leverage, WAD) + TOL) {
                mintLeverageRaisedLeverage = true;
                _flag(true, "actor mintLeverage raised leverage");
            }
            _checkEquity(b, s, "actor mintLeverage lost equity");
        } catch {}
    }

    /// @dev Open markets only: any actor redeems part of its xSTOCK.
    function actorRedeemLeverage(uint256 seed, uint256 amt) external {
        if (!pool.leverageOpen()) return;
        address a = _actor(seed);
        uint256 bal = xT.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        pool.accrue();
        PoolState memory b = pool.state();
        calls["actorRedeemLeverage"]++;
        vm.prank(a);
        try pool.redeemLeverage(amt, 0, a) {
            succeeded["actorRedeemLeverage"]++;
            PoolState memory s = pool.state();
            if (s.nav + 1 < b.nav) {
                navDropped = true;
                _flag(true, "actor redeemLeverage lowered NAV");
            }
            _checkEquity(b, s, "actor redeemLeverage lost equity");
        } catch {}
    }

    /// @dev Collateral value never falls below the sUSD supply across an operation that started solvent.
    function _checkEquity(PoolState memory b, PoolState memory s, string memory what) internal {
        if (b.equityUsd >= 0 && s.leverageSupply > 0 && s.equityUsd < -int256(TOL)) {
            equityLost = true;
            _flag(true, what);
        }
    }

    function redeemLeverage(uint256 amt) external {
        uint256 bal = xT.balanceOf(vault);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        pool.accrue();
        PoolState memory b = pool.state();
        uint256 tdBefore = sp.totalDeposits();
        uint256 sell = pool.effectiveBand().sell;
        // L(up) before, as the pool computes it
        uint256 lLim = b.leverage > sell ? _sat(b.leverage, TOL) : sell;
        calls["redeemLeverage"]++;
        vm.prank(vault);
        try pool.redeemLeverage(amt, 0, vault) returns (uint256, uint256 debt) {
            succeeded["redeemLeverage"]++;
            if (debt > 0) succeeded["redeemLeverageDelever"]++;
            PoolState memory s = pool.state();
            if (s.leverageSupply > 0 && s.nav + 1 < b.nav) {
                navDropped = true;
                _flag(true, "redeemLeverage lowered NAV");
            }
            _checkEquity(b, s, "redeemLeverage lost equity");
            if (s.leverageSupply > 0 && s.leverage > _sat(lLim, TOL)) {
                redeemAboveLimit = true;
                _flag(true, "redeemLeverage above limit");
            }
            if (tdBefore >= sp.MIN_TOTAL() && sp.totalDeposits() < sp.MIN_TOTAL()) {
                minTotalBroken = true;
                _flag(true, "offset below MIN_TOTAL");
            }
        } catch {}
        _checkScale();
    }

    function redeemPair(uint256 amt, uint256 seed) external {
        uint256 bal = xT.balanceOf(vault);
        if (bal <= 1) return;
        amt = bound(amt, 1, bal - 1); // keep the market open
        // give the vault the sUSD it needs from an actor
        pool.accrue();
        uint256 need = amt * sUSD.totalSupply() / xT.totalSupply() + 1;
        address a = _actor(seed);
        if (sUSD.balanceOf(vault) < need) {
            uint256 give = sUSD.balanceOf(a);
            if (give == 0) return;
            vm.prank(a);
            sUSD.transfer(vault, give);
        }
        PoolState memory b = pool.state();
        calls["redeemPair"]++;
        vm.prank(vault);
        try pool.redeemPair(amt, vault, 0, 0, vault) {
            succeeded["redeemPair"]++;
            PoolState memory s = pool.state();
            if (s.nav + 1 < b.nav) {
                navDropped = true;
                _flag(true, "redeemPair lowered NAV");
            }
            _checkEquity(b, s, "redeemPair lost equity");
        } catch {}
    }

    function rebalance() external {
        uint256 tdBefore = sp.totalDeposits();
        calls["rebalance"]++;
        try pool.rebalance() returns (uint256 before, uint256 afterL) {
            succeeded["rebalance"]++;
            if (pool.lastDexTime() == block.timestamp) succeeded["rebalanceDex"]++;
            uint256 t = pool.effectiveBand().target;
            if ((before > t && afterL + TOL < t) || (before < t && afterL > t + TOL)) {
                rebalanceOvershoot = true;
                _flag(true, "rebalance overshoot");
            }
            if (tdBefore >= sp.MIN_TOTAL() && sp.totalDeposits() < sp.MIN_TOTAL()) {
                minTotalBroken = true;
                _flag(true, "rebalance offset below MIN_TOTAL");
            }
        } catch {}
        _checkScale();
    }

    function accrue() external {
        uint256 s0 = sUSD.totalSupply();
        PoolState memory b = pool.state();
        bool empty = sp.totalDeposits() == 0;
        calls["accrue"]++;
        pool.accrue();
        uint256 minted = sUSD.totalSupply() - s0;
        if (empty && minted > 0) {
            fundingWhileEmpty = true;
            _flag(true, "funding while SP empty");
        }
        if (b.price > 0 && minted > (b.equityUsd > 0 ? uint256(b.equityUsd) : 0)) {
            fundingTooLarge = true;
            _flag(true, "funding above equity");
        }
    }

    function pokePrice() external {
        pool.pokePrice();
    }

    function retire(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        uint256 bal = sUSD.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        vm.prank(a);
        try pool.retireDollar(amt) {} catch {}
    }

    function donate(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        amt = bound(amt, 1, 5e18);
        pool.accrue();
        uint256 c0 = pool.collateral();
        uint256 s0 = sUSD.totalSupply();
        vm.prank(a);
        try pool.donateCollateral(amt) {
            if (pool.collateral() != c0 + amt || sUSD.totalSupply() != s0) {
                donateWrong = true;
                _flag(true, "donate");
            }
        } catch {}
    }

    // ------------------------------------------------------------------
    // StabilityPool actions
    // ------------------------------------------------------------------

    function deposit(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        uint256 bal = sUSD.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        calls["deposit"]++;
        vm.startPrank(a);
        sUSD.approve(address(sp), amt);
        try sp.deposit(amt) {
            succeeded["deposit"]++;
        } catch {}
        vm.stopPrank();
    }

    function withdraw(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        calls["withdraw"]++;
        vm.prank(a);
        try sp.withdraw(bound(amt, 1, type(uint128).max), a) {
            succeeded["withdraw"]++;
        } catch {}
    }

    function claim(uint256 seed) external {
        address a = _actor(seed);
        calls["claim"]++;
        vm.prank(a);
        try sp.claim(a) {
            succeeded["claim"]++;
        } catch {}
    }

    function moveDeposit(uint256 seedFrom, uint256 seedTo, uint256 amt) external {
        address f = _actor(seedFrom);
        address t = _actor(seedTo);
        uint256 have = sp.depositOf(f);
        if (have == 0) return;
        vm.prank(f);
        try sp.moveDeposit(t, bound(amt, 1, have)) {} catch {}
    }

    function addReward(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        uint256 bal = sUSD.balanceOf(a);
        if (bal == 0) return;
        amt = bound(amt, 1, bal);
        vm.startPrank(a);
        sUSD.approve(address(sp), amt);
        try sp.addReward(amt) {
            added[0] += amt;
        } catch {}
        vm.stopPrank();
    }

    function addExtraReward(uint256 amt) external {
        amt = bound(amt, 1, 1000e18);
        usd.mint(address(this), amt);
        usd.approve(address(sp), amt);
        try sp.addExtraReward(amt) {
            added[2] += amt;
        } catch {}
    }

    /// @dev I-14: a deposit and withdrawal in the same block never earns funding or streamed rewards.
    function jit(uint256 seed, uint256 amt) external {
        address a = _actor(seed);
        uint256 bal = sUSD.balanceOf(a);
        if (bal < 2) return;
        amt = bound(amt, 1, bal);
        address j = address(0x717);
        vm.prank(a);
        sUSD.transfer(j, amt);
        (uint256 s0, uint256 r0, uint256 e0) = sp.pendingOf(j);
        vm.startPrank(j);
        sUSD.approve(address(sp), amt);
        try sp.deposit(amt) {
            pool.accrue();
            sp.withdraw(type(uint256).max, j);
        } catch {}
        vm.stopPrank();
        (uint256 s1, uint256 r1, uint256 e1) = sp.pendingOf(j);
        if (s1 > s0 || r1 > r0 || e1 > e0) {
            jitEarned = true;
            _flag(true, "jit earned");
        }
        uint256 back = sUSD.balanceOf(j);
        vm.prank(j);
        sUSD.transfer(a, back);
    }

    // ------------------------------------------------------------------
    // environment
    // ------------------------------------------------------------------

    /// @dev Moves the price by up to ±20% (bps in [-2000, 2000]) and keeps the router at the oracle price.
    function movePrice(int256 bps) external {
        bps = bound(bps, -2000, 2000);
        uint256 p = _price();
        uint256 np = uint256(int256(p) * (10_000 + bps) / 10_000);
        if (np < 1e18) np = 1e18;
        if (np > 10_000e18) np = 10_000e18;
        feed.pushPrice(int256(np));
        router.setRate(address(stock), address(usd), np);
        router.setRate(address(usd), address(stock), 1e36 / np);
        calls["movePrice"]++;
    }

    /// @dev Advances 0–200 s (sometimes 10 h, stale) and usually refreshes the feed.
    function warp(uint256 dt, bool refresh, uint8 kind) external {
        // kind % 8 == 0: a 10 h gap (feed may stay stale); otherwise 0-200 s, usually refreshed
        bool longGap = kind % 8 == 0;
        dt = longGap ? 10 hours : bound(dt, 0, 200);
        vm.warp(block.timestamp + dt);
        if (refresh || !longGap) feed.pushPrice(int256(_price()));
        calls["warp"]++;
    }

    function togglePause(uint8 seed) external {
        vm.prank(pauser);
        registry.setGlobalMintPaused(seed % 5 == 0);
    }

    function cutCeiling(uint256 c) external {
        c = bound(c, 1.3e18, 2.1e18);
        vm.prank(pauser);
        try risk.setCeiling(address(stock), uint64(c)) {} catch {}
    }

    /// @dev With a reserve and little sUSD, leverage can sit below 1.0; a mint then lifts it toward 1.0 but no higher.
    function _max(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a : b;
    }

    function _sat(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > type(uint256).max - b ? type(uint256).max : a + b;
    }

    function _checkScale() internal {
        uint256 sc = sp.currentScale();
        if (sc < lastScale) {
            scaleDecreased = true;
            _flag(true, "scale decreased");
        }
        lastScale = sc;
    }
}
