// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {MoreAuth} from "../core/MoreAuth.sol";
import {Treasury} from "../core/Treasury.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {MarketFactory} from "../periphery/MarketFactory.sol";
import {IMarketFactory} from "../periphery/interfaces/IMarketFactory.sol";
import {CoinVault} from "../coin/CoinVault.sol";
import {CreatorRewards} from "./CreatorRewards.sol";
import {FounderBudget} from "./FounderBudget.sol";
import {ProtocolReserve} from "./ProtocolReserve.sol";

interface IRevenueRouter {
    function WETH() external view returns (address);
    function swapExactTokensForETH(
        uint256 amount,
        uint256 minimum,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory);
}

/// @notice One distributor per factory. Only the non-treasury shares leave the pool via collect().
contract RevenueDistributor is CreatorRewards, ProtocolReserve, FounderBudget {
    using SafeTransferLib for address;
    Treasury public immutable treasury;
    MarketFactory public immutable factory;
    CoinVault public immutable vault;
    IRevenueRouter public immutable router;
    IMarketRegistry public immutable registry;

    uint16 public creatorBps = 3000;
    uint16 public buybackBps = 3000;
    uint16 public reserveBps = 1000;
    mapping(address => bool) public platformCreator;
    mapping(address stock => uint256) public pendingBuyback;
    mapping(address stock => address) public intermediate;

    event Allocated(
        address indexed pool,
        address indexed stock,
        address indexed creator,
        uint256 commission,
        uint256 buyback,
        uint256 retained,
        uint256 risk
    );
    event SplitSet(uint16 creator, uint16 buyback, uint16 risk);
    event PlatformCreatorSet(address indexed account, bool enabled);
    event RouteSet(address indexed stock, address intermediate);
    event Converted(address indexed stock, uint256 sold, uint256 bnb);
    error InvalidConfig();
    error BadTransfer();
    error BadSwap();

    constructor(Treasury t, MarketFactory f, CoinVault v) MoreAuth(t.timelock(), t.guardian(), t.pauser()) {
        treasury = t;
        factory = f;
        vault = v;
        registry = IMarketRegistry(f.registry());
        if (
            v.registry() != f.registry() || v.treasury() != address(t) || v.token() != f.coin()
                || v.router().code.length == 0
        ) revert InvalidConfig();
        router = IRevenueRouter(v.router());
        founders = [v.founderA(), v.founderB()];
        platformCreator[t.pauser()] = true;
    }

    /// @dev Treasury before compensation retains at least 10% plus rounding. All rates apply prospectively.
    function setSplit(uint16 creator, uint16 buyback, uint16 risk) external onlyTimelock {
        if (creator > 4000 || buyback > 5000 || risk > 3000 || creator + buyback + risk > 9000) revert InvalidConfig();
        (creatorBps, buybackBps, reserveBps) = (creator, buyback, risk);
        emit SplitSet(creator, buyback, risk);
    }

    function setPlatformCreator(address account, bool enabled) external onlyTimelock {
        platformCreator[account] = enabled;
        emit PlatformCreatorSet(account, enabled);
    }

    /// @dev Configured markets collect the explicit commission once, in addition to the current platform fee.
    function _shares(uint256 fee, IMarketFactory.Market memory m) private returns (uint256 commission, uint256 buy, uint256 risk, uint256 pay) {
        (bool configured, uint8 rate) = registry.creatorFee(msg.sender);
        uint256 creatorPart = configured ? fee * rate / (registry.platformFee(msg.sender) + rate) : fee * creatorBps / 10_000;
        uint256 base = configured ? fee - creatorPart : fee;
        if (m.state == IMarketFactory.State.Live && !platformCreator[m.creator] && m.creator != treasury.feeRecipient()) {
            commission = creatorPart;
        }
        buy = base * (configured ? 4000 : buybackBps) / 10_000;
        risk = base * (configured ? 1500 : reserveBps) / 10_000;
        pay = _accruePay(m.stock, base);
    }

    /// @dev The pool grants a temporary allowance capped at its current non-staker fee.
    function collect(uint256 fee) external nonReentrant returns (uint256 pulled) {
        if (registry.poolOf(msg.sender) != msg.sender) revert NotAuthorized();
        IMarketFactory.Market memory m = factory.marketInfo(msg.sender);
        if (m.state == IMarketFactory.State.None || m.state == IMarketFactory.State.Settled) revert NotAuthorized();
        address stock = m.stock;
        (uint256 commission, uint256 buy, uint256 risk, uint256 pay) = _shares(fee, m);
        pulled = commission + buy + risk + pay;
        if (pulled != 0) {
            uint256 before = stock.balanceOf(address(this));
            stock.safeTransferFrom(msg.sender, address(this), pulled);
            if (stock.balanceOf(address(this)) != before + pulled) revert BadTransfer();
            if (commission != 0) _credit(m.creator, stock, commission);
            pendingBuyback[stock] += buy;
            reserve[stock] += risk;
        }
        emit Allocated(msg.sender, stock, m.creator, commission, buy, fee - pulled, risk);
    }

    /// @notice Zero selects the direct stock/WBNB pair. A single governance-approved bridge is optional.
    function setIntermediate(address stock, address mid) external onlyTimelock {
        if (mid == stock || mid == router.WETH()) revert InvalidConfig();
        intermediate[stock] = mid;
        emit RouteSet(stock, mid);
    }

    receive() external payable {
        if (msg.sender != address(router)) revert NotAuthorized();
    }

    /// @notice Batch accrued bStock into the existing CoinVault buyback budget, outside user transactions.
    function convert(address stock, uint256 amount, uint256 minBnb, uint256 deadline)
        external
        nonReentrant
        returns (uint256 received)
    {
        if (msg.sender != treasury.pauser() && msg.sender != guardian) revert NotAuthorized();
        if (amount == 0 || amount > pendingBuyback[stock] || minBnb == 0 || deadline < block.timestamp) {
            revert BadSwap();
        }
        pendingBuyback[stock] -= amount;
        address mid = intermediate[stock];
        address[] memory path = new address[](mid == address(0) ? 2 : 3);
        path[0] = stock;
        if (mid != address(0)) path[1] = mid;
        path[path.length - 1] = router.WETH();
        uint256 before = address(this).balance;
        uint256 held = stock.balanceOf(address(this));
        stock.safeApprove(address(router), amount);
        router.swapExactTokensForETH(amount, minBnb, path, address(this), deadline);
        stock.safeApprove(address(router), 0);
        received = address(this).balance - before;
        if (received < minBnb || held - stock.balanceOf(address(this)) != amount) revert BadSwap();
        vault.fundBuyback{value: received}();
        emit Converted(stock, amount, received);
    }
}
