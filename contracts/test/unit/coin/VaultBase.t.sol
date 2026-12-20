// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";

import {CoreFixture} from "../../utils/CoreFixture.sol";
import "../../../src/core/MoreTypes.sol";
import {LeveragePool} from "../../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";
import {DollarToken} from "../../../src/core/DollarToken.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {CoinVaultInit} from "../../../src/coin/CoinTypes.sol";
import {MockTaxCoin} from "./mocks/MockTaxCoin.sol";
import {MockV2EthRouter} from "./mocks/MockV2EthRouter.sol";

/// @notice Shared setup of the vault tests: the real core, the coin, a CoinVault behind a beacon proxy that is
///         initialised the way the vault factory does, two real markets that pay the coin as their extra reward,
///         and a mock V2 router. The Hub (Portal) and the Flap Guardian are impersonated by address.
abstract contract VaultBase is CoreFixture {
    address internal constant HUB = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant WBNB = address(0xBB);

    // Net reserve = gross - 10% of (gross + two equal pool/presale allocations).
    uint256 internal constant PRESALE = RESERVE / 2;
    uint256 internal constant GROSS = RESERVE * 11 / 9;
    uint256 internal constant DURATION = 1000 days;
    /// @dev reserve = 1e12 per second over DURATION: the emission arithmetic is exact in whole wei.
    uint256 internal constant RESERVE = 1e12 * 1000 days;
    uint256 internal constant RATE = 1e12;
    uint256 internal constant REFILL = 90 days;

    MockTaxCoin internal mcoin;
    MockV2EthRouter internal pcs;
    CoinVault internal impl;
    CoinVault internal cv;
    UpgradeableBeacon internal beacon;

    address internal launcherAddr = makeAddr("launcher");
    address internal vaultFactory = makeAddr("vaultFactory");
    address internal stranger = makeAddr("stranger");

    LeveragePool internal poolA;
    StabilityPool internal spA;
    DollarToken internal susdA;
    LeveragePool internal poolB;
    StabilityPool internal spB;
    DollarToken internal susdB;

    function setUp() public virtual override {
        vm.chainId(97);
        super.setUp();
        mcoin = new MockTaxCoin();
        pcs = new MockV2EthRouter(mcoin, WBNB);
        impl = new CoinVault(address(registry), address(treasury), address(pcs), address(0xF001), address(0xF002));
        beacon = new UpgradeableBeacon(address(this), address(impl));
        cv = CoinVault(payable(LibClone.deployERC1967BeaconProxy(address(beacon))));
        vm.prank(vaultFactory);
        cv.initialize(
            CoinVaultInit({
                token: address(mcoin),
                launcher: launcherAddr,
                presaleTokens: PRESALE,
                reserveTokens: GROSS,
                rewardDuration: DURATION
            })
        );
        mcoin.processor().setTarget(payable(address(cv)));
        (poolA, spA, susdA) = _openMarket(Tier.X2, bytes32("A"), address(mcoin), carol, 100e18, 100e18);
        (poolB, spB, susdB) = _openMarket(Tier.X1_5, bytes32("B"), address(mcoin), dave, 100e18, 50e18);
    }

    /// @dev Opens a v2-style market (leverage open, no vault) whose extra reward token is `extra`; sUSD goes to `sTo`.
    function _openMarket(Tier tier, bytes32 salt, address extra, address sTo, uint256 lev, uint256 dol)
        internal
        returns (LeveragePool p, StabilityPool s, DollarToken d)
    {
        MarketParams memory mp = MarketParams({
            stock: address(stock),
            tier: tier,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA",
            salt: salt,
            extraRewardToken: extra
        });
        vm.prank(creator);
        MarketAddresses memory m = registry.createMarket(mp);
        p = LeveragePool(m.pool);
        s = StabilityPool(m.stabilityPool);
        d = DollarToken(m.dollarToken);
        vm.prank(creator);
        p.bind(address(0), address(0));
        stock.mint(creator, lev + dol);
        vm.startPrank(creator);
        stock.approve(address(p), lev + dol);
        p.seed(lev, dol, alice, sTo);
        vm.stopPrank();
    }

    /// @dev What the Portal does inside `launchTaxTokenV2`: sends presale + reserve to the vault and calls it.
    function _intake() internal {
        mcoin.mint(HUB, PRESALE + GROSS);
        vm.startPrank(HUB);
        mcoin.approve(address(cv), PRESALE + GROSS);
        cv.initializeDistribution(address(mcoin), PRESALE + GROSS, "", bytes32(0));
        vm.stopPrank();
    }

    function _stakeAll(address who, DollarToken d, StabilityPool s) internal {
        uint256 amount = d.balanceOf(who);
        vm.startPrank(who);
        d.approve(address(s), amount);
        s.deposit(amount);
        vm.stopPrank();
    }

    function _markets(address a, address b, uint16 wa, uint16 wb)
        internal
        pure
        returns (address[] memory pools, uint16[] memory w)
    {
        pools = new address[](2);
        w = new uint16[](2);
        (pools[0], pools[1]) = (a, b);
        (w[0], w[1]) = (wa, wb);
    }

    function _setBoth(uint16 wa, uint16 wb) internal {
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolB), wa, wb);
        vm.prank(address(timelock));
        cv.setMarkets(p, w);
    }

    function _setOne(address pool_) internal {
        address[] memory p = new address[](1);
        uint16[] memory w = new uint16[](1);
        p[0] = pool_;
        w[0] = 10_000;
        vm.prank(address(timelock));
        cv.setMarkets(p, w);
    }

    /// @dev Intake, stakers in both markets, both listed 60/40; the clock starts now.
    function _live() internal {
        _intake();
        _stakeAll(carol, susdA, spA);
        _stakeAll(dave, susdB, spB);
        _setBoth(6000, 4000);
    }

    /// @dev Coin held by the two StabilityPools: what the vault handed over, less what stakers claimed.
    function _inPools() internal view returns (uint256) {
        return mcoin.balanceOf(address(spA)) + mcoin.balanceOf(address(spB));
    }

    /// @dev Moves time forward by `secs` calling `drip()` at least once a day, so no drip is held back by the
    ///      one-day cap and the stream is exactly linear.
    function _streamFor(uint256 secs) internal {
        uint256 target = block.timestamp + secs;
        while (block.timestamp < target) {
            uint256 step = target - block.timestamp;
            if (step > 1 days) step = 1 days;
            vm.warp(block.timestamp + step);
            cv.drip();
        }
    }

    function _assertConserved() internal view {
        assertEq(cv.totalDistributed() + cv.reserve(), cv.totalIn(), "distributed + reserve == in");
        assertEq(mcoin.balanceOf(address(cv)), cv.reserve(), "vault holds exactly the reserve");
    }
}
