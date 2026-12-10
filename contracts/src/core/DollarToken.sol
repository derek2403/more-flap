// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketToken} from "./MarketToken.sol";

/// @title DollarToken (sUSD)
/// @notice Each unit is a $1 claim on its market's pool. Minted and burned only by that pool.
contract DollarToken is MarketToken {}
