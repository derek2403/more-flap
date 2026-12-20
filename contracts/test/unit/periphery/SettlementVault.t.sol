// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoreFixture} from "../../utils/CoreFixture.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import "../../../src/core/MoreTypes.sol";
import {SettlementVault} from "../../../src/periphery/SettlementVault.sol";
import {ISettlementVault} from "../../../src/interfaces/ISettlementVault.sol";
import {ISettlementVaultViews} from "../../../src/periphery/interfaces/ISettlementVaultViews.sol";

/// @dev The one registry call the vault makes.
contract FakeRegistry {
    mapping(address => address) public poolOf;

    function add(address pool_) external {
        poolOf[pool_] = pool_;
    }
}

/// @dev The pool getters the vault reads. Tests call `onSettle` from this address.
contract FakePool {
    address public stock;
    address public reserveAsset;
    address public dollarToken;
    address public leverageToken;
    uint256 public reserveScale;

    constructor(address stock_, address reserveAsset_, uint256 scale_) {
        stock = stock_;
        reserveAsset = reserveAsset_;
        reserveScale = scale_;
        dollarToken = address(new MockERC20("sUSD", "sUSD", 18));
        leverageToken = address(new MockERC20("xSTOCK", "xS", 18));
    }

    function mintDollar(address to, uint256 amount) external {
        MockERC20(dollarToken).mint(to, amount);
    }

    function mintLeverage(address to, uint256 amount) external {
        MockERC20(leverageToken).mint(to, amount);
    }
}

/// @notice `SettlementVault` books, split and claims (SPEC-V2 §9.3 and §9.4), driven by fake pools so that the
///         reserve asset, 6-decimal reserves and shared stock can be exercised directly.
contract SettlementVaultTest is CoreFixture {
    SettlementVault internal sv;
    FakeRegistry internal reg;
    MockERC20 internal usdc;
    MockERC20 internal stk;

    function setUp() public override {
        super.setUp();
        reg = new FakeRegistry();
        sv = new SettlementVault(address(reg));
        usdc = new MockERC20("USDC", "USDC", 6);
        stk = new MockERC20("Stock", "STK", 18);
    }

    function _pool(address reserve, uint256 scale) internal returns (FakePool fp) {
        fp = new FakePool(address(stk), reserve, scale);
        reg.add(address(fp));
    }

    function _fundVault(FakePool, uint256 C, uint256 U) internal {
        stk.mint(address(sv), C);
        if (U != 0) usdc.mint(address(sv), U);
    }

    /// @dev Sends the collateral and reserve to the vault, then calls `onSettle` as the pool.
    function _settle(FakePool fp, uint256 C, uint256 U, uint256 S, uint256 X, uint256 price) internal {
        _fundVault(fp, C, U);
        address reserve = fp.reserveAsset();
        vm.prank(address(fp));
        sv.onSettle(address(stk), reserve, C, U, S, X, price);
    }

    function _hold(FakePool fp, address who, uint256 s, uint256 x) internal {
        if (s != 0) fp.mintDollar(who, s);
        if (x != 0) fp.mintLeverage(who, x);
        vm.startPrank(who);
        MockERC20(fp.dollarToken()).approve(address(sv), type(uint256).max);
        MockERC20(fp.leverageToken()).approve(address(sv), type(uint256).max);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- the split

    function test_backed_split_stock_only() public {
        FakePool fp = _pool(address(0), 1);
        _fundVault(fp, 100e18, 0);
        vm.expectEmit(true, true, false, true, address(sv));
        emit ISettlementVault.MarketSettled(address(fp), address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.prank(address(fp));
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);

        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertTrue(b.settled);
        assertEq(b.stock, address(stk));
        assertEq(b.reserveAsset, address(0));
        assertEq(b.dollarToken, fp.dollarToken());
        assertEq(b.leverageToken, fp.leverageToken());
        assertEq(b.reserveScale, 1);
        assertEq(b.price, 100e18);
        assertEq(b.collateral, 100e18);
        assertEq(b.reserve, 0);
        assertEq(b.dollarSupply, 5000e18);
        assertEq(b.leverageSupply, 1000e18);
        assertEq(b.dollarStock, 50e18);
        assertEq(b.dollarReserve, 0);
        assertEq(b.leverageStock, 50e18);
        assertEq(b.leverageReserve, 0);
        assertEq(b.dollarClaimed + b.leverageClaimed + b.dollarStockPaid + b.leverageStockPaid, 0);
        assertEq(sv.held(address(stk)), 100e18);
        (uint256 sl, uint256 rl) = sv.remaining(address(fp));
        assertEq(sl, 100e18);
        assertEq(rl, 0);
        assertEq(sv.registry(), address(reg));
    }

    function test_backed_split_rounds_the_dollar_side_up() public {
        FakePool fp = _pool(address(0), 1);
        // 100 dollars at $3 is 33.33.. stock: rounded up, so the dollar side is never short.
        _settle(fp, 1000e18, 0, 100e18, 10e18, 3e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 33_333_333_333_333_333_334);
        assertEq(b.leverageStock, 1000e18 - 33_333_333_333_333_333_334);
    }

    function test_backed_split_pays_the_reserve_asset_first() public {
        FakePool fp = _pool(address(usdc), 1e12);
        // 3,000 USDC and 100 stock at $100 against 5,000 dollars: all the reserve, then 20 stock.
        _settle(fp, 100e18, 3000e6, 5000e18, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.reserveScale, 1e12);
        assertEq(b.dollarReserve, 3000e6);
        assertEq(b.dollarStock, 20e18);
        assertEq(b.leverageReserve, 0);
        assertEq(b.leverageStock, 80e18);
        assertEq(sv.held(address(usdc)), 3000e6);
        assertEq(sv.held(address(stk)), 100e18);
    }

    function test_backed_split_when_the_reserve_covers_the_dollar_side() public {
        FakePool fp = _pool(address(usdc), 1e12);
        _settle(fp, 100e18, 8000e6, 5000e18, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarReserve, 5000e6);
        assertEq(b.dollarStock, 0, "no stock needed");
        assertEq(b.leverageReserve, 3000e6);
        assertEq(b.leverageStock, 100e18);
    }

    function test_backed_split_pays_a_sub_unit_remainder_in_reserve_when_there_is_no_stock() public {
        FakePool fp = _pool(address(usdc), 1e12);
        // S is 5,000 USDC and half a unit of USDC (5e11 wei of a dollar); 8,000 USDC and no stock: the half unit is
        // paid with one whole extra unit of USDC.
        _settle(fp, 0, 8000e6, 5000e18 + 5e11, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarReserve, 5000e6 + 1);
        assertEq(b.dollarStock, 0);
        assertEq(b.leverageReserve, 3000e6 - 1);
    }

    function test_exactly_backed_is_backed() public {
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 50e18, 0, 5000e18, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 50e18);
        assertEq(b.leverageStock, 0);
    }

    function test_underbacked_split_gives_the_dollar_side_everything() public {
        FakePool fp = _pool(address(usdc), 1e12);
        // 100 stock at $20 and 1,000 USDC are worth 3,000 against 5,000 dollars.
        _settle(fp, 100e18, 1000e6, 5000e18, 1000e18, 20e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 100e18);
        assertEq(b.dollarReserve, 1000e6);
        assertEq(b.leverageStock, 0);
        assertEq(b.leverageReserve, 0);
    }

    function test_one_wei_underbacked_is_underbacked() public {
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 50e18, 0, 5000e18 + 1, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 50e18);
        assertEq(b.leverageStock, 0);
    }

    function test_no_leverage_supply_gives_the_dollar_side_everything() public {
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 100e18, 0, 5000e18, 0, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 100e18);
        assertEq(b.leverageStock, 0);
    }

    function test_no_dollar_supply_gives_the_leverage_side_everything() public {
        FakePool fp = _pool(address(usdc), 1e12);
        _settle(fp, 100e18, 50e6, 0, 1000e18, 100e18);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarStock, 0);
        assertEq(b.dollarReserve, 0);
        assertEq(b.leverageStock, 100e18);
        assertEq(b.leverageReserve, 50e6);
    }

    // ---------------------------------------------------------------- onSettle guards

    function test_onSettle_only_from_a_registry_pool() public {
        FakePool fp = new FakePool(address(stk), address(0), 1); // not added to the registry
        stk.mint(address(sv), 100e18);
        vm.prank(address(fp));
        vm.expectRevert(ISettlementVaultViews.NotRegistryPool.selector);
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);

        vm.prank(alice);
        vm.expectRevert(ISettlementVaultViews.NotRegistryPool.selector);
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);
    }

    function test_onSettle_rejects_a_contract_the_registry_maps_to_another_pool() public {
        // The registry also resolves a market's other contracts to the pool; only the pool itself may call.
        FakePool fp = _pool(address(0), 1);
        address stabilityPool = address(0x5EED);
        vm.mockCall(address(reg), abi.encodeWithSignature("poolOf(address)", stabilityPool), abi.encode(address(fp)));
        vm.prank(stabilityPool);
        vm.expectRevert(ISettlementVaultViews.NotRegistryPool.selector);
        sv.onSettle(address(stk), address(0), 0, 0, 1, 1, 1e18);
    }

    function test_onSettle_only_once() public {
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        stk.mint(address(sv), 100e18);
        vm.prank(address(fp));
        vm.expectRevert(ISettlementVaultViews.AlreadySettled.selector);
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);
        assertEq(sv.held(address(stk)), 100e18, "books unchanged");
    }

    function test_onSettle_checks_price_and_assets() public {
        FakePool fp = _pool(address(usdc), 1e12);
        stk.mint(address(sv), 100e18);
        vm.startPrank(address(fp));
        vm.expectRevert(ISettlementVaultViews.BadPrice.selector);
        sv.onSettle(address(stk), address(usdc), 100e18, 0, 5000e18, 1000e18, 0);
        vm.expectRevert(ISettlementVaultViews.BadAsset.selector);
        sv.onSettle(address(usdc), address(usdc), 100e18, 0, 5000e18, 1000e18, 1e18);
        vm.expectRevert(ISettlementVaultViews.BadAsset.selector);
        sv.onSettle(address(stk), address(stk), 100e18, 0, 5000e18, 1000e18, 1e18);
        vm.stopPrank();

        FakePool noReserve = _pool(address(0), 1);
        vm.prank(address(noReserve));
        vm.expectRevert(ISettlementVaultViews.BadAsset.selector);
        sv.onSettle(address(stk), address(0), 100e18, 1, 5000e18, 1000e18, 1e18);
    }

    function test_onSettle_checks_that_the_assets_arrived() public {
        FakePool fp = _pool(address(usdc), 1e12);
        vm.prank(address(fp));
        vm.expectRevert(abi.encodeWithSelector(ISettlementVaultViews.ShortArrival.selector, address(stk), 100e18, 0));
        sv.onSettle(address(stk), address(usdc), 100e18, 0, 5000e18, 1000e18, 100e18);

        stk.mint(address(sv), 100e18);
        usdc.mint(address(sv), 999e6);
        vm.prank(address(fp));
        vm.expectRevert(
            abi.encodeWithSelector(ISettlementVaultViews.ShortArrival.selector, address(usdc), 1000e6, 999e6)
        );
        sv.onSettle(address(stk), address(usdc), 100e18, 1000e6, 5000e18, 1000e18, 100e18);
        assertFalse(sv.settlementOf(address(fp)).settled);
        assertEq(sv.held(address(stk)), 0);
    }

    function test_donations_are_not_part_of_a_book() public {
        stk.mint(address(sv), 7e18); // sent in ahead of any settlement
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        assertEq(sv.held(address(stk)), 100e18);
        assertEq(stk.balanceOf(address(sv)), 107e18);
        (uint256 sl,) = sv.remaining(address(fp));
        assertEq(sl, 100e18);
    }

    function test_unsettled_pool_reads() public {
        FakePool fp = _pool(address(0), 1);
        assertFalse(sv.settlementOf(address(fp)).settled);
        vm.expectRevert(ISettlementVaultViews.NotSettled.selector);
        sv.claim(address(fp), 1, 0);
        vm.expectRevert(ISettlementVaultViews.NotSettled.selector);
        sv.quoteClaim(address(fp), 1, 0);
    }

    // ---------------------------------------------------------------- claims

    function test_claim_pays_pro_rata_and_keeps_the_tokens() public {
        FakePool fp = _pool(address(usdc), 1e12);
        _hold(fp, alice, 1000e18, 200e18);
        _hold(fp, bob, 4000e18, 800e18);
        _settle(fp, 100e18, 3000e6, 5000e18, 1000e18, 100e18);
        // dollar side: 3,000 USDC + 20 stock; leverage side: 80 stock.

        (uint256 qStock, uint256 qReserve) = sv.quoteClaim(address(fp), 1000e18, 200e18);
        assertEq(qStock, 4e18 + 16e18);
        assertEq(qReserve, 600e6);

        vm.expectEmit(true, true, false, true, address(sv));
        emit ISettlementVaultViews.Claimed(address(fp), alice, 1000e18, 200e18, 20e18, 600e6);
        vm.prank(alice);
        (uint256 stockOut, uint256 reserveOut) = sv.claim(address(fp), 1000e18, 200e18);
        assertEq(stockOut, 20e18);
        assertEq(reserveOut, 600e6);
        assertEq(stk.balanceOf(alice), 20e18);
        assertEq(usdc.balanceOf(alice), 600e6);
        assertEq(MockERC20(fp.dollarToken()).balanceOf(alice), 0);
        assertEq(MockERC20(fp.leverageToken()).balanceOf(alice), 0);
        assertEq(MockERC20(fp.dollarToken()).balanceOf(address(sv)), 1000e18, "sUSD stays locked");
        assertEq(MockERC20(fp.leverageToken()).balanceOf(address(sv)), 200e18, "xSTOCK stays locked");
        assertEq(sv.held(address(stk)), 80e18);
        assertEq(sv.held(address(usdc)), 2400e6);

        vm.prank(bob);
        (stockOut, reserveOut) = sv.claim(address(fp), 4000e18, 800e18);
        assertEq(stockOut, 80e18);
        assertEq(reserveOut, 2400e6);
        (uint256 sl, uint256 rl) = sv.remaining(address(fp));
        assertEq(sl, 0);
        assertEq(rl, 0);
        assertEq(stk.balanceOf(address(sv)), 0);
        assertEq(usdc.balanceOf(address(sv)), 0);
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(fp));
        assertEq(b.dollarClaimed, 5000e18);
        assertEq(b.leverageClaimed, 1000e18);
    }

    function test_claim_one_side_only() public {
        FakePool fp = _pool(address(0), 1);
        _hold(fp, alice, 5000e18, 0);
        _hold(fp, bob, 0, 1000e18);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.prank(alice);
        (uint256 s,) = sv.claim(address(fp), 5000e18, 0);
        assertEq(s, 50e18);
        vm.prank(bob);
        (s,) = sv.claim(address(fp), 0, 1000e18);
        assertEq(s, 50e18);
    }

    function test_claim_in_pieces_in_any_order() public {
        FakePool fp = _pool(address(0), 1);
        _hold(fp, alice, 5000e18, 1000e18);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.startPrank(alice);
        (uint256 a,) = sv.claim(address(fp), 0, 400e18);
        (uint256 b,) = sv.claim(address(fp), 5000e18, 0);
        (uint256 c,) = sv.claim(address(fp), 0, 600e18);
        vm.stopPrank();
        assertEq(a, 20e18);
        assertEq(b, 50e18);
        assertEq(c, 30e18);
    }

    function test_claim_of_zero_reverts() public {
        FakePool fp = _pool(address(0), 1);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.expectRevert(ISettlementVaultViews.ZeroClaim.selector);
        sv.claim(address(fp), 0, 0);
        // A quote of zero is just zero.
        (uint256 s, uint256 r) = sv.quoteClaim(address(fp), 0, 0);
        assertEq(s + r, 0);
    }

    function test_claim_cannot_exceed_the_supply() public {
        FakePool fp = _pool(address(0), 1);
        _hold(fp, alice, 6000e18, 2000e18);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.startPrank(alice);
        vm.expectRevert(ISettlementVaultViews.ClaimExceedsSupply.selector);
        sv.claim(address(fp), 5000e18 + 1, 0);
        vm.expectRevert(ISettlementVaultViews.ClaimExceedsSupply.selector);
        sv.claim(address(fp), 0, 1000e18 + 1);
        vm.expectRevert(ISettlementVaultViews.ClaimExceedsSupply.selector);
        sv.quoteClaim(address(fp), 5000e18 + 1, 0);
        sv.claim(address(fp), 5000e18, 0);
        vm.expectRevert(ISettlementVaultViews.ClaimExceedsSupply.selector);
        sv.claim(address(fp), 1, 0);
        vm.stopPrank();
    }

    function test_claim_needs_the_tokens_and_the_approval() public {
        FakePool fp = _pool(address(0), 1);
        _hold(fp, alice, 100e18, 0);
        _settle(fp, 100e18, 0, 5000e18, 1000e18, 100e18);
        vm.prank(bob);
        vm.expectRevert();
        sv.claim(address(fp), 100e18, 0);

        address carolAcct = carol;
        fp.mintDollar(carolAcct, 100e18); // no approval
        vm.prank(carolAcct);
        vm.expectRevert();
        sv.claim(address(fp), 100e18, 0);
        assertEq(sv.held(address(stk)), 100e18);
    }

    function test_claim_rounds_down_so_dust_stays() public {
        FakePool fp = _pool(address(0), 1);
        _hold(fp, alice, 1, 0);
        _hold(fp, bob, 0, 1);
        _settle(fp, 10, 0, 3, 3, 1e18);
        // S = 3 dollars owed 3 stock at $1; leverage side 7 stock for 3 x. One unit of each is worth 1 and 7/3 = 2.
        vm.prank(alice);
        (uint256 s,) = sv.claim(address(fp), 1, 0);
        assertEq(s, 1);
        vm.prank(bob);
        (s,) = sv.claim(address(fp), 0, 1);
        assertEq(s, 2);
        (uint256 sl,) = sv.remaining(address(fp));
        assertEq(sl, 7, "everything not yet claimed stays for the rest of the supply");
    }

    function test_claim_works_after_other_markets_empty_their_books() public {
        FakePool a = _pool(address(0), 1);
        FakePool b = _pool(address(0), 1);
        _hold(a, alice, 5000e18, 1000e18);
        _hold(b, bob, 500e18, 100e18);
        _settle(a, 100e18, 0, 5000e18, 1000e18, 100e18);
        _settle(b, 60e18, 0, 500e18, 100e18, 10e18);
        vm.prank(alice);
        sv.claim(address(a), 5000e18, 1000e18);
        assertEq(stk.balanceOf(address(sv)), 60e18);
        vm.prank(bob);
        (uint256 s,) = sv.claim(address(b), 500e18, 100e18);
        assertEq(s, 60e18);
        assertEq(stk.balanceOf(address(sv)), 0);
    }

    // ---------------------------------------------------------------- two markets, one stock

    function test_two_markets_sharing_a_stock_keep_separate_books() public {
        FakePool a = _pool(address(0), 1);
        FakePool b = _pool(address(0), 1);
        _hold(a, alice, 5000e18, 1000e18);
        _hold(b, bob, 1200e18, 300e18);

        _settle(a, 100e18, 0, 5000e18, 1000e18, 100e18); // dollar 50, leverage 50
        _settle(b, 60e18, 0, 1200e18, 300e18, 40e18); // 1,200 dollars at $40 = 30 stock; leverage 30
        assertEq(sv.held(address(stk)), 160e18);
        assertEq(stk.balanceOf(address(sv)), 160e18);
        assertEq(sv.settlementOf(address(a)).dollarStock, 50e18);
        assertEq(sv.settlementOf(address(b)).dollarStock, 30e18);

        // Market A is claimed in full; market B is untouched.
        vm.prank(alice);
        (uint256 s,) = sv.claim(address(a), 5000e18, 1000e18);
        assertEq(s, 100e18);
        (uint256 bl,) = sv.remaining(address(b));
        (uint256 al,) = sv.remaining(address(a));
        assertEq(al, 0);
        assertEq(bl, 60e18);
        assertEq(sv.held(address(stk)), 60e18);
        assertEq(stk.balanceOf(address(sv)), 60e18);

        vm.prank(bob);
        (s,) = sv.claim(address(b), 600e18, 0);
        assertEq(s, 15e18);
        (bl,) = sv.remaining(address(b));
        assertEq(bl, 45e18);
        // Holders of A cannot claim from B with A's tokens, and a claim past A's supply fails.
        vm.prank(alice);
        vm.expectRevert(ISettlementVaultViews.ClaimExceedsSupply.selector);
        sv.claim(address(a), 1, 0);
    }

    function test_a_second_market_cannot_borrow_the_first_markets_stock() public {
        FakePool a = _pool(address(0), 1);
        FakePool b = _pool(address(0), 1);
        _settle(a, 100e18, 0, 5000e18, 1000e18, 100e18);
        // Market B claims to have sent 100 stock but sent nothing: the vault's balance is all A's.
        vm.prank(address(b));
        vm.expectRevert(abi.encodeWithSelector(ISettlementVaultViews.ShortArrival.selector, address(stk), 100e18, 0));
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);
        // Half of it arrived: still short, by the arrival not the balance.
        stk.mint(address(sv), 40e18);
        vm.prank(address(b));
        vm.expectRevert(
            abi.encodeWithSelector(ISettlementVaultViews.ShortArrival.selector, address(stk), 100e18, 40e18)
        );
        sv.onSettle(address(stk), address(0), 100e18, 0, 5000e18, 1000e18, 100e18);
        assertEq(sv.held(address(stk)), 100e18);
    }

    // ---------------------------------------------------------------- conservation (fuzz)

    struct Run {
        FakePool fp;
        uint256 C;
        uint256 U;
        uint256 S;
        uint256 X;
        uint256 price;
        uint256 scale;
        uint256 n;
        uint256 stockPaid;
        uint256 reservePaid;
        uint256 dollarStockPaid;
        uint256 dollarReservePaid;
    }

    /// @dev Splits `total` over `n` holders with weights derived from `seed` (the last holder takes the remainder).
    function _shares(uint256 total, uint256 n, bytes32 seed) internal pure returns (uint256[] memory out) {
        out = new uint256[](n);
        uint256[] memory w = new uint256[](n);
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            w[i] = uint256(keccak256(abi.encode(seed, i))) % 1e6 + 1;
            sum += w[i];
        }
        uint256 given;
        for (uint256 i; i + 1 < n; ++i) {
            out[i] = total * w[i] / sum;
            given += out[i];
        }
        out[n - 1] = total - given;
    }

    function testFuzz_everything_claimed_plus_what_is_left_equals_what_arrived(
        uint96 C_,
        uint96 U_,
        uint96 S_,
        uint96 X_,
        uint64 price_,
        bool sixDecimals,
        uint8 n_,
        bytes32 seed
    ) public {
        vm.assume(S_ != 0 || X_ != 0); // with no tokens outstanding nobody can claim
        Run memory r;
        r.n = bound(n_, 1, 8);
        r.scale = sixDecimals ? 1e12 : 1;
        r.C = C_;
        r.U = sixDecimals ? uint256(U_) / 1e6 : U_;
        r.S = S_;
        r.X = X_;
        r.price = bound(price_, 1e12, 1e24);
        address reserve = sixDecimals ? address(usdc) : address(usd);
        r.fp = new FakePool(address(stk), reserve, r.scale);
        reg.add(address(r.fp));

        uint256[] memory sh = _shares(r.S, r.n, seed);
        uint256[] memory xh = _shares(r.X, r.n, keccak256(abi.encode(seed)));
        for (uint256 i; i < r.n; ++i) {
            _hold(r.fp, address(uint160(0x1000 + i)), sh[i], xh[i]);
        }
        stk.mint(address(sv), r.C);
        MockERC20(reserve).mint(address(sv), r.U);
        vm.prank(address(r.fp));
        sv.onSettle(address(stk), reserve, r.C, r.U, r.S, r.X, r.price);

        ISettlementVaultViews.Settlement memory b = sv.settlementOf(address(r.fp));
        // The split itself accounts for every unit.
        assertEq(b.dollarStock + b.leverageStock, r.C, "stock split");
        assertEq(b.dollarReserve + b.leverageReserve, r.U, "reserve split");
        bool backed = r.C * r.price / 1e18 + r.U * r.scale >= r.S;
        if (!backed || r.X == 0) {
            assertEq(b.leverageStock + b.leverageReserve, 0, "no leverage share");
        } else {
            // The dollar side is owed at least S dollars.
            assertGe(b.dollarStock * r.price / 1e18 + b.dollarReserve * r.scale + 1, r.S, "dollar side made whole");
        }

        for (uint256 i; i < r.n; ++i) {
            if (sh[i] == 0 && xh[i] == 0) continue;
            address h = address(uint160(0x1000 + i));
            (uint256 qs, uint256 qr) = sv.quoteClaim(address(r.fp), sh[i], xh[i]);
            vm.prank(h);
            (uint256 so, uint256 ro) = sv.claim(address(r.fp), sh[i], xh[i]);
            assertEq(so, qs, "quote stock");
            assertEq(ro, qr, "quote reserve");
            assertEq(stk.balanceOf(h), so);
            assertEq(MockERC20(reserve).balanceOf(h), ro);
            r.stockPaid += so;
            r.reservePaid += ro;
        }

        (uint256 sl, uint256 rl) = sv.remaining(address(r.fp));
        assertEq(r.stockPaid + sl, r.C, "stock conservation");
        assertEq(r.reservePaid + rl, r.U, "reserve conservation");
        assertEq(stk.balanceOf(address(sv)), sl, "vault stock");
        assertEq(MockERC20(reserve).balanceOf(address(sv)), rl, "vault reserve");
        assertEq(sv.held(address(stk)), sl);
        assertEq(sv.held(reserve), rl);
        // Rounding down leaves less than one unit per holder and side.
        assertLe(sl, 2 * r.n, "stock dust");
        assertLe(rl, 2 * r.n, "reserve dust");
        // Every sUSD and xSTOCK went in and stayed.
        assertEq(MockERC20(r.fp.dollarToken()).balanceOf(address(sv)), r.S);
        assertEq(MockERC20(r.fp.leverageToken()).balanceOf(address(sv)), r.X);
    }

    function testFuzz_splitting_a_claim_never_pays_more_than_the_whole(
        uint96 C_,
        uint96 S_,
        uint96 X_,
        uint64 price_,
        uint96 s1,
        uint96 x1
    ) public {
        uint256 C = C_;
        uint256 S = bound(S_, 1, type(uint96).max);
        uint256 X = bound(X_, 1, type(uint96).max);
        FakePool fp = _pool(address(0), 1);
        uint256 price = bound(price_, 1e12, 1e24);
        _hold(fp, alice, S, X);
        _hold(fp, bob, S, X); // bob's tokens are minted too, only supply bookkeeping matters
        _settle(fp, C, 0, S, X, price);

        // Reference: what the whole supply of this market pays for the full claim.
        (uint256 whole,) = sv.quoteClaim(address(fp), S, X);
        uint256 a = bound(s1, 0, S);
        uint256 x = bound(x1, 0, X);
        if (a == 0 && x == 0) return;
        vm.startPrank(alice);
        (uint256 first,) = sv.claim(address(fp), a, x);
        uint256 second;
        if (S - a != 0 || X - x != 0) (second,) = sv.claim(address(fp), S - a, X - x);
        vm.stopPrank();
        assertLe(first + second, whole, "pieces do not pay more than the whole");
        assertLe(whole, C);
    }
}
