// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./MainnetForkBase.sol";

interface IMainnetV2Pair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

interface IMainnetV2Router {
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
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
}

interface IMainnetTaxBalances {
    function feeQuoteBalance() external view returns (uint256);
    function marketQuoteBalance() external view returns (uint256);
    function commissionQuoteBalance() external view returns (uint256);
}

/// @notice Launch helpers for the mainnet scenarios (the `F2X` fixture of TEST-PLAN §2 with the real NVDAB).
abstract contract MainnetLaunchBase is MainnetForkBase {
    bytes32 internal constant LAUNCHER_CREATED = keccak256("FlapNewLauncherCreated(address,address,address,string)");
    bytes32 internal constant LAUNCHED = keccak256("FlapDirectLaunched(address,uint8,address,bytes32,bytes)");
    bytes32 internal constant SPLIT = keccak256("RevenueSplit(uint256,uint256,uint256,uint256)");

    MarketLauncher internal launcher;
    MarketVault internal vault;
    LeveragePool internal pool;
    StabilityPool internal sp;
    address internal token;

    function _cfg(bytes32 salt) internal pure returns (LaunchConfig memory c) {
        c = LaunchConfig({
            stock: NVDAB,
            tier: Tier.X2,
            name: "NVIDIA 2x",
            symbol: "NVDA2X",
            meta: "bafkreimorenvda2x",
            salt: salt,
            quoteToken: address(0),
            quoteBudget: 45e18,
            backingStock: 154e18,
            feeStock: 7.7e18,
            capacityUsd: 100_000e18,
            initialNav: 1e18,
            taxBps: 100,
            window: 3 days
        });
    }

    /// @dev Creates a launch through the Portal; ERC-20 quotes are dealt and approved, native is sent as value.
    function _createLaunch(LaunchConfig memory c) internal returns (MarketLauncher l, Vm.Log[] memory logs) {
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        _give(creator, c.backingStock + c.feeStock);
        bool native = c.quoteToken == address(0);
        if (!native) deal(c.quoteToken, creator, c.quoteBudget);
        vm.deal(creator, fee + (native ? c.quoteBudget : 0) + 1 ether);
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        if (!native) IERC20(c.quoteToken).approve(address(lf), c.quoteBudget);
        vm.recordLogs();
        l = MarketLauncher(
            payable(IPortal(PORTAL).newLauncher{value: fee + (native ? c.quoteBudget : 0)}(address(lf), abi.encode(c)))
        );
        logs = vm.getRecordedLogs();
        vm.stopPrank();
    }

    function _escrow(MarketLauncher l, address who, uint8 side, uint256 amount) internal {
        _give(who, amount);
        vm.startPrank(who);
        stock.approve(address(lf), amount);
        lf.escrow(address(l), side, amount);
        vm.stopPrank();
    }

    function _escrowF2X(MarketLauncher l) internal {
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _escrow(l, carol, SIDE_DOLLAR, 240e18);
        _escrow(l, dave, SIDE_DOLLAR, 160e18);
    }

    /// @dev Creates, escrows and opens `c` (F2X escrows); sets launcher, pool, sp, vault, token.
    function _open(LaunchConfig memory c) internal returns (Vm.Log[] memory openLogs) {
        (launcher,) = _createLaunch(c);
        _escrowF2X(launcher);
        _warp(launcher.deadline() + 1);
        assertEq(launcher.openBlocker(), 0, "open blocker");
        vm.recordLogs();
        vm.prank(keeper);
        launcher.open();
        openLogs = vm.getRecordedLogs();
        (address p, address s,,, address v) = launcher.market();
        pool = LeveragePool(p);
        sp = StabilityPool(s);
        vault = MarketVault(payable(v));
        token = launcher.token();
    }

    function _openF2X() internal returns (Vm.Log[] memory) {
        return _open(_cfg(_mineSalt()));
    }

    function _approx(uint256 a, uint256 b, uint256 tol, string memory err) internal pure {
        uint256 d = a > b ? a - b : b - a;
        require(d <= tol, err);
    }

    function _xSupply() internal view returns (uint256) {
        return IERC20(pool.leverageToken()).totalSupply();
    }

    /// @dev Trades the market token on its Flap V2 pool (native quote) until the processor holds the vault's share.
    function _generateTax(address proc) internal {
        _warp(block.timestamp + 601);
        vm.deal(trader, 1000 ether);
        vm.startPrank(trader);
        _buy(20 ether);
        for (uint256 i; i < 60; ++i) {
            if (IMainnetTaxBalances(proc).marketQuoteBalance() > 0) break;
            uint256 amt = IERC20(token).balanceOf(trader) * 30 / 100;
            if (amt == 0) break;
            uint256 b0 = trader.balance;
            _sell(amt);
            uint256 got = trader.balance - b0;
            if (got > 0) _buy(got * 90 / 100);
        }
        vm.stopPrank();
    }

    function _buy(uint256 bnb) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (WBNB, token);
        IMainnetV2Router(V2_ROUTER).swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnb}(
            0, path, trader, block.timestamp + 600
        );
    }

    function _sell(uint256 amount) internal {
        IERC20(token).approve(V2_ROUTER, amount);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (token, WBNB);
        IMainnetV2Router(V2_ROUTER)
            .swapExactTokensForETHSupportingFeeOnTransferTokens(amount, 0, path, trader, block.timestamp + 600);
    }

    /// @dev Calls `target` with `data` as `from` (value `v`) and returns the revert data.
    function _revertData(address from, address target, uint256 v, bytes memory data)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.prank(from);
        (ok, ret) = target.call{value: v}(data);
    }
}
