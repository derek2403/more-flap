// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibString} from "solady/utils/LibString.sol";
import {VaultBase} from "./VaultBase.t.sol";
import {FounderVesting} from "../../../src/coin/FounderVesting.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";

/// @notice Review fixes R9 (the vault discloses the founder grants and compensation) and R1 (open fundBuyback).
contract VaultFounderDisclosureTest is VaultBase {
    function _has(string memory d, string memory part) internal pure {
        assertTrue(LibString.contains(d, part), part);
    }

    function test_R9_descriptionBeforeLaunchNamesTheGrants() public view {
        string memory d = cv.description();
        _has(d, "Founder grants: 10% of the supply, 5% each to founder A (");
        _has(d, LibString.toHexString(address(0xF001)));
        _has(d, LibString.toHexString(address(0xF002)));
        _has(d, "a vesting contract created at launch");
        _has(d, "nothing before day 365, a quarter at day 365, then monthly, all of it by day 1,460");
        _has(d, "time-limited compensation from MORE's share of market fees");
        _has(d, "at most 5% each of the eligible platform fee");
        _has(d, "for at most 90 days at a time");
        _has(d, "anyone through fundBuyback");
        _has(cv.vaultUISchema().description, "10% of the supply is granted to the two founders (5% each)");
    }

    /// @dev The disclosed numbers match the code: 5% of supply each, a quarter at day 365, all at day 1,460.
    function test_R9_disclosedNumbersMatchTheCode() public {
        _intake();
        FounderVesting v = cv.vesting();
        string memory d = cv.description();
        _has(d, string.concat("the vesting contract ", LibString.toHexString(address(v))));
        // Supply = the pool's tokens (equal to the presale) + presale + gross reserve.
        uint256 supply = PRESALE + PRESALE + GROSS;
        assertEq(v.grant(), supply / 20, "5% each");
        assertEq(mcoin.balanceOf(address(v)), 2 * (supply / 20), "10% in all");
        vm.warp(v.start() + 365 days - 1);
        assertEq(v.vested(), 0);
        vm.warp(v.start() + 365 days);
        assertEq(v.vested(), v.grant() / 4);
        vm.warp(v.start() + 1460 days - 1);
        assertLt(v.vested(), v.grant());
        vm.warp(v.start() + 1460 days);
        assertEq(v.vested(), v.grant());
    }

    function test_R1_fundBuybackIsOpen() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        cv.fundBuyback{value: 1 ether}();
        assertEq(cv.marketBudget(), 1 ether);
        assertEq(cv.unbookedBnb(), 0);
        vm.prank(stranger);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.fundBuyback();
    }
}
