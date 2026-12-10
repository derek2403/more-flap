// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketToken} from "./MarketToken.sol";

/// @title LeverageToken (xSTOCK)
/// @notice Owns its market's equity. Minted and burned only by that pool.
contract LeverageToken is MarketToken {}
