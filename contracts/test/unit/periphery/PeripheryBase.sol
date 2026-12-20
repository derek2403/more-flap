// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";

import {CoreFixture} from "../../utils/CoreFixture.sol";
import "../../../src/core/MoreTypes.sol";
import {MoreGateway} from "../../../src/periphery/MoreGateway.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";

/// @notice ERC-20 whose `transfer` calls back into an arbitrary target once armed (reentrancy tests).
contract HookToken is ERC20 {
    address public hookTarget;
    bytes public hookData;
    bool public hookRan;
    bool public hookSucceeded;
    bytes public hookReturn;

    function name() public pure override returns (string memory) {
        return "Hook";
    }

    function symbol() public pure override returns (string memory) {
        return "HOOK";
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(address target, bytes calldata data) external {
        hookTarget = target;
        hookData = data;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (hookTarget != address(0) && !hookRan) {
            hookRan = true;
            (hookSucceeded, hookReturn) = hookTarget.call(hookData);
        }
        return super.transfer(to, amount);
    }
}

/// @notice A v2-style market for the periphery tests: `leverageOpen = true`, bound with no minter and the gateway as
///         operator, opened by the `creator` straight through the registry.
abstract contract PeripheryBase is CoreFixture {
    MoreGateway internal gateway;
    address internal seedHolder = acct(20);

    uint256 internal constant SEED_LEV = 100e18;
    uint256 internal constant SEED_DOL = 50e18;

    function setUp() public virtual override {
        super.setUp();
        gateway = new MoreGateway(IMarketRegistry(address(registry)));
        _openV2(Tier.X2, bytes32("v2"), SEED_LEV, SEED_DOL);
        _user(alice);
        _user(bob);
    }

    /// @dev Creates, binds and seeds a v2 market the way `MarketFactory` does, leaving `pool`, `sp`, `sUSD`, `xT` set.
    function _openV2(Tier tier, bytes32 salt, uint256 lev, uint256 dol) internal {
        _create(tier, true, salt);
        vm.prank(creator);
        pool.bind(address(0), address(gateway));
        _seed(lev, dol, seedHolder, seedHolder);
    }

    /// @dev Gives `who` 1,000 stock and approves the gateway for stock, sUSD and xSTOCK and the pool and StabilityPool for direct calls.
    function _user(address who) internal {
        stock.mint(who, 1000e18);
        vm.startPrank(who);
        stock.approve(address(gateway), type(uint256).max);
        sUSD.approve(address(gateway), type(uint256).max);
        xT.approve(address(gateway), type(uint256).max);
        stock.approve(address(pool), type(uint256).max);
        sUSD.approve(address(sp), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev The zero-balance rule: the gateway holds nothing of the market's tokens.
    function _assertGatewayEmpty() internal view {
        assertEq(stock.balanceOf(address(gateway)), 0, "gateway stock");
        assertEq(sUSD.balanceOf(address(gateway)), 0, "gateway sUSD");
        assertEq(xT.balanceOf(address(gateway)), 0, "gateway xSTOCK");
        assertEq(usd.balanceOf(address(gateway)), 0, "gateway usd");
        assertEq(address(gateway).balance, 0, "gateway bnb");
    }
}
