// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "./LaunchMore.fork.t.sol";

/// @notice The launch fork scenarios on BNB Chain mainnet (chain 56). RPC: `BSC_RPC_URL`, default the public node.
///         Live Portal, token implementation, Token Dock, WBNB, PancakeSwap V2 router, Chainlink BNB/USD (pinned
///         to $450), USDT as the ERC-20 quote, the mainnet Flap Guardian. The bStock is a `MockBStock` with a
///         `MockFeed` at $130 and conversion goes through `MockSwapRouter`, as on testnet (BUILD-NOTES), so this
///         subclass runs every testnet scenario against the mainnet Portal. The scenarios with the real NVDAB, the
///         real Atlas feed and the PancakeSwap V3 routes (TEST-PLAN "both" rows, FM-01, FM-02) are in
///         `MainnetLaunch.BSC.fork.t.sol` and `MainnetRoutes.BSC.fork.t.sol` (base `MainnetForkBase.sol`).
contract LaunchBSCForkTest is LaunchForkMoreTest {
    address internal constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address internal constant NVDAB = 0x02Fca66C1D1aFB4E2A7884261eB00F63598a7436;

    function _usdQuote() internal pure override returns (address) {
        return USDT; // enabled at the Portal at $1 (read 2026-12-10)
    }

    function _chain()
        internal
        pure
        override
        returns (string memory, string memory, uint256, address, address, address, address)
    {
        return (
            "BSC_RPC_URL",
            "https://bsc-rpc.publicnode.com",
            56,
            0x9e27098dcD8844bcc6287a557E0b4D09C86B8a4b, // Flap Guardian (BNB Chain)
            0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c, // WBNB
            0x10ED43C718714eb63d5aA57B78B54704E256024E, // PancakeSwap V2 router
            0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE // Chainlink BNB/USD
        );
    }

    // ------------------------------------------------------------------
    // FM-01 a bStock is not an enabled Portal quote: our factory rejects it, and the Portal says so
    // ------------------------------------------------------------------

    function test_FM01_bStockQuoteNotEnabled() public {
        (bool en,) = IPortalReads(PORTAL).launchQuoteConfig(0, NVDAB);
        assertFalse(en, "NVDAB is not an enabled Portal quote");
        (bool enMock,) = IPortalReads(PORTAL).launchQuoteConfig(0, address(stock));
        assertFalse(enMock, "nor is our bStock");
        LaunchConfig memory c = _cfg(_mineSalt());
        c.quoteToken = address(stock);
        c.quoteBudget = 300e18;
        stock.mint(creator, c.backingStock + c.feeStock + c.quoteBudget);
        vm.deal(creator, 1 ether);
        vm.prank(creator);
        stock.approve(address(lf), type(uint256).max);
        (bool ok, bytes memory ret) = _revertData(
            creator,
            PORTAL,
            IPortal(PORTAL).SALT_LOCK_FEE(),
            abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c)))
        );
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(MarketLauncherFactory.QuoteNotAllowed.selector, address(stock)));
    }
}
