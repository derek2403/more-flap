// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {CoinLauncher} from "../../../src/coin/CoinLauncher.sol";
import {CoinLauncherFactory} from "../../../src/coin/CoinLauncherFactory.sol";
import {CoinConfig, LauncherState, LAUNCH_GRACE} from "../../../src/coin/CoinTypes.sol";
import {CloneAddress} from "../../../src/coin/CloneAddress.sol";
import {StubPortal, StubTaxToken} from "../../utils/StubPortal.sol";
import {LauncherMockTreasury, LauncherMockVaultFactory} from "./mocks/LauncherMocks.sol";

/// @notice Shared setup of the launcher and factory tests: the stub Portal etched at Flap's Portal address, the
///         launcher factory with the test-only vault factory, and a default configuration that passes Flap's floor
///         exactly at the 0.1 multiplier.
abstract contract LauncherFixture is Test {
    address internal constant HUB = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    uint256 internal constant LOCK_FEE = 0.005 ether;
    uint256 internal constant BNB_PRICE = 600e18;
    uint16 internal constant MULT_TENTH = 1000;
    uint16 internal constant MULT_FULL = 10_000;

    /// @dev Salts whose EIP-1167 clone of TOKEN_IMPL from HUB ends in 0x7777 (mined with CloneAddress).
    bytes32 internal constant SALT0 = bytes32(uint256(0x3c54c));
    bytes32 internal constant SALT1 = bytes32(uint256(0x681dd));
    bytes32 internal constant SALT2 = bytes32(uint256(0x8995a));
    bytes32 internal constant SALT3 = bytes32(uint256(0x8cf17));

    address internal creator = makeAddr("creator");
    address internal feeTo = makeAddr("feeTo");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal stranger = makeAddr("stranger");
    address internal keeper = makeAddr("keeper");

    StubPortal internal portal = StubPortal(payable(HUB));
    CoinLauncher internal impl;
    CoinLauncherFactory internal factory;
    LauncherMockVaultFactory internal vaultFactory;
    LauncherMockTreasury internal treasury;

    function setUp() public virtual {
        vm.chainId(97);
        vm.warp(1_700_000_000);
        vm.etch(HUB, address(new StubPortal()).code);
        vm.etch(TOKEN_IMPL, address(new StubTaxToken()).code);
        portal.setTokenImpl(TOKEN_IMPL);
        portal.setQuote(address(0), true, BNB_PRICE);

        treasury = new LauncherMockTreasury(feeTo);
        impl = new CoinLauncher();
        address predictedFactory = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        vaultFactory = new LauncherMockVaultFactory(predictedFactory, HUB);
        factory = new CoinLauncherFactory(
            HUB, FLAP_GUARDIAN, address(vaultFactory), address(treasury), creator, TOKEN_IMPL, address(impl)
        );
        assertEq(address(factory), predictedFactory);
        portal.setLauncherFactoryMultiplier(address(factory), MULT_TENTH, true);
        vm.deal(creator, 10 ether);
    }

    /// @dev The default launch: 1,000,000,000 coin, 10% pool, 10% sold in 1,250 lots of 0.01 BNB (a raise of 12.5
    ///      BNB), 3% tax, 4 years of rewards. At the 0.1 multiplier the floor needs 1.25 BNB.
    function _cfg() internal pure returns (CoinConfig memory c) {
        c = CoinConfig({
            name: "MORE",
            symbol: "MORE",
            meta: "",
            totalSupply: 1_000_000_000e18,
            poolBps: 1000,
            presaleBps: 1000,
            lotCount: 1250,
            lotPrice: 0.01 ether,
            maxLotsPerWallet: 0,
            saleDuration: 3 days,
            taxBps: 300,
            rewardDuration: 4 * 365 days,
            salt: SALT0
        });
    }

    function _create(CoinConfig memory c) internal returns (CoinLauncher l) {
        vm.prank(creator);
        l = CoinLauncher(payable(portal.newLauncher{value: LOCK_FEE}(address(factory), abi.encode(c))));
    }

    function _createDefault() internal returns (CoinLauncher l) {
        l = _create(_cfg());
    }

    function _buy(CoinLauncher l, address who, uint32 n) internal {
        uint256 price = l.config().lotPrice;
        vm.deal(who, who.balance + price * n);
        vm.prank(who);
        l.buyLots{value: price * n}(n);
    }

    /// @dev Sells every lot: alice 500, bob 400, carol the rest.
    function _sellOut(CoinLauncher l) internal {
        uint256 total = l.config().lotCount;
        uint256 a = total * 2 / 5;
        uint256 b = total * 8 / 25;
        _buy(l, alice, uint32(a));
        _buy(l, bob, uint32(b));
        _buy(l, carol, uint32(total - a - b));
    }

    function _toDeadline(CoinLauncher l) internal {
        vm.warp(l.deadline());
    }

    function _coinOf(CoinLauncher l) internal view returns (ERC20) {
        return ERC20(l.expectedToken());
    }
}
