# Memes Pool: Internal Security Review

Internal security review of the Memes Pool smart contracts deployed on Elysium (chain id 99901).

> This is an internal review performed by the Memes Pool team. It is **not** a third-party audit, and it is not a
> guarantee that the contracts are free of defects. It is published for transparency, so that users, liquidity
> providers and integrators can see what was reviewed, how it was reviewed, and what was found.

Full report: [reports/2026-12-internal-review.md](reports/2026-12-internal-review.md)

## Summary

Memes Pool lets anyone open a Uniswap v4 pool for a graduated launchpad token, paired with native HYPE, KNTQ or
MONTRA, at a fee tier from 0.30% to 3.00%. A single hook validates each new pool once, in `beforeInitialize`, and
keeps an on-chain registry. It has no other callbacks, charges no protocol fee and never holds funds. LPs hold
standard Uniswap v4 PositionManager NFTs.

The review found no way to take funds from users, LPs or the contracts, and no way to open a pool against the
configured rules. The main finding (MP-01) is a design property of permissionless pool creation: the first caller
sets a pool's starting price, and with no on-chain repricer deployed, pool tiers can be squatted cheaply. Users who
add liquidity with slippage limits, as the Memes Pool interface does, are not exposed to loss.

| Severity | Count |
| --- | --- |
| Critical | 0 |
| High | 0 |
| Medium | 1 |
| Low | 1 |
| Informational | 6 |

| ID | Title | Severity | Status |
| --- | --- | --- | --- |
| MP-01 | Pool initialization can be front-run or squatted at an arbitrary price | Medium | Acknowledged |
| MP-02 | All privileged roles are held by a single externally owned account | Low | Acknowledged |
| MP-03 | Automatic eligibility relies on launchpad invariants the verifier cannot check | Informational | Acknowledged |
| MP-04 | Gating applies only at pool creation | Informational | Acknowledged |
| MP-05 | Registry metadata is descriptive, not authoritative | Informational | Acknowledged |
| MP-06 | Design documentation is out of date with the deployed code | Informational | Acknowledged |
| MP-07 | Rescue surface: payable `receive()` and unchecked ERC721 recipient | Informational | Won't fix |
| MP-08 | Code quality and gas notes | Informational | Won't fix |

## Scope

| Item | Value |
| --- | --- |
| Repository | [Memes Pool contracts](https://github.com/MemesPool/contracts) |
| Commit reviewed | `6b00ad6ec96e2c554bd2982200a58c353a2897f2` |
| Later commits | Up to `187078d6dfe2f6d37327b26ba3a48e312b114fd7`, documentation and deployment records only; `src/` unchanged |
| Compiler | solc 0.8.26, EVM `cancun`, optimizer on (1000 runs), `via_ir` off, `bytecode_hash = none` |
| Dependencies | Uniswap v4-periphery `dce236d` (v4-core `59d3ecf`), OpenZeppelin Contracts 5.7.0 |

### In scope

| File | SHA-256 |
| --- | --- |
| `src/FeeTierHook.sol` | `aaf584779e86c0c7154d6955d3ad9a2200e9b00b2c4429352d33f0deca10f576` |
| `src/LaunchStageVerifier.sol` | `90f5e55ee938f3089ab35a1d48065e24e688de0396e8091450aa295ff034469e` |
| `src/base/Rescuable.sol` | `eb6a538840674a496aa9aae4b3a569f6e5776bc78136334e0b75029c8626a3b6` |
| `src/interfaces/IEligibilityVerifier.sol` | `f766879ffb08bac7869c7c2df045edba78e724760270abdabcd82b0322a30563` |

An exact copy of these files is in [`poc/src`](poc/src).

### Out of scope

- `src/PoolRepricer.sol`. It exists in the repository but is **not deployed**. MP-01 describes how its absence
  affects the system.
- Deployment and salt-mining scripts, and the project's own test suite.
- Uniswap v4 core and periphery, OpenZeppelin, and the launchpad contracts (launch tokens and launch hook). These are
  external dependencies. The assumptions made about them are listed in section 3 of the report.
- The web interface. Where a finding depends on interface behaviour, the report says so.

### Deployed contracts (Elysium, chain id 99901)

| Contract | Address |
| --- | --- |
| FeeTierHook | `0x24DB6c3058E518Df626d07A79d7707Cbd804e000` |
| LaunchStageVerifier | `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3` |
| Uniswap v4 PoolManager (external) | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |

We compared the deployed runtime bytecode of both contracts byte for byte with the bytecode compiled from the reviewed
sources, with immutables masked. Both match. The only immutable (`FeeTierHook.poolManager`) holds the PoolManager
address above.

## Methodology

1. **Manual review** of every in-scope line against the intended design. Focus areas: hook permission bits and
   address, every path into `beforeInitialize`, fee and tick spacing math, eligibility spoofing, privileged roles,
   reentrancy, rescue functions, native and ERC20 currency ordering, and the dynamic fee flag.
2. **On-chain verification** of the deployed bytecode and configuration (owner, listers, verifier, fee grid, pair
   assets, approved launch hooks).
3. **Proof of concept and regression tests** for every finding, run against a real Uniswap v4 `PoolManager` built
   from the pinned v4-core sources.
4. **Fuzz and invariant testing** of the fee grid, tick spacing, eligibility and the pool registry, including a
   differential invariant campaign that compares every pool-opening outcome with an independent model of the rules.
5. **Static analysis** with Slither 0.11.6. The triaged output is in [`tools/slither.md`](tools/slither.md).

## Repository layout

    reports/2026-12-internal-review.md   full report
    poc/src/                             exact copy of the in-scope sources
    poc/test/findings/                   PoC and regression tests, one file per finding
    poc/test/properties/                 tests for reviewed areas without findings
    poc/test/fuzz/                       fuzz tests (fee grid, eligibility, verifier)
    poc/test/invariant/                  differential registry invariant campaign
    poc/test/fork/                       opt-in read-only checks against the live deployment
    tools/slither.md                     Slither triage
    tools/slither-output.txt             Slither raw output
    tools/verify_bytecode.py             deployed bytecode comparison

## Reproducing

Requirements: [Foundry](https://getfoundry.sh) and git. Python 3 is needed for the bytecode check and Slither.

    cd poc
    ./install-deps.sh        # pinned forge-std, OpenZeppelin 5.7.0, v4-periphery dce236d
    forge test               # 71 tests; the live-deployment suite is skipped
    FOUNDRY_PROFILE=deep forge test    # 20,000 fuzz runs, 512 x 128 invariant calls

    # read-only checks against Elysium (nothing is broadcast)
    ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path test/fork/LiveDeployment.t.sol

    # deployed bytecode equals the reviewed source
    cd .. && python3 tools/verify_bytecode.py

Results at the time of review: 71 of 71 offline tests pass under both the default and deep profiles, and 4 of 4 live
checks pass.

## License

[MIT](LICENSE)
