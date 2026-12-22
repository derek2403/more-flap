// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {Tier} from "../../../src/core/MoreTypes.sol";
import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import {MockV2EthRouter} from "../coin/mocks/MockV2EthRouter.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {CoinVaultInit} from "../../../src/coin/CoinTypes.sol";
import {RevenueDistributor} from "../../../src/revenue/RevenueDistributor.sol";

/// @notice V2 router stand-in for `RevenueDistributor.convert`: pays one wei of BNB per wei of stock.
contract StockToBnbRouter is MockV2EthRouter {
    constructor(MockERC20 token) MockV2EthRouter(token, address(123)) {}

    function swapExactTokensForETH(uint256 amount, uint256, address[] calldata path, address to, uint256)
        external
        returns (uint256[] memory amounts)
    {
        require(path[path.length - 1] == weth);
        SafeTransferLib.safeTransferFrom(path[0], msg.sender, address(this), amount);
        SafeTransferLib.safeTransferETH(to, amount);
        amounts = new uint256[](path.length);
    }
}

/// @notice A contract that claims to be a pool of `stock` but is not in the registry.
contract FakePool {
    address public immutable stock;

    constructor(address s) {
        stock = s;
    }

    function donateCollateral(uint256) external {}
}

/// @notice The revenue setup of `RevenueDistributor.t.sol`: the real factory, a CoinVault clone, an active
///         distributor and one market opened by alice (`p`), for the review-fix tests and the invariant suite.
abstract contract RevenueBase is MarketFactoryBase {
    RevenueDistributor internal dist;
    CoinVault internal cv;
    StockToBnbRouter internal router;
    address internal p;
    address internal asset;
    uint256 internal constant PART = 0.003 ether;
    address internal constant FOUNDER_A = address(0xF001);
    address internal constant FOUNDER_B = address(0xF002);

    function setUp() public virtual override {
        vm.chainId(97);
        super.setUp();
        asset = address(stock);
        router = new StockToBnbRouter(stakeCoin);
        vm.deal(address(router), 1000 ether);
        CoinVault impl = new CoinVault(address(registry), address(treasury), address(router), FOUNDER_A, FOUNDER_B);
        cv = CoinVault(payable(LibClone.clone(address(impl))));
        cv.initialize(CoinVaultInit(address(stakeCoin), alice, 100e18, 500e18, 365 days));
        dist = new RevenueDistributor(treasury, factory, cv);
        _asTimelock();
        treasury.setRevenueDistributor(address(dist));
        p = _open(alice);
        _approveHolder(alice);
        _approveHolder(bob);
    }

    /// @dev Bob mints 10 stock of xSTOCK through the gateway (fee 0.04 stock, eligible platform share 0.01).
    function _trade() internal returns (uint256 x) {
        vm.prank(bob);
        x = gateway.depositLeverage(p, 10e18, 0);
    }

    /// @dev Alice opens a configured market with creator fee `fee` and points the handles at it.
    function _custom(uint8 fee) internal {
        vm.prank(alice);
        p = factory.createConfiguredMarket(asset, Tier.X1_5, 100e18, 25e18, 0, 8, 6, fee);
        _use(p);
        _approveHolder(bob);
    }

    /// @dev Pauses `pool`'s mints (pauser), marks the pause and waits the timelock's delay: a draw may then run.
    function _markedPause(address pool_) internal returns (bytes32 mark) {
        vm.prank(multisig);
        registry.setMarketMintPaused(pool_, true);
        mark = dist.markPaused(pool_);
        vm.warp(block.timestamp + timelock.getMinDelay());
        _fresh();
    }

    /// @dev The distributor's stock balance is exactly what it owes, and no allowance is left behind.
    function _balanced() internal view {
        assertEq(
            stock.balanceOf(address(dist)),
            dist.outstanding(asset) + dist.founderDue(asset, 0) + dist.founderDue(asset, 1) + dist.pendingBuyback(asset)
                + dist.reserve(asset),
            "stock books"
        );
        assertEq(stock.allowance(p, address(dist)), 0, "pool allowance");
        assertEq(stock.allowance(address(dist), address(router)), 0, "router allowance");
        assertEq(stock.allowance(address(dist), p), 0, "donation allowance");
    }
}
