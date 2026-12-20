// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultBase} from "./VaultBase.t.sol";
import {TaxInfo, BUYBACK_COOLDOWN} from "../../../src/coin/CoinTypes.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {RevertingReceiver, GasBurner, RecordingReceiver} from "./mocks/BnbSinks.sol";

/// @notice The coin's BNB tax: a light `receive()`, booking by balance change, the `cycle()` split with a failing
///         MORE recipient, and the buyback with its limits, cooldown, minimum and access (SPEC-V2 §4.5).
contract VaultTaxTest is VaultBase {
    address internal pauserAddr;

    function setUp() public override {
        super.setUp();
        pauserAddr = multisig; // the Treasury's pauser
        _intake();
    }

    function _tax(uint256 amount) internal {
        vm.deal(address(this), address(this).balance + amount);
        (bool ok,) = address(cv).call{value: amount}("");
        assertTrue(ok);
    }

    function _setRecipient(address r) internal {
        vm.prank(address(timelock));
        treasury.setFeeRecipient(r);
    }

    // ------------------------------------------------------------------
    // receive and booking
    // ------------------------------------------------------------------

    function test_Receive_IsLightAndBooksNothing() public {
        vm.deal(address(this), 1 ether);
        // The beacon proxy's own lookup costs more than the 2,300 gas stipend; 30,000 gas must be plenty.
        (bool ok,) = address(cv).call{value: 1 ether, gas: 30_000}("");
        assertTrue(ok);
        assertEq(address(cv).balance, 1 ether);
        TaxInfo memory t = cv.taxInfo();
        assertEq(t.bnbReceived, 0, "receive does no bookkeeping");
        assertEq(cv.unbookedBnb(), 1 ether);
    }

    function test_Sync_BooksTheBalanceChangeOnceOnly() public {
        _tax(3 ether);
        cv.sync();
        TaxInfo memory t = cv.taxInfo();
        assertEq(t.bnbReceived, 3 ether);
        assertEq(cv.unsplitBnb(), 3 ether);
        assertEq(cv.unbookedBnb(), 0);
        cv.sync();
        assertEq(cv.taxInfo().bnbReceived, 3 ether, "idempotent");
        _tax(1 ether);
        vm.expectEmit(address(cv));
        emit ICoinVault.TaxBooked(1 ether);
        cv.sync();
        assertEq(cv.taxInfo().bnbReceived, 4 ether);
    }

    function test_Cycle_AsksTheTaxProcessorToDispatch() public {
        vm.deal(address(mcoin.processor()), 2 ether);
        cv.cycle();
        assertEq(cv.taxInfo().bnbReceived, 2 ether, "dispatched BNB is booked in the same call");
        assertEq(feeTo.balance, 1 ether);
        assertEq(cv.taxInfo().buybackBudget, 1 ether);
    }

    // ------------------------------------------------------------------
    // cycle
    // ------------------------------------------------------------------

    function test_Cycle_SplitsHalfToMoreAndHalfToTheBudget() public {
        _tax(10 ether);
        vm.expectEmit(address(cv));
        emit ICoinVault.Cycled(5 ether, 5 ether, 0);
        cv.cycle();
        TaxInfo memory t = cv.taxInfo();
        assertEq(feeTo.balance, 5 ether, "MORE's share goes to the Treasury fee recipient");
        assertEq(t.sentToMore, 5 ether);
        assertEq(t.buybackBudget, 5 ether);
        assertEq(t.parked, 0);
        assertEq(t.bnbReceived, 10 ether);
        assertEq(address(cv).balance, 5 ether);
        assertEq(cv.unsplitBnb(), 0);
    }

    function test_Cycle_OddAmountRoundsInTheBudgetsFavour() public {
        _tax(7);
        cv.cycle();
        assertEq(feeTo.balance, 3);
        assertEq(cv.taxInfo().buybackBudget, 4);
    }

    function test_Cycle_NothingToDoIsHarmless() public {
        cv.cycle();
        assertEq(feeTo.balance, 0);
        assertEq(cv.taxInfo().bnbReceived, 0);
    }

    function test_Cycle_UsesTheCurrentMoreBps() public {
        vm.prank(address(timelock));
        cv.setMoreBps(2000);
        _tax(10 ether);
        cv.cycle();
        assertEq(feeTo.balance, 2 ether);
        assertEq(cv.taxInfo().buybackBudget, 8 ether);
    }

    function test_Cycle_ZeroMoreBpsKeepsAllForBuybacks() public {
        vm.prank(address(timelock));
        cv.setMoreBps(0);
        _tax(4 ether);
        cv.cycle();
        assertEq(feeTo.balance, 0);
        assertEq(cv.taxInfo().buybackBudget, 4 ether);
    }

    function test_Cycle_RevertingRecipientIsParkedThenRetried() public {
        RevertingReceiver bad = new RevertingReceiver();
        _setRecipient(address(bad));
        _tax(10 ether);
        vm.expectEmit(address(cv));
        emit ICoinVault.MoreTransferFailed(5 ether);
        cv.cycle();
        TaxInfo memory t = cv.taxInfo();
        assertEq(t.parked, 5 ether, "MORE's share is parked");
        assertEq(t.sentToMore, 0);
        assertEq(t.buybackBudget, 5 ether, "the budget is not held back by the failure");
        assertEq(address(cv).balance, 10 ether);

        // A retry while it still fails keeps it parked and adds the new share.
        _tax(2 ether);
        cv.cycle();
        t = cv.taxInfo();
        assertEq(t.parked, 6 ether);
        assertEq(t.buybackBudget, 6 ether);

        // MORE fixes the recipient: the next cycle pays everything that was parked, plus the new share.
        RecordingReceiver good = new RecordingReceiver();
        _setRecipient(address(good));
        _tax(4 ether);
        cv.cycle();
        t = cv.taxInfo();
        assertEq(good.total(), 8 ether, "6 parked + 2 of the new 4");
        assertEq(t.parked, 0);
        assertEq(t.sentToMore, 8 ether);
        assertEq(t.buybackBudget, 8 ether);
        assertEq(address(cv).balance, 8 ether, "what is left is exactly the budget");
    }

    function test_Cycle_GasBurningRecipientIsParkedAndCannotBlock() public {
        GasBurner bad = new GasBurner();
        _setRecipient(address(bad));
        _tax(2 ether);
        cv.cycle{gas: 5_000_000}();
        assertEq(cv.taxInfo().parked, 1 ether);
        assertEq(cv.taxInfo().buybackBudget, 1 ether);
    }

    function test_Cycle_RecipientCannotReenter() public {
        ReenteringReceiver r = new ReenteringReceiver(address(cv));
        _setRecipient(address(r));
        _tax(2 ether);
        cv.cycle();
        assertEq(cv.taxInfo().parked, 1 ether, "the re-entrant call reverted, so the payment failed and was parked");
        assertEq(r.total(), 0);
    }

    function test_Cycle_BalanceAlwaysCoversWhatIsOwed() public {
        RevertingReceiver bad = new RevertingReceiver();
        _setRecipient(address(bad));
        _tax(9 ether);
        cv.cycle();
        TaxInfo memory t = cv.taxInfo();
        assertEq(address(cv).balance, t.parked + t.buybackBudget + cv.unsplitBnb());
    }

    // ------------------------------------------------------------------
    // buyback
    // ------------------------------------------------------------------

    function _budget(uint256 bnb) internal {
        _tax(bnb * 2);
        cv.cycle();
        assertEq(cv.taxInfo().buybackBudget, bnb);
    }

    function test_Buyback_BuysAndAddsToTheReserve() public {
        _budget(1 ether);
        uint256 reserveBefore = cv.reserve();
        vm.expectEmit(address(cv));
        emit ICoinVault.BoughtBack(0.4 ether, 400e18);
        vm.prank(pauserAddr);
        uint256 out = cv.buyback(0.4 ether, 400e18);

        assertEq(out, 400e18);
        assertEq(cv.reserve(), reserveBefore + 400e18);
        assertEq(cv.totalIn(), reserveBefore + 400e18);
        assertEq(mcoin.balanceOf(address(cv)), reserveBefore + 400e18);
        TaxInfo memory t = cv.taxInfo();
        assertEq(t.buybackBudget, 0.6 ether);
        assertEq(t.bnbSpentOnBuybacks, 0.4 ether);
        assertEq(t.coinBought, 400e18);
        assertEq(t.lastBuyback, block.timestamp);
        assertEq(address(cv).balance, 0.6 ether);
        assertEq(pcs.lastValue(), 0.4 ether);
        assertEq(pcs.lastMinOut(), 400e18);
        assertEq(pcs.lastTo(), address(cv));
        assertEq(pcs.lastDeadline(), block.timestamp);
        assertEq(pcs.lastPath(0), WBNB);
        assertEq(pcs.lastPath(1), address(mcoin));
        assertEq(pcs.lastPathLength(), 2);
        _assertConserved();
    }

    function test_Buyback_GuardianMayAlso() public {
        _budget(1 ether);
        vm.prank(FLAP_GUARDIAN);
        assertEq(cv.buyback(1 ether, 1), 1000e18);
    }

    function test_Buyback_CreditsOnlyWhatArrivedWhenTheCoinTaxesTheBuy() public {
        _budget(1 ether);
        pcs.setOutputTax(1000); // 10% never arrives
        vm.prank(pauserAddr);
        uint256 out = cv.buyback(1 ether, 900e18);
        assertEq(out, 900e18);
        assertEq(cv.taxInfo().coinBought, 900e18);
        assertEq(cv.reserve(), RESERVE + 900e18);
        _assertConserved();
    }

    function test_Buyback_WhileStreamingSettlesFirstAndKeepsTheEnd() public {
        _stakeAll(carol, susdA, spA);
        _stakeAll(dave, susdB, spB);
        _setBoth(6000, 4000);
        uint256 end = cv.rewardEnd();
        _budget(1 ether);
        _streamFor(100 days);
        vm.prank(pauserAddr);
        cv.buyback(1 ether, 1);
        assertEq(cv.totalDistributed(), RATE * 100 days, "the stream was settled before the new coin joined");
        assertEq(cv.rewardEnd(), end);
        assertEq(cv.releasable(), 0);
        _assertConserved();
    }

    function test_Buyback_AfterTheEndStartsARefillPeriod() public {
        _stakeAll(carol, susdA, spA);
        _setOne(address(poolA));
        _budget(1 ether);
        _streamFor(DURATION);
        vm.warp(block.timestamp + 1 days);
        vm.prank(pauserAddr);
        cv.buyback(1 ether, 1);
        assertEq(cv.totalDistributed(), RESERVE);
        assertEq(cv.reserve(), 1000e18);
        assertEq(cv.rewardEnd(), block.timestamp + 90 days);
    }

    function test_Buyback_LimitedByTheBudget() public {
        _budget(0.5 ether);
        vm.prank(pauserAddr);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackTooLarge.selector, 0.5 ether + 1, 0.5 ether));
        cv.buyback(0.5 ether + 1, 1);
    }

    function test_Buyback_LimitedByMaxBuybackWei() public {
        _budget(3 ether);
        vm.prank(pauserAddr);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackTooLarge.selector, 1 ether + 1, 1 ether));
        cv.buyback(1 ether + 1, 1);
        vm.prank(address(timelock));
        cv.setMaxBuybackWei(2 ether);
        vm.prank(pauserAddr);
        cv.buyback(2 ether, 1);
        assertEq(cv.taxInfo().buybackBudget, 1 ether);
    }

    function test_Buyback_UnbookedBnbIsNotSpendable() public {
        _tax(5 ether); // not cycled: no budget
        vm.prank(pauserAddr);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackTooLarge.selector, 1, 0));
        cv.buyback(1, 1);
    }

    function test_Buyback_Cooldown() public {
        _budget(1 ether);
        vm.startPrank(pauserAddr);
        uint256 t0 = block.timestamp;
        cv.buyback(0.1 ether, 1);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackCooldown.selector, t0 + BUYBACK_COOLDOWN));
        cv.buyback(0.1 ether, 1);
        vm.warp(t0 + BUYBACK_COOLDOWN - 1);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackCooldown.selector, t0 + BUYBACK_COOLDOWN));
        cv.buyback(0.1 ether, 1);
        vm.warp(t0 + BUYBACK_COOLDOWN);
        cv.buyback(0.1 ether, 1);
        vm.stopPrank();
        assertEq(cv.taxInfo().bnbSpentOnBuybacks, 0.2 ether);
        assertEq(pcs.calls(), 2);
    }

    function test_Buyback_MinCoinOutIsEnforcedByTheVaultToo() public {
        _budget(1 ether);
        pcs.setIgnoreMin(true); // a router that pays less than asked and does not revert
        pcs.setRate(500e18);
        vm.prank(pauserAddr);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.BuybackOutputLow.selector, 500e18, 500e18 + 1));
        cv.buyback(1 ether, 500e18 + 1);
        // Nothing was spent: the whole call reverted.
        assertEq(cv.taxInfo().buybackBudget, 1 ether);
        assertEq(cv.taxInfo().lastBuyback, 0);
    }

    function test_Buyback_RouterMinimumRevertsToo() public {
        _budget(1 ether);
        vm.prank(pauserAddr);
        vm.expectRevert("INSUFFICIENT_OUTPUT_AMOUNT");
        cv.buyback(1 ether, 1000e18 + 1);
    }

    function test_Buyback_RouterFailureRevertsWithoutSpending() public {
        _budget(1 ether);
        pcs.setFail(true);
        vm.prank(pauserAddr);
        vm.expectRevert("SWAP_FAILED");
        cv.buyback(1 ether, 1);
        assertEq(cv.taxInfo().buybackBudget, 1 ether);
        assertEq(address(cv).balance, 1 ether);
    }

    function test_Buyback_ZeroArgumentsRevert() public {
        _budget(1 ether);
        vm.startPrank(pauserAddr);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.buyback(0, 1);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.buyback(1 ether, 0);
        vm.stopPrank();
    }

    function test_Buyback_Access() public {
        _budget(1 ether);
        address[4] memory nope = [stranger, address(timelock), alice, keeper];
        for (uint256 i; i < nope.length; ++i) {
            vm.prank(nope[i]);
            vm.expectRevert(ICoinVault.NotAuthorized.selector);
            cv.buyback(0.1 ether, 1);
        }
        assertEq(cv.taxInfo().bnbSpentOnBuybacks, 0);
    }

    function test_Buyback_FollowsATreasuryPauserChange() public {
        _budget(1 ether);
        vm.prank(address(timelock));
        treasury.setPauser(alice);
        vm.prank(pauserAddr);
        vm.expectRevert(ICoinVault.NotAuthorized.selector);
        cv.buyback(0.1 ether, 1);
        vm.prank(alice);
        cv.buyback(0.1 ether, 1);
    }
}

/// @dev MORE's recipient that tries to call back into `sync()` while being paid.
contract ReenteringReceiver {
    address internal immutable _vault;
    uint256 public total;

    constructor(address v) {
        _vault = v;
    }

    receive() external payable {
        (bool ok,) = _vault.call(abi.encodeWithSignature("sync()"));
        require(ok, "reentry blocked");
        total += msg.value;
    }
}
