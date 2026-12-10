// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMarketToken} from "./IMarketToken.sol";

/// @notice sUSD of one market: a $1 claim on its pool.
interface IDollarToken is IMarketToken {}
