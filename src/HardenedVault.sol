// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {BoundedPermit} from "./BoundedPermit.sol";

/// @title HardenedVault — a vault that only ever moves value under a bounded permit
/// @notice The demonstration for BoundedPermit: the same vault, rebuilt
/// so the unbounded allowance cannot exist.
/// @dev BEFORE (the pattern this replaces): an owner grants a spender an
/// ERC20 allowance of the largest possible value and forgets about it. The
/// spender then holds a permanent, never-decaying key to the owner's
/// current AND future balance — a single approval that never expires,
/// never shrinks, and cannot be taken back without a second transaction
/// the owner may never send. That is how a max-allowance grant becomes
/// a perpetual drain.
///
/// AFTER (this contract): value leaves only under a live BoundedPermit.
/// The issuer deposits, issues a permit to one named spender — a cap,
/// an expiry, a nonce — and the spender can withdraw only up to the
/// remaining cap, only before the deadline, only while the permit is
/// unrevoked, and only while the kill switch is off. The cap decays
/// on every withdrawal and never refills. There is no allowance mapping
/// at all in this contract, so there is nothing to set to infinity.
///
/// THE DBPRECEPT PATTERN, applied here:
///   1. NOTHING HAPPENS WITHOUT A PERMIT. A withdrawal executes only
///      by spending a permit the issuer created for that spender.
///   2. EVERY PERMIT IS BOUNDED. Cap, expiry, nonce — and the cap
///      shrinks with every spend.
///   3. EVERY PERMIT IS REVOCABLE. Issuer or spender can cancel it.
///   4. THE KILL SWITCH IS REAL. The registry's one-way pause halts
///      every withdrawal. There is no unpause.
///   5. CHECKS, THEN EFFECTS, THEN THE CALL. The permit is spent
///      (state updated) before any value leaves, and the reentrancy
///      guard blocks a recipient from calling back in mid-withdrawal.
///   6. A HUMAN APPROVES FIRST. Only the issuer issues permits; the
///      issuer seat is rotatable. No one can grant themselves a permit.
///
/// FEES: none. There is no fee anywhere in this file — nothing to
/// charge, nothing to widen later.
contract HardenedVault {
    uint256 private constant _NOT_ENTERED = 1;
    uint256 private constant _ENTERED = 2;
    uint256 private _status;

    // The permit registry that authorizes every withdrawal. Set once
    // at deploy; the registry's issuer is the vault's issuer.
    BoundedPermit public immutable permitRegistry;

    event Deposited(address indexed from, uint256 amount);
    event Withdrawn(uint256 indexed permitId, address indexed spender, uint256 amount);

    constructor(address permitRegistryAddress) {
        require(permitRegistryAddress != address(0), "DBP: ZERO_PERMIT_REGISTRY");
        permitRegistry = BoundedPermit(permitRegistryAddress);
        _status = _NOT_ENTERED;
    }

    modifier nonReentrant() {
        require(_status != _ENTERED, "DBP: REENTRANCY_GUARD_TRIGGERED");
        _status = _ENTERED;
        _;
        _status = _NOT_ENTERED;
    }

    /// @notice Fund the vault. Anyone may deposit; only a permit can
    /// withdraw.
    function deposit() external payable {
        require(msg.value > 0, "DBP: ZERO_DEPOSIT");
        emit Deposited(msg.sender, msg.value);
    }

    /// @notice Withdraw ONLY by spending a live permit. The caller must
    /// be the permit's named spender, and the permit must be unrevoked,
    /// unexpired, unpaused, and have enough remaining cap.
    /// @dev Checks, in order: the kill switch (read from the registry),
    /// the caller IS the permit's spender, the permit spend succeeds
    /// (which decrements the remaining cap), and the vault holds enough
    /// value. State is updated (the permit is spent) BEFORE the call.
    function withdraw(uint256 permitId, uint256 amount) external nonReentrant {
        require(!permitRegistry.paused(), "DBP: PAUSED");

        (address spender, , , , , ) = permitRegistry.permits(permitId);
        require(msg.sender == spender, "DBP: NOT_PERMIT_SPENDER");
        require(amount > 0, "DBP: ZERO_AMOUNT");
        require(amount <= address(this).balance, "DBP: INSUFFICIENT_VAULT_BALANCE");

        // EFFECTS FIRST: spend the permit (decrements the remaining cap)
        // before any value leaves the vault.
        require(permitRegistry.usePermit(permitId, msg.sender, amount), "DBP: PERMIT_USE_FAILED");

        // THEN THE CALL: value leaves only after every check passed.
        (bool success, ) = payable(msg.sender).call{value: amount}("");
        require(success, "DBP: ETH_TRANSFER_FAILED");
        emit Withdrawn(permitId, msg.sender, amount);
    }

    receive() external payable {
        emit Deposited(msg.sender, msg.value);
    }
}
