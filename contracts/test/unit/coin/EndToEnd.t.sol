// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {FounderVesting} from "../../../src/coin/FounderVesting.sol";

import {ERC20} from "solady/tokens/ERC20.sol";

import {CoreFixture} from "../../utils/CoreFixture.sol";
import {StubPortal, StubTaxToken} from "../../utils/StubPortal.sol";
import "../../../src/core/MoreTypes.sol";
import {CoinLauncher} from "../../../src/coin/CoinLauncher.sol";
import {CoinLauncherFactory} from "../../../src/coin/CoinLauncherFactory.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {CoinVaultFactory} from "../../../src/coin/CoinVaultFactory.sol";
import {CoinConfig, LauncherState, RewardInfo, TaxInfo} from "../../../src/coin/CoinTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {SettlementVault} from "../../../src/periphery/SettlementVault.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {ISettlementVaultViews} from "../../../src/periphery/interfaces/ISettlementVaultViews.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {MoreGateway} from "../../../src/periphery/MoreGateway.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {LeveragePool} from "../../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";
import {DollarToken} from "../../../src/core/DollarToken.sol";
import {LeverageToken} from "../../../src/core/LeverageToken.sol";

/// @notice The whole v2 platform together: the coin is launched through the stub Portal by the real launcher
///         factory, launcher, vault factory and vault; a creator stakes the coin at the real MarketFactory to open a
///         market that pays the coin; users trade through the gateway; the market is closed, settled into the real
///         SettlementVault and the holders claim. Only the Portal and the coin token are stand-ins.
contract EndToEndTest is CoreFixture {
    address internal constant HUB = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant PCS_ROUTER = address(0x9999);
    uint256 internal constant LOCK_FEE = 0.005 ether;
    uint256 internal constant BNB_PRICE = 600e18;
    uint16 internal constant MULT_TENTH = 1000;
    /// @dev Salt whose clone of TOKEN_IMPL from HUB ends in 0x7777 (see LauncherFixture).
    bytes32 internal constant SALT0 = bytes32(uint256(0x3c54c));

    uint256 internal constant SUPPLY = 1_000_000_000e18;
    uint256 internal constant POOL_TOKENS = 100_000_000e18;
    uint256 internal constant RESERVE = 700_000_000e18;
    uint256 internal constant REWARD_DURATION = 4 * 365 days;
    uint256 internal constant STREAM_PERIOD = 3 days;

    StubPortal internal portal = StubPortal(payable(HUB));
    address internal launchCreator = makeAddr("launchCreator");
    address internal buyerA = makeAddr("buyerA");
    address internal buyerB = makeAddr("buyerB");

    CoinLauncher internal launcher;
    CoinLauncherFactory internal launcherFactory;
    CoinVaultFactory internal vaultFactory;
    CoinVault internal coinVault;
    ERC20 internal platformCoin;
    MoreGateway internal gateway;
    MarketFactory internal factory;
    SettlementVault internal sv;

    uint256 internal constant STAKE = 1_000_000e18;
    address internal creatorA;
    address internal creatorB;
    // Scratch values of the lifecycle test (kept in storage to stay clear of the stack limit).
    uint256 internal sA;
    uint256 internal xB;
    uint256 internal xC;
    uint256 internal aliceStock0;
    uint256 internal aStockOut;

    function setUp() public override {
        vm.chainId(97);
        super.setUp();
        vm.etch(HUB, address(new StubPortal()).code);
        vm.etch(TOKEN_IMPL, address(new StubTaxToken()).code);
        portal.setTokenImpl(TOKEN_IMPL);
        portal.setQuote(address(0), true, BNB_PRICE);

        CoinVault vaultImpl =
            new CoinVault(address(registry), address(treasury), PCS_ROUTER, address(0xF001), address(0xF002));
        CoinLauncher launcherImpl = new CoinLauncher();
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        vaultFactory = new CoinVaultFactory(predicted, address(vaultImpl));
        launcherFactory = new CoinLauncherFactory(
            HUB,
            FLAP_GUARDIAN,
            address(vaultFactory),
            address(treasury),
            launchCreator,
            TOKEN_IMPL,
            address(launcherImpl)
        );
        assertEq(address(launcherFactory), predicted, "factory address");
        portal.setLauncherFactoryMultiplier(address(launcherFactory), MULT_TENTH, true);
        vm.deal(launchCreator, 1 ether);

        _launchCoin();

        gateway = new MoreGateway(IMarketRegistry(address(registry)));
        sv = new SettlementVault(address(registry));
        factory = new MarketFactory(
            address(registry),
            address(gateway),
            address(platformCoin),
            address(sv),
            address(risk),
            address(lens),
            address(timelock),
            guardian,
            multisig
        );
        vm.startPrank(address(timelock));
        registry.setCreator(address(factory), true);
        registry.setCloser(address(factory));
        vm.stopPrank();

        // The two presale buyers are the market creators: they hold the coin they stake.
        creatorA = buyerA;
        creatorB = buyerB;
        for (uint256 i; i < 2; ++i) {
            address who = i == 0 ? creatorA : creatorB;
            stock.mint(who, 1000e18);
            vm.startPrank(who);
            platformCoin.approve(address(factory), type(uint256).max);
            stock.approve(address(factory), type(uint256).max);
            vm.stopPrank();
        }
    }

    // ------------------------------------------------------------------
    // Setup steps
    // ------------------------------------------------------------------

    function _launchCoin() internal {
        CoinConfig memory c = CoinConfig({
            name: "MORE",
            symbol: "MORE",
            meta: "",
            totalSupply: SUPPLY,
            poolBps: 1000,
            presaleBps: 1000,
            lotCount: 1250,
            lotPrice: 0.01 ether,
            maxLotsPerWallet: 0,
            saleDuration: 3 days,
            taxBps: 300,
            rewardDuration: REWARD_DURATION,
            salt: SALT0
        });
        vm.prank(launchCreator);
        launcher = CoinLauncher(payable(portal.newLauncher{value: LOCK_FEE}(address(launcherFactory), abi.encode(c))));

        _buyLots(buyerA, 800);
        _buyLots(buyerB, 450);
        assertEq(launcher.lotsSold(), 1250);
        launcher.launch();

        assertEq(uint8(launcher.state()), uint8(LauncherState.Launched));
        platformCoin = ERC20(launcher.coin());
        coinVault = CoinVault(payable(launcherFactory.vault()));

        vm.prank(buyerA);
        launcher.claim();
        launcher.claimFor(buyerB);
    }

    function _buyLots(address who, uint32 n) internal {
        uint256 cost = uint256(n) * 0.01 ether;
        vm.deal(who, cost);
        vm.prank(who);
        launcher.buyLots{value: cost}(n);
    }

    function _openMarket(uint256 leverageStock, uint256 dollarStock) internal {
        _openMarketAs(creatorA, leverageStock, dollarStock);
    }

    function _openMarketAs(address who, uint256 leverageStock, uint256 dollarStock) internal {
        vm.prank(who);
        address p = factory.createMarket(address(stock), Tier.X2, leverageStock, dollarStock, 0);
        _use(p);
    }

    function _use(address p) internal {
        pool = LeveragePool(p);
        sp = StabilityPool(registry.stabilityPoolOf(p));
        uint256 last = registry.marketIndexPlusOne(p) - 1;
        sUSD = DollarToken(registry.dollarTokenAt(last));
        xT = LeverageToken(registry.leverageTokenAt(last));
    }

    function _wire() internal {
        address[] memory pools = new address[](1);
        uint16[] memory weights = new uint16[](1);
        pools[0] = address(pool);
        weights[0] = 10_000;
        vm.prank(address(timelock));
        coinVault.setMarkets(pools, weights);
    }

    function _user(address who, uint256 amount) internal {
        stock.mint(who, amount);
        vm.startPrank(who);
        stock.approve(address(gateway), type(uint256).max);
        sUSD.approve(address(gateway), type(uint256).max);
        xT.approve(address(gateway), type(uint256).max);
        vm.stopPrank();
    }

    function _assertGatewayEmpty() internal view {
        assertEq(stock.balanceOf(address(gateway)), 0, "gateway stock");
        assertEq(sUSD.balanceOf(address(gateway)), 0, "gateway sUSD");
        assertEq(xT.balanceOf(address(gateway)), 0, "gateway xSTOCK");
        assertEq(platformCoin.balanceOf(address(gateway)), 0, "gateway coin");
        assertEq(address(gateway).balance, 0, "gateway bnb");
    }

    // ------------------------------------------------------------------
    // The launch itself
    // ------------------------------------------------------------------

    function test_launch_coinPoolVaultAndBuyers() public view {
        address token = launcher.expectedToken();
        assertEq(address(platformCoin), token);
        assertEq(uint160(token) & 0xffff, 0x7777, "address ends in 7777");
        assertEq(launcherFactory.coin(), token);
        assertEq(platformCoin.totalSupply(), SUPPLY);

        (address v, address vf) = portal.getLaunchVault(token);
        assertEq(v, address(coinVault));
        assertEq(vf, address(vaultFactory));
        assertEq(vaultFactory.vaultOf(token), v);

        // The raise (12.5 BNB) is the pool's quote: nothing stays in the launcher; every coin is somewhere.
        assertEq(address(launcher).balance, 0, "launcher bnb");
        assertEq(address(portal).balance, 12.5 ether + LOCK_FEE, "raise and the salt lock fee at the portal");
        assertEq(platformCoin.balanceOf(address(launcher)), 0, "launcher coin");
        assertEq(platformCoin.balanceOf(address(coinVault)), RESERVE, "vault reserve");
        assertEq(platformCoin.balanceOf(buyerA), 800 * 80_000e18, "buyer A coin");
        assertEq(platformCoin.balanceOf(buyerB), 450 * 80_000e18, "buyer B coin");
        assertEq(
            platformCoin.balanceOf(address(coinVault)) + platformCoin.balanceOf(buyerA) + platformCoin.balanceOf(buyerB)
                + POOL_TOKENS + platformCoin.balanceOf(address(coinVault.vesting())),
            SUPPLY,
            "supply accounted"
        );

        RewardInfo memory ri = coinVault.rewardInfo();
        assertEq(ri.reserve, RESERVE);
        assertEq(ri.start, 0, "clock not started");
        assertEq(coinVault.presaleTokens(), 100_000_000e18);
    }

    // ------------------------------------------------------------------
    // Market, stakers, emission, claim
    // ------------------------------------------------------------------

    function test_sharedMultisigGrantsRemainIndependent() public {
        FounderVesting v = new FounderVesting(address(platformCoin), multisig, multisig, 101);
        vm.prank(buyerA);
        platformCoin.transfer(address(v), 202);
        uint256 before = platformCoin.balanceOf(multisig);
        vm.warp(v.start() + 365 days);
        assertEq(v.release(0), 25);
        assertEq(v.released(1), 0);
        assertEq(v.release(1), 25);
        vm.warp(v.start() + 1460 days);
        assertEq(v.release(0), 76);
        assertEq(v.release(1), 76);
        assertEq(platformCoin.balanceOf(multisig), before + 202);
    }

    function test_founderGrants() public {
        FounderVesting v = coinVault.vesting();
        assertEq(platformCoin.balanceOf(address(v)), 100_000_000e18);
        assertEq(v.grant(), 50_000_000e18);
        uint256 start = v.start();
        vm.warp(start + 365 days - 1);
        vm.expectRevert(FounderVesting.NothingDue.selector);
        v.release(0);
        vm.warp(start + 365 days);
        assertEq(v.release(0), 12_500_000e18);
        vm.expectRevert(FounderVesting.NothingDue.selector);
        v.release(0);
        vm.warp(start + 396 days);
        assertEq(v.vested(), uint256(50_000_000e18) * 13 / 48);
        vm.warp(start + 1460 days);
        v.release(0);
        v.release(1);
        assertEq(platformCoin.balanceOf(v.beneficiary(0)), v.grant());
        assertEq(platformCoin.balanceOf(v.beneficiary(1)), v.grant());
        assertEq(platformCoin.balanceOf(address(v)), 0);
        assertEq(coinVault.reserve(), RESERVE);
    }

    function test_openStakeSetMarketsDripClaimThroughGateway() public {
        _openMarket(100e18, 0);
        assertEq(factory.marketOf(address(stock), Tier.X2), address(pool));
        assertEq(sp.extraToken(), address(platformCoin), "market pays the coin");
        assertEq(sp.availableForOffset(), 0, "no dollar side yet");
        assertEq(_lev(), 1e18, "opened at 1.0");

        _user(alice, 40e18);
        _user(bob, 20e18);
        vm.prank(alice);
        sA = gateway.depositDollar(address(pool), 40e18, 0);
        vm.prank(bob);
        uint256 sB = gateway.depositDollar(address(pool), 20e18, 0);
        assertGt(sA, 0);
        assertEq(sp.depositOf(alice), sA, "alice stake");
        assertEq(sp.depositOf(bob), sB, "bob stake");
        assertEq(sUSD.balanceOf(alice), 0, "all minted sUSD is staked");
        // 40 stock at $100, less the 0.1% sUSD mint fee? The exact amounts are whatever the pool quotes.
        assertApproxEqRel(sA, 2 * sB, 1e12, "alice staked twice bob");
        _assertGatewayEmpty();

        // Governance wires the market into the vault; the clock starts here.
        address[] memory pools = new address[](1);
        uint16[] memory weights = new uint16[](1);
        pools[0] = address(pool);
        weights[0] = 10_000;
        vm.prank(address(timelock));
        coinVault.setMarkets(pools, weights);
        RewardInfo memory ri = coinVault.rewardInfo();
        assertEq(ri.start, block.timestamp);
        assertEq(ri.end, block.timestamp + REWARD_DURATION);

        uint256 dt = 30 days;
        _warp(dt);
        // A drip releases at most one day of emission, however long the gap (SPEC-V2 section 10 item 5).
        uint256 expected = RESERVE * 1 days / REWARD_DURATION;
        assertEq(coinVault.rewardInfo().releasable, expected, "releasable");

        (uint256 released, uint256 distributed) = coinVault.drip();
        assertEq(released, expected, "released");
        assertEq(distributed, expected, "distributed");
        assertEq(coinVault.rewardInfo().reserve, RESERVE - expected, "reserve left");
        assertEq(platformCoin.balanceOf(address(sp)), expected, "coin in the StabilityPool");

        // Stream the whole reward period, then claim through the gateway.
        _warp(STREAM_PERIOD);
        (,, uint256 pendA) = sp.pendingOf(alice);
        (,, uint256 pendB) = sp.pendingOf(bob);
        assertGt(pendA, 0);

        vm.prank(alice);
        (,, uint256 gotA) = gateway.claim(address(pool));
        vm.prank(bob);
        (,, uint256 gotB) = gateway.claim(address(pool));
        assertEq(gotA, pendA, "alice claim equals pending");
        assertEq(gotB, pendB, "bob claim equals pending");
        assertEq(platformCoin.balanceOf(alice), gotA);
        assertEq(platformCoin.balanceOf(bob), gotB);
        // Stake split is 2:1, and everything streamed is paid out up to rounding dust.
        assertApproxEqRel(gotA, 2 * gotB, 1e12, "coin follows stake");
        assertLe(gotA + gotB, expected, "never more than released");
        assertGe(gotA + gotB + 1e6, expected, "all released coin reaches stakers");
        _assertGatewayEmpty();
    }

    function test_dripWithNoStakeKeepsTheShareInTheReserve() public {
        _openMarket(100e18, 0);
        address[] memory pools = new address[](1);
        uint16[] memory weights = new uint16[](1);
        pools[0] = address(pool);
        weights[0] = 10_000;
        vm.prank(address(timelock));
        coinVault.setMarkets(pools, weights);

        _warp(10 days);
        (uint256 released, uint256 distributed) = coinVault.drip();
        assertEq(released, RESERVE * 1 days / REWARD_DURATION, "one day of emission at most");
        assertEq(distributed, 0, "no stake, nothing sent");
        assertEq(coinVault.rewardInfo().reserve, RESERVE, "share stays in the reserve");
        assertEq(platformCoin.balanceOf(address(sp)), 0);
    }

    // ------------------------------------------------------------------
    // A full user round trip through the gateway
    // ------------------------------------------------------------------

    function test_userRoundTripThroughGateway() public {
        _openMarket(100e18, 20e18);
        _user(alice, 100e18);
        _user(bob, 100e18);
        _user(carol, 100e18);

        // Leverage side: deposit and redeem.
        uint256 stockBefore = stock.balanceOf(alice);
        vm.prank(alice);
        uint256 xOut = gateway.depositLeverage(address(pool), 10e18, 1);
        assertEq(xT.balanceOf(alice), xOut);
        assertEq(stock.balanceOf(alice), stockBefore - 10e18);
        vm.prank(alice);
        uint256 back = gateway.redeemLeverage(address(pool), xOut, 1);
        assertEq(xT.balanceOf(alice), 0);
        assertEq(stock.balanceOf(alice), stockBefore - 10e18 + back);
        assertLt(back, 10e18, "fees were charged");
        assertGt(back, 9.9e18, "but only fees");
        _assertGatewayEmpty();

        // Dollar side: deposit (staked), then unstake and redeem in one call.
        vm.prank(bob);
        uint256 sOut = gateway.depositDollar(address(pool), 30e18, 1);
        assertEq(sp.depositOf(bob), sOut);
        uint256 bobStock = stock.balanceOf(bob);
        vm.prank(bob);
        (uint256 stockOut, uint256 reserveOut) = gateway.unstakeAndRedeem(address(pool), sOut, 1, 0);
        assertEq(sp.depositOf(bob), 0, "stake gone");
        assertEq(sUSD.balanceOf(bob), 0, "sUSD burned");
        assertEq(reserveOut, 0, "no reserve asset");
        assertEq(stock.balanceOf(bob), bobStock + stockOut);
        assertApproxEqRel(stockOut, 30e18, 1e16, "round trip costs only fees");
        _assertGatewayEmpty();

        // Pair exit: carol holds xSTOCK and a stake and leaves with the matching pair, with no price.
        vm.startPrank(carol);
        uint256 cx = gateway.depositLeverage(address(pool), 10e18, 1);
        uint256 cs = gateway.depositDollar(address(pool), 10e18, 1);
        vm.stopPrank();
        assertEq(sp.depositOf(carol), cs);
        uint256 carolStock = stock.balanceOf(carol);
        vm.prank(carol);
        (uint256 sBurned, uint256 pairStock, uint256 pairReserve) = gateway.pairExit(address(pool), cx, 1, 0);
        assertGt(sBurned, 0);
        assertEq(xT.balanceOf(carol), 0, "xSTOCK burned");
        assertEq(sp.depositOf(carol), cs - sBurned, "stake paid the sUSD");
        assertEq(pairReserve, 0);
        assertEq(stock.balanceOf(carol), carolStock + pairStock);
        assertGt(pairStock, 0);
        _assertGatewayEmpty();
    }

    // ------------------------------------------------------------------
    // Tax booked by the vault of the launched coin
    // ------------------------------------------------------------------

    function test_taxBnbIsSplitBetweenMoreAndBuybackBudget() public {
        vm.deal(address(coinVault), 2 ether);
        uint256 feeBefore = feeTo.balance;
        coinVault.cycle();
        assertEq(feeTo.balance - feeBefore, 1 ether, "5,000 bps to the fee recipient");
        TaxInfo memory t = coinVault.taxInfo();
        assertEq(t.bnbReceived, 2 ether);
        assertEq(t.sentToMore, 1 ether);
        assertEq(t.buybackBudget, 1 ether);
        assertEq(address(coinVault).balance, 1 ether, "the budget stays in the vault");
    }

    // ------------------------------------------------------------------
    // Create by staking, use, close, settle, claim, reopen (SPEC-V2 sections 8 and 9)
    // ------------------------------------------------------------------

    function test_lifecycle_stakeUseCloseSettleClaimAndReopen() public {
        uint256 coinA0 = platformCoin.balanceOf(creatorA);
        _openMarket(100e18, 0);
        address oldPool = address(pool);

        // The creator's stake is locked in the factory and nothing else is.
        assertEq(platformCoin.balanceOf(address(factory)), STAKE, "stake locked");
        assertEq(platformCoin.balanceOf(creatorA), coinA0 - STAKE, "creator paid the stake");
        assertEq(factory.totalStaked(), STAKE);
        IMarketFactory.Market memory info = factory.marketInfo(oldPool);
        assertEq(info.creator, creatorA);
        assertEq(info.stake, STAKE);
        assertEq(uint8(info.state), uint8(IMarketFactory.State.Live));
        assertEq(stock.balanceOf(address(factory)), 0, "no stock left in the factory");
        assertEq(sp.extraToken(), address(platformCoin), "market pays the coin");

        // Users take both sides through the gateway.
        _user(alice, 40e18);
        _user(bob, 20e18);
        _user(carol, 30e18);
        _user(dave, 5e18);
        vm.prank(alice);
        sA = gateway.depositDollar(oldPool, 40e18, 1);
        vm.prank(bob);
        xB = gateway.depositLeverage(oldPool, 20e18, 1);
        vm.prank(carol);
        xC = gateway.depositLeverage(oldPool, 30e18, 1);
        assertEq(sp.depositOf(alice), sA);
        assertEq(xT.balanceOf(bob), xB);
        assertEq(xT.balanceOf(carol), xC);
        _assertGatewayEmpty();

        // The coin streams to the sUSD stakers.
        _wire();
        _warp(30 days);
        {
            (uint256 released, uint256 distributed) = coinVault.drip();
            assertEq(released, RESERVE * 1 days / REWARD_DURATION);
            assertEq(distributed, released);
            _warp(STREAM_PERIOD);
            vm.prank(alice);
            (,, uint256 coinGot) = gateway.claim(oldPool);
            assertEq(platformCoin.balanceOf(alice), coinGot);
            assertGt(coinGot, 0, "alice earned coin");
        }

        // The creator asks to close: deposits stop at once, the notice runs.
        vm.prank(creatorA);
        factory.requestClose(oldPool);
        info = factory.marketInfo(oldPool);
        assertEq(uint8(info.state), uint8(IMarketFactory.State.Closing));
        assertEq(uint8(info.reason), uint8(IMarketFactory.CloseReason.Creator));
        assertEq(info.settleAfter, block.timestamp + 7 days);
        vm.prank(dave);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(oldPool, 5e18, 1);
        vm.prank(dave);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositDollar(oldPool, 5e18, 1);

        // Settling before the notice is over reverts, with the exact time.
        _warp(7 days - 1);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NoticeNotElapsed.selector, info.settleAfter));
        factory.settle(oldPool);

        // During the notice Bob leaves and Alice takes half of her stake out; redemptions keep working.
        {
            uint256 bobStock0 = stock.balanceOf(bob);
            vm.prank(bob);
            uint256 bobBack = gateway.redeemLeverage(oldPool, xB, 1);
            assertEq(xT.balanceOf(bob), 0);
            assertEq(stock.balanceOf(bob), bobStock0 + bobBack);
        }
        uint256 half = sA / 2;
        aliceStock0 = stock.balanceOf(alice);
        vm.prank(alice);
        (aStockOut,) = gateway.unstakeAndRedeem(oldPool, half, 1, 0);
        assertEq(stock.balanceOf(alice), aliceStock0 + aStockOut);
        assertEq(sp.depositOf(alice), sA - half);

        // Anyone settles once the notice has passed; the creator gets the stake back.
        _warp(1);
        assertEq(platformCoin.balanceOf(creatorA), coinA0 - STAKE);
        factory.settle(oldPool);
        assertEq(platformCoin.balanceOf(creatorA), coinA0, "creator whole again");
        assertEq(platformCoin.balanceOf(address(factory)), 0, "factory holds nothing");
        assertEq(factory.totalStaked(), 0);
        assertEq(factory.marketOf(address(stock), Tier.X2), address(0), "slot freed");
        assertEq(uint8(factory.marketInfo(oldPool).state), uint8(IMarketFactory.State.Settled));
        assertTrue(ILeveragePool(oldPool).settled());
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Settled));
        factory.settle(oldPool);

        // The books are fixed from the pool's own numbers and the price, by plain arithmetic.
        ISettlementVaultViews.Settlement memory b = sv.settlementOf(oldPool);
        uint256 S = sUSD.totalSupply();
        uint256 X = xT.totalSupply();
        assertEq(b.price, P0);
        assertEq(b.dollarSupply, S, "S");
        assertEq(b.leverageSupply, X, "X");
        assertEq(b.reserve, 0);
        assertEq(b.dollarStock, (S * 1e18 + P0 - 1) / P0, "dollar side is paid S dollars in stock, rounded up");
        assertEq(b.leverageStock, b.collateral - b.dollarStock, "the leverage side gets the rest");
        assertEq(stock.balanceOf(address(sv)), b.collateral, "all collateral arrived");
        assertEq(ILeveragePool(oldPool).collateral(), 0, "the pool is empty");

        // The remaining holders claim exact shares. Alice unstakes the rest of her stake first (still allowed).
        vm.prank(alice);
        gateway.unstake(oldPool, sA - half);
        // Her wallet also holds the sUSD funding she earned as a staker; she claims all of it.
        uint256 aliceS = sUSD.balanceOf(alice);
        assertGe(aliceS, sA - half, "the stake only compounds");
        uint256 total;
        {
            uint256 expectA = aliceS * b.dollarStock / S;
            vm.startPrank(alice);
            sUSD.approve(address(sv), aliceS);
            (uint256 gotA, uint256 resA) = sv.claim(oldPool, aliceS, 0);
            vm.stopPrank();
            assertEq(gotA, expectA, "alice dollar-side share");
            assertEq(resA, 0);
            assertEq(stock.balanceOf(alice), aliceStock0 + aStockOut + expectA);
            total += gotA;
        }
        {
            uint256 expectC = xC * b.leverageStock / X;
            vm.startPrank(carol);
            xT.approve(address(sv), xC);
            (uint256 gotC,) = sv.claim(oldPool, 0, xC);
            vm.stopPrank();
            assertEq(gotC, expectC, "carol leverage-side share");
            assertEq(stock.balanceOf(carol), expectC);
            total += gotC;
        }
        {
            uint256 xA = xT.balanceOf(creatorA);
            assertGt(xA, 0, "the creator holds the opening xSTOCK");
            uint256 expectCr = xA * b.leverageStock / X;
            vm.startPrank(creatorA);
            xT.approve(address(sv), xA);
            (uint256 gotCr,) = sv.claim(oldPool, 0, xA);
            vm.stopPrank();
            assertEq(gotCr, expectCr, "creator leverage-side share");
            total += gotCr;
        }
        (uint256 stockLeft,) = sv.remaining(oldPool);
        assertEq(stockLeft + total, b.collateral, "claimed plus left is what arrived");
        assertEq(stock.balanceOf(address(sv)), stockLeft, "the vault holds what is left");

        // The slot is free: a second creator opens the same stock and setting as a new market.
        _warp(1 hours);
        _openMarketAs(creatorB, 50e18, 0);
        assertTrue(address(pool) != oldPool, "a new market");
        assertEq(factory.marketOf(address(stock), Tier.X2), address(pool));
        assertEq(factory.marketInfo(address(pool)).creator, creatorB);
        assertEq(platformCoin.balanceOf(address(factory)), STAKE, "only the new stake");
        assertEq(uint8(factory.marketInfo(oldPool).state), uint8(IMarketFactory.State.Settled));

        // The old pool stays closed (a settled market keeps its closing flag, so deposits see MintsPaused first).
        vm.prank(dave);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(oldPool, 5e18, 1);
    }

    function test_lifecycle_thirdPartyTakesOverDuringTheNotice() public {
        uint256 coinA0 = platformCoin.balanceOf(creatorA);
        uint256 coinB0 = platformCoin.balanceOf(creatorB);
        _openMarket(100e18, 0);
        address p = address(pool);
        _user(alice, 40e18);
        vm.prank(alice);
        gateway.depositLeverage(p, 10e18, 1);

        vm.prank(creatorA);
        factory.requestClose(p);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(p, 10e18, 1);

        // A third party locks the stake: the first creator is repaid, the market is live again.
        _warp(2 days);
        vm.prank(creatorB);
        factory.takeOver(p);
        assertEq(platformCoin.balanceOf(creatorA), coinA0, "first stake returned");
        assertEq(platformCoin.balanceOf(creatorB), coinB0 - STAKE, "new stake locked");
        assertEq(platformCoin.balanceOf(address(factory)), STAKE);
        assertEq(factory.totalStaked(), STAKE);
        IMarketFactory.Market memory info = factory.marketInfo(p);
        assertEq(info.creator, creatorB);
        assertEq(info.stake, STAKE);
        assertEq(uint8(info.state), uint8(IMarketFactory.State.Live));
        assertEq(info.settleAfter, 0);

        // Deposits reopen, the old creator has no say, and the market cannot settle.
        vm.prank(alice);
        uint256 xOut = gateway.depositLeverage(p, 10e18, 1);
        assertEq(xT.balanceOf(alice) >= xOut, true);
        vm.prank(creatorA);
        vm.expectRevert(IMarketFactory.NotMarketCreator.selector);
        factory.requestClose(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Live));
        factory.settle(p);

        // The new creator can close in turn and gets their own stake back.
        vm.prank(creatorB);
        factory.requestClose(p);
        _warp(7 days);
        factory.settle(p);
        assertEq(platformCoin.balanceOf(creatorB), coinB0, "second stake returned");
        assertEq(platformCoin.balanceOf(address(factory)), 0);
        assertTrue(ILeveragePool(p).settled());
    }
}
