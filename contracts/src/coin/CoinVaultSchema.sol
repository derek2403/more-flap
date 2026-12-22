// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultUISchema, VaultMethodSchema, FieldDescriptor, ApproveAction} from "../flap/IVaultSchemas.sol";

/// @title CoinVaultSchema
/// @notice A CoinVault's `vaultUISchema()` (SPEC-V2 §4.5). External linked library (for size); pure.
library CoinVaultSchema {
    /// @return u The Vault UI schema.
    function schema() external pure returns (VaultUISchema memory u) {
        u.vaultType = "MorePlatformCoinVault";
        u.description = "MORE platform coin vault: streams the coin reserve to sUSD stakers, books the coin's BNB "
            "tax, pays MORE its share and buys the coin back into the reserve. Market-fee buybacks send coins to 0xdead. "
            "10% of the supply is granted to the two founders (5% each), vesting from day 365 to day 1,460.";
        VaultMethodSchema[] memory m = new VaultMethodSchema[](10);
        FieldDescriptor[] memory none = new FieldDescriptor[](0);
        FieldDescriptor[] memory amountIn = new FieldDescriptor[](1);
        amountIn[0] = FieldDescriptor("amount", "uint256", "coin to add to the reward reserve", 18);
        FieldDescriptor[] memory buyIn = new FieldDescriptor[](2);
        buyIn[0] = FieldDescriptor("bnbIn", "uint256", "BNB of the buyback budget to spend", 18);
        buyIn[1] = FieldDescriptor("minCoinOut", "uint256", "least coin that must arrive", 18);
        m[0] = _w("drip", "Keeper: stream the due part of the reserve to the listed markets", none);
        m[1] = _w("fund", "Add coin to the reward reserve", amountIn);
        m[1].approvals = new ApproveAction[](1);
        m[1].approvals[0] = ApproveAction("taxToken", "amount");
        m[2] = _w("sync", "Keeper: book BNB that arrived", none);
        m[3] = _w("cycle", "Keeper: dispatch and book the tax, pay MORE, fill the buyback budget", none);
        m[4] = _w("buyback", "MORE or the Flap Guardian: buy the coin into the reserve", buyIn);
        m[5] = _r("rewardSummary", "Reward stream overview", none);
        FieldDescriptor[] memory o = new FieldDescriptor[](7);
        o[0] = FieldDescriptor("reserve", "uint256", "coin held for emission", 18);
        o[1] = FieldDescriptor("rate", "uint256", "coin a second", 18);
        o[2] = FieldDescriptor("start", "time", "emission start", 0);
        o[3] = FieldDescriptor("end", "time", "emission end", 0);
        o[4] = FieldDescriptor("lastDrip", "time", "last drip", 0);
        o[5] = FieldDescriptor("releasable", "uint256", "coin a drip would release now", 18);
        o[6] = FieldDescriptor("marketCount", "uint256", "markets paid", 0);
        m[5].outputs = o;
        m[6] = _r("taxInfo", "Tax overview", none);
        FieldDescriptor[] memory t = new FieldDescriptor[](9);
        t[0] = FieldDescriptor("bnbReceived", "uint256", "BNB booked", 18);
        t[1] = FieldDescriptor("sentToMore", "uint256", "BNB paid to MORE", 18);
        t[2] = FieldDescriptor("parked", "uint256", "BNB owed to MORE, retried next cycle", 18);
        t[3] = FieldDescriptor("buybackBudget", "uint256", "BNB available for buybacks", 18);
        t[4] = FieldDescriptor("bnbSpentOnBuybacks", "uint256", "BNB spent on buybacks", 18);
        t[5] = FieldDescriptor("coinBought", "uint256", "coin bought", 18);
        t[6] = FieldDescriptor("moreBps", "uint16", "share of tax sent to MORE, bps", 0);
        t[7] = FieldDescriptor("maxBuybackWei", "uint256", "most BNB one buyback may spend", 18);
        t[8] = FieldDescriptor("lastBuyback", "time", "time of the last buyback", 0);
        m[6].outputs = t;
        m[7] = _w("rescue", "Flap Guardian: rescue stray tokens or unbooked BNB", _rescueIn());
        m[8] = _r("version", "Implementation version", none);
        m[9] = _w("buybackMarket", "MORE or the Flap Guardian can spend market fees to burn coins via 0xdead", buyIn);
        u.methods = m;
    }

    function _rescueIn() private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](3);
        f[0] = FieldDescriptor("asset", "address", "token, or zero for BNB", 0);
        f[1] = FieldDescriptor("to", "address", "recipient", 0);
        f[2] = FieldDescriptor("amount", "uint256", "amount", 18);
    }

    function _w(string memory n, string memory d, FieldDescriptor[] memory inputs)
        private
        pure
        returns (VaultMethodSchema memory m)
    {
        m.name = n;
        m.description = d;
        m.inputs = inputs;
        m.isWriteMethod = true;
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
}
