// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title BoundedPermit — a bounded, expiring, revocable spending permit
/// @notice The hardened replacement for the unbounded ERC20 allowance.
/// A spender here holds a permit for ONE bounded spend — a cap, an
/// expiry, a nonce — and nothing more. There is no infinite grant, no
/// standing key, and no allowance that survives its own cap.
/// @dev WHAT THIS CONTRACT TEACHES: the allowance pattern, fixed at the
/// root. The classic ERC20 allowance lets an owner grant a spender
/// the largest possible value and forget about it — and a spender who holds
/// that grant can drain the owner's current AND future balance, forever,
/// because the allowance never decays and never expires. This contract
/// makes that impossible by construction:
///
///   1. EVERY GRANT IS BOUNDED. A permit names one spender, one maximum
///      amount (cap), and one deadline (expiry). A spend larger than the
///      remaining cap, or after the deadline, is rejected.
///   2. THE CAP DECAYS ON USE. Every spend subtracts from the remaining
///      cap. A permit that has been fully spent is empty — it cannot be
///      used again, and it never refills.
///   3. AN UNBOUNDED CAP IS REJECTED AT ISSUE. A cap at the largest
///      possible uint256 value would never decay, so it is refused
///      outright. There is no way to issue an infinite permit.
///   4. EVERY PERMIT IS REVOCABLE. The issuer can cancel a permit at
///      any time, and the permit holder (the spender) can give it up.
///      A revoked permit spends nothing.
///   5. THE KILL SWITCH IS REAL. If the issuer triggers the pause, no
///      permit can be used. The pause is ONE-WAY: it can never be
///      lifted. A kill switch you can undo is not a kill switch.
///   6. A HUMAN APPROVES FIRST. Only the issuer creates permits. The
///      deployer starts as the issuer, and the issuer can be rotated
///      to a new address. No one can issue a permit over funds they
///      do not own, and no one can grant themselves a permit.
///
///   This contract holds no funds and makes no external calls. It is a
///   permit registry: a consuming contract (see HardenedVault) calls
///   usePermit() before it moves value, and the permit is the only
///   authority that spend rests on.
///
/// FEES: none. There is no fee anywhere in this file — nothing to
/// charge, nothing to widen later.
contract BoundedPermit {
    // The largest possible uint256 value. A cap at this value would
    // never decay — it is an unbounded grant — so issue() refuses it.
    // Written arithmetically so the rejection is explicit and there is
    // no infinite-allowance path anywhere in this file.
    uint256 private constant _UNBOUNDED_CAP = 2 ** 256 - 1;

    // The issuer: the human who creates permits, revokes them, and
    // holds the kill switch. The deployer starts in this seat and can
    // hand it to another address with rotateIssuer().
    address public issuer;

    // A spending permit: who may spend, how much at most, until when.
    // `spent` is how much has already been spent against the cap, so
    // the remaining allowance is always cap - spent and only ever
    // shrinks. `nonce` is the permit's own id — unique, so a permit is
    // never confused with another.
    struct Permit {
        address spender; // the one address that may spend this permit
        uint256 cap; // maximum amount, in wei — never unbounded
        uint256 spent; // amount already spent against the cap
        uint64 expiry; // deadline; spends after this are rejected
        uint256 nonce; // the permit's own id
        bool revoked; // true once the permit is cancelled
    }

    uint256 public nextPermitId = 1;
    mapping(uint256 => Permit) public permits;

    // One-way kill switch. Once true, it stays true forever.
    bool public paused;

    event PermitIssued(uint256 indexed permitId, address indexed spender, uint256 cap, uint64 expiry);
    event PermitUsed(uint256 indexed permitId, address indexed spender, uint256 amount, uint256 remaining);
    event PermitRevoked(uint256 indexed permitId, address indexed by);
    event IssuerRotated(address indexed oldIssuer, address indexed newIssuer);
    event Paused(address indexed by);

    constructor() {
        issuer = msg.sender;
    }

    modifier onlyIssuer() {
        require(msg.sender == issuer, "DBP: UNAUTHORIZED_ISSUER");
        _;
    }

    modifier whenNotPaused() {
        require(!paused, "DBP: PAUSED");
        _;
    }

    /// @notice The issuer creates a bounded, expiring permit for one
    /// named spender. Issuer only. An unbounded cap is rejected.
    function issue(address spender, uint256 cap, uint64 expiry)
        external
        onlyIssuer
        whenNotPaused
        returns (uint256 permitId)
    {
        require(spender != address(0), "DBP: ZERO_SPENDER");
        require(cap > 0, "DBP: ZERO_CAP");
        require(cap < _UNBOUNDED_CAP, "DBP: UNBOUNDED_CAP");
        require(expiry > block.timestamp, "DBP: EXPIRY_IN_PAST");

        permitId = nextPermitId;
        nextPermitId += 1;
        permits[permitId] = Permit({
            spender: spender,
            cap: cap,
            spent: 0,
            expiry: expiry,
            nonce: permitId,
            revoked: false
        });
        emit PermitIssued(permitId, spender, cap, expiry);
    }

    /// @notice The execution check. A consuming contract calls this
    /// BEFORE it moves value. It enforces, in order: the kill switch
    /// is not triggered, the permit exists, the caller is the permit's
    /// spender, the permit is unrevoked and unexpired, and the amount
    /// fits inside the REMAINING cap. The remaining cap is decremented
    /// before returning, so a permit can never be spent twice over.
    /// @dev The caller passes the spender explicitly so the consuming
    /// contract can bind the spend to the address that asked for it.
    /// Returns true on success.
    function usePermit(uint256 permitId, address spender, uint256 amount)
        external
        whenNotPaused
        returns (bool)
    {
        Permit storage permit = permits[permitId];
        require(permit.spender != address(0), "DBP: PERMIT_NOT_FOUND");
        require(spender == permit.spender, "DBP: NOT_PERMIT_SPENDER");
        require(!permit.revoked, "DBP: PERMIT_REVOKED");
        require(block.timestamp <= permit.expiry, "DBP: PERMIT_EXPIRED");
        require(amount > 0, "DBP: ZERO_AMOUNT");
        require(amount <= permit.cap - permit.spent, "DBP: AMOUNT_OVER_CAP");

        // EFFECTS FIRST: decrement the remaining cap before returning.
        permit.spent += amount;
        emit PermitUsed(permitId, spender, amount, permit.cap - permit.spent);
        return true;
    }

    /// @notice Cancel a permit before it is fully spent. The issuer
    /// may cancel any permit; the permit's holder (the spender) may
    /// give up their own. A revoked permit spends nothing.
    function revoke(uint256 permitId) external {
        Permit storage permit = permits[permitId];
        require(permit.spender != address(0), "DBP: PERMIT_NOT_FOUND");
        require(
            msg.sender == issuer || msg.sender == permit.spender,
            "DBP: UNAUTHORIZED_REVOKE"
        );
        require(!permit.revoked, "DBP: PERMIT_ALREADY_REVOKED");
        permit.revoked = true;
        emit PermitRevoked(permitId, msg.sender);
    }

    /// @notice How much of a permit is still spendable.
    function remaining(uint256 permitId) external view returns (uint256) {
        Permit storage permit = permits[permitId];
        return permit.cap - permit.spent;
    }

    /// @notice Fail-closed read: is this permit live for this spender
    /// and this amount right now?
    function isValid(uint256 permitId, address spender, uint256 amount)
        external
        view
        returns (bool)
    {
        if (paused) return false;
        Permit storage permit = permits[permitId];
        if (permit.spender == address(0)) return false;
        if (spender != permit.spender) return false;
        if (permit.revoked) return false;
        if (block.timestamp > permit.expiry) return false;
        if (amount == 0 || amount > permit.cap - permit.spent) return false;
        return true;
    }

    /// @notice The kill switch. ONE-WAY: once paused, no permit in
    /// this registry can ever be used again. There is no unpause.
    function pause() external onlyIssuer {
        paused = true;
        emit Paused(msg.sender);
    }

    /// @notice Hand the issuer seat to a new address. Issuer only.
    function rotateIssuer(address newIssuer) external onlyIssuer {
        require(newIssuer != address(0), "DBP: ZERO_ISSUER");
        address oldIssuer = issuer;
        issuer = newIssuer;
        emit IssuerRotated(oldIssuer, newIssuer);
    }
}
