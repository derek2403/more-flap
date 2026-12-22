// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibString} from "solady/utils/LibString.sol";

import {IFlapTaxToken} from "./interfaces/IFlapTaxToken.sol";
import {ITaxProcessor, PackedFeeConfigV2} from "./interfaces/ITaxProcessor.sol";

/// @notice Figures the vault description names.
struct VaultDisclosure {
    address token;
    address feeRecipient;
    uint256 reserve;
    uint256 ratePerSecond;
    uint256 rewardStart;
    uint256 rewardEnd;
    uint256 marketCount;
    uint16 moreBps;
    uint256 maxBuybackWei;
    uint256 bnbReceived;
    uint256 sentToMore;
    uint256 parked;
    uint256 buybackBudget;
    uint256 bnbSpent;
    uint256 coinBought;
    uint256 totalDistributed;
    address founderA;
    address founderB;
    address vesting;
}

/// @title CoinVaultInfo
/// @notice A CoinVault's `description()` (SPEC-V2 §4.5): live text naming every fee, every recipient and every
///         total. External linked library (for size); read-only.
library CoinVaultInfo {
    using LibString for uint256;

    /// @param d The figures.
    /// @return The description.
    function description(VaultDisclosure memory d) external view returns (string memory) {
        string memory sym = _symbol(d.token);
        string memory a = string.concat(
            "MORE platform coin vault for ",
            sym,
            ". Reward reserve ",
            _amt(d.reserve),
            " ",
            sym,
            d.rewardStart == 0
                ? ", not streaming yet (the clock starts at the first set of markets). "
                : string.concat(
                    ", streaming ",
                    _amt(d.ratePerSecond * 1 days),
                    " ",
                    sym,
                    " a day until unix time ",
                    d.rewardEnd.toString(),
                    ". "
                ),
            "The reserve is paid to the sUSD stakers of ",
            d.marketCount.toString(),
            " listed MORE markets by weight; a market with no stake is skipped and its share stays in the reserve. ",
            "Anyone may add coin to the reserve. Paid to stakers so far ",
            _amt(d.totalDistributed),
            ". "
        );
        string memory b = string.concat(
            "Tax ",
            _taxPct(d.token),
            ", ",
            _taxTerm(d.token),
            ". ",
            _flapFees(d.token),
            " This vault receives the rest as BNB: ",
            _pct(d.moreBps),
            " to MORE (",
            LibString.toHexString(d.feeRecipient),
            "), ",
            _pct(10_000 - d.moreBps),
            " to buybacks of ",
            sym,
            " that join the reserve (at most ",
            _amt(d.maxBuybackWei),
            " BNB per buyback, one every 10 minutes, by MORE or the Flap Guardian). "
        );
        return string.concat(
            a,
            b,
            _totals(d),
            " Market fees, and anyone through fundBuyback, fund buybacks that send the coin to 0xdead. Total supply stays unchanged. ",
            _founders(d)
        );
    }

    /// @dev The founder grants (FounderVesting, created by `initializeDistribution`) and the founder compensation
    ///      the RevenueDistributor may pay (FounderBudget).
    function _founders(VaultDisclosure memory d) private pure returns (string memory) {
        return string.concat(
            "Founder grants: 10% of the supply, 5% each to founder A (",
            LibString.toHexString(d.founderA),
            ") and founder B (",
            LibString.toHexString(d.founderB),
            "), locked in ",
            d.vesting == address(0)
                ? "a vesting contract created at launch"
                : string.concat("the vesting contract ", LibString.toHexString(d.vesting)),
            ": nothing before day 365, a quarter at day 365, then monthly, all of it by day 1,460. The founders may also receive time-limited compensation from MORE's share of market fees, paid in the market's stock: at most 5% each of the eligible platform fee, only within a budget the MORE timelock approves for at most 90 days at a time."
        );
    }

    function _totals(VaultDisclosure memory d) private pure returns (string memory) {
        return string.concat(
            "BNB received ",
            _amt(d.bnbReceived),
            "; sent to MORE ",
            _amt(d.sentToMore),
            "; parked for MORE ",
            _amt(d.parked),
            "; buyback budget ",
            _amt(d.buybackBudget),
            "; spent on buybacks ",
            _amt(d.bnbSpent),
            " for ",
            _amt(d.coinBought),
            " coin. A drip releases at most one day of emission; a settled market is skipped. Upgrades: Flap Guardian only. MORE settings: 24 h timelock, which the Flap Guardian can cancel; the Flap Guardian can also call setMarkets, setMoreBps and setMaxBuybackWei without that delay, and is the only caller of rescue."
        );
    }

    function _flapFees(address token) private view returns (string memory) {
        address tp;
        try IFlapTaxToken(token).taxProcessor() returns (address p) {
            tp = p;
        } catch {}
        if (tp == address(0)) return "Flap protocol fee and commission: see Flap tax info.";
        string memory fee = "see Flap tax info";
        string memory comm = "see Flap tax info";
        try ITaxProcessor(tp).feeConfigV2() returns (PackedFeeConfigV2 memory c) {
            fee = string.concat(_pct(c.feeRate), " of the tax");
        } catch {}
        try ITaxProcessor(tp).commissionBps() returns (uint16 bps) {
            comm = string.concat(_pct(bps), " of the remainder");
        } catch {}
        address cr;
        try ITaxProcessor(tp).commissionReceiver() returns (address r) {
            cr = r;
        } catch {}
        return string.concat(
            "Flap protocol fee: ",
            fee,
            ". Flap commission to MORE (",
            LibString.toHexString(cr),
            "): ",
            cr == address(0) ? "none" : comm,
            "."
        );
    }

    function _taxPct(address token) private view returns (string memory) {
        try IFlapTaxToken(token).taxRate() returns (uint256 bps) {
            return string.concat(_pct(bps), " buy and sell");
        } catch {
            return "rate: see Flap tax info";
        }
    }

    function _taxTerm(address token) private view returns (string memory) {
        try IFlapTaxToken(token).taxExpirationTime() returns (uint256 end) {
            if (end >= block.timestamp + 100 * 365 days) return "permanent";
            return string.concat("until unix time ", end.toString());
        } catch {
            return "duration: see Flap tax info";
        }
    }

    function _symbol(address token) private view returns (string memory) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSignature("symbol()"));
        if (!ok || ret.length < 64) return "the coin";
        return abi.decode(ret, (string));
    }

    /// @dev 18-decimal amount with two decimals, rounded down.
    function _amt(uint256 x) private pure returns (string memory) {
        uint256 cents = x / 1e16;
        uint256 frac = cents % 100;
        return string.concat((cents / 100).toString(), frac < 10 ? ".0" : ".", frac.toString());
    }

    /// @dev Bps as a percentage, e.g. 30 -> "0.3%", 8000 -> "80%".
    function _pct(uint256 bps) private pure returns (string memory) {
        uint256 frac = bps % 100;
        if (frac == 0) return string.concat((bps / 100).toString(), "%");
        string memory f = frac % 10 == 0
            ? (frac / 10).toString()
            : (frac < 10 ? string.concat("0", frac.toString()) : frac.toString());
        return string.concat((bps / 100).toString(), ".", f, "%");
    }
}
