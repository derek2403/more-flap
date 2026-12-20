// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultBase} from "./VaultBase.t.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {ISettlementVault} from "../../../src/interfaces/ISettlementVault.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Minimal settlement receiver: accepts any `onSettle`.
contract SettleSink is ISettlementVault {
    function onSettle(
        address stock,
        address reserveAsset,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    ) external {
        emit MarketSettled(msg.sender, stock, reserveAsset, collateral, reserve, dollarSupply, leverageSupply, price);
    }
}

/// @notice A settled market and the CoinVault (SPEC-V2 §9.3, last bullet): `drip` skips it and keeps its share,
///         `setMarkets` rejects it. The market is settled for real through the registry.
contract VaultSettledTest is VaultBase {
    SettleSink internal sink;

    function setUp() public override {
        super.setUp();
        sink = new SettleSink();
    }

    function _settle(address pool_) internal {
        _price(P0);
        vm.prank(closer);
        registry.settleMarket(pool_, address(sink), 0);
        assertTrue(IPoolSettled(pool_).settled());
    }

    function test_Drip_SkipsASettledPoolAndKeepsItsShare() public {
        _live();
        _settle(address(poolB));
        vm.warp(block.timestamp + 1 days);
        uint256 due = RATE * 1 days;

        vm.expectEmit(address(cv));
        emit ICoinVault.MarketFunded(address(poolA), due * 6000 / 10_000);
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketSkipped(address(poolB), due * 4000 / 10_000);
        vm.expectEmit(address(cv));
        emit ICoinVault.Dripped(due, due * 6000 / 10_000, due * 4000 / 10_000);
        (uint256 released, uint256 distributed) = cv.drip();

        assertEq(released, due);
        assertEq(distributed, due * 6000 / 10_000, "only the live market is paid");
        assertEq(mcoin.balanceOf(address(spB)), 0, "nothing reaches the settled market");
        assertEq(mcoin.balanceOf(address(spA)), due * 6000 / 10_000);
        assertEq(cv.reserve(), RESERVE - due * 6000 / 10_000, "its share stays in the reserve");
        _assertConserved();
    }

    function test_Drip_KeptShareIsSpreadAndPaidToTheLiveMarket() public {
        _live();
        _settle(address(poolB));
        _streamFor(DURATION);
        assertEq(mcoin.balanceOf(address(spB)), 0);
        assertGt(mcoin.balanceOf(address(spA)), RESERVE * 6000 / 10_000, "A also gets its share of the kept coin");
        assertEq(cv.totalDistributed(), mcoin.balanceOf(address(spA)));
        _assertConserved();
    }

    function test_Drip_PoolSettledAfterListingStopsBeingPaidMidStream() public {
        _live();
        vm.warp(block.timestamp + 1 days);
        cv.drip();
        uint256 beforeB = mcoin.balanceOf(address(spB));
        assertEq(beforeB, RATE * 1 days * 4000 / 10_000);
        _price(P0); // a fresh price, as settlement needs one
        _settle(address(poolB));
        vm.warp(block.timestamp + 1 days);
        cv.drip();
        assertEq(mcoin.balanceOf(address(spB)), beforeB, "no more coin after the settlement");
        _assertConserved();
    }

    function test_SetMarkets_RejectsASettledPool() public {
        _intake();
        _settle(address(poolB));
        (address[] memory p, uint16[] memory w) = _markets(address(poolA), address(poolB), 6000, 4000);
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.SettledMarket.selector, address(poolB)));
        cv.setMarkets(p, w);

        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.SettledMarket.selector, address(poolB)));
        cv.setMarkets(p, w);

        _setOne(address(poolA)); // a live market is still accepted
        assertEq(cv.rewardInfo().markets.length, 1);
    }

    function test_SetMarkets_CanDropASettledPoolFromTheList() public {
        _live();
        _settle(address(poolB));
        _setOne(address(poolA));
        assertEq(cv.rewardInfo().markets.length, 1);
        assertEq(cv.rewardInfo().markets[0], address(poolA));
    }
}

interface IPoolSettled {
    function settled() external view returns (bool);
}
