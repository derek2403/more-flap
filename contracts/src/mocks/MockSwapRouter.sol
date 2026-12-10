// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "solady/auth/Ownable.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {ISmartRouter} from "../interfaces/ISmartRouter.sol";

/// @title MockSwapRouter
/// @notice Testnet-only stand-in for the PancakeSwap routers in FlapConfig routes (SPEC-FLAP §17): fills at the
///         feeds' prices minus `spreadBps` from a mock-bStock balance the owner funds. Never deployed on mainnet.
contract MockSwapRouter is Ownable {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    /// @notice Wrapped native token (priced by the BNB/USD feed).
    address public immutable wbnb;
    /// @notice BNB/USD feed.
    address public immutable bnbUsdFeed;

    /// @notice USD feed of each output stock.
    mapping(address => address) public stockFeed;
    /// @notice Spread kept on each fill, bps.
    mapping(address => uint16) public spreadBps;

    error InsufficientOutput();
    error Expired();
    error UnknownStock();
    error BadPath();
    error BadPrice();

    /// @param wbnb_ Wrapped native token.
    /// @param bnbUsdFeed_ BNB/USD AggregatorV3.
    /// @param owner_ Owner (funds the router, sets stocks).
    constructor(address wbnb_, address bnbUsdFeed_, address owner_) {
        wbnb = wbnb_;
        bnbUsdFeed = bnbUsdFeed_;
        _initializeOwner(owner_);
    }

    /// @notice Sets the feed and spread of an output stock. Owner only; spread at most 300 bps.
    /// @param stock Output token.
    /// @param feed Its USD feed.
    /// @param spread Spread in bps.
    function setStock(address stock, address feed, uint16 spread) external onlyOwner {
        if (spread > 300) revert BadPrice();
        stockFeed[stock] = feed;
        spreadBps[stock] = spread;
    }

    /// @notice V2 shape: native in, `path = [WBNB, stock]`.
    function swapExactETHForTokens(uint256 amountOutMin, address[] calldata path, address to, uint256 deadline)
        external
        payable
        returns (uint256[] memory amounts)
    {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2 || path[0] != wbnb) revert BadPath();
        uint256 out = _fill(wbnb, path[path.length - 1], msg.value, amountOutMin, to);
        amounts = new uint256[](2);
        (amounts[0], amounts[1]) = (msg.value, out);
    }

    /// @notice V2 shape: ERC-20 in (WBNB priced by the feed, any other token at $1), last token out.
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert BadPath();
        path[0].safeTransferFrom(msg.sender, address(this), amountIn);
        uint256 out = _fill(path[0], path[path.length - 1], amountIn, amountOutMin, to);
        amounts = new uint256[](2);
        (amounts[0], amounts[1]) = (amountIn, out);
    }

    /// @notice V3 shape: first and last token of the packed path.
    function exactInput(ISmartRouter.ExactInputParams calldata p) external payable returns (uint256 amountOut) {
        bytes calldata path = p.path;
        if (path.length < 43) revert BadPath();
        address tokenIn = address(bytes20(path[0:20]));
        address tokenOut = address(bytes20(path[path.length - 20:path.length]));
        tokenIn.safeTransferFrom(msg.sender, address(this), p.amountIn);
        amountOut = _fill(tokenIn, tokenOut, p.amountIn, p.amountOutMinimum, p.recipient);
    }

    /// @notice Withdraws funds. Owner only; token 0 = native.
    function withdraw(address token, address to, uint256 amount) external onlyOwner {
        if (token == address(0)) SafeTransferLib.safeTransferETH(to, amount);
        else token.safeTransfer(to, amount);
    }

    /// @dev USD value in at the feed (WBNB) or $1, out at the stock feed, minus the spread.
    function _fill(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address to)
        internal
        returns (uint256 out)
    {
        address sf = stockFeed[tokenOut];
        if (sf == address(0)) revert UnknownStock();
        uint256 usdIn = tokenIn == wbnb ? amountIn.fullMulDiv(_price(bnbUsdFeed), 1e18) : amountIn;
        out = usdIn.fullMulDiv(1e18, _price(sf)).mulDiv(10_000 - spreadBps[tokenOut], 10_000);
        if (out < minOut) revert InsufficientOutput();
        tokenOut.safeTransfer(to, out);
    }

    function _price(address feed) internal view returns (uint256) {
        (, int256 a,,,) = IAggregatorV3(feed).latestRoundData();
        if (a <= 0) revert BadPrice();
        return uint256(a) * 10 ** (18 - IAggregatorV3(feed).decimals());
    }

    receive() external payable {}
}
