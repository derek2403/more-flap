// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibString} from "solady/utils/LibString.sol";

import {VaultBase} from "./VaultBase.t.sol";
import "../../../src/core/MoreTypes.sol";
import {LeveragePool} from "../../../src/core/LeveragePool.sol";
import {RewardInfo, MAX_MARKETS, MAX_MORE_BPS} from "../../../src/coin/CoinTypes.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {CoinVaultInit} from "../../../src/coin/CoinTypes.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {VaultUISchema} from "../../../src/flap/IVaultSchemas.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import {RecordingReceiver} from "./mocks/BnbSinks.sol";

/// @notice Access control and bounds of every permissioned function, `setMarkets` validation, rescue, the vault's
///         one-time setup, and the Flap disclosure views.
contract VaultAdminTest is VaultBase {
    function setUp() public override {
        super.setUp();
        _intake();
    }

    function _expectAuthFailure(address who) internal {
        vm.prank(who);
        vm.expectRevert(ICoinVault.NotAuthorized.selector);
    }

    function _one(address pool_) internal pure returns (address[] memory p, uint16[] memory w) {
        p = new address[](1);
        w = new uint16[](1);
        p[0] = pool_;
        w[0] = 10_000;
    }

    // ------------------------------------------------------------------
    // setMarkets validation
    // ------------------------------------------------------------------

    function test_SetMarkets_WeightsMustSumTo10000() public {
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolB), 6000, 3999);
        vm.prank(address(timelock));
        vm.expectRevert(ICoinVault.BadWeights.selector);
        cv.setMarkets(p, w);
        (p, w) = _markets(address(poolA), address(poolB), 6000, 4001);
        vm.prank(address(timelock));
        vm.expectRevert(ICoinVault.BadWeights.selector);
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_LengthMismatchAndZeroWeight() public {
        (address[] memory p, uint16[] memory w) = _one(address(poolA));
        uint16[] memory w2 = new uint16[](2);
        vm.prank(address(timelock));
        vm.expectRevert(ICoinVault.BadWeights.selector);
        cv.setMarkets(p, w2);
        (p, w) = _markets(address(poolA), address(poolB), 10_000, 0);
        vm.prank(address(timelock));
        vm.expectRevert(ICoinVault.BadWeights.selector);
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_UnknownPool() public {
        (address[] memory p, uint16[] memory w) = _one(stranger);
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.UnknownMarket.selector, stranger));
        cv.setMarkets(p, w);
        // A market's StabilityPool is registered, but only a pool address names a market.
        (p, w) = _one(address(spA));
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.UnknownMarket.selector, address(spA)));
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_WrongExtraToken() public {
        (LeveragePool other,,) = _openMarket(Tier.X2, bytes32("other"), address(usd), alice, 100e18, 100e18);
        (address[] memory p, uint16[] memory w) = _one(address(other));
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.WrongRewardToken.selector, address(other)));
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_MarketWithNoExtraTokenIsRejected() public {
        MarketParams memory mp = MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA2X",
            salt: bytes32("none"),
            extraRewardToken: address(0)
        });
        vm.prank(creator);
        MarketAddresses memory m = registry.createMarket(mp);
        (address[] memory p, uint16[] memory w) = _one(m.pool);
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.WrongRewardToken.selector, m.pool));
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_MoreThanSixteen() public {
        address[] memory p = new address[](MAX_MARKETS + 1);
        uint16[] memory w = new uint16[](MAX_MARKETS + 1);
        for (uint256 i; i < p.length; ++i) {
            p[i] = address(uint160(i + 1));
            w[i] = 1;
        }
        vm.prank(address(timelock));
        vm.expectRevert(ICoinVault.TooManyMarkets.selector);
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_SixteenIsAllowed() public {
        // 16 distinct real markets sharing the emission equally (625 bps each).
        address[] memory p = new address[](MAX_MARKETS);
        uint16[] memory w = new uint16[](MAX_MARKETS);
        for (uint256 i; i < p.length; ++i) {
            p[i] = i == 0 ? address(poolA) : i == 1 ? address(poolB) : address(_extraMarket(i));
            w[i] = 625;
        }
        vm.prank(address(timelock));
        cv.setMarkets(p, w);
        assertEq(cv.rewardInfo().markets.length, MAX_MARKETS);
    }

    function test_SetMarkets_Duplicate() public {
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolA), 5000, 5000);
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.DuplicateMarket.selector, address(poolA)));
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_ReplacesTheListAndPaysTheOldOneFirst() public {
        _stakeAll(carol, susdA, spA);
        _stakeAll(dave, susdB, spB);
        _setBoth(6000, 4000);
        vm.warp(block.timestamp + 1 days);
        _setOne(address(poolB));
        assertEq(mcoin.balanceOf(address(spA)), RATE * 1 days * 6000 / 10_000, "the old list got its share to now");
        assertEq(mcoin.balanceOf(address(spB)), RATE * 1 days * 4000 / 10_000);
        RewardInfo memory ri = cv.rewardInfo();
        assertEq(ri.markets.length, 1);
        assertEq(ri.markets[0], address(poolB));
        assertEq(ri.weightsBps[0], 10_000);
        _assertConserved();
    }

    function test_SetMarkets_EmitsTheList() public {
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolB), 7000, 3000);
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketsSet(p, w);
        vm.prank(address(timelock));
        cv.setMarkets(p, w);
    }

    function test_SetMarkets_Access() public {
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolB), 6000, 4000);
        address[4] memory nope = [stranger, multisig, alice, address(this)];
        for (uint256 i; i < nope.length; ++i) {
            _expectAuthFailure(nope[i]);
            cv.setMarkets(p, w);
        }
        vm.prank(FLAP_GUARDIAN);
        cv.setMarkets(p, w);
        assertEq(cv.rewardInfo().markets.length, 2, "the Flap Guardian may");
        vm.prank(address(timelock));
        cv.setMarkets(p, w);
    }

    function test_Timelock_LosesPowerWhenTheGuardianVetoIsRemoved() public {
        bytes32 proposer = timelock.PROPOSER_ROLE();
        vm.prank(address(timelock));
        timelock.revokeRole(proposer, guardian);
        (address[] memory p, uint16[] memory w) = _one(address(poolA));
        _expectAuthFailure(address(timelock));
        cv.setMarkets(p, w);
        _expectAuthFailure(address(timelock));
        cv.setMoreBps(1);
        _expectAuthFailure(address(timelock));
        cv.setMaxBuybackWei(1);
        // The Flap Guardian still can.
        vm.prank(FLAP_GUARDIAN);
        cv.setMoreBps(1);
        assertEq(cv.moreBps(), 1);
    }

    // ------------------------------------------------------------------
    // setMoreBps and setMaxBuybackWei
    // ------------------------------------------------------------------

    function test_SetMoreBps_Bounds() public {
        vm.startPrank(address(timelock));
        vm.expectEmit(address(cv));
        emit ICoinVault.MoreBpsSet(MAX_MORE_BPS);
        cv.setMoreBps(MAX_MORE_BPS);
        assertEq(cv.moreBps(), 5000);
        cv.setMoreBps(0);
        assertEq(cv.moreBps(), 0);
        vm.expectRevert(ICoinVault.BadBps.selector);
        cv.setMoreBps(MAX_MORE_BPS + 1);
        vm.expectRevert(ICoinVault.BadBps.selector);
        cv.setMoreBps(10_000);
        vm.stopPrank();
        assertEq(cv.moreBps(), 0);
        assertEq(cv.taxInfo().moreBps, 0);
    }

    function test_SetMoreBps_Access() public {
        address[3] memory nope = [stranger, multisig, alice];
        for (uint256 i; i < nope.length; ++i) {
            _expectAuthFailure(nope[i]);
            cv.setMoreBps(100);
        }
        vm.prank(FLAP_GUARDIAN);
        cv.setMoreBps(100);
        assertEq(cv.moreBps(), 100);
    }

    function test_SetMaxBuybackWei_BoundsAndAccess() public {
        vm.startPrank(address(timelock));
        vm.expectEmit(address(cv));
        emit ICoinVault.MaxBuybackSet(7 ether);
        cv.setMaxBuybackWei(7 ether);
        assertEq(cv.maxBuybackWei(), 7 ether);
        assertEq(cv.taxInfo().maxBuybackWei, 7 ether);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.setMaxBuybackWei(0);
        vm.stopPrank();
        address[3] memory nope = [stranger, multisig, alice];
        for (uint256 i; i < nope.length; ++i) {
            _expectAuthFailure(nope[i]);
            cv.setMaxBuybackWei(1);
        }
        vm.prank(FLAP_GUARDIAN);
        cv.setMaxBuybackWei(3);
        assertEq(cv.maxBuybackWei(), 3);
    }

    // ------------------------------------------------------------------
    // rescue
    // ------------------------------------------------------------------

    function test_Rescue_StrayTokenByTheGuardianOnly() public {
        MockERC20 stray = new MockERC20("Stray", "STR", 18);
        stray.mint(address(cv), 5e18);
        vm.prank(FLAP_GUARDIAN);
        vm.expectEmit(address(cv));
        emit ICoinVault.Rescued(address(stray), alice, 5e18);
        cv.rescue(address(stray), alice, 5e18);
        assertEq(stray.balanceOf(alice), 5e18);
        assertEq(stray.balanceOf(address(cv)), 0);

        stray.mint(address(cv), 1e18);
        address[4] memory nope = [stranger, multisig, address(timelock), alice];
        for (uint256 i; i < nope.length; ++i) {
            vm.prank(nope[i]);
            vm.expectRevert(abi.encodeWithSignature("NotGuardian(address)", nope[i]));
            cv.rescue(address(stray), nope[i], 1e18);
        }
    }

    function test_Rescue_NeverTheCoin() public {
        mcoin.mint(address(cv), 1e18); // a donation on top of the reserve
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinVault.RescueCoin.selector);
        cv.rescue(address(mcoin), alice, 1);
        assertEq(mcoin.balanceOf(address(cv)), RESERVE + 1e18);
    }

    function test_Rescue_BnbOnlyAboveTheBookedBalance() public {
        RecordingReceiver sink = new RecordingReceiver();
        vm.deal(address(cv), 10 ether);
        cv.sync(); // 10 booked
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinVault.RescueBooked.selector);
        cv.rescue(address(0), address(sink), 1);

        cv.cycle(); // 5 to MORE, 5 budget
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinVault.RescueBooked.selector);
        cv.rescue(address(0), address(sink), 1);

        vm.deal(address(cv), address(cv).balance + 2 ether); // unbooked
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinVault.RescueBooked.selector);
        cv.rescue(address(0), address(sink), 2 ether + 1);
        vm.prank(FLAP_GUARDIAN);
        cv.rescue(address(0), address(sink), 2 ether);
        assertEq(sink.total(), 2 ether);
        assertEq(address(cv).balance, 5 ether, "the budget is intact");
        assertEq(cv.taxInfo().buybackBudget, 5 ether);
    }

    function test_Rescue_ZeroRecipientAndAmount() public {
        MockERC20 stray = new MockERC20("Stray", "STR", 18);
        stray.mint(address(cv), 1e18);
        vm.startPrank(FLAP_GUARDIAN);
        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        cv.rescue(address(stray), address(0), 1);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.rescue(address(stray), alice, 0);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // One-time setup
    // ------------------------------------------------------------------

    function test_Initialize_OnlyOnce() public {
        vm.expectRevert(abi.encodeWithSignature("InvalidInitialization()"));
        cv.initialize(
            CoinVaultInit({
                token: address(mcoin),
                launcher: launcherAddr,
                presaleTokens: 1,
                reserveTokens: 1,
                rewardDuration: DURATION
            })
        );
    }

    function test_Initialize_ImplementationIsLocked() public {
        vm.expectRevert(abi.encodeWithSignature("InvalidInitialization()"));
        impl.initialize(
            CoinVaultInit({
                token: address(mcoin),
                launcher: launcherAddr,
                presaleTokens: 1,
                reserveTokens: 1,
                rewardDuration: DURATION
            })
        );
    }

    function test_Initialize_RejectsBadValues() public {
        CoinVault fresh = CoinVault(payable(_newProxy()));
        vm.expectRevert(ICoinVault.ZeroAddress.selector);
        fresh.initialize(CoinVaultInit(address(0), launcherAddr, 1, 1, DURATION));
        vm.expectRevert(ICoinVault.ZeroAddress.selector);
        fresh.initialize(CoinVaultInit(address(mcoin), address(0), 1, 1, DURATION));
        vm.expectRevert(ICoinVault.BadInit.selector);
        fresh.initialize(CoinVaultInit(address(mcoin), launcherAddr, 1, 0, DURATION));
        vm.expectRevert(ICoinVault.BadInit.selector);
        fresh.initialize(CoinVaultInit(address(mcoin), launcherAddr, 1, 1, 90 days - 1));
        vm.expectRevert(ICoinVault.BadInit.selector);
        fresh.initialize(CoinVaultInit(address(mcoin), launcherAddr, 1, 1, 3650 days + 1));
        fresh.initialize(CoinVaultInit(address(mcoin), launcherAddr, 1, 1, 90 days));
        assertEq(fresh.factory(), address(this));
    }

    function test_Constructor_RejectsZeroAddresses() public {
        vm.expectRevert(ICoinVault.ZeroAddress.selector);
        new CoinVault(address(0), address(treasury), address(pcs), address(0xF001), address(0xF002));
        vm.expectRevert(ICoinVault.ZeroAddress.selector);
        new CoinVault(address(registry), address(0), address(pcs), address(0xF001), address(0xF002));
        vm.expectRevert(ICoinVault.ZeroAddress.selector);
        new CoinVault(address(registry), address(treasury), address(0), address(0xF001), address(0xF002));
    }

    // ------------------------------------------------------------------
    // Flap disclosure
    // ------------------------------------------------------------------

    function test_Description_NamesTheFeesRecipientsAndTotals() public {
        _stakeAll(carol, susdA, spA);
        _setOne(address(poolA));
        vm.deal(address(cv), 2 ether);
        cv.cycle();
        string memory d = cv.description();
        assertTrue(LibString.contains(d, "MORE platform coin vault for MORE"), "names the coin");
        assertTrue(LibString.contains(d, "Reward reserve 86.40"), "reserve");
        assertTrue(LibString.contains(d, "3% buy and sell"), "tax rate");
        assertTrue(LibString.contains(d, "permanent"), "tax term");
        assertTrue(LibString.contains(d, "50% to MORE"), "MORE share");
        assertTrue(LibString.contains(d, "50% to buybacks"), "buyback share");
        assertTrue(LibString.contains(d, LibString.toHexString(feeTo)), "the fee recipient is named");
        assertTrue(LibString.contains(d, "BNB received 2.00"), "totals");
        assertTrue(LibString.contains(d, "Flap Guardian only"), "upgrade rule");
        assertTrue(LibString.contains(d, "24 h timelock"), "settings rule");
        assertTrue(
            LibString.contains(
                d,
                "the Flap Guardian can also call setMarkets, setMoreBps and setMaxBuybackWei without that delay, and is the only caller of rescue"
            ),
            "the Guardian's powers"
        );
        assertTrue(LibString.contains(d, "at most one day of emission"), "drip cap");
        assertTrue(LibString.contains(d, "a settled market is skipped"), "settled markets");
    }

    function test_Description_BeforeTheClockStarts() public view {
        assertTrue(LibString.contains(cv.description(), "not streaming yet"));
    }

    function test_Schema_ListsTheKeeperActions() public view {
        VaultUISchema memory s = cv.vaultUISchema();
        assertEq(s.vaultType, "MorePlatformCoinVault");
        string[10] memory names =
            ["drip", "fund", "sync", "cycle", "buyback", "rewardSummary", "taxInfo", "rescue", "version", "buybackMarket"];
        assertEq(s.methods.length, names.length);
        for (uint256 i; i < names.length; ++i) {
            assertEq(s.methods[i].name, names[i]);
        }
        assertTrue(s.methods[1].isWriteMethod);
        assertEq(s.methods[1].approvals.length, 1);
        assertEq(s.methods[1].approvals[0].tokenType, "taxToken");
        assertEq(s.methods[1].approvals[0].amountFieldName, "amount");
        assertEq(cv.taxToken(), address(mcoin));
        assertEq(s.methods[5].outputs.length, 7);
        assertEq(s.methods[6].outputs.length, 9);
        assertEq(cv.vaultSpecVersion(), "pl-v1");
        assertEq(cv.version(), "1.1.0");
    }

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------

    function _newProxy() internal returns (address) {
        return address(new FreshBeaconProxy(address(beacon)));
    }

    /// @dev One more market whose extra reward is the coin, for the sixteen-market test.
    function _extraMarket(uint256 i) internal returns (address) {
        MarketParams memory mp = MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA2X",
            salt: bytes32(i),
            extraRewardToken: address(mcoin)
        });
        vm.prank(creator);
        return registry.createMarket(mp).pool;
    }
}

/// @dev A beacon proxy that has not been initialised (the vault factory would initialise it).
contract FreshBeaconProxy {
    address internal immutable _beacon;

    constructor(address beacon_) {
        _beacon = beacon_;
    }

    fallback() external payable {
        (bool ok, bytes memory r) = _beacon.staticcall(abi.encodeWithSignature("implementation()"));
        require(ok);
        (bool s, bytes memory out) = abi.decode(r, (address)).delegatecall(msg.data);
        assembly {
            if iszero(s) { revert(add(out, 0x20), mload(out)) }
            return(add(out, 0x20), mload(out))
        }
    }
}
