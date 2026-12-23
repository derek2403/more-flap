// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ICoinLauncher} from "../../src/coin/interfaces/ICoinLauncher.sol";
import {FounderVesting} from "../../src/coin/FounderVesting.sol";
import {RevenueDistributor} from "../../src/revenue/RevenueDistributor.sol";
import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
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
import {IPortal} from "../../src/flap/IPortal.sol";
import {CloneAddress} from "../../src/coin/CloneAddress.sol";
import {CoinLauncher} from "../../src/coin/CoinLauncher.sol";
import {CoinLauncherFactory} from "../../src/coin/CoinLauncherFactory.sol";
import {CoinVault} from "../../src/coin/CoinVault.sol";
import {CoinVaultFactory} from "../../src/coin/CoinVaultFactory.sol";
import {CoinConfig, LauncherState, RewardInfo, TaxInfo} from "../../src/coin/CoinTypes.sol";
import {IPortalReads, LaunchAllocationView} from "../../src/coin/interfaces/IPortalReads.sol";
import {IFlapTaxToken} from "../../src/coin/interfaces/IFlapTaxToken.sol";
import {ITaxProcessor} from "../../src/coin/interfaces/ITaxProcessor.sol";
import {MoreGateway} from "../../src/periphery/MoreGateway.sol";
import {MarketFactory} from "../../src/periphery/MarketFactory.sol";
import {SettlementVault} from "../../src/periphery/SettlementVault.sol";
import {IMarketFactory} from "../../src/periphery/interfaces/IMarketFactory.sol";
import {ISettlementVaultViews} from "../../src/periphery/interfaces/ISettlementVaultViews.sol";
import {ICoinLauncherFactory} from "../../src/coin/interfaces/ICoinLauncherFactory.sol";
import {ILeveragePool} from "../../src/interfaces/ILeveragePool.sol";
import {IMarketRegistry} from "../../src/interfaces/IMarketRegistry.sol";

interface IProxyAdminLike {
    function owner() external view returns (address);
}

interface IV2RouterLike {
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

/// @notice Chain-97 snapshot only. No broadcast. Tests locally simulate admin approval except the
/// gate check, which restores the original snapshot. Mock price, funded users and time are simulated.
contract DeployedSale97Test is Test {
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant PROXY_ADMIN = 0x0000Ed588dfc01749C20bA69b5f8c77d706E0000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant WBNB = 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd;
    address internal constant V2_ROUTER = 0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3;
    string internal constant DEFAULT_RPC = "https://bsc-testnet-rpc.publicnode.com";
    uint256 internal constant CHAIN_ID = 97;
    uint16 internal constant MULTIPLIER_BPS = 1000;
    uint16 internal constant MULTIPLIER_ONE = 10_000;
    uint256 internal constant STAKE = 1_000_000e18;

    uint256 internal constant SUPPLY = 1_000_000_000e18;
    uint256 internal constant RESERVE = 700_000_000e18;
    uint256 internal constant LOTS = 1250;
    uint256 internal constant LOT_PRICE = 0.01 ether;
    uint256 internal constant TOKENS_PER_LOT = 80_000e18;
    uint256 internal constant REWARD_DURATION = 4 * 365 days;
    uint256 internal constant P0 = 130e18;
    uint256 internal constant NAV0 = 10e18;
    uint256 internal constant CAP = 1_000_000e18;

    address internal multisig = makeAddr("multisig");
    address internal feeTo = makeAddr("feeTo");
    address internal launchCreator = makeAddr("launchCreator");
    address internal buyerA = makeAddr("buyerA");
    address internal buyerB = makeAddr("buyerB");
    address internal trader = makeAddr("trader");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    address internal admin;
    uint256 internal saltNonce;

    TimelockController internal timelock;
    Treasury internal treasury;
    RiskConfig internal risk;
    MarketRegistry internal registry;
    MockBStock internal stock;
    MockFeed internal feed;
    CoinLauncherFactory internal launcherFactory;
    CoinVaultFactory internal vaultFactory;
    CoinLauncher internal launcher;
    CoinVault internal coinVault;
    address internal coin;
    MoreGateway internal gateway;
    MarketFactory internal factory;
    SettlementVault internal sv;

    function setUp() public {
        if (vm.envOr("SKIP_FORK", false)) vm.skip(true);
        vm.createSelectFork(vm.envOr("BSC_TESTNET_RPC_URL", DEFAULT_RPC), 150_076_073);
        assertEq(block.chainid, 97);
        emit log_named_uint("fork block", block.number);
        admin = IProxyAdminLike(PROXY_ADMIN).owner();
        timelock = TimelockController(payable(address(bytes20(hex"84d508ece4b5a64ccb9abd117a3545a09ed1ca71"))));
        treasury = Treasury(address(bytes20(hex"92b27e8b3c14e678c39b965dfd8be387d2f6b51b")));
        risk = RiskConfig(address(bytes20(hex"d6a9597139d70570cae85e45413c3ce784a3c767")));
        registry = MarketRegistry(address(bytes20(hex"c253d3206d587692a8e4a48b24e8424d9e5a6907")));
        stock = MockBStock(address(bytes20(hex"a6790371a1fa8dcfc12af74fbbc8b74dd878dd33")));
        feed = MockFeed(address(bytes20(hex"3e4e8dfb7284c1494370df3a6dbe143bc297a6b5")));
        gateway = newGateway();
        sv = SettlementVault(address(bytes20(hex"6f8bee4683ff86576b0c1f81f884468f561b8615")));
        launcherFactory = CoinLauncherFactory(address(bytes20(hex"3c0afd1549a023cececa58baa30816907aa558f7")));
        vaultFactory = CoinVaultFactory(address(bytes20(hex"c091cca65f6d7eb842b1610167693f1027f6fe1d")));
        launchCreator = launcherFactory.creator();
        multisig = treasury.pauser();
        feeTo = treasury.feeRecipient();
        assertEq(launcherFactory.launcher(), address(0));
        assertEq(launcherFactory.vaultFactory(), address(vaultFactory));
        assertEq(vaultFactory.launcherFactory(), address(launcherFactory));
        assertEq(timelock.getMinDelay(), 1 days);
        (bool enabled,) = IPortal(PORTAL).launcherFactoryMultiplier(address(launcherFactory));
        assertFalse(enabled);
        uint256 snap = vm.snapshotState();
        original = snap;
        _setMultiplier(MULTIPLIER_ONE);
    }
    uint256 original;

    function newGateway() internal pure returns (MoreGateway) {
        return MoreGateway(address(bytes20(hex"754c910805fd7a59900ea91739ec2743644242a7")));
    }

    function test_currentGate() public {
        assertTrue(vm.revertToState(original));
        CoinConfig memory cfg = _config(LOTS, LOT_PRICE);
        (uint256 required, bool passes) = launcherFactory.floorFor(cfg);
        emit log_named_uint("required BNB wei", required);
        assertTrue(passes);
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(launchCreator, fee);
        vm.expectRevert(ICoinLauncherFactory.FactoryNotEnabled.selector);
        vm.prank(launchCreator);
        IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(cfg));
        assertEq(launcherFactory.launcher(), address(0));
    }

    function _saleOnly() internal {
        CoinConfig memory cfg = _config(LOTS, LOT_PRICE);
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(launchCreator, fee);
        vm.prank(launchCreator);
        launcher =
            CoinLauncher(payable(IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(cfg))));
    }

    function test_partialSaleRefund() public {
        _saleOnly();
        vm.expectRevert(ICoinLauncher.ZeroLots.selector);
        launcher.buyLots(0);
        vm.expectPartialRevert(ICoinLauncher.BadValue.selector);
        launcher.buyLot();
        _buyLots(buyerA, 800);
        _buyLots(buyerB, 449);
        vm.expectPartialRevert(ICoinLauncher.NoLotsLeft.selector);
        launcher.buyLots(2);
        vm.expectRevert(ICoinLauncher.NotSoldOut.selector);
        launcher.launch();
        vm.warp(launcher.deadline());
        launcher.fail();
        vm.prank(buyerA);
        launcher.refund();
        vm.prank(buyerB);
        launcher.refund();
        assertEq(buyerA.balance, 8 ether);
        assertEq(buyerB.balance, 4.49 ether);
        assertEq(address(launcher).balance, 0);
        vm.expectRevert(ICoinLauncher.NothingToRefund.selector);
        vm.prank(buyerA);
        launcher.refund();
    }

    function test_cancelRefund() public {
        _saleOnly();
        _buyLots(buyerA, 1);
        vm.expectRevert(ICoinLauncher.NotAuthorized.selector);
        vm.prank(buyerA);
        launcher.cancel();
        vm.prank(launchCreator);
        launcher.cancel();
        vm.prank(buyerA);
        launcher.refund();
        assertEq(buyerA.balance, LOT_PRICE);
    }

    function test_expiredSoldOutRefund() public {
        _saleOnly();
        _buyLots(buyerA, 1250);
        vm.expectRevert(ICoinLauncher.GracePending.selector);
        launcher.fail();
        vm.warp(launcher.deadline() + 3 days);
        vm.expectRevert(ICoinLauncher.LaunchWindowOver.selector);
        launcher.launch();
        launcher.fail();
        vm.prank(buyerA);
        launcher.refund();
        assertEq(buyerA.balance, 12.5 ether);
    }

    function test_vesting() public {
        _runSaleAndLaunch();
        FounderVesting v = coinVault.vesting();
        assertEq(v.grant(), 50_000_000 ether);
        assertEq(v.beneficiary(0), coinVault.founderA());
        assertEq(v.beneficiary(1), coinVault.founderB());
        vm.expectRevert(FounderVesting.NothingDue.selector);
        v.release(0);
        vm.warp(v.start() + 365 days);
        assertEq(v.release(0), 12_500_000 ether);
        assertEq(v.release(1), 12_500_000 ether);
        vm.warp(v.start() + 1460 days);
        assertEq(v.release(0), 37_500_000 ether);
        assertEq(v.release(1), 37_500_000 ether);
        assertEq(IERC20(coin).balanceOf(address(v)), 0);
    }
    // ------------------------------------------------------------------
    // Scenarios
    // ------------------------------------------------------------------

    function test_fork_saleLaunchAndClaim() public {
        _runSaleAndLaunch();
        assertEq(uint8(launcher.state()), uint8(LauncherState.Launched));
        assertEq(coin, launcher.expectedToken(), "token = predicted");
        assertEq(uint160(coin) & 0xffff, 0x7777, "vanity address");
        assertEq(IFlapTaxToken(coin).taxExpirationTime(), block.timestamp + type(uint32).max, "permanent tax");

        (address v, address vf) = IPortal(PORTAL).getLaunchVault(coin);
        assertEq(v, address(coinVault), "vault recorded by the Portal");
        assertEq(vf, address(vaultFactory), "vault factory recorded");
        assertEq(v, vaultFactory.vaultOf(coin));

        LaunchAllocationView memory al = IPortalReads(PORTAL).getLaunchAllocation(coin);
        assertEq(al.totalSupply, SUPPLY, "alloc supply");
        assertEq(al.poolToken, 100_000_000e18, "alloc pool tokens");
        assertEq(al.poolQuote, LOTS * LOT_PRICE, "pool quote is the whole raise");

        assertEq(IERC20(coin).totalSupply(), SUPPLY);
        assertEq(IERC20(coin).balanceOf(address(coinVault)), RESERVE, "vault reserve");
        assertEq(address(launcher).balance, 0, "launcher holds no BNB");

        vm.prank(buyerA);
        launcher.claim();
        launcher.claimFor(buyerB);
        assertEq(IERC20(coin).balanceOf(buyerA), 800 * TOKENS_PER_LOT, "buyer A coin");
        assertEq(IERC20(coin).balanceOf(buyerB), 450 * TOKENS_PER_LOT, "buyer B coin");
        assertEq(IERC20(coin).balanceOf(address(launcher)), 0, "launcher coin");
        vm.expectRevert();
        vm.prank(buyerA);
        launcher.claim();
    }

    function test_fork_marketBuybackRetiresWithoutChangingSupply() public {
        _runSaleAndLaunch();
        address source = makeAddr("marketRevenue");
        vm.mockCall(source, abi.encodeWithSignature("treasury()"), abi.encode(address(treasury)));
        vm.prank(address(timelock));
        treasury.setRevenueDistributor(source);
        vm.deal(source, 0.1 ether);
        vm.prank(source);
        coinVault.fundBuyback{value: 0.1 ether}();
        uint256 before = IERC20(coin).balanceOf(address(0xdead));
        vm.prank(multisig);
        uint256 bought = coinVault.buybackMarket(0.1 ether, 1);
        assertEq(IERC20(coin).balanceOf(address(0xdead)) - before, bought);
        assertEq(IERC20(coin).totalSupply(), SUPPLY);
        assertEq(coinVault.reserve(), RESERVE);
        assertEq(coinVault.marketBudget(), 0);
    }

    function test_fork_taxCycleAndBuyback() public {
        _runSaleAndLaunch();
        address processor = IFlapTaxToken(coin).taxProcessor();
        assertTrue(processor != address(0), "tax processor");

        // Trade the coin on the live V2 pool: buys and sells both pay the 3% tax.
        vm.deal(trader, 50 ether);
        vm.startPrank(trader);
        _buy(10 ether);
        uint256 held = IERC20(coin).balanceOf(trader);
        assertGt(held, 0, "bought");
        _sell(held / 2);
        _buy(5 ether);
        vm.stopPrank();

        ITaxProcessor(processor).dispatch();
        // Flap pays the vault with a call; whatever arrived is booked by sync/cycle.
        uint256 feeBefore = feeTo.balance;
        coinVault.cycle();
        TaxInfo memory t = coinVault.taxInfo();
        assertGt(t.bnbReceived, 0, "tax BNB reached the vault");
        assertEq(t.sentToMore + t.buybackBudget + t.parked, t.bnbReceived, "every booked wei is assigned");
        assertEq(feeTo.balance - feeBefore, t.sentToMore, "MORE got its share of the vault's tax");

        // Buyback by the pauser: the coin bought joins the reserve.
        uint256 spend = t.buybackBudget < t.maxBuybackWei ? t.buybackBudget : t.maxBuybackWei;
        assertGt(spend, 0, "budget");
        uint256 reserveBefore = coinVault.rewardInfo().reserve;
        vm.prank(multisig);
        uint256 out = coinVault.buyback(spend, 1);
        assertGt(out, 0, "coin bought");
        assertEq(coinVault.rewardInfo().reserve, reserveBefore + out, "bought coin joined the reserve");
        TaxInfo memory t2 = coinVault.taxInfo();
        assertEq(t2.bnbSpentOnBuybacks, spend);
        assertEq(t2.coinBought, out);
        assertEq(t2.buybackBudget, t.buybackBudget - spend);
    }

    function test_fork_marketDripAndClaim() public {
        _runSaleAndLaunch();
        address pool = _openMarketByStaking(buyerA, 100e18);
        StabilityPool sp = StabilityPool(registry.stabilityPoolOf(pool));
        assertEq(sp.extraToken(), coin, "market pays the coin");
        assertEq(IERC20(coin).balanceOf(address(factory)), STAKE, "the real coin is locked as the stake");

        vm.prank(stock.owner());
        stock.mint(alice, 40e18);
        vm.prank(stock.owner());
        stock.mint(bob, 20e18);
        vm.startPrank(alice);
        stock.approve(address(gateway), type(uint256).max);
        gateway.depositDollar(pool, 40e18, 0);
        vm.stopPrank();
        vm.startPrank(bob);
        stock.approve(address(gateway), type(uint256).max);
        gateway.depositDollar(pool, 20e18, 0);
        vm.stopPrank();

        address[] memory pools = new address[](1);
        uint16[] memory weights = new uint16[](1);
        (pools[0], weights[0]) = (pool, 10_000);
        vm.prank(address(timelock));
        coinVault.setMarkets(pools, weights);

        _warp(30 days);
        // One drip releases at most one day of emission (SPEC-V2 section 10 item 5).
        uint256 expected = RESERVE * 1 days / REWARD_DURATION;
        (uint256 released, uint256 distributed) = coinVault.drip();
        assertEq(released, expected, "released");
        assertEq(distributed, expected, "the real coin is accepted by the StabilityPool (untaxed transfer)");
        assertEq(IERC20(coin).balanceOf(address(sp)), expected, "coin in the StabilityPool");

        _warp(3 days);
        (,, uint256 pendA) = sp.pendingOf(alice);
        vm.prank(alice);
        (,, uint256 gotA) = gateway.claim(pool);
        vm.prank(bob);
        (,, uint256 gotB) = gateway.claim(pool);
        assertEq(gotA, pendA, "claim equals pending");
        assertEq(IERC20(coin).balanceOf(alice), gotA);
        assertApproxEqRel(gotA, 2 * gotB, 1e12, "coin follows the 2:1 stake");
        assertLe(gotA + gotB, expected);
        assertGe(gotA + gotB + 1e6, expected, "all released coin reaches stakers");
    }

    /// @notice Create by staking the real coin, trade, close, settle, claim, and the stake comes back.
    function test_fork_stakeCoinCloseSettleAndClaim() public {
        _runSaleAndLaunch();
        _claimPresale(buyerA);
        uint256 coinBefore = IERC20(coin).balanceOf(buyerA);
        assertEq(coinBefore, 800 * TOKENS_PER_LOT);
        address pool = _openMarketByStaking(buyerA, 100e18);
        LeverageToken xT = LeverageToken(registry.leverageTokenAt(registry.marketIndexPlusOne(pool) - 1));
        DollarToken sUSD = DollarToken(registry.dollarTokenAt(registry.marketIndexPlusOne(pool) - 1));
        assertEq(IERC20(coin).balanceOf(buyerA), coinBefore - STAKE, "stake pulled in full (no tax between wallets)");

        vm.prank(stock.owner());
        stock.mint(alice, 40e18);
        vm.startPrank(alice);
        stock.approve(address(gateway), type(uint256).max);
        uint256 xA = gateway.depositLeverage(pool, 40e18, 1);
        vm.stopPrank();

        vm.prank(buyerA);
        factory.requestClose(pool);
        vm.prank(stock.owner());
        stock.mint(bob, 1e18);
        vm.startPrank(bob);
        stock.approve(address(gateway), type(uint256).max);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(pool, 1e18, 1);
        vm.stopPrank();

        _warp(7 days);
        factory.settle(pool);
        assertTrue(ILeveragePool(pool).settled());
        assertEq(IERC20(coin).balanceOf(buyerA), coinBefore, "the real coin stake came back in full");
        assertEq(IERC20(coin).balanceOf(address(factory)), 0);

        ISettlementVaultViews.Settlement memory b = sv.settlementOf(pool);
        uint256 S = sUSD.totalSupply();
        uint256 X = xT.totalSupply();
        assertEq(b.dollarSupply, S);
        assertEq(b.leverageSupply, X);
        assertEq(b.reserve, 0);
        assertEq(b.dollarStock, (S * 1e18 + P0 - 1) / P0, "dollar side first");
        assertEq(stock.balanceOf(address(sv)), b.collateral);

        // The creator holds the xSTOCK of the opening, Alice her own: both claim exact shares.
        uint256 xCreator = xT.balanceOf(buyerA);
        vm.startPrank(alice);
        xT.approve(address(sv), xA);
        (uint256 gotAlice,) = sv.claim(pool, 0, xA);
        vm.stopPrank();
        assertEq(gotAlice, xA * b.leverageStock / X, "alice leverage share");
        assertEq(stock.balanceOf(alice), gotAlice);
        vm.startPrank(buyerA);
        xT.approve(address(sv), xCreator);
        (uint256 gotCreator,) = sv.claim(pool, 0, xCreator);
        vm.stopPrank();
        assertEq(gotCreator, xCreator * b.leverageStock / X, "creator leverage share");
        (uint256 left,) = sv.remaining(pool);
        assertEq(left + gotAlice + gotCreator, b.collateral, "claimed plus left is what arrived");
    }

    /// @notice SPEC-V2 section 10 item 8: Flap's multiplier at 1 and the default raise (12.5 BNB for a 10% pool).
    function test_fork_launchAtMultiplierOne_defaultRaisePasses() public {
        _setMultiplier(MULTIPLIER_ONE);
        CoinConfig memory c = _config(LOTS, LOT_PRICE);
        (uint256 requiredBnb, bool passes) = launcherFactory.floorFor(c);
        emit log_named_uint("floor at multiplier 1 (wei of BNB)", requiredBnb);
        assertTrue(passes, "the default raise 12.5 BNB meets the floor at multiplier 1");
        assertLe(requiredBnb, LOTS * LOT_PRICE);

        _runSaleAndLaunch();
        assertEq(uint8(launcher.state()), uint8(LauncherState.Launched));
        assertEq(IFlapTaxToken(coin).taxExpirationTime(), block.timestamp + type(uint32).max);
        LaunchAllocationView memory al = IPortalReads(PORTAL).getLaunchAllocation(coin);
        assertEq(al.poolQuote, LOTS * LOT_PRICE, "the whole raise is the pool quote");
    }

    /// @notice SPEC-V2 section 10 item 8: a raise one lot short of the floor is refused at creation, as designed.
    function test_fork_launchOneLotShortOfFloor_refused() public {
        _setMultiplier(MULTIPLIER_ONE);
        (uint256 requiredBnb,) = launcherFactory.floorFor(_config(LOTS, LOT_PRICE));
        // 1,000 lots divide the presale exactly; price them so the whole raise is the floor minus one lot.
        uint256 lots = 1000;
        uint256 okPrice = (requiredBnb + lots - 1) / lots;
        (, bool okPasses) = launcherFactory.floorFor(_config(lots, okPrice));
        assertTrue(okPasses, "priced at the floor the launch passes");
        uint256 shortPrice = requiredBnb / (lots + 1);
        assertLt(lots * shortPrice, requiredBnb, "the raise is short of the floor");
        assertGe(lots * shortPrice + shortPrice + lots, requiredBnb, "by about one lot");
        CoinConfig memory c = _config(lots, shortPrice);
        (, bool shortPasses) = launcherFactory.floorFor(c);
        assertFalse(shortPasses, "floorFor reports the shortfall");

        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(launchCreator, fee);
        vm.prank(launchCreator);
        vm.expectPartialRevert(ICoinLauncherFactory.FloorNotMet.selector);
        IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(c));

        // The same sale at the passing price is accepted.
        vm.prank(launchCreator);
        address ok =
            IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(_config(lots, okPrice)));
        assertTrue(launcherFactory.isLauncher(ok));
    }

    // ------------------------------------------------------------------
    // Setup helpers
    // ------------------------------------------------------------------

    function _config(uint256 lots, uint256 lotPrice) internal returns (CoinConfig memory) {
        return CoinConfig({
            name: "MORE",
            symbol: "MORE",
            meta: "",
            totalSupply: SUPPLY,
            poolBps: 1000,
            presaleBps: 1000,
            lotCount: uint32(lots),
            lotPrice: lotPrice,
            maxLotsPerWallet: 0,
            saleDuration: 3 days,
            taxBps: 300,
            rewardDuration: REWARD_DURATION,
            salt: _mineSalt()
        });
    }

    /// @dev Flap's role: changes the multiplier of both coin factories.
    function _setMultiplier(uint16 bps) internal {
        vm.startPrank(admin);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(launcherFactory), bps, true);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vaultFactory), bps, true);
        vm.stopPrank();
    }

    /// @dev The buyer collects the presale coin once (a later call does nothing).
    function _claimPresale(address who) internal {
        if (IERC20(coin).balanceOf(who) != 0) return;
        vm.prank(who);
        launcher.claim();
    }

    /// @dev Deploys the gateway, vault and factory (once), has `creator` claim the coin and stake it to open a market.
    function _openMarketByStaking(address creator, uint256 leverageStock) internal returns (address pool) {
        if (address(factory) == address(0)) {
            _warp(1);

            factory = new MarketFactory(
                address(registry),
                address(gateway),
                coin,
                address(sv),
                address(risk),
                address(bytes20(hex"4173b6a75ef290402234d5aa89b7da48ba96d23a")),
                address(timelock),
                FLAP_GUARDIAN,
                multisig
            );
            vm.startPrank(address(timelock));
            registry.setCreator(address(factory), true);
            registry.setCloser(address(factory));
            vm.stopPrank();
        }
        _claimPresale(creator);
        vm.prank(stock.owner());
        stock.mint(creator, leverageStock);
        vm.startPrank(creator);
        IERC20(coin).approve(address(factory), type(uint256).max);
        stock.approve(address(factory), leverageStock);
        pool = factory.createMarket(address(stock), Tier.X2, leverageStock, 0, 0);
        vm.stopPrank();
    }

    /// @dev Creates the launch through the live Portal, buys every lot and calls `launch()`.
    function _runSaleAndLaunch() internal {
        CoinConfig memory c = _config(LOTS, LOT_PRICE);
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(launchCreator, fee);
        vm.prank(launchCreator);
        launcher =
            CoinLauncher(payable(IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(c))));
        assertEq(IPortal(PORTAL).getLauncher(address(launcher)).launcherFactory, address(launcherFactory));

        _buyLots(buyerA, 800);
        _buyLots(buyerB, 450);
        assertEq(launcher.lotsSold(), LOTS);
        launcher.launch();
        coin = launcher.coin();
        coinVault = CoinVault(payable(launcherFactory.vault()));
    }

    function _buyLots(address who, uint32 n) internal {
        uint256 cost = uint256(n) * LOT_PRICE;
        vm.deal(who, cost);
        vm.prank(who);
        launcher.buyLots{value: cost}(n);
    }

    function _buy(uint256 bnb) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (WBNB, coin);
        IV2RouterLike(V2_ROUTER).swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnb}(
            0, path, trader, block.timestamp + 600
        );
    }

    function _sell(uint256 amount) internal {
        IERC20(coin).approve(V2_ROUTER, amount);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (coin, WBNB);
        IV2RouterLike(V2_ROUTER)
            .swapExactTokensForETHSupportingFeeOnTransferTokens(amount, 0, path, trader, block.timestamp + 600);
    }

    /// @dev Moves time and refreshes the mock feed at its last answer.
    function _warp(uint256 dt) internal {
        vm.warp(block.timestamp + dt);
        (, int256 a,,,) = feed.latestRoundData();
        vm.prank(feed.owner());
        feed.pushPrice(a);
    }

    /// @dev A salt whose EIP-1167 token address from the Portal ends in 0x7777.
    function _mineSalt() internal returns (bytes32 salt) {
        bytes32 h = CloneAddress.initCodeHash(TOKEN_IMPL);
        uint256 start = uint256(keccak256(abi.encode(block.timestamp, block.number, ++saltNonce, address(this))));
        address portal = PORTAL;
        for (uint256 i = start;; ++i) {
            address a;
            assembly ("memory-safe") {
                mstore(0x00, i)
                salt := keccak256(0x00, 0x20)
                let p := mload(0x40)
                mstore8(p, 0xff)
                mstore(add(p, 0x01), shl(96, portal))
                mstore(add(p, 0x15), salt)
                mstore(add(p, 0x35), h)
                a := and(keccak256(p, 0x55), 0xffffffffffffffffffffffffffffffffffffffff)
            }
            if (uint16(uint160(a)) == 0x7777) return salt;
        }
    }

    RevenueDistributor dist;

    function _activate() internal {
        factory = new MarketFactory(
            address(registry),
            address(gateway),
            coin,
            address(sv),
            address(risk),
            address(bytes20(hex"4173b6a75ef290402234d5aa89b7da48ba96d23a")),
            address(timelock),
            FLAP_GUARDIAN,
            multisig
        );
        dist = new RevenueDistributor(treasury, factory, coinVault);
        address[] memory targets = new address[](4);
        targets[0] = targets[1] = address(registry);
        targets[2] = address(treasury);
        targets[3] = address(dist);
        uint256[] memory values = new uint256[](4);
        bytes[] memory calls = new bytes[](4);
        calls[0] = abi.encodeCall(registry.setCreator, (address(factory), true));
        calls[1] = abi.encodeCall(registry.setCloser, (address(factory)));
        calls[2] = abi.encodeCall(treasury.setRevenueDistributor, (address(dist)));
        calls[3] = abi.encodeCall(dist.setBudget, (address(stock), 1 ether, block.timestamp + 30 days));
        vm.prank(multisig);
        timelock.scheduleBatch(targets, values, calls, 0, 0, 1 days);
        vm.expectRevert();
        timelock.executeBatch(targets, values, calls, 0, 0);
        _warp(1 days);
        timelock.executeBatch(targets, values, calls, 0, 0);
        assertEq(treasury.revenueDistributor(), address(dist));
    }

    function test_customMarketRevenueAndBurn() public {
        _runSaleAndLaunch();
        _claimPresale(buyerA);
        _claimPresale(buyerB);
        _activate();
        vm.startPrank(buyerA);
        stock.faucet();
        IERC20(coin).approve(address(factory), STAKE);
        stock.approve(address(factory), 100 ether);
        address pool = factory.createRange(address(stock), 100 ether, 0, 1, 160, 190, 3, 15, 0, 185);
        vm.stopPrank();
        assertEq(factory.stakeFor(address(stock)), 1_250_000 ether);
        vm.startPrank(buyerB);
        IERC20(coin).approve(address(dist), 10_000 ether);
        dist.stakeMore(10_000 ether);
        assertEq(dist.discountPercent(buyerB), 0);
        vm.stopPrank();
        _warp(1 days);
        assertEq(dist.discountPercent(buyerB), 5);
        vm.startPrank(buyerB);
        stock.faucet();
        stock.approve(address(gateway), 200 ether);
        gateway.depositDollar(pool, 50 ether, 1);
        assertGt(gateway.depositLeverage(pool, 100 ether, 1), 0);
        vm.stopPrank();
        address asset = address(stock);
        assertEq(dist.claimable(buyerA, asset), 0.03 ether);
        assertEq(dist.claimable(buyerB, asset), 0.005 ether);
        assertEq(dist.pendingBuyback(asset), 0.038 ether);
        assertEq(dist.reserve(asset), 0.014_25 ether);
        assertEq(dist.founderDue(asset, 0), 0.004_75 ether);
        assertEq(dist.founderDue(asset, 1), 0.004_75 ether);
        vm.prank(buyerA);
        assertEq(dist.claim(asset), 0.03 ether);
        vm.prank(buyerB);
        assertEq(dist.claim(asset), 0.005 ether);
        dist.payFounders(asset);
        vm.prank(multisig);
        try dist.convert(asset, 0.038 ether, 1, block.timestamp + 60) returns (uint256 out) {
            emit log_named_uint("existing route output", out);
        } catch {
            emit log("No working stock/BNB route. Adding fork-only liquidity.");
            assertEq(dist.pendingBuyback(asset), 0.038 ether);
            vm.deal(alice, 10 ether);
            vm.startPrank(alice);
            stock.faucet();
            stock.approve(V2_ROUTER, 100 ether);
            (bool ok,) = V2_ROUTER.call{value: 10 ether}(
                abi.encodeWithSignature(
                    "addLiquidityETH(address,uint256,uint256,uint256,address,uint256)",
                    asset,
                    100 ether,
                    1,
                    1,
                    alice,
                    block.timestamp + 10
                )
            );
            require(ok, "liquidity failed");
            vm.stopPrank();
            vm.prank(multisig);
            dist.convert(asset, 0.038 ether, 1, block.timestamp + 60);
        }
        uint256 budget = coinVault.marketBudget();
        assertGt(budget, 0);
        uint256 before = IERC20(coin).balanceOf(address(0xdead));
        vm.prank(multisig);
        uint256 bought = coinVault.buybackMarket(budget, 1);
        assertGt(bought, 0);
        assertEq(IERC20(coin).balanceOf(address(0xdead)) - before, bought);
        emit log_named_uint("burn in MORE wei", bought);
    }

    function test_optionalReducedFloorOnlyWithFlapApproval() public {
        CoinConfig memory cfg = _config(LOTS, 0.001 ether);
        (uint256 floor, bool passes) = launcherFactory.floorFor(cfg);
        assertFalse(passes);
        assertEq(floor, 12.5 ether);
        _setMultiplier(1000);
        (floor, passes) = launcherFactory.floorFor(cfg);
        assertTrue(passes);
        assertEq(floor, 1.25 ether);
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(launchCreator, fee);
        vm.prank(launchCreator);
        launcher =
            CoinLauncher(payable(IPortal(PORTAL).newLauncher{value: fee}(address(launcherFactory), abi.encode(cfg))));
        vm.deal(buyerA, 1.25 ether);
        vm.prank(buyerA);
        launcher.buyLots{value: 1.25 ether}(1250);
        launcher.launch();
        vm.prank(buyerA);
        launcher.claim();
        assertEq(IERC20(launcher.coin()).balanceOf(buyerA), 100_000_000 ether);
    }

    function test_staleFeedAndRecovery() public {
        _runSaleAndLaunch();
        _claimPresale(buyerA);
        factory = new MarketFactory(
            address(registry),
            address(gateway),
            coin,
            address(sv),
            address(risk),
            address(bytes20(hex"4173b6a75ef290402234d5aa89b7da48ba96d23a")),
            address(timelock),
            FLAP_GUARDIAN,
            multisig
        );
        vm.startPrank(address(timelock));
        registry.setCreator(address(factory), true);
        registry.setCloser(address(factory));
        vm.stopPrank();
        vm.startPrank(buyerA);
        stock.faucet();
        stock.approve(address(factory), 100 ether);
        IERC20(coin).approve(address(factory), STAKE);
        vm.stopPrank();
        uint256 balance = IERC20(coin).balanceOf(buyerA);
        vm.prank(buyerA);
        try factory.createMarket(address(stock), Tier.X2, 100 ether, 0, 0) returns (address) {
            revert("stale opening passed");
        } catch (bytes memory err) {
            assertEq(bytes4(err), ILeveragePool.StalePrice.selector);
            emit log_bytes(err);
        }
        assertEq(IERC20(coin).balanceOf(buyerA), balance);
        _warp(1);
        vm.prank(buyerA);
        assertTrue(factory.createMarket(address(stock), Tier.X2, 100 ether, 0, 0) != address(0));
    }
}
