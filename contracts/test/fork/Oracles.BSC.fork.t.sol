// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {MedianFeed} from "../../src/oracles/MedianFeed.sol";
import {PythFeedAdapter} from "../../src/oracles/PythFeedAdapter.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {ResilientFeed} from "../../src/oracles/ResilientFeed.sol";

/// @notice MedianFeed and ResilientFeed against the live BSC mainnet sources, at the latest block. Nothing is broadcast.
///         Skips when `SKIP_FORK=true` or the fork cannot be created.
contract OraclesBSCForkTest is Test {
    address internal constant ATLAS_NVDAB_USD = 0xf25Af12920D408bAf6211e9e90eDa89DF3D8CCDa; // 18 decimals
    address internal constant APRO_NVDAB_USD = 0x310EFC9Fefe89B8085F89E91Ac782Bef6416499E; // 8 decimals
    address internal constant CHAINLINK_NVDA_USD = 0xea5c2Cbb5cD57daC24E26180b19a929F3E9699B8; // 8 decimals
    address internal constant PYTH = 0x4D7E825f80bDf85e913E0DD2A2D54927e9dE1594;
    bytes32 internal constant PYTH_NVDA_USD = 0xb1073854ed24cbc755dc527418f52b7d271f6cc967bbf8d8129112b18860a593;

    PythFeedAdapter internal pyth;

    function setUp() public {
        if (vm.envOr("SKIP_FORK", false)) {
            vm.skip(true);
            return;
        }
        try vm.createSelectFork(vm.envOr("BSC_RPC_URL", string("https://bsc-rpc.publicnode.com"))) returns (uint256) {}
        catch {
            vm.skip(true);
            return;
        }
        pyth = new PythFeedAdapter(PYTH, PYTH_NVDA_USD, 100, 120, "PYTH NVDA/USD");
    }

    function _log(string memory name, address f) internal view {
        (bool ok, bytes memory ret) = f.staticcall(abi.encodeWithSignature("latestRoundData()"));
        if (!ok) {
            console2.log(name, "reverts");
            return;
        }
        (, int256 answer,, uint256 at,) = abi.decode(ret, (uint80, int256, uint256, uint256, uint80));
        console2.log(name, "raw answer:", uint256(answer));
        console2.log(name, "age in seconds:", block.timestamp - at);
    }

    /// @dev Shows the live state of each source.
    function test_fork_liveSources() public view {
        _log("Atlas NVDAB/USD", ATLAS_NVDAB_USD);
        _log("Pyth NVDA/USD (on chain)", address(pyth));
    }

    /// @dev APRO is the second live NVDAB source on BSC, but it lets only allowlisted contracts read it.
    ///      An unlisted contract gets "No access", so MedianFeed cannot use it at any age and refuses with one
    ///      source.
    ///      When APRO adds MedianFeed to its allowlist, this test fails at the first check: then change it
    ///      to expect two sources.
    function test_fork_atlasPlusApro_needsAllowlist() public {
        (bool ok, bytes memory ret) = APRO_NVDAB_USD.staticcall(abi.encodeWithSignature("latestRoundData()"));
        assertFalse(ok, "APRO lets this contract read; update the test");
        console2.log("APRO revert reason length:", ret.length);
        address[] memory f = new address[](2);
        (f[0], f[1]) = (ATLAS_NVDAB_USD, APRO_NVDAB_USD);
        uint256[] memory t = new uint256[](2);
        (t[0], t[1]) = (1 days, 2 hours);
        MedianFeed m = new MedianFeed("MEDIAN NVDAB/USD", f, t, 2, 200, 100);
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.NotEnoughSources.selector, 1, 2));
        m.latestRoundData();
    }

    /// @dev Atlas and Pyth only: Pyth on BSC is stale unless someone pushes updates. The adapter refuses a Pyth
    ///      price older than its own 120 s, so the median has one source at any age and refuses.
    function test_fork_atlasPlusStalePyth_refuses() public {
        address[] memory f = new address[](2);
        (f[0], f[1]) = (ATLAS_NVDAB_USD, address(pyth));
        uint256[] memory t = new uint256[](2);
        (t[0], t[1]) = (1 days, 1 days);
        MedianFeed m = new MedianFeed("MEDIAN NVDAB/USD", f, t, 2, 200, 100);
        (bool atlasOk, bool atlasLive,,) = m.readSource(0);
        (bool pythOk,,,) = m.readSource(1);
        console2.log("Atlas usable:", atlasOk);
        console2.log("Atlas live:", atlasLive);
        console2.log("Pyth usable:", pythOk);
        if (!atlasOk || !pythOk) {
            vm.expectRevert();
            m.latestRoundData();
        }
    }

    /// @dev Real Atlas, the real Pyth adapter (stale) and a third source that copies Atlas's price.
    ///      The median works on two sources and skips stale Pyth.
    function test_fork_threeSources_skipsStalePyth() public {
        (, int256 atlas,,,) = MockFeed(ATLAS_NVDAB_USD).latestRoundData();
        MockFeed third = new MockFeed(8, "THIRD NVDAB/USD", atlas / 1e10, address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (ATLAS_NVDAB_USD, address(pyth), address(third));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 days, 1 hours, 1 hours);
        MedianFeed m = new MedianFeed("MEDIAN NVDAB/USD", f, t, 2, 200, 100);
        (bool atlasOk, bool atlasLive,, uint256 atlasAt) = m.readSource(0);
        vm.assume(atlasOk && atlasLive); // Atlas itself is more than a day old: nothing to show
        (uint256 price, uint256 at, uint256 used, bool live) = m.read();
        console2.log("median x1e18:", price);
        console2.log("sources used:", used);
        assertTrue(live);
        (bool pythOk,,,) = m.readSource(1);
        if (!pythOk) {
            assertEq(used, 2, "stale Pyth is refused by its adapter");
            assertEq(at, atlasAt, "the older of Atlas and the fresh third source");
        }
        assertApproxEqRel(price, uint256(atlas), 1e14, "median equals Atlas within 0.01%");
        uint256 g = gasleft();
        m.latestRoundData();
        console2.log("gas for one median read:", g - gasleft());
    }

    // ------------------------------------------------------------------
    // ResilientFeed, set up as Venus does for NVDAB: Atlas main, APRO pivot, no fallback, +-5%
    // ------------------------------------------------------------------

    function _resilient() internal returns (ResilientFeed) {
        return new ResilientFeed(
            "RESILIENT NVDAB/USD",
            ATLAS_NVDAB_USD,
            APRO_NVDAB_USD,
            address(0),
            [uint256(1 days), 2 hours, 0],
            0.95e18,
            1.05e18
        );
    }

    /// @dev Today the feed refuses: APRO does not let an unlisted contract read it.
    function test_fork_resilient_refusesUntilAproAllowlists() public {
        ResilientFeed r = _resilient();
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, true, false, false));
        r.latestRoundData();
    }

    /// @dev Simulates the allowlist: APRO's live answer, read as a wallet, is served to every caller.
    function test_fork_resilient_withAllowlist_returnsAtlas() public {
        vm.prank(address(0xA11CE), address(0xA11CE));
        (bool ok, bytes memory ret) = APRO_NVDAB_USD.staticcall(abi.encodeWithSignature("latestRoundData()"));
        assertTrue(ok, "a wallet can read APRO");
        vm.mockCall(APRO_NVDAB_USD, abi.encodeWithSignature("latestRoundData()"), ret);
        (, int256 aproAnswer,, uint256 aproAt,) = abi.decode(ret, (uint80, int256, uint256, uint256, uint80));
        (, int256 atlasAnswer,, uint256 atlasAt,) = MockFeed(ATLAS_NVDAB_USD).latestRoundData();

        ResilientFeed r = _resilient();
        (uint256 price, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        console2.log("Atlas x1e18:", uint256(atlasAnswer));
        console2.log("APRO x1e18:", uint256(aproAnswer) * 1e10);
        console2.log("APRO age, s:", block.timestamp - aproAt);
        console2.log("returned x1e18:", price);
        console2.log("returned age, s:", block.timestamp - at);
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        assertEq(price, uint256(atlasAnswer), "Atlas's price");
        // Live tier: Atlas's time. Otherwise (APRO or Atlas past its max age) the older of the two.
        assertEq(at, live ? atlasAt : (atlasAt < aproAt ? atlasAt : aproAt), "honest time");
        uint256 g = gasleft();
        r.latestRoundData();
        console2.log("gas for one read:", g - gasleft());
    }

    // ------------------------------------------------------------------
    // Full set-up: Atlas main, APRO pivot, Chainlink NVDA/USD fallback
    // ------------------------------------------------------------------

    /// @dev Chainlink's NVDA/USD updates in US market hours only, so its fallback age must cover a long
    ///      weekend (Friday close to Tuesday open is about 89.5 h).
    function _full() internal returns (ResilientFeed) {
        return new ResilientFeed(
            "RESILIENT NVDAB/USD",
            ATLAS_NVDAB_USD,
            APRO_NVDAB_USD,
            CHAINLINK_NVDA_USD,
            [uint256(1 days), 2 hours, 4 days],
            0.95e18,
            1.05e18
        );
    }

    function _allowApro() internal {
        vm.prank(address(0xA11CE), address(0xA11CE));
        (bool ok, bytes memory ret) = APRO_NVDAB_USD.staticcall(abi.encodeWithSignature("latestRoundData()"));
        assertTrue(ok);
        vm.mockCall(APRO_NVDAB_USD, abi.encodeWithSignature("latestRoundData()"), ret);
    }

    function test_fork_chainlinkSource() public view {
        _log("Chainlink NVDA/USD", CHAINLINK_NVDA_USD);
        assertEq(MockFeed(CHAINLINK_NVDA_USD).decimals(), 8);
    }

    /// @dev Today, without APRO access: rule 3 checks Atlas against Chainlink and returns Atlas.
    function test_fork_full_today_atlasCheckedByChainlink() public {
        ResilientFeed r = _full();
        (uint256 price, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        (, int256 atlas,, uint256 atlasAt,) = MockFeed(ATLAS_NVDAB_USD).latestRoundData();
        (,,, uint256 clAt,) = MockFeed(CHAINLINK_NVDA_USD).latestRoundData();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.MainCheckedByFallback), "APRO blocked: rule 3");
        assertEq(price, uint256(atlas));
        assertEq(at, live ? atlasAt : (atlasAt < clAt ? atlasAt : clAt), "honest time");
        console2.log("live tier:", live);
        console2.log("returned x1e18 (Atlas):", price);
    }

    /// @dev With APRO access: rule 1 returns Atlas, checked by APRO.
    function test_fork_full_withApro_rule1() public {
        _allowApro();
        ResilientFeed r = _full();
        (,, ResilientFeed.Choice c,) = r.read();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
    }

    /// @dev Atlas down, APRO allowed: rule 2 returns Chainlink if it agrees with APRO.
    function test_fork_full_atlasDown_rule2() public {
        _allowApro();
        vm.mockCallRevert(ATLAS_NVDAB_USD, abi.encodeWithSignature("latestRoundData()"), "down");
        ResilientFeed r = _full();
        (uint256 price,, ResilientFeed.Choice c,) = r.read();
        (, int256 cl,,,) = MockFeed(CHAINLINK_NVDA_USD).latestRoundData();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Fallback));
        assertEq(price, uint256(cl) * 1e10);
    }
}
