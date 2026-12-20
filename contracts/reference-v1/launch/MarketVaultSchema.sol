// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultUISchema, VaultMethodSchema, FieldDescriptor, ApproveAction} from "../flap/IVaultSchemas.sol";

/// @title MarketVaultSchema
/// @notice A MarketVault's `vaultUISchema()` (SPEC-FLAP §7.10), with the read methods' outputs and a label for
///         every field. External linked library (split from MarketVaultInfo for size); pure.
library MarketVaultSchema {
    /// @notice The Vault UI schema (SPEC-FLAP §7.10).
    /// @return u The schema.
    function schema() external pure returns (VaultUISchema memory u) {
        u.vaultType = "MoreMarketVault";
        u.description = "MORE market vault: mint and redeem the market token 1:1 against xSTOCK, stake sUSD, "
            "claim yield, pair exit, and keeper actions. Approve the bStock to this vault for deposits.";
        VaultMethodSchema[] memory m = new VaultMethodSchema[](14);
        FieldDescriptor memory stockIn = _in("stockIn", "bStock to deposit");
        FieldDescriptor memory minStock = _in("minStockOut", "least bStock to receive");
        FieldDescriptor memory minRes = _in("minReserveOut", "least reserve stablecoin to receive");
        FieldDescriptor memory tokenIn = _in("tokenIn", "market tokens to give");
        FieldDescriptor memory amount = _in("amount", "staked sUSD to withdraw");
        m[0] = _w(
            "depositLeverage",
            "Mint market tokens with bStock (0.4% fee)",
            _l(stockIn, _in("minOut", "least market tokens to receive")),
            ""
        );
        m[1] = _w("redeemLeverage", "Redeem market tokens for bStock (0.4% fee)", _l(tokenIn, minStock), "tokenIn");
        m[2] = _w(
            "depositDollar",
            "Mint sUSD with bStock and stake it (0.1% mint fee, staking free)",
            _l(stockIn, _in("minSOut", "least sUSD to receive")),
            ""
        );
        m[3] = _w("unstake", "Withdraw staked sUSD", _l1(amount), "");
        m[4] = _w("redeemDollar", "Redeem sUSD for bStock", _l(_in("sIn", "sUSD to redeem"), minStock, minRes), "");
        m[5] = _w("unstakeAndRedeem", "Unstake and redeem sUSD", _l(amount, minStock, minRes), "");
        m[6] = _w("claimYield", "Claim bStock gains, sUSD and quote rewards", new FieldDescriptor[](0), "");
        m[7] = _w(
            "pairExit",
            "Exit market tokens with the matching sUSD, no price needed",
            _l(tokenIn, minStock, minRes),
            "tokenIn"
        );
        m[8] = _w("cycle", "Keeper: dispatch, split and convert tax revenue", new FieldDescriptor[](0), "");
        m[9] = _w("cover", "Keeper: use the cushion while backing is under 100%", new FieldDescriptor[](0), "");
        m[10] = _w("sync", "Keeper: book quote revenue", new FieldDescriptor[](0), "");
        m[11] = _r("marketInfo", "Market overview", new FieldDescriptor[](0));
        m[11].outputs = _marketOutputs();
        FieldDescriptor[] memory acct = new FieldDescriptor[](1);
        acct[0] = FieldDescriptor("account", "address", "wallet to show", 0);
        m[12] = _r("accountInfo", "Account position", acct);
        m[12].outputs = _accountOutputs();
        m[13] = _w(
            "requestUnstake", "Queue a staked sUSD withdrawal (only while a withdrawal delay is set)", _l1(amount), ""
        );
        u.methods = m;
    }

    // =====================================================================
    // Schema helpers
    // =====================================================================

    function _w(string memory n, string memory d, FieldDescriptor[] memory inputs, string memory approveField)
        private
        pure
        returns (VaultMethodSchema memory m)
    {
        m.name = n;
        m.description = d;
        m.inputs = inputs;
        m.isWriteMethod = true;
        if (bytes(approveField).length > 0) {
            m.approvals = new ApproveAction[](1);
            m.approvals[0] = ApproveAction("taxToken", approveField);
        }
    }

    function _r(string memory n, string memory d, FieldDescriptor[] memory inputs)
        private
        pure
        returns (VaultMethodSchema memory m)
    {
        m.name = n;
        m.description = d;
        m.inputs = inputs;
    }

    /// @dev An 18-decimal amount input.
    function _in(string memory n, string memory d) private pure returns (FieldDescriptor memory) {
        return FieldDescriptor(n, "uint256", d, 18);
    }

    function _l1(FieldDescriptor memory a) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](1);
        f[0] = a;
    }

    function _l(FieldDescriptor memory a, FieldDescriptor memory b) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](2);
        (f[0], f[1]) = (a, b);
    }

    function _l(FieldDescriptor memory a, FieldDescriptor memory b, FieldDescriptor memory c)
        private
        pure
        returns (FieldDescriptor[] memory f)
    {
        f = new FieldDescriptor[](3);
        (f[0], f[1], f[2]) = (a, b, c);
    }

    /// @dev `accountInfo` outputs: the static `VaultAccountInfo` tuple, field by field (ABI-identical).
    function _accountOutputs() private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](8);
        f[0] = FieldDescriptor("tokenBalance", "uint256", "market tokens held", 18);
        f[1] = FieldDescriptor("staked", "uint256", "staked sUSD", 18);
        f[2] = FieldDescriptor("liquidDollar", "uint256", "sUSD in the wallet", 18);
        f[3] = FieldDescriptor("pendingStock", "uint256", "bStock gains to claim", 18);
        f[4] = FieldDescriptor("pendingReward", "uint256", "sUSD rewards to claim", 18);
        f[5] = FieldDescriptor("pendingExtra", "uint256", "quote-token rewards to claim", 18);
        f[6] = FieldDescriptor("operatorBlocked", "bool", "vault may not act for this wallet", 0);
        f[7] = FieldDescriptor("valueUsd", "uint256", "position value in USD", 18);
    }

    /// @dev `marketInfo` outputs: the static `VaultMarketInfo` tuple flattened in ABI order (ABI-identical; the
    ///      uint64 band and uint8 zone words are read as uint256, `equityUsd` is int256).
    function _marketOutputs() private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](48);
        f[0] = FieldDescriptor("price", "uint256", "bStock price, USD", 18);
        f[1] = FieldDescriptor("priceUpdatedAt", "time", "price time", 0);
        f[2] = FieldDescriptor("collateral", "uint256", "bStock held by the market", 18);
        f[3] = FieldDescriptor("reserveBalance", "uint256", "reserve stablecoin held", 18);
        f[4] = FieldDescriptor("dollarSupply", "uint256", "sUSD supply", 18);
        f[5] = FieldDescriptor("leverageSupply", "uint256", "xSTOCK supply (= circulating market tokens)", 18);
        f[6] = FieldDescriptor("valueUsd", "uint256", "market value, USD", 18);
        f[7] = FieldDescriptor("equityUsd", "int256", "leverage-side equity, USD", 18);
        f[8] = FieldDescriptor("nav", "uint256", "NAV of one market token, USD", 18);
        f[9] = FieldDescriptor("leverage", "uint256", "current leverage", 18);
        f[10] = FieldDescriptor("backing", "uint256", "collateral ratio of sUSD", 18);
        f[11] = FieldDescriptor("fundingRate", "uint256", "funding a year paid by the leverage side", 18);
        f[12] = FieldDescriptor("zone", "uint256", "0 in band, 1 sell zone, 2 buy zone", 0);
        f[13] = FieldDescriptor("effBuy", "uint256", "effective buy line", 18);
        f[14] = FieldDescriptor("effTarget", "uint256", "effective target leverage", 18);
        f[15] = FieldDescriptor("effSell", "uint256", "effective sell line", 18);
        f[16] = FieldDescriptor("mintPriceFresh", "bool", "price fresh for mints", 0);
        f[17] = FieldDescriptor("redeemPriceFresh", "bool", "price fresh for sUSD redeems", 0);
        f[18] = FieldDescriptor("priceJumpPending", "bool", "price jump waiting for confirmation", 0);
        f[19] = FieldDescriptor("bandBuy", "uint256", "configured buy line", 18);
        f[20] = FieldDescriptor("bandTarget", "uint256", "configured target", 18);
        f[21] = FieldDescriptor("bandSell", "uint256", "configured sell line", 18);
        string[14] memory fees = [
            "mintStakerBps",
            "mintTreasuryBps",
            "redeemStakerBps",
            "redeemTreasuryBps",
            "dollarMintFeeBps",
            "dollarRedeemFeeBps",
            "fundingTreasuryBps",
            "launchFeeBps",
            "taxMoreBps",
            "taxStakerBps",
            "taxCushionBps",
            "fundingAtBuy",
            "fundingAtTarget",
            "fundingAtSell"
        ];
        for (uint256 i; i < 14; ++i) {
            f[22 + i] = i < 11
                ? FieldDescriptor(fees[i], "uint16", "fee schedule, bps", 0)
                : FieldDescriptor(fees[i], "uint256", "funding curve point, a year", 18);
        }
        f[36] = FieldDescriptor("taxMoreBps", "uint16", "tax share to MORE, bps of the vault's share", 0);
        f[37] = FieldDescriptor("taxStakerBps", "uint16", "tax share to sUSD stakers, bps", 0);
        f[38] = FieldDescriptor("taxCushionBps", "uint16", "tax share to the cushion, bps", 0);
        f[39] = FieldDescriptor("circulating", "uint256", "market tokens outside the vault", 18);
        f[40] = FieldDescriptor("inventory", "uint256", "market tokens reserved for mints", 18);
        f[41] = FieldDescriptor("navAtExhaustion", "uint256", "NAV at which inventory runs out", 18);
        f[42] = FieldDescriptor("cushionStaked", "uint256", "cushion sUSD staked", 18);
        f[43] = FieldDescriptor("cushionPendingStock", "uint256", "cushion bStock waiting", 18);
        f[44] = FieldDescriptor("priceAge", "uint256", "seconds since the price (max = never)", 0);
        f[45] = FieldDescriptor("mintOpen", "bool", "vault mints open", 0);
        f[46] = FieldDescriptor("redeemOpen", "bool", "vault redeems open", 0);
        f[47] = FieldDescriptor("mintsPaused", "bool", "MORE paused mints for this market", 0);
    }
}
