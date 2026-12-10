// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMarketToken} from "./IMarketToken.sol";

/// @notice xSTOCK of one market: owns the pool's equity.
interface ILeverageToken is IMarketToken {}
