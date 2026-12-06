# Hardened Utility — BoundedPermit

A clean, hardened alternative to the unbounded ERC20 allowance — built to the DBPrecept Standard.

## The pattern this replaces

The unbounded allowance is a known, already-documented pattern: an owner grants a spender an allowance of the maximum possible value and forgets about it. That grant never decays and never expires, so the spender holds a permanent key to the owner's current *and future* balance. A single approval becomes a standing drain — not because of a new bug, but because the allowance itself was designed without a bound.

This repository replaces that pattern with a bounded permit. It is a demonstration of the hardened alternative, not a report of a new finding, and it claims no live exploit.

## The rules it follows (the DBPrecept Standard)

- **Default-Deny.** Nothing is allowed unless explicitly permitted. A withdrawal executes only by spending a permit the issuer created.
- **Every permit is bounded.** A permit names one spender, one maximum amount (cap), one deadline (expiry), and one nonce. A spend larger than the remaining cap, or after the deadline, is rejected.
- **The cap decays on use.** Every spend subtracts from the remaining cap. A fully spent permit is empty and never refills.
- **No unbounded grant is possible.** A cap at the largest possible uint256 value is rejected at issue. There is no infinite-allowance path anywhere in this code — no allowance mapping at all.
- **Every permit is revocable.** The issuer can cancel any permit, and the permit holder (the spender) can give up their own.
- **The kill switch is real.** The issuer's pause is one-way: once triggered, no permit can ever be used again. There is no unpause.
- **A human approves first.** Only the issuer creates permits. The deployer starts as the issuer, and the issuer seat is rotatable.

## Files

| File | What it is |
|---|---|
| `src/BoundedPermit.sol` | The core utility. The permit registry: issue, spend, revoke, pause, rotate issuer. Holds no funds and makes no external calls. |
| `src/HardenedVault.sol` | The demonstration. A vault that moves value only under a live bounded permit, with checks-effects-interactions and a reentrancy guard. |
| `test/BoundedPermit.t.sol` | Foundry tests proving the guarantees, including the key negative test: a max-uint cap is rejected. |
| `foundry.toml` | Foundry config, pinned to solc 0.8.39. |

## How to use it

Deploy `BoundedPermit` first — the deployer becomes the issuer — then deploy `HardenedVault` with the registry address, and fund the vault with `deposit()`.

```solidity
// 1. Issue a bounded permit: spender, cap, expiry.
uint256 permitId = registry.issue(spender, 3 ether, uint64(block.timestamp + 7 days));

// 2. The spender withdraws up to the remaining cap, before the deadline.
vault.withdraw(permitId, 1 ether);

// 3. Revoke it at any time (issuer, or the spender giving it up).
registry.revoke(permitId);

// 4. The kill switch halts every withdrawal, permanently.
registry.pause();

// 5. Hand the issuer seat to a new address.
registry.rotateIssuer(newIssuer);
```

Useful reads before spending: `registry.remaining(permitId)` returns the spendable remainder, and `registry.isValid(permitId, spender, amount)` answers fail-closed whether a permit is live for that spender and amount right now.

## How to run the tests

```bash
forge install foundry-rs/forge-std
forge test
```

The suite proves: a permit works within its cap and expiry; the cap decays on use; spending beyond the remaining cap reverts; spending after expiry reverts; a revoked permit reverts; the kill switch halts execution; only the issuer can issue; only the named spender can spend; the issuer seat is rotatable — and, the key negative test, a max-uint cap is rejected at issue.

## Contact

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [Twitter / X](https://x.com/web3from2build)
- Website: [dbprecept.us](https://dbprecept.us)

## License

MIT. See [LICENSE](LICENSE).
