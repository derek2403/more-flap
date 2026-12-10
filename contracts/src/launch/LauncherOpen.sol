// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../flap/Distribution.sol";
import {LaunchExtensionHelper} from "../flap/LaunchExtensionHelper.sol";

import {MarketParams, MarketAddresses, FeeSchedule} from "../core/MoreTypes.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";

import "./LaunchTypes.sol";
import {LauncherInfo} from "./LauncherInfo.sol";
import {CloneAddress} from "./CloneAddress.sol";
import {IFlapConfig} from "./interfaces/IFlapConfig.sol";
import {IMarketVaultFactory} from "./interfaces/IMarketVaultFactory.sol";
import {IMarketLauncherFactory} from "./interfaces/IMarketLauncherFactory.sol";

/// @title LauncherOpen
/// @notice The body of `MarketLauncher.open()` (SPEC-FLAP §4.7): create and seed the market, stake the dollar
///         side, then launch the market token on the Portal last. External linked library, run by delegatecall
///         from the launcher (which holds the reentrancy guard); every revert undoes the whole call.
library LauncherOpen {
    using SafeTransferLib for address;

    event Opened(
        address indexed token,
        address indexed vault,
        address pool,
        address flapPool,
        uint256 price,
        uint256 matchedLeverage,
        uint256 matchedDollar,
        uint256 backingUsed,
        uint256 poolToken,
        uint256 poolQuote,
        uint256 xOut,
        uint256 sOut,
        uint256 launchFee
    );

    error SeedMismatch();
    error LaunchMismatch();

    /// @notice Opens the market and launches its token (SPEC-FLAP §4.7 steps 1-11). First records the current
    ///         bStock price against the launch's reference (`LauncherInfo.observe`); when the price is not yet
    ///         confirmed (`openBlocker() == 5`) it returns without opening, so the observation is kept and a later
    ///         call can open (review fix, BUILD-NOTES).
    /// @param c Launch configuration.
    /// @param b Escrow book.
    /// @param o Opening record (written here).
    /// @param pots Settlement pots (initialised here).
    /// @return opened_ True when the market opened; false when only the price was recorded.
    function open(LaunchCfg storage c, Book storage b, Opening storage o, Pots storage pots)
        external
        returns (bool opened_)
    {
        LauncherInfo.observe(c, b);
        Plan memory p = LauncherInfo.plan(c, b);
        if (p.blocker == BLOCKER_PRICE_UNCONFIRMED) return false;
        if (p.blocker != 0) LauncherInfo.requireOpenable(c, b); // reverts with the named error
        _record(c, o, p);
        b.launching = true;
        _createAndSeed(c, b, o, p);
        address t = _launch(c, o);
        _finish(c, b, o, pots, t);
        opened_ = true;
    }

    /// @dev Step 1: store the opening numbers and freeze the vault's tax split (SPEC-FLAP §7.6).
    function _record(LaunchCfg storage c, Opening storage o, Plan memory p) private {
        o.openPrice = p.price;
        o.matchedLeverage = p.matchedLeverage;
        o.matchedDollar = p.matchedDollar;
        o.backingUsed = p.backingUsed;
        o.totalSupply = p.supply;
        o.poolToken = p.poolToken;
        o.poolQuote = p.poolQuote;
        o.xOut = p.xOut;
        o.userX = p.userX;
        o.launchFee = p.launchFee;

        ITreasury tr = ITreasury(c.s.treasury);
        FeeSchedule memory f = tr.fees();
        address recv = c.s.commissionOn ? tr.feeRecipient() : address(0);
        uint256 moreCap = recv != address(0) ? 0 : (c.taxBps <= 100 ? 600 : 60_000 / c.taxBps);
        uint256 more = f.taxMoreBps < moreCap ? f.taxMoreBps : moreCap;
        o.commissionReceiver = recv;
        o.taxMoreBps = uint16(more);
        o.taxStakerBps = uint16(f.taxStakerBps + (f.taxMoreBps - more));
        o.taxCushionBps = f.taxCushionBps;
    }

    /// @dev Steps 2-7: market, bind to the predicted vault, launch fee, seed, stake the dollar side.
    function _createAndSeed(LaunchCfg storage c, Book storage b, Opening storage o, Plan memory p) private {
        address q = c.quoteToken;
        address extra = q == address(0) ? IFlapConfig(c.s.flapConfig).wbnb() : (q == c.stock ? address(0) : q);
        MarketAddresses memory m = IMarketRegistry(c.s.registry)
            .createMarket(
                MarketParams({
                    stock: c.stock,
                    tier: c.tier,
                    initialNav: c.initialNav,
                    capacityUsd: p.capEff,
                    leverageOpen: false,
                    label: c.symbol,
                    salt: c.salt,
                    extraRewardToken: extra
                })
            );
        o.pool = m.pool;
        o.stabilityPool = m.stabilityPool;
        o.dollarToken = m.dollarToken;
        o.leverageToken = m.leverageToken;
        o.token = CloneAddress.predict(c.s.tokenImpl, c.salt, c.hub);
        o.vault = IMarketVaultFactory(c.s.vaultFactory).predictVault(o.token);

        ILeveragePool pool = ILeveragePool(m.pool);
        pool.bind(o.vault, o.vault);
        pool.setOperatorBlocked(true);
        // A bStock freeze of the fee recipient must not block open(): on a failed transfer the fee stays here,
        // accounted, until `payLaunchFee()` sends it (review fix, finding 23).
        if (p.launchFee > 0 && !_tryTransfer(c.stock, ITreasury(c.s.treasury).feeRecipient(), p.launchFee)) {
            b.launchFeeOwed = p.launchFee;
        }
        c.stock.safeApprove(m.pool, p.lev + p.matchedDollar);
        (uint256 x, uint256 s) = pool.seed(p.lev, p.matchedDollar, o.vault, address(this));
        if (x != p.xOut) revert SeedMismatch();
        m.dollarToken.safeApprove(m.stabilityPool, s);
        IStabilityPool(m.stabilityPool).deposit(s);
        o.sOut = s;
    }

    /// @dev Steps 8-9: the Portal launch, last (SPEC-FLAP §5.2).
    function _launch(LaunchCfg storage c, Opening storage o) private returns (address t) {
        bool native = c.quoteToken == address(0);
        if (!native) c.quoteToken.safeApprove(c.hub, o.poolQuote);

        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({vaultFactory: c.s.vaultFactory, vaultData: abi.encode(address(this))})
            )
        });
        IPortalTypes.CreateTaxTokenParams memory p;
        p.name = c.name;
        p.symbol = c.symbol;
        p.meta = c.meta;
        p.totalSupply = o.totalSupply;
        p.salt = c.salt;
        p.quoteToken = c.quoteToken;
        p.poolQuote = o.poolQuote;
        p.poolToken = o.poolToken;
        p.buyTaxRate = c.taxBps;
        p.sellTaxRate = c.taxBps;
        p.taxDuration = c.s.taxDuration;
        p.feeConfigs = fees;
        p.exemptAddrs = new address[](0);
        (p.extensionID, p.extensionData) = LaunchExtensionHelper.encodeCreator(c.creator);
        p.commissionReceiver = o.commissionReceiver;

        Distribution memory d = Distribution({
            target: DistributionTarget.VAULT,
            strategy: address(0),
            amount: uint128(o.totalSupply - o.poolToken),
            configData: ""
        });
        IPortalTypes.CreatorBuyParams memory cb = IPortalTypes.CreatorBuyParams({minOutputAmount: 0, permitData: ""});
        address flapPool;
        (t, flapPool) = IPortal(c.hub).launchTaxTokenV2{value: native ? o.poolQuote : 0}(p, d, cb);
        o.flapPool = flapPool;
        if (!native) c.quoteToken.safeApprove(c.hub, 0);
    }

    /// @dev Steps 10-11: read-only checks, settlement pots, accounting, index.
    function _finish(LaunchCfg storage c, Book storage b, Opening storage o, Pots storage pots, address t) private {
        if (t != o.token) revert LaunchMismatch();
        (address v, address vf) = IPortal(c.hub).getLaunchVault(t);
        if (v != o.vault || vf != c.s.vaultFactory) revert LaunchMismatch();
        if (t.balanceOf(address(this)) != o.userX) revert LaunchMismatch();

        uint256 lTot = b.leverageTotal;
        uint256 dTot = b.dollarTotal;
        pots.levWeight = lTot;
        pots.levRefundWeight = lTot;
        pots.levTokenLeft = o.userX;
        pots.levRefundLeft = lTot - o.matchedLeverage;
        pots.dolWeight = dTot;
        pots.dolRefundWeight = dTot;
        pots.dolRefundLeft = dTot - o.matchedDollar;
        pots.creatorQuoteRefund = b.quoteBudget - o.poolQuote;
        pots.creatorStockRefund = (b.feeBudget - o.launchFee) + (b.backingStock - o.backingUsed);
        uint256 used = o.matchedLeverage + o.backingUsed + o.matchedDollar + o.launchFee;
        if (c.quoteToken == c.stock) used += o.poolQuote;
        b.stockAccounted -= used - b.launchFeeOwed;
        b.opened = true;
        b.launching = false;
        IMarketLauncherFactory(c.factory).recordOpen(t);
        _emitOpened(o);
    }

    /// @dev ERC-20 transfer that reports failure instead of reverting (no return data counts as success).
    function _tryTransfer(address token, address to, uint256 amount) private returns (bool ok) {
        bytes memory ret;
        (ok, ret) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));
        if (ok && ret.length > 0) ok = ret.length >= 32 && abi.decode(ret, (uint256)) == 1;
        if (ok && ret.length == 0) ok = token.code.length > 0;
    }

    function _emitOpened(Opening storage o) private {
        emit Opened(
            o.token,
            o.vault,
            o.pool,
            o.flapPool,
            o.openPrice,
            o.matchedLeverage,
            o.matchedDollar,
            o.backingUsed,
            o.poolToken,
            o.poolQuote,
            o.xOut,
            o.sOut,
            o.launchFee
        );
    }
}
