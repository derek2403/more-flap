// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";
import {Ownable} from "solady/auth/Ownable.sol";

/// @title MockBStock
/// @notice Testnet bStock stand-in with a faucet and a settable `uiMultiplier` (SPEC-CORE §15.1).
contract MockBStock is ERC20, Ownable {
    uint256 public constant FAUCET_AMOUNT = 1000e18;
    uint256 public constant FAUCET_COOLDOWN = 1 hours;

    /// @notice UI multiplier, WAD (default 1e18).
    uint256 public uiMultiplier;
    /// @notice Last faucet use per account.
    mapping(address => uint256) public lastFaucet;

    string internal _name;
    string internal _symbol;

    event FaucetUsed(address indexed account, uint256 amount);
    event UiMultiplierSet(uint256 value);

    error FaucetCooldown(uint256 readyAt);
    error OutOfBounds();

    constructor(string memory name_, string memory symbol_, address owner_) {
        _name = name_;
        _symbol = symbol_;
        uiMultiplier = 1e18;
        _initializeOwner(owner_);
    }

    /// @notice Token name.
    function name() public view override returns (string memory) {
        return _name;
    }

    /// @notice Token symbol.
    function symbol() public view override returns (string memory) {
        return _symbol;
    }

    /// @notice 18 decimals.
    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /// @notice Mints FAUCET_AMOUNT to the caller, once per FAUCET_COOLDOWN.
    function faucet() external {
        uint256 last = lastFaucet[msg.sender];
        if (last != 0 && block.timestamp < last + FAUCET_COOLDOWN) revert FaucetCooldown(last + FAUCET_COOLDOWN);
        lastFaucet[msg.sender] = block.timestamp;
        _mint(msg.sender, FAUCET_AMOUNT);
        emit FaucetUsed(msg.sender, FAUCET_AMOUNT);
    }

    /// @notice Mints `amount` to `to`. Owner only.
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }

    /// @notice Sets the UI multiplier within [0.5e18, 2e18]. Owner only.
    function setUiMultiplier(uint256 m) external onlyOwner {
        if (m < 0.5e18 || m > 2e18) revert OutOfBounds();
        uiMultiplier = m;
        emit UiMultiplierSet(m);
    }
}
