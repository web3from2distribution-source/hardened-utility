// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {BoundedPermit} from "../src/BoundedPermit.sol";
import {HardenedVault} from "../src/HardenedVault.sol";

/// @notice Foundry tests for BoundedPermit + HardenedVault.
/// Proves the hardened pattern: a permit works within its cap and
/// expiry, the cap decays on use, and there is no way to grant an
/// unbounded (infinite) allowance — a max-uint cap is rejected at
/// issue. Run with: forge test
contract BoundedPermitTest is Test {
    BoundedPermit public registry;
    HardenedVault public vault;

    address public spender = address(0xBEEF);
    address public other = address(0xCAFE);

    uint256 public constant VAULT_FUNDING = 10 ether;

    function setUp() public {
        registry = new BoundedPermit();
        vault = new HardenedVault(address(registry));
        vm.deal(address(this), 100 ether);
        vault.deposit{value: VAULT_FUNDING}();
    }

    function _issue(uint256 cap, uint64 expiry) internal returns (uint256) {
        return registry.issue(spender, cap, expiry);
    }

    function _expiry(uint256 plusSeconds) internal view returns (uint64) {
        return uint64(block.timestamp + plusSeconds);
    }

    /// @notice A permit works within its cap and expiry.
    function testPermitWorksWithinCapAndExpiry() public {
        uint256 permitId = _issue(3 ether, _expiry(1 days));

        vm.prank(spender);
        vault.withdraw(permitId, 1 ether);
        assertEq(address(vault).balance, VAULT_FUNDING - 1 ether);
        assertEq(registry.remaining(permitId), 2 ether);

        vm.prank(spender);
        vault.withdraw(permitId, 2 ether);
        assertEq(address(vault).balance, VAULT_FUNDING - 3 ether);
        assertEq(registry.remaining(permitId), 0);
    }

    /// @notice The cap decays on use: spending the full cap empties it.
    function testCapDecrementsOnUse() public {
        uint256 permitId = _issue(3 ether, _expiry(1 days));

        vm.prank(spender);
        vault.withdraw(permitId, 1 ether);
        assertEq(registry.remaining(permitId), 2 ether);

        vm.prank(spender);
        vault.withdraw(permitId, 2 ether);
        assertEq(registry.remaining(permitId), 0);
    }

    /// @notice Spending beyond the remaining cap reverts — in one
    /// call, and cumulatively across calls.
    function testUseBeyondCapReverts() public {
        uint256 permitId = _issue(1 ether, _expiry(1 days));

        vm.prank(spender);
        vm.expectRevert("DBP: AMOUNT_OVER_CAP");
        vault.withdraw(permitId, 1 ether + 1 wei);

        vm.prank(spender);
        vault.withdraw(permitId, 1 ether);

        vm.prank(spender);
        vm.expectRevert("DBP: AMOUNT_OVER_CAP");
        vault.withdraw(permitId, 1 wei);
    }

    /// @notice Spending after the deadline reverts.
    function testUseAfterExpiryReverts() public {
        uint256 permitId = _issue(1 ether, _expiry(1 hours));

        vm.warp(block.timestamp + 2 hours);

        vm.prank(spender);
        vm.expectRevert("DBP: PERMIT_EXPIRED");
        vault.withdraw(permitId, 1 ether);
    }

    /// @notice A revoked permit spends nothing — revoked by the issuer.
    function testRevokedPermitReverts() public {
        uint256 permitId = _issue(1 ether, _expiry(1 days));
        registry.revoke(permitId);

        vm.prank(spender);
        vm.expectRevert("DBP: PERMIT_REVOKED");
        vault.withdraw(permitId, 1 ether);
    }

    /// @notice The permit holder (the spender) can give up their own permit.
    function testSpenderCanRevokeOwnPermit() public {
        uint256 permitId = _issue(1 ether, _expiry(1 days));

        vm.prank(spender);
        registry.revoke(permitId);

        vm.prank(spender);
        vm.expectRevert("DBP: PERMIT_REVOKED");
        vault.withdraw(permitId, 1 ether);
    }

    /// @notice The kill switch halts execution — and no new permit can
    /// be issued once it is triggered.
    function testKillSwitchHaltsExecution() public {
        uint256 permitId = _issue(1 ether, _expiry(1 days));
        registry.pause();

        vm.prank(spender);
        vm.expectRevert("DBP: PAUSED");
        vault.withdraw(permitId, 1 ether);

        vm.expectRevert("DBP: PAUSED");
        registry.issue(spender, 1 ether, _expiry(1 days));
    }

    /// @notice THE KEY NEGATIVE TEST: there is no way to grant an
    /// unbounded / infinite allowance. A max-uint cap is rejected at
    /// issue — and a zero cap is rejected too.
    function testMaxUintCapIsRejected() public {
        vm.expectRevert("DBP: UNBOUNDED_CAP");
        registry.issue(spender, type(uint256).max, _expiry(1 days));

        vm.expectRevert("DBP: UNBOUNDED_CAP");
        registry.issue(spender, 2 ** 256 - 1, _expiry(1 days));

        vm.expectRevert("DBP: ZERO_CAP");
        registry.issue(spender, 0, _expiry(1 days));
    }

    /// @notice Only the issuer can issue permits.
    function testOnlyIssuerCanIssue() public {
        vm.prank(other);
        vm.expectRevert("DBP: UNAUTHORIZED_ISSUER");
        registry.issue(spender, 1 ether, _expiry(1 days));
    }

    /// @notice Only the permit's named spender can spend it.
    function testOnlySpenderCanUse() public {
        uint256 permitId = _issue(1 ether, _expiry(1 days));

        vm.prank(other);
        vm.expectRevert("DBP: NOT_PERMIT_SPENDER");
        vault.withdraw(permitId, 1 ether);
    }

    /// @notice The issuer seat is rotatable; the old issuer loses the
    /// seat and the new issuer gains it.
    function testRotateIssuer() public {
        registry.rotateIssuer(other);

        vm.expectRevert("DBP: UNAUTHORIZED_ISSUER");
        registry.issue(spender, 1 ether, _expiry(1 days));

        vm.prank(other);
        uint256 permitId = registry.issue(spender, 1 ether, _expiry(1 days));
        (address gotSpender, , , , , ) = registry.permits(permitId);
        assertEq(gotSpender, spender);
    }

    /// @notice A permit cannot be issued with an expiry in the past.
    function testExpiryInPastReverts() public {
        vm.expectRevert("DBP: EXPIRY_IN_PAST");
        registry.issue(spender, 1 ether, uint64(block.timestamp - 1));
    }
}
