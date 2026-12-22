// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoreFixture} from "../../utils/CoreFixture.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import "../../../src/core/MoreTypes.sol";
import {MoreGateway} from "../../../src/periphery/MoreGateway.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {SettlementVault} from "../../../src/periphery/SettlementVault.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";

/// @notice Coin whose transfers to a blocked account revert (a stake refund that cannot be paid).
contract BlockableCoin is MockERC20 {
    mapping(address => bool) public blocked;

    constructor() MockERC20("MORE", "MORE", 18) {}

    function setBlocked(address who, bool on) external {
        blocked[who] = on;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(!blocked[to], "blocked");
        return super.transfer(to, amount);
    }
}

/// @notice The v2 factory wired to the real registry, gateway, lens and a plain ERC-20 as the platform coin.
abstract contract MarketFactoryBase is CoreFixture {
    uint256 internal constant STAKE = 1_000_000e18;
    uint256 internal constant LEV = 100e18;
    uint256 internal constant DOL = 50e18;

    MoreGateway internal gateway;
    SettlementVault internal sv;
    MarketFactory internal factory;
    MockERC20 internal stakeCoin;

    function setUp() public virtual override {
        super.setUp();
        stakeCoin = _platformCoin();
        gateway = new MoreGateway(IMarketRegistry(address(registry)));
        sv = new SettlementVault(address(registry));
        factory = _deployFactory(address(stakeCoin));
        _fundCreator(alice);
        _fundCreator(bob);
    }

    function _deployFactory(address coin_) internal returns (MarketFactory f) {
        f = new MarketFactory(
            address(registry),
            address(gateway),
            coin_,
            address(sv),
            address(risk),
            address(lens),
            address(timelock),
            guardian,
            multisig
        );
        vm.startPrank(address(timelock));
        registry.setCreator(address(f), true);
        registry.setCloser(address(f));
        vm.stopPrank();
    }

    /// @dev Gives `who` five launch stakes of coin (the bond grows with each open pool of the stock) and 1,000 stock,
    ///      and approves the factory, gateway and vault.
    function _fundCreator(address who) internal {
        _fundCreatorWith(who, address(stakeCoin), address(factory));
    }

    function _fundCreatorWith(address who, address coin_, address f) internal {
        MockERC20(coin_).mint(who, 5 * STAKE);
        stock.mint(who, 1000e18);
        vm.startPrank(who);
        MockERC20(coin_).approve(f, type(uint256).max);
        stock.approve(f, type(uint256).max);
        stock.approve(address(gateway), type(uint256).max);
        vm.stopPrank();
    }

    function _open(address who) internal returns (address p) {
        return _openTier(who, Tier.X2);
    }

    function _openTier(address who, Tier tier) internal returns (address p) {
        vm.prank(who);
        p = factory.createMarket(address(stock), tier, LEV, DOL, 0);
        _use(p);
    }

    /// @dev Points the fixture's handles at `p`.
    function _use(address p) internal {
        pool = LeveragePoolHandle.at(p);
        sp = LeveragePoolHandle.spOf(registry, p);
        sUSD = LeveragePoolHandle.sOf(registry, p);
        xT = LeveragePoolHandle.xOf(registry, p);
    }

    function _approveHolder(address who) internal {
        vm.startPrank(who);
        sUSD.approve(address(sv), type(uint256).max);
        xT.approve(address(sv), type(uint256).max);
        sUSD.approve(address(gateway), type(uint256).max);
        xT.approve(address(gateway), type(uint256).max);
        vm.stopPrank();
    }

    function _info(address p) internal view returns (IMarketFactory.Market memory) {
        return factory.marketInfo(p);
    }

    /// @dev The factory's coin balance is exactly the stakes it holds plus the refunds it owes.
    function _assertStakeBooks() internal view {
        assertEq(stakeCoin.balanceOf(address(factory)), factory.totalStaked() + factory.totalOwed(), "stake books");
    }

    /// @dev Pushes the same price now (keeps the feed fresh after a warp).
    function _fresh() internal {
        (, int256 a,,,) = feed.latestRoundData();
        feed.pushPrice(a);
    }

    function _asTimelock() internal {
        vm.prank(address(timelock));
    }
}

import {LeveragePool} from "../../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";
import {DollarToken} from "../../../src/core/DollarToken.sol";
import {LeverageToken} from "../../../src/core/LeverageToken.sol";
import {MarketRegistry} from "../../../src/core/MarketRegistry.sol";

/// @dev Typed lookups of a market's contracts from its pool address.
library LeveragePoolHandle {
    function at(address p) internal pure returns (LeveragePool) {
        return LeveragePool(p);
    }

    function spOf(MarketRegistry r, address p) internal view returns (StabilityPool) {
        return StabilityPool(r.stabilityPoolOf(p));
    }

    function sOf(MarketRegistry r, address p) internal view returns (DollarToken) {
        return DollarToken(r.marketAt(r.marketIndexPlusOne(p) - 1).addrs.dollarToken);
    }

    function xOf(MarketRegistry r, address p) internal view returns (LeverageToken) {
        return LeverageToken(r.marketAt(r.marketIndexPlusOne(p) - 1).addrs.leverageToken);
    }
}
