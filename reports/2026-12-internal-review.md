# Memes Pool: Internal Security Review, December 2026

| | |
| --- | --- |
| Project | Memes Pool fee-tier pools on Elysium (chain id 99901) |
| Review type | Internal review by the Memes Pool team. **Not a third-party audit.** |
| Review period | 2026-12-01 to 2026-12-02 |
| Commit reviewed | `6b00ad6ec96e2c554bd2982200a58c353a2897f2` |
| Later commits | Up to `187078d6dfe2f6d37327b26ba3a48e312b114fd7` only add documentation and deployment records. `src/` is identical. |
| In scope | `FeeTierHook.sol`, `LaunchStageVerifier.sol`, `base/Rescuable.sol`, `interfaces/IEligibilityVerifier.sol` |
| Out of scope | `PoolRepricer.sol` (not deployed), scripts, Uniswap v4, OpenZeppelin, launchpad contracts, frontend |

## Contents

1. [Summary](#1-summary)
2. [System overview](#2-system-overview)
3. [Trust model and external assumptions](#3-trust-model-and-external-assumptions)
4. [Severity classification](#4-severity-classification)
5. [Findings](#5-findings)
6. [Reviewed areas without findings](#6-reviewed-areas-without-findings)
7. [Testing](#7-testing)
8. [Deployment verification](#8-deployment-verification)
9. [Disclaimer](#9-disclaimer)

## 1. Summary

The reviewed system is small and deliberately narrow. The hook uses a single Uniswap v4 callback,
`beforeInitialize`, holds no funds and has no influence on swaps, liquidity or fees once a pool exists. No issue was
found that lets anyone take funds from the hook, the verifier, the PoolManager or liquidity providers, or that lets an
ineligible token open a pool against the configured rules.

The most significant issue is a design property rather than a coding error. Pool creation is permissionless, so the
first caller chooses a pool's starting price (MP-01). Without the on-chain repricer, a pool tier can be squatted at a
wrong price for about 150,000 gas, and anyone who adds liquidity to it without slippage limits can lose value to
arbitrage. The team mitigates this in the frontend. The remaining findings concern centralization of the admin key,
assumptions about the launchpad, and documentation and code quality.

| Severity | Count |
| --- | --- |
| Critical | 0 |
| High | 0 |
| Medium | 1 |
| Low | 1 |
| Informational | 6 |

| ID | Title | Severity | Status |
| --- | --- | --- | --- |
| [MP-01](#mp-01-pool-initialization-can-be-front-run-or-squatted-at-an-arbitrary-price) | Pool initialization can be front-run or squatted at an arbitrary price | Medium | Acknowledged |
| [MP-02](#mp-02-all-privileged-roles-are-held-by-a-single-externally-owned-account) | All privileged roles are held by a single externally owned account | Low | Acknowledged |
| [MP-03](#mp-03-automatic-eligibility-relies-on-launchpad-invariants-the-verifier-cannot-check) | Automatic eligibility relies on launchpad invariants the verifier cannot check | Informational | Acknowledged |
| [MP-04](#mp-04-gating-applies-only-at-pool-creation) | Gating applies only at pool creation | Informational | Acknowledged |
| [MP-05](#mp-05-registry-metadata-is-descriptive-not-authoritative) | Registry metadata is descriptive, not authoritative | Informational | Acknowledged |
| [MP-06](#mp-06-design-documentation-is-out-of-date-with-the-deployed-code) | Design documentation is out of date with the deployed code | Informational | Acknowledged |
| [MP-07](#mp-07-rescue-surface-payable-receive-and-unchecked-erc721-recipient) | Rescue surface: payable `receive()` and unchecked ERC721 recipient | Informational | Won't fix |
| [MP-08](#mp-08-code-quality-and-gas-notes) | Code quality and gas notes | Informational | Won't fix |

Both contracts are immutable (no proxy). A code change for any finding would require a new deployment and a new
hook address, which would split the pool registry. This is why no finding is marked Fixed.

## 2. System overview

**FeeTierHook** is a Uniswap v4 hook whose address carries only the `BEFORE_INITIALIZE` permission bit. When the
PoolManager initializes a pool whose key names this hook, the hook checks, in order:

1. opening is not paused;
2. the fee is static (not the `0x800000` dynamic flag);
3. `minFee <= fee <= maxFee` and `(fee - minFee) % feeStep == 0` (production: 3000 to 30000 pips, step 1000, 28 tiers);
4. `tickSpacing == fee / 50` (production: 60 to 600);
5. at least one currency is an allowed pair asset (native HYPE, KNTQ, MONTRA);
6. the other currency is eligible: not blocked, and listed by a lister, or approved by the verifier, or `openMode`;
7. the pool is not already registered.

It then stores a `PoolRecord` and emits `PoolOpened`. All other callbacks revert and are never invoked, because their
permission bits are not set. Swaps, liquidity changes and fee collection go directly through the PoolManager. There
is no protocol fee. LPs hold standard PositionManager NFTs.

**LaunchStageVerifier** answers `isEligible(token)` without trusting the token. It reads `token.hook()` and
`token.poolId()`, requires the hook to be in an owner-approved set, reads `hook.poolKey(poolId)` and checks that
`keccak256(key) == poolId` and that the key names the same hook, reads `hook.poolConfig(poolId)`, requires
`exists == 1`, requires the launched currency (the non-quote side) to be `token`, and requires
`2 <= stage <= 4` (graduated or later).

**Rescuable** is the shared base: `Ownable2Step`, `renounceOwnership` disabled, a payable `receive()`, and owner-only
`emergencyWithdrawEth`, `emergencyWithdrawERC20` and `emergencyWithdrawERC721`.

## 3. Trust model and external assumptions

| Role | Powers | Cannot |
| --- | --- | --- |
| Owner (hook) | pause and unpause new openings; set the fee grid within 100 to 100000 pips; set the verifier; add or remove pair assets; add or remove listers; toggle `openMode`; list and block tokens; rescue assets held by the hook | change, pause or tax existing pools; move LP funds; touch the PoolManager or PositionManager |
| Lister (hook) | list and block tokens in batches; pause new openings | unpause; change any configuration; rescue |
| Owner (verifier) | approve or revoke launch hooks; rescue assets held by the verifier | anything in the hook |

On Elysium, at the time of review, one externally owned account
(`0xFa6727F6f376a522d0F717b634E2b4673E7C20C6`) is the owner of both contracts and is also a lister. See MP-02.

External components are trusted as follows:

- **Uniswap v4 PoolManager** enforces currency ordering, tick spacing bounds, hook address validity, the fee ceiling
  and the one-time initialization of each key. The hook relies on these checks and does not repeat them.
- **The approved launch hook** (`0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC`) is assumed to report its pools and
  stages truthfully, with `exists`, `quoteIsCurrency0` and `stage` at words 3, 4 and 11 of `poolConfig`. See MP-03.
- **Pair assets** are assumed to be standard tokens without transfer fees or rebasing. KNTQ is an upgradeable beacon
  proxy controlled by a third party. A change in its behaviour would affect every v4 pool that holds it, not only
  these pools.

## 4. Severity classification

| Severity | Meaning |
| --- | --- |
| Critical | Direct loss or permanent lock of user or protocol funds, exploitable by anyone at low cost. |
| High | Loss of funds or a broken core guarantee under realistic conditions. |
| Medium | Loss of funds only under specific conditions, or a cheap and persistent denial of service of core functionality. |
| Low | Limited impact, unlikely conditions, or risks that depend on the behaviour of a trusted party. |
| Informational | No direct security impact: design notes, assumptions, documentation and code quality. |

Statuses: **Acknowledged** means the team accepts the finding and handles it outside the contracts (operations,
frontend or documentation). **Fixed** means a code change was deployed. **Won't fix** means the team decided not to
act, with the reason given.

## 5. Findings

### MP-01: Pool initialization can be front-run or squatted at an arbitrary price

| | |
| --- | --- |
| Severity | Medium |
| Location | `FeeTierHook.sol` L150-176 (`beforeInitialize`), system design |
| PoC | [`poc/test/findings/MP01_InitializationSquatting.t.sol`](../poc/test/findings/MP01_InitializationSquatting.t.sol) |
| Status | Acknowledged |

**Description.** For each token, pair asset and fee there is exactly one valid key, because the tick spacing is
derived from the fee. Anyone can call `PoolManager.initialize` for that key with any `sqrtPriceX96`. The hook validates
the key but not the price, and it cannot: there is no reference price on chain. The caller needs no tokens. The
design originally included `PoolRepricer`, a helper that moves an empty or mispriced pool to a target price. The team
decided not to deploy it and to rely on a frontend price guard instead.

Consequences, each reproduced in the PoC:

1. *Tier denial of service.* After a squat, the honest opener's `initialize` reverts with `PoolAlreadyRegistered`.
   Squatting all 84 combinations for one token (28 tiers times 3 pair assets) costs about 12.6M gas in total, about
   150,000 gas per tier, and requires no capital. A squatter can do this as soon as a token graduates.
2. *Silent fallthrough in the standard open flow.* `PositionManager.initializePool` catches the revert and returns
   `type(int24).max`. In the recommended `multicall(initializePool, modifyLiquidities)` flow, the mint then runs at
   the squatter's price.
3. *Loss for unprotected liquidity.* In the PoC, an LP that adds full-range liquidity without amount limits into a
   pool squatted at 4x the fair price deposits a value of 250 tokens and, after arbitrage back to the fair price,
   leaves with about 200. The loss of about 49.85 tokens (20%) goes to the arbitrageur.
4. *Recovery needs a custom contract or several manual steps.* The Universal Router's v4 swap has no price limit.
   Without `PoolRepricer`, an empty squatted pool can be fixed either by a contract that swaps with
   `sqrtPriceLimitX96` set to the target (free on an empty pool), or with standard tooling: add a narrow one-sided
   position around the fair price, swap a small amount through the empty range into it, and withdraw. The PoC shows
   both, at a cost of gas plus rounding dust. A squat with real liquidity at a wrong price is simply arbitraged at the
   squatter's expense.

The same situation arises without an attacker. Any pool whose liquidity is fully withdrawn keeps its last price, and
the next LP inherits it. At the time of review the registry held one pool, the 0.40% HYPE/MONTRA pool used by the
deployment smoke test. It had zero liquidity and a price of about 2,689 MONTRA per HYPE, so it behaves exactly like a
squatted pool for the next opener.

**Impact.** No funds are at risk for users who add liquidity with tight `amount0Max` / `amount1Max`, which the PoC
confirms. Users of other interfaces, scripts or aggregators that skip slippage limits can lose a large share of their
deposit. Any tier can be blocked cheaply and persistently until someone repairs the price.

**Recommendation.**

1. Keep the frontend guard: before opening or adding liquidity, read `StateView.getSlot0(poolId)`. If the pool exists
   and its price deviates from the intended price beyond a small tolerance, block the action and explain why. Always
   send tight `amount0Max` / `amount1Max` on `MINT_POSITION` and `INCREASE_LIQUIDITY`. Treat a return value of
   `type(int24).max` from `initializePool` as "pool already existed".
2. Provide a repair path. Either deploy a reviewed repricer, or give users the standard-tooling recovery steps shown
   in `test_MP01_emptyPoolRepricedWithStandardToolingOnly`.
3. Document the slippage requirement for integrators, together with the registry and hook addresses.
4. If a future version is deployed, consider gating `beforeInitialize` on `sender` being an approved opener contract
   that initializes and seeds a pool atomically with caller-supplied price bounds. This trades some permissionlessness
   for squatting resistance.

**Team response.** Acknowledged. On 2026-12-01 the team decided not to deploy the on-chain repricer and to handle
mispriced pools in the Memes Pool interface: before opening or adding liquidity it reads the pool state, blocks the
action if the price deviates from the intended price beyond a small tolerance, and always sends tight amount limits.
This protects users of the Memes Pool interface only. Tier griefing remains possible and is repaired as described
above.

### MP-02: All privileged roles are held by a single externally owned account

| | |
| --- | --- |
| Severity | Low |
| Location | `FeeTierHook.sol` L244-297 (admin functions), `LaunchStageVerifier.sol` L37-41, `base/Rescuable.sol` |
| PoC | [`poc/test/findings/MP02_PrivilegedRoles.t.sol`](../poc/test/findings/MP02_PrivilegedRoles.t.sol) |
| Status | Acknowledged |

**Description.** The hook owner, the verifier owner and a hook lister are the same externally owned account on
Elysium. `renounceOwnership` is disabled on both contracts, so these powers exist for the lifetime of the contracts.
Ownership transfer is two-step.

**Impact.** The contracts limit the damage a compromised key can do. The PoC confirms that the owner cannot freeze,
tax or drain existing pools: after the owner pauses opening, removes the verifier and the pair asset, changes the fee
grid and blocks and delists the token, swaps still work and the LP withdraws in full. The hook never holds funds.
However, a compromised or careless key can:

- turn on `openMode`, list arbitrary tokens, or add an arbitrary pair asset, so pools for scam or malicious tokens
  appear in the official registry that the frontend reads;
- approve a launch hook with a different layout in the verifier (see MP-03);
- pause new openings indefinitely.

Users would lose funds only by trading or providing liquidity in such pools, but they would be doing so through the
official registry.

**Recommendation.** Transfer ownership of both contracts to a multisig, ideally behind a timelock for
`setOpenMode`, `setPairAsset`, `setVerifier` and `setLaunchHook`. Keep listing on a separate operational key with lister
rights only, which can list, block and pause but cannot unpause or reconfigure. Monitor the admin events
(`OpenModeSet`, `PairAssetSet`, `VerifierSet`, `ListerSet`, `LaunchHookSet`, `TokenListed`) and alert on them.

**Team response.** Acknowledged. Moving ownership of both contracts to a multisig is recommended; the decision and
the choice of signers are pending.

### MP-03: Automatic eligibility relies on launchpad invariants the verifier cannot check

| | |
| --- | --- |
| Severity | Informational |
| Location | `LaunchStageVerifier.sol` L56-84 (`inspect`) |
| PoC | [`poc/test/findings/MP03_LaunchStageVerifierTrust.t.sol`](../poc/test/findings/MP03_LaunchStageVerifierTrust.t.sol) |
| Status | Acknowledged |

**Description.** The verifier withstands spoofing by anyone who controls only the token contract. The PoC confirms
that the following are all rejected: a fake token that points at a real graduated pool, the quote asset of a
graduated launch, a token that points at a hook that is not approved, an unknown pool id, a `hook()` word with dirty
upper bits, `exists != 1`, a non-boolean `quoteIsCurrency0`, stages outside 2 to 4, externally owned accounts and
precompiles. A fuzz test confirms that a fake token is never eligible, whatever pool id it reports.

What the verifier cannot check is the approved launch hook itself. It trusts that:

1. `poolConfig` keeps `exists`, `quoteIsCurrency0` and `stage` at words 3, 4 and 11. The PoC shows that a hook with a
   different layout would be misread, so a non-graduated token could become eligible.
2. A `poolConfig` with `exists == 1` only exists for pools created by the launchpad factory. We checked this on chain
   with a simulated call (`eth_call`, nothing broadcast): calling `PoolManager.initialize` with the approved launch
   hook from an arbitrary address reverts inside the hook with `NotFactory()`.
3. Stages only move forward. If they did not, existing pools would still be unaffected (MP-04).

The launchpad itself is permissionless. Anyone can launch a token and, by buying it up to the graduation line, make it
eligible here. Graduation is a market milestone, not a statement that a token is safe.

**Impact.** None while the approved hook behaves as documented. A misreviewed hook approval would let non-graduated
tokens open pools, with the same impact as a bad listing (MP-02).

**Recommendation.** Before approving a new launch hook, re-run the fork tests against it, confirm the `poolConfig`
layout and confirm that pool creation is factory-only. Present eligibility in the interface as "graduated on the
launchpad", not as an endorsement, and use the block list for known bad tokens.

**Team response.** Acknowledged. Only the launch hook generation reviewed here is approved. The procedure above
applies to any future approval.

### MP-04: Gating applies only at pool creation

| | |
| --- | --- |
| Severity | Informational |
| Location | `FeeTierHook.sol` L150-176, L288-297 (`setBlocked`), L307-312 (`isFeeAllowed`) |
| PoC | [`poc/test/findings/MP04_CreationTimeChecks.t.sol`](../poc/test/findings/MP04_CreationTimeChecks.t.sol) |
| Status | Acknowledged |

**Description.** The hook runs only in `beforeInitialize`. Blocking or delisting a token, removing a pair asset,
changing the fee grid, revoking a launch hook or pausing does not affect pools that already exist: they stay
registered and fully tradable. After a grid change, `isFeeAllowed` returns false for the fee of existing pools on
removed tiers. In addition, the hook only gates pools whose key names it. Anyone can create a v4 pool for the same
tokens with no hook or with another hook, including for a blocked token. Such pools never appear in the registry.

**Impact.** This is by design (the hook guarantees it never interferes with LP funds), but it means the block list is
not an emergency brake. A token found to be malicious after its pools were opened stays tradable in them.

**Recommendation.** The frontend should apply the current block list to existing pools as well (hide them, or show a
warning and disable deposits), should treat `isFeeAllowed` as relevant to new pools only, and should only route
through pools in the registry.

**Team response.** Acknowledged. This is the intended trade-off.

### MP-05: Registry metadata is descriptive, not authoritative

| | |
| --- | --- |
| Severity | Informational |
| Location | `FeeTierHook.sol` L162-174, L427-430 |
| PoC | [`poc/test/findings/MP05_RegistryMetadata.t.sol`](../poc/test/findings/MP05_RegistryMetadata.t.sol) |
| Status | Acknowledged |

**Description.**

- `PoolRecord.initializer` is the direct caller of `PoolManager.initialize`. In the standard flow this is the
  PositionManager, not the user.
- `PoolOpened.origin` is `tx.origin`. It is informational only and is never used for authorization, which is correct.
- `PoolOpened.sqrtPriceX96` is the price chosen by the first caller (see MP-01).
- For a pool between two pair assets (for example KNTQ/MONTRA), the `token` label goes to the side with stronger
  eligibility, and to `currency1` on a tie. It says nothing about which asset is the launch token.

**Impact.** None on chain. Indexers or interfaces that treat these fields as identity or price data would display
wrong information.

**Recommendation.** Do not use `initializer` or `origin` as the pool creator for anything other than display. Never
use the opening price as a reference price. Read live prices from the PoolManager.

**Team response.** Acknowledged.

### MP-06: Design documentation is out of date with the deployed code

| | |
| --- | --- |
| Severity | Informational |
| Location | `DESIGN.md` L3, L158, L172-180 (section 6.2), L191; `.env.example` L12 |
| Status | Acknowledged |

**Description.** The design document, which the code comments refer to as the sole documentation, contradicts the
deployed system in several places:

- L158 states that `renounceOwnership` "still works" and describes the frozen state that would follow. The code
  reverts with `RenounceDisabled` on both contracts (tested in MP-02).
- L3 states that nothing has been deployed. Both contracts are live on Elysium.
- Section 6.2 presents `PoolRepricer` as the squatting mitigation. It is not deployed. A decision note at the end of
  the document supersedes it, but the section itself was not updated.
- L191 states that the contracts are not audited. This review is internal and does not change that statement for
  third-party purposes, but the line should point to this report.
- `.env.example` still defaults `DEPLOY_REPRICER=true`.

**Impact.** Integrators and reviewers could rely on incorrect statements about ownership and squatting protection.

**Recommendation.** Update `DESIGN.md` and `.env.example` to match the deployed state and link to this report.

**Team response.** Acknowledged. This is a documentation-only change in the contracts repository and does not
affect deployed code.

### MP-07: Rescue surface: payable `receive()` and unchecked ERC721 recipient

| | |
| --- | --- |
| Severity | Informational |
| Location | `base/Rescuable.sol` L22, L41-45 |
| PoC | [`poc/test/findings/MP07_Rescue.t.sol`](../poc/test/findings/MP07_Rescue.t.sol) |
| Status | Won't fix |

**Description.** Neither the hook nor the verifier ever needs native currency, yet both accept it through a payable
`receive()`. Accidental transfers are therefore accepted and must be rescued by the owner, instead of being rejected.
`emergencyWithdrawERC721` uses `transferFrom`, so an owner typo that sends an NFT to a contract that cannot handle
NFTs strands it there. NFTs sent to the hook with `safeTransferFrom` are rejected, because the hook does not implement
`onERC721Received`.

We also checked that the rescue functions, which call owner-chosen addresses, cannot be used to make the hook call
`PoolManager.initialize`. Under v4's `noSelfCall` rule that would skip `beforeInitialize`. The selectors used
(`transfer`, `transferFrom(address,address,uint256)`, and an empty call with value) do not exist on the PoolManager,
and the PoC confirms that all three revert.

**Impact.** Negligible. Only the owner can move assets, and only assets that the contracts hold by mistake.

**Recommendation.** In a future version, remove `receive()` from contracts that never need native currency, and use
`safeTransferFrom` for ERC721 rescue.

**Team response.** Won't fix. The contracts are immutable, the risk is negligible, and a redeploy would change the
hook address and split the registry.

### MP-08: Code quality and gas notes

| | |
| --- | --- |
| Severity | Informational |
| Location | `FeeTierHook.sol` (various) |
| Status | Won't fix |

**Description.**

1. `key.toId()` (a keccak over the key) is computed in `_validate` (L431) and again in `beforeInitialize` (L162).
2. The fee grid rule exists twice, in `isFeeAllowed` (L307-312) and in `_validate` (L415-418). The fuzz tests show
   that the two agree today, but a future edit could make them diverge.
3. `setOpeningPaused`, `pauseOpening`, `setOpenMode` and `setVerifier` emit events even when the value does not
   change, which adds noise to monitoring (see MP-02).
4. `poolIdAt` reverts with a generic array panic for an out-of-range index rather than a custom error.
5. The sources contain no NatSpec by house rule, so `DESIGN.md` is the only specification. This makes MP-06 more
   significant than it would otherwise be.

**Impact.** None on security. Gas impact is a few hundred gas per pool opening.

**Recommendation.** Address these in any future version.

**Team response.** Won't fix in the deployed contracts, for the same reason as MP-07.

## 6. Reviewed areas without findings

Each of the following areas was reviewed specifically, and each is covered by tests in
[`poc/test/properties/HookSurface.t.sol`](../poc/test/properties/HookSurface.t.sol) or the fuzz and invariant suites.

**Hook permission bits and address.** The deployed address `0x24DB...e000` has the low 14 bits `0x2000`, which is
exactly `BEFORE_INITIALIZE_FLAG`. `getHookPermissions` matches, and the constructor calls
`Hooks.validateHookPermissions`, so a mismatched deployment would have reverted. No return-delta flags are set, so
the hook cannot alter balances. The reverting stubs for the other callbacks are unreachable through the PoolManager.
A test runs swaps, liquidity changes and a donation on a hooked pool without touching them.

**`beforeInitialize` bypass paths.** We found none.

- Direct calls revert with `OnlyPoolManager`, and the invariant campaign confirms that no direct call ever succeeds.
- v4 skips the hook when the hook itself is the caller (`noSelfCall`). The hook never calls the PoolManager, and the
  rescue functions cannot reach `initialize` (MP-07).
- The verifier is called with `STATICCALL`, so it cannot re-enter state-changing code. A verifier that tries to write
  state fails and the token is treated as ineligible (fail closed).
- A pool keyed with another hook, or with none, is not a bypass: it is simply not in the registry (MP-04).
- A differential invariant campaign drives the real PoolManager with random keys, fees, tick spacings, prices and
  admin changes, and compares every outcome with an independent model of the rules. Zero mismatches.

**Fee and tick spacing math.** `_setFeeConfig` requires `minFee` and `feeStep` to be multiples of 50, and `maxFee`
to be on the grid. Every allowed fee is therefore a multiple of 50, and `fee / 50` is exact. With the hard bounds
(100 to 100000), tick spacing ranges from 2 to 2000, well inside v4's 1 to 32767. `tickSpacingForFee` cannot revert
for any `uint24`. Fuzzing confirms that a key initializes if and only if the fee is allowed and the spacing equals
`fee / 50`, that `setFeeConfig` accepts exactly the valid configurations, and that production has exactly 28 tiers.
Because the spacing is a function of the fee, each token, pair and fee maps to a single pool, which prevents
spacing-variant fragmentation.

**Dynamic fee flag misuse.** `0x800000` is rejected explicitly by `_validate` and `isFeeAllowed`. Values carrying the
override flag `0x400000` exceed `MAX_LP_FEE` and are rejected by the PoolManager before the hook runs. Since the fee is
static, the fee in the key is the fee charged, permanently.

**Stage spoofing.** See MP-03. An attacker who controls only a token contract cannot make it eligible. This holds
whether the attacker supplies a fake hook, a real pool id, an arbitrary pool id, a quote-side asset, dirty return data
or an excessive return size.

**Native and ERC20 ordering.** Native HYPE is `address(0)` and always sorts as `currency0`. `_eligibility` returns 0
for `address(0)`, so native can never be the labelled token, and `setListed` and `setBlocked` reject the zero
address. Reversed keys are rejected by the PoolManager (`CurrenciesOutOfOrderOrEqual`) and reported by `checkKey`.
Wrapped native (WHYPE) is not a pair asset and is rejected with `NoPairAsset`, which is also confirmed on the live
chain. Two eligible tokens without a pair asset are rejected.

**Reentrancy.** `beforeInitialize` performs only static calls before writing state, and the verifier performs only
static calls. No path can re-enter a state-changing function. The rescue functions are owner-only and write no state
after their external calls.

**Custody.** The hook and verifier hold no user funds at any point, as shown by the invariant
`invariant_hookHoldsNothing` and by `test_MP02_hookHoldsNoFunds`. LP positions are standard PositionManager NFTs.

**Gas griefing of eligibility.** If an opener supplies too little gas for the verifier call, the token is treated as
ineligible and the transaction reverts. An ineligible token cannot be made eligible by gas manipulation. Registry
arrays grow without limit, but every list view is paginated (maximum 500), so no view can be made to run out of gas.

**Access control.** Every state-changing function except `beforeInitialize` is `onlyOwner` or `onlyListerOrOwner`.
The lister cannot unpause or reconfigure (MP-02 PoC).

## 7. Testing

The [`poc/`](../poc) Foundry project compiles an exact copy of the in-scope sources with the deployment compiler
settings, and tests them against a real `PoolManager` built from the pinned v4-core sources.

| Suite | Location | Tests |
| --- | --- | --- |
| Finding PoCs and regressions | `poc/test/findings/` | 37 |
| Hook surface properties | `poc/test/properties/` | 17 |
| Fuzz: fee grid and spacing | `poc/test/fuzz/FeeGrid.fuzz.t.sol` | 6 (5 fuzz tests at 2,000 runs, 1 unit test) |
| Fuzz: eligibility and verifier | `poc/test/fuzz/Eligibility.fuzz.t.sol` | 6 (5 fuzz tests at 2,000 runs, 1 unit test) |
| Invariant: differential registry model | `poc/test/invariant/Registry.invariant.t.sol` | 5 invariants (128 runs x 64 calls) |
| Live deployment, read-only (opt in) | `poc/test/fork/LiveDeployment.t.sol` | 4 |

Result: all 71 offline tests pass. The 4 live tests pass against Elysium when `ELYSIUM_RPC_URL` is set, and are
skipped otherwise. A deeper profile (`FOUNDRY_PROFILE=deep`, 20,000 fuzz runs and 512 x 128 invariant calls) also
passes.

Static analysis with Slither 0.11.6 reported 14 results, none of which is a vulnerability. The triage is in
[`tools/slither.md`](../tools/slither.md).

## 8. Deployment verification

| Check | Result |
| --- | --- |
| Runtime bytecode of FeeTierHook equals the reviewed source (immutables masked) | Match, 13,646 bytes |
| Runtime bytecode of LaunchStageVerifier equals the reviewed source | Match, 4,772 bytes |
| `FeeTierHook.poolManager` (immutable) | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |
| Hook address permission bits | `0x2000` (`beforeInitialize` only) |
| Fee grid | 3000 / 30000 / 1000 |
| Pair assets | native, KNTQ `0xe45a...acF0`, MONTRA `0x063F...F327` |
| `openMode`, `openingPaused` | false, false |
| Verifier in hook | `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3` |
| Approved launch hooks | `0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC` only |
| Owner of both contracts, pending owner | `0xFa6727F6f376a522d0F717b634E2b4673E7C20C6` (an EOA, also a lister), none |

Reproduce with `python3 tools/verify_bytecode.py` after `forge build` in `poc/`, and with
`ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path test/fork/LiveDeployment.t.sol`.

## 9. Disclaimer

This report is the result of an internal review performed by the Memes Pool team over a limited period. It is not a
third-party audit, and it does not guarantee that the code is free of vulnerabilities. It covers only the files and
commit listed above, under the stated assumptions about external contracts. Providing liquidity and trading carry
market risks that no code review addresses. An independent audit is recommended before significant value is placed
in these pools.
