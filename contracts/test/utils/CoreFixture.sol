// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import "../../src/core/MoreTypes.sol";
import {Treasury} from "../../src/core/Treasury.sol";
import {RiskConfig} from "../../src/core/RiskConfig.sol";
import {MarketRegistry} from "../../src/core/MarketRegistry.sol";
import {MarketLens} from "../../src/core/MarketLens.sol";
import {LeveragePool} from "../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../src/core/StabilityPool.sol";
import {DollarToken} from "../../src/core/DollarToken.sol";
import {LeverageToken} from "../../src/core/LeverageToken.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {MockERC20} from "./MockERC20.sol";
import {MockV2Router, MockV3Router} from "./MockRouters.sol";

/// @notice Deploys the whole core with mocks (TEST-PLAN §2, fixture FCORE: P0 = $100, initialNav = $10).
abstract contract CoreFixture is Test {
    uint256 internal constant T0 = 1_700_000_000;
    uint256 internal constant P0 = 100e18;
    uint256 internal constant NAV0 = 10e18;
    uint256 internal constant CAP = 1_000_000e18;

    address internal multisig = acct(1);
    address internal guardian = acct(2);
    address internal creator = acct(3);
    address internal vault = acct(4);
    address internal feeTo = acct(5);
    address internal alice = acct(10);
    address internal bob = acct(11);
    address internal carol = acct(12);
    address internal dave = acct(13);
    address internal keeper = acct(14);
    address internal closer = acct(6);

    TimelockController internal timelock;
    Treasury internal treasury;
    RiskConfig internal risk;
    MarketRegistry internal registry;
    MarketLens internal lens;
    MockBStock internal stock;
    MockFeed internal feed;
    MockERC20 internal usd;
    MockERC20 internal coin;
    MockV2Router internal v2;
    MockV3Router internal v3;

    LeveragePool internal pool;
    StabilityPool internal sp;
    DollarToken internal sUSD;
    LeverageToken internal xT;

    function acct(uint256 i) internal pure returns (address) {
        return address(uint160(0xC0DE0001 + i));
    }

    function setUp() public virtual {
        vm.warp(T0);
        _deployCore();
    }

    function _deployCore() internal {
        address[] memory props = new address[](2);
        props[0] = multisig;
        props[1] = guardian;
        address[] memory execs = new address[](1);
        execs[0] = address(0);
        timelock = new TimelockController(1 days, props, execs, address(0));

        treasury = new Treasury(address(timelock), guardian, multisig, feeTo, _defaultFees());
        stock = new MockBStock("Mock NVIDIA bStock", "mNVDAB", address(this));
        feed = new MockFeed(18, "MOCK NVDAB/USD", int256(P0), address(this));
        usd = new MockERC20("Test USD", "USD", 18);
        v2 = new MockV2Router();
        v3 = new MockV3Router();

        address[] memory routers = new address[](2);
        routers[0] = address(v2);
        routers[1] = address(v3);
        address[] memory stocks = new address[](1);
        stocks[0] = address(stock);
        StockConfig[] memory cfgs = new StockConfig[](1);
        cfgs[0] = _stockCfg(address(feed));
        risk = new RiskConfig(address(timelock), guardian, multisig, routers, stocks, cfgs);

        registry = new MarketRegistry(
            address(timelock),
            guardian,
            multisig,
            address(risk),
            address(treasury),
            address(new LeveragePool()),
            address(new StabilityPool()),
            address(new DollarToken()),
            address(new LeverageToken())
        );
        lens = new MarketLens();
        vm.prank(address(timelock));
        registry.setCreator(creator, true);
        vm.prank(address(timelock));
        registry.setCloser(closer);
    }

    function _defaultFees() internal pure returns (FeeSchedule memory f) {
        f = FeeSchedule({
            mintStakerBps: 30,
            mintTreasuryBps: 10,
            redeemStakerBps: 30,
            redeemTreasuryBps: 10,
            dollarMintFeeBps: 10,
            dollarRedeemFeeBps: 10,
            fundingTreasuryBps: 1000,
            launchFeeBps: 100,
            taxMoreBps: 0,
            taxStakerBps: 8000,
            taxCushionBps: 2000,
            fundingAtBuy: 0.15e18,
            fundingAtTarget: 0.08e18,
            fundingAtSell: 0.02e18
        });
    }

    /// @dev Sets the sUSD mint fee through the timelock's own call (the 24 h path is in `SusdMintFee.t.sol`).
    function _setDollarMintFee(uint16 bps) internal {
        FeeSchedule memory f = treasury.fees();
        f.dollarMintFeeBps = bps;
        vm.prank(address(timelock));
        treasury.setFees(f);
    }

    function _stockCfg(address feed_) internal pure returns (StockConfig memory c) {
        c.feed = feed_;
        c.listed = true;
        c.mintMaxAge = 120;
        c.redeemMaxAge = 86_400;
        c.maxStepBps = 1500;
        c.stepWindow = 3600;
        c.confirmDelay = 900;
        c.staleSpreadPerHourBps = 50;
        c.maxStaleSpreadBps = 500;
        c.ceilingTarget = 2.1e18;
        c.spDiscountBps = 100;
        c.spWithdrawDelay = 0;
        c.maxSlippageBps = 100;
        c.dexCooldown = 300;
        c.maxMarketValueUsd = uint128(CAP);
        c.maxDexChunkUsd = 5000e18;
    }

    // ------------------------------------------------------------------
    // Market helpers
    // ------------------------------------------------------------------

    function _create(Tier tier, bool leverageOpen, bytes32 salt) internal returns (MarketAddresses memory m) {
        return _createWithExtra(tier, leverageOpen, salt, address(usd));
    }

    function _createWithExtra(Tier tier, bool leverageOpen, bytes32 salt, address extra)
        internal
        returns (MarketAddresses memory m)
    {
        MarketParams memory p = MarketParams({
            stock: address(stock),
            tier: tier,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: leverageOpen,
            label: "NVDA2X",
            salt: salt,
            extraRewardToken: extra
        });
        vm.prank(creator);
        m = registry.createMarket(p);
        pool = LeveragePool(m.pool);
        sp = StabilityPool(m.stabilityPool);
        sUSD = DollarToken(m.dollarToken);
        xT = LeverageToken(m.leverageToken);
    }

    /// @dev FCORE: 100 bStock leverage side and 100 * (T - 1) dollar side at $100; xSTOCK to the vault, sUSD to Carol.
    function _openCore(Tier tier) internal {
        _create(tier, false, bytes32("core"));
        vm.prank(creator);
        pool.bind(vault, vault);
        _seed(100e18, tier == Tier.X2 ? 100e18 : 50e18, vault, carol);
    }

    function _openCoreOpen(Tier tier) internal {
        _create(tier, true, bytes32("open"));
        vm.prank(creator);
        pool.bind(address(0), address(0));
        _seed(100e18, tier == Tier.X2 ? 100e18 : 50e18, alice, carol);
    }

    /// @dev The platform coin of v2 markets: a plain ERC-20 used as the StabilityPool's extra reward token.
    ///      Created on first use so fixtures that never open a v2 market keep their addresses.
    function _platformCoin() internal returns (MockERC20) {
        if (address(coin) == address(0)) coin = new MockERC20("MORE", "MORE", 18);
        return coin;
    }

    /// @dev Opens a v2-style market: `leverageOpen` true, `bind(address(0), operator_)`, the platform coin as
    ///      the extra reward token, `leverageStock` of stock on the leverage side and `dollarStock` on the dollar
    ///      side (0 to open at 1.0, up to `leverageStock * (target - 1)` to open at the target). xSTOCK goes to
    ///      `xTo`, sUSD to `sTo`. The opener is `creator`.
    function _openV2(Tier tier, address operator_, uint256 leverageStock, uint256 dollarStock, address xTo, address sTo)
        internal
    {
        _createWithExtra(tier, true, bytes32("v2"), address(_platformCoin()));
        vm.prank(creator);
        pool.bind(address(0), operator_);
        _seed(leverageStock, dollarStock, xTo, sTo);
    }

    function _seed(uint256 lev, uint256 dol, address xTo, address sTo) internal {
        stock.mint(creator, lev + dol);
        vm.startPrank(creator);
        stock.approve(address(pool), lev + dol);
        pool.seed(lev, dol, xTo, sTo);
        vm.stopPrank();
    }

    /// @dev Pushes `p` stamped now.
    function _price(uint256 p) internal {
        feed.pushPrice(int256(p));
    }

    /// @dev Widest price guard (50% step) so the worked-number moves of SPEC-CORE §11 pass in one block.
    function _looseGuard() internal {
        vm.prank(address(timelock));
        risk.setPriceGuard(address(stock), 5000, 600, 300);
    }

    /// @dev Jumps to `p` after the guard's step window (no SP deposits => no funding accrues meanwhile).
    function _jumpTo(uint256 p) internal {
        _looseGuard();
        vm.warp(block.timestamp + 601);
        _price(p);
    }

    /// @dev Stakes `amount` sUSD for `who` (who must hold it).
    function _stake(address who, uint256 amount) internal {
        vm.startPrank(who);
        sUSD.approve(address(sp), amount);
        sp.deposit(amount);
        vm.stopPrank();
    }

    function _fund(address who, uint256 amount, address spender) internal {
        stock.mint(who, amount);
        vm.prank(who);
        stock.approve(spender, type(uint256).max);
    }

    /// @dev Moves time forward and refreshes the feed at the same price.
    function _warp(uint256 dt) internal {
        vm.warp(block.timestamp + dt);
        (, int256 a,,,) = feed.latestRoundData();
        feed.pushPrice(a);
    }

    function _lev() internal view returns (uint256) {
        return pool.state().leverage;
    }
}
