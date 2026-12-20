// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IPortalTypes} from "../../../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../../../src/flap/Distribution.sol";
import {IStrategy} from "../../../../src/flap/IStrategy.sol";
import {ICoinLauncher} from "../../../../src/coin/interfaces/ICoinLauncher.sol";
import {ICoinLauncherFactory} from "../../../../src/coin/interfaces/ICoinLauncherFactory.sol";
import {LaunchTerms, VAULT_SLOT_BPS} from "../../../../src/coin/CoinTypes.sol";

/// @notice Treasury stand-in: only `feeRecipient()`, which the launcher passes as the commission receiver.
contract LauncherMockTreasury {
    address public feeRecipient;

    constructor(address recipient) {
        feeRecipient = recipient;
    }
}

/// @notice Test-only vault: takes the Portal's distribution, forwards `presaleTokens` to the launcher, keeps the rest.
///         Not the real CoinVault; it exists so the launcher can be tested before the vault engineer's files.
contract LauncherMockVault is IStrategy {
    address public hub;
    address public token;
    address public launcher;
    uint256 public presaleTokens;
    uint256 public reserveTokens;
    /// @dev Test knob: tokens sent to the launcher are `presaleTokens + presaleDelta` (int).
    int256 public presaleDelta;
    bool public initialized;

    error NotHub();
    error AlreadyInitialized();
    error WrongToken();
    error WrongAmount();

    function setup(address hub_, address token_, address launcher_, uint256 presale, uint256 reserve, int256 delta)
        external
    {
        if (token != address(0)) revert AlreadyInitialized();
        hub = hub_;
        token = token_;
        launcher = launcher_;
        presaleTokens = presale;
        reserveTokens = reserve;
        presaleDelta = delta;
    }

    function initializeDistribution(address token_, uint256 amount, bytes calldata, bytes32) external {
        if (msg.sender != hub) revert NotHub();
        if (initialized) revert AlreadyInitialized();
        if (token_ != token) revert WrongToken();
        if (amount != presaleTokens + reserveTokens) revert WrongAmount();
        initialized = true;
        SafeTransferLib.safeTransferFrom(token_, msg.sender, address(this), amount);
        uint256 toLauncher = uint256(int256(presaleTokens) + presaleDelta);
        SafeTransferLib.safeTransfer(token_, launcher, toLauncher);
        emit FlapDistributionInitialized(token_, amount);
    }
}

/// @notice Test-only vault factory: accepts only a launcher of the paired factory that is inside `launch()`, checks
///         the launch shape and creates a `LauncherMockVault` at an address predicted from the token.
contract LauncherMockVaultFactory {
    address public immutable launcherFactory;
    address public immutable hub;

    mapping(address => address) public vaultOf;

    /// @dev Test knobs.
    bool public skipTokenCheck;
    bool public deployElsewhere;
    int256 public presaleDelta;

    error NotHub();
    error NotLauncherOfFactory(address account);
    error TokenMismatch(address got, address expected);
    error WrongShape();

    constructor(address launcherFactory_, address hub_) {
        launcherFactory = launcherFactory_;
        hub = hub_;
    }

    function setKnobs(bool skipTokenCheck_, bool deployElsewhere_, int256 presaleDelta_) external {
        skipTokenCheck = skipTokenCheck_;
        deployElsewhere = deployElsewhere_;
        presaleDelta = presaleDelta_;
    }

    function predictVault(address token) public view returns (address) {
        return _predict(bytes32(uint256(uint160(token))));
    }

    function _predict(bytes32 salt) internal view returns (address) {
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff), address(this), salt, keccak256(type(LauncherMockVault).creationCode)
                        )
                    )
                )
            )
        );
    }

    function beacon() external pure returns (address) {
        return address(0);
    }

    function upgradeVaultImplementation(address) external pure {
        revert();
    }

    function newVault(address token, address creator, uint8, bytes calldata launchParams)
        external
        returns (address vault)
    {
        if (msg.sender != hub) revert NotHub();
        if (!ICoinLauncherFactory(launcherFactory).isLauncher(creator)) revert NotLauncherOfFactory(creator);
        LaunchTerms memory t = ICoinLauncher(creator).launchTerms();
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) =
            abi.decode(launchParams, (IPortalTypes.CreateTaxTokenParams, Distribution));
        if (!skipTokenCheck && token != t.token) revert TokenMismatch(token, t.token);
        if (
            p.feeConfigs.length != 1 || p.feeConfigs[0].feeType != IPortalTypes.FeeSlotType.VAULT
                || p.feeConfigs[0].bps != VAULT_SLOT_BPS || d.target != DistributionTarget.VAULT
                || d.amount != t.totalSupply - t.poolToken || p.totalSupply != t.totalSupply
                || p.poolToken != t.poolToken
        ) revert WrongShape();
        bytes32 salt = bytes32(uint256(uint160(token)));
        if (deployElsewhere) salt = ~salt;
        LauncherMockVault v = new LauncherMockVault{salt: salt}();
        v.setup(hub, token, creator, t.presaleTokens, t.reserveTokens, presaleDelta);
        vaultOf[token] = address(v);
        return address(v);
    }
}
