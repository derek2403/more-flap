// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./MainnetLaunchBase.sol";
import {CycleReport} from "../../src/launch/interfaces/IMarketVault.sol";

/// @notice FM-02 (TEST-PLAN §6.2): the PancakeSwap V3 routes with the real NVDAB, priced by the live Atlas and
///         Chainlink answers. One $1,000 tax-conversion chunk through the SmartRouter for `[WBNB, USDT, NVDAB]`
///         fees `[100, 2500]` and for `[USDT, NVDAB]` fee `[2500]` (100 bps oracle minimum, chunk cap, cooldown);
///         one core sell-zone DEX chunk NVDAB→USDT through the 0.25% pool (100 bps). The V2 pair
///         `0x9540E735…acc2` is shown, with a read-only quote, to fail the same minimum.
contract MainnetRoutesBSCForkTest is MainnetLaunchBase {
    bytes32 internal constant CONVERTED = keccak256("Converted(uint256,uint256,uint256,uint256,uint256)");
    bytes32 internal constant REBALANCED =
        keccak256("Rebalanced(uint8,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");

    struct Conv {
        uint256 quoteIn;
        uint256 out;
        uint256 minOut;
        uint256 qUsd;
        uint256 price;
    }

    function _converted(Vm.Log[] memory logs) internal view returns (Conv memory c, bool seen) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(vault) || logs[i].topics[0] != CONVERTED) continue;
            (c.quoteIn, c.out, c.minOut, c.qUsd, c.price) =
                abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256));
            seen = true;
        }
    }

    /// @dev One cycle; checks the conversion against the $1,000 cap and the 100 bps oracle minimum.
    function _cycleAndCheck(uint256 expectQUsd) internal returns (Conv memory c) {
        vm.recordLogs();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        emit log_named_uint("skippedMask", r.skippedMask);
        bool seen;
        (c, seen) = _converted(vm.getRecordedLogs());
        assertTrue(seen, "Converted: the SmartRouter output met the oracle minimum");
        assertEq(r.quoteIn, c.quoteIn, "report = event");
        assertEq(c.qUsd, expectQUsd, "quote priced by its feed");
        assertEq(c.price, uint256(liveNvdab), "NVDAB priced by the live Atlas answer");
        uint256 usdIn = c.quoteIn * c.qUsd / 1e18;
        _approx(usdIn, 1000e18, 1e6, "one full $1,000 chunk");
        uint256 minOut = (usdIn * 9900 * 1e18 + c.price * 10_000 - 1) / (c.price * 10_000);
        _approx(c.minOut, minOut, 1, "minOut = usdIn / P x (1 - 100 bps)");
        assertGe(c.out, c.minOut, "output >= minOut");
        emit log_named_uint("chunk NVDAB out", c.out);
        emit log_named_uint("chunk minOut", c.minOut);
        emit log_named_uint("margin over minOut (bps)", (c.out - c.minOut) * 10_000 / c.minOut);
    }

    /// @dev Cooldown: an immediate second cycle converts nothing. After the cooldown the next chunk is tried again;
    ///      on a fork nobody arbitrages the V3 pool back after the first chunk, so that chunk either converts or is
    ///      skipped with `OutputLow` (the oracle minimum doing its job). Returns true when it converted.
    function _checkCooldown() internal returns (bool convertedAgain) {
        vm.prank(keeper);
        assertEq(vault.cycle().quoteIn, 0, "cooldown: no second chunk");
        _warp(block.timestamp + 300);
        vm.recordLogs();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (r.quoteIn > 0) return true;
        assertTrue(r.skippedMask & (1 << 5) != 0, "after the cooldown the conversion step ran");
        bytes4 sel = bytes4(keccak256("OutputLow(uint256,uint256)"));
        bool low;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(vault) || logs[i].topics[0] != keccak256("StepSkipped(uint8,bytes)")) {
                continue;
            }
            (uint8 step, bytes memory reason) = abi.decode(logs[i].data, (uint8, bytes));
            if (step == 5 && reason.length >= 4 && bytes4(reason) == sel) {
                low = true;
                (, uint256 out, uint256 minOut) = abi.decode(abi.encodePacked(bytes28(0), reason), (bytes32, uint256, uint256));
                emit log_named_uint("2nd chunk out (OutputLow)", out);
                emit log_named_uint("2nd chunk minOut", minOut);
            }
        }
        assertTrue(low, "2nd chunk skipped only because the V3 output was under the 100 bps minimum");
    }

    // ------------------------------------------------------------------
    // FM-02 (a) native revenue: [WBNB, USDT, NVDAB], fees [100, 2500]
    // ------------------------------------------------------------------

    function test_FM02a_nativeConversionV3() public {
        _openF2X();
        _pinLive();
        vm.deal(address(this), 10 ether);
        (bool ok,) = address(vault).call{value: 10 ether}("");
        assertTrue(ok, "native revenue booked by receive");
        uint256 nv0 = stock.balanceOf(address(vault));
        Conv memory c = _cycleAndCheck(uint256(liveBnb) * 1e10);
        assertGe(stock.balanceOf(address(vault)) + 1, nv0, "vault kept or staked the NVDAB");
        assertEq(IERC20(WBNB).allowance(address(vault), SMART_ROUTER), 0, "approval reset");
        assertGt(c.out, 0);
        _checkCooldown();
    }

    // ------------------------------------------------------------------
    // FM-02 (b) USDT revenue: [USDT, NVDAB], fee [2500]; the same chunk through V2 would fail minOut
    // ------------------------------------------------------------------

    function test_FM02b_usdtConversionV3() public {
        LaunchConfig memory cfg = _cfg(_mineSalt());
        cfg.quoteToken = USDT;
        cfg.quoteBudget = 20_000e18;
        _open(cfg);
        _pinLive();
        deal(USDT, address(this), 5000e18);
        IERC20(USDT).transfer(address(vault), 5000e18);
        (bool ok,) = address(vault).call("");
        assertTrue(ok, "ERC-20 revenue booked by the ping");
        Conv memory c = _cycleAndCheck(1e18);
        assertEq(c.quoteIn, 1000e18, "1,000 USDT in");
        assertEq(IERC20(USDT).allowance(address(vault), SMART_ROUTER), 0, "approval reset");

        // read-only: the V2 pair cannot fill the same chunk at the minimum
        address[] memory path = new address[](2);
        (path[0], path[1]) = (USDT, NVDAB);
        uint256 v2Out = IMainnetV2Router(V2_ROUTER).getAmountsOut(c.quoteIn, path)[1];
        emit log_named_uint("V2 quote for the same chunk (NVDAB)", v2Out);
        assertLt(v2Out, c.minOut, "the V2 route would fail minOut");
        _checkCooldown();
    }

    // ------------------------------------------------------------------
    // FM-02 (c) core sell-zone DEX chunk NVDAB -> USDT through the 0.25% V3 pool (100 bps, $5,000 cap)
    // ------------------------------------------------------------------

    function test_FM02c_coreSellChunkV3() public {
        _openF2X();
        // empty the StabilityPool so the sell zone has to use the DEX
        address[] memory a = new address[](2);
        (a[0], a[1]) = (carol, dave);
        launcher.settleMany(a);
        vm.startPrank(carol);
        vault.unstake(sp.depositOf(carol));
        vm.stopPrank();
        vm.startPrank(dave);
        vault.unstake(sp.depositOf(dave));
        vm.stopPrank();
        assertEq(sp.totalDeposits(), 0, "SP empty");

        // -12%: 2x moves into its sell zone (a step under the 15% guard, accepted at once)
        _pinNvdab(114.4e18);
        uint256 c0 = pool.collateral();
        uint256 u0 = pool.reserveBalance();
        vm.recordLogs();
        pool.rebalance();
        (uint256 dexIn, uint256 dexOut, uint256 P) = _rebalanced(vm.getRecordedLogs());
        assertEq(P, 114.4e18, "rebalanced at the oracle price");
        assertGt(dexIn, 0, "sold a DEX chunk");
        assertLe(dexIn * P / 1e18, 5000e18, "chunk cap $5,000");
        uint256 minOut = (dexIn * P / 1e18 * 9900 + 9999) / 10_000;
        assertGe(dexOut, minOut, "output >= the 100 bps oracle minimum");
        uint256 minAtLive = dexIn * uint256(liveNvdab) / 1e18 * 9900 / 10_000;
        emit log_named_uint("core chunk NVDAB in", dexIn);
        emit log_named_uint("core chunk USDT out", dexOut);
        emit log_named_uint("minOut at the live Atlas price", minAtLive);
        assertGe(dexOut, minAtLive, "also above the minimum at the live Atlas price");
        assertEq(pool.collateral(), c0 - dexIn, "collateral down by the chunk");
        assertEq(pool.reserveBalance(), u0 + dexOut, "reserve up by the output");
        assertEq(IERC20(USDT).balanceOf(address(pool)), u0 + dexOut, "USDT held by the pool");
        assertEq(IERC20(NVDAB).allowance(address(pool), SMART_ROUTER), 0, "approval reset");

        // V2 read-only: the empty pair would fail the same minimum
        address[] memory path = new address[](2);
        (path[0], path[1]) = (NVDAB, USDT);
        assertLt(IMainnetV2Router(V2_ROUTER).getAmountsOut(dexIn, path)[1], minOut, "V2 fails minOut");

        // cooldown: a second rebalance inside 300 s has no route (SP empty, DEX cooling down)
        if (pool.state().leverage > 2e18 + 0.05e18) {
            vm.expectRevert();
            pool.rebalance();
        }
        _warp(block.timestamp + 300);
        assertEq(uint256(pool.lastDexTime()) + 300, block.timestamp, "cooldown measured from the last chunk");
    }

    function _rebalanced(Vm.Log[] memory logs) internal view returns (uint256 dexIn, uint256 dexOut, uint256 P) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(pool) || logs[i].topics[0] != REBALANCED) continue;
            (, P,,, dexIn, dexOut,,) =
                abi.decode(logs[i].data, (uint8, uint256, uint256, uint256, uint256, uint256, uint256, uint256));
        }
    }
}
