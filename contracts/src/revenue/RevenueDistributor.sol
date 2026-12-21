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

    struct Membership {
        uint192 amount;
        uint64 eligibleAt;
    }
    mapping(address => Membership) public membership;
    uint256 public totalMembership;
    event MembershipChanged(address indexed account, uint256 amount, uint64 eligibleAt);
    event RebateCredited(address indexed account, address indexed stock, uint256 amount);

    function stakeMore(uint192 amount) external nonReentrant {
        address token = factory.coin();
        if (amount == 0 || treasury.revenueDistributor() != address(this)) revert InvalidConfig();
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) != before + amount) revert BadTransfer();
        Membership storage m = membership[msg.sender];
        m.amount += amount;
        totalMembership += amount;
        m.eligibleAt = uint64(block.timestamp + 1 days);
        emit MembershipChanged(msg.sender, m.amount, m.eligibleAt);
    }

    function unstakeMore(uint192 amount) external nonReentrant {
        Membership storage m = membership[msg.sender];
        if (amount == 0 || amount > m.amount) revert InvalidConfig();
        m.amount -= amount;
        totalMembership -= amount;
        if (m.amount == 0) delete m.eligibleAt;
        factory.coin().safeTransfer(msg.sender, amount);
        emit MembershipChanged(msg.sender, m.amount, m.eligibleAt);
    }

    function discountPercent(address account) public view returns (uint8) {
        Membership memory m = membership[account];
        if (block.timestamp < m.eligibleAt) return 0;
        uint256 n = m.amount / 1e18;
        if (n >= 5_000_000) return 40;
        if (n >= 1_000_000) return 30;
        if (n >= 500_000) return 20;
        if (n >= 100_000) return 15;
        if (n >= 50_000) return 10;
        return n >= 10_000 ? 5 : 0;
    }

    struct Shares {
        uint256 creator;
        uint256 buy;
        uint256 risk;
        uint256 pay;
        uint256 rebate;
    }

    /// @dev Rates in hundredths of a basis point. Both fee floors apply after rebates.
    function _rebateRate(address account, uint256 platform, uint256 total) private view returns (uint256) {
        uint256 rate = platform * discountPercent(account);
        if (platform <= 5 || total <= 20) return 0;
        if (rate > (platform - 5) * 100) rate = (platform - 5) * 100;
        if (rate > (total - 20) * 100) rate = (total - 20) * 100;
        return rate;
    }

    function rebateRate(address account, address pool, bool mint) external view returns (uint256) {
        if (treasury.revenueDistributor() != address(this)) return 0;
        (uint16 staker, uint16 other) = registry.tradeFee(pool, mint);
        (, uint8 creator) = registry.creatorFee(pool);
        return _rebateRate(account, other - creator, staker + other);
    }

    function _shares(uint256 fee, IMarketFactory.Market memory m, address recipient, uint256 staker, uint256 other)
        private
        returns (Shares memory s)
    {
        (bool configured, uint8 rate) = registry.creatorFee(msg.sender);
        uint256 creatorPart = configured ? fee * rate / other : fee * creatorBps / 10_000;
        s.rebate = fee * _rebateRate(recipient, other - rate, staker + other) / (100 * other);
        // Standard commissions are embedded. Scale only the other allocations to absorb the rebate.
        uint256 base = configured
            ? fee - creatorPart - s.rebate
            : fee - (s.rebate * 10_000 + 9999 - creatorBps) / (10_000 - creatorBps);
        if (m.state == IMarketFactory.State.Live && !platformCreator[m.creator] && m.creator != treasury.feeRecipient())
        {
            s.creator = creatorPart;
        }
        s.buy = base * (configured ? 4000 : buybackBps) / 10_000;
        s.risk = base * (configured ? 1500 : reserveBps) / 10_000;
        s.pay = _accruePay(m.stock, base);
    }

    function collect(uint256 fee, address recipient, uint256 staker, uint256 other)
        external
        nonReentrant
        returns (uint256 pulled)
    {
        if (registry.poolOf(msg.sender) != msg.sender) revert NotAuthorized();
        IMarketFactory.Market memory m = factory.marketInfo(msg.sender);
        if (m.state == IMarketFactory.State.None || m.state == IMarketFactory.State.Settled) revert NotAuthorized();
        address stock = m.stock;
        Shares memory s = _shares(fee, m, recipient, staker, other);
        pulled = s.creator + s.buy + s.risk + s.pay + s.rebate;
        if (pulled != 0) {
            uint256 before = stock.balanceOf(address(this));
            stock.safeTransferFrom(msg.sender, address(this), pulled);
            if (stock.balanceOf(address(this)) != before + pulled) revert BadTransfer();
            if (s.creator != 0) _credit(m.creator, stock, s.creator);
            if (s.rebate != 0) {
                _credit(recipient, stock, s.rebate);
                emit RebateCredited(recipient, stock, s.rebate);
            }
            pendingBuyback[stock] += s.buy;
            reserve[stock] += s.risk;
        }
        emit Allocated(msg.sender, stock, m.creator, s.creator, s.buy, fee - pulled, s.risk);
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
