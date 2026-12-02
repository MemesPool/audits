# Memes Pool: Internal Security Review

Internal security review of the Memes Pool smart contracts deployed on Elysium (chain id 99901).

> This is an internal review performed by the Memes Pool team. It is **not** a third-party audit, and it is not a
> guarantee that the contracts are free of defects. It is published for transparency, so that users, liquidity
> providers and integrators can see what was reviewed, how it was reviewed, and what was found.

## Scope

| Item | Value |
| --- | --- |
| Repository | Memes Pool contracts (private) |
| Commit | `6b00ad6ec96e2c554bd2982200a58c353a2897f2` |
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

- `src/PoolRepricer.sol`. It exists in the repository but is **not deployed**. See MP-01 for how its absence affects
  the system.
- Deployment and salt-mining scripts, and the project's own test suite.
- Uniswap v4 core and periphery (PoolManager, PositionManager, Universal Router, StateView), OpenZeppelin, and the
  launchpad contracts (launch tokens and the launch hook). These are treated as external dependencies. Assumptions made
  about them are listed in the report.
- The web frontend. Where a finding depends on frontend behaviour, this is stated explicitly.

### Deployed contracts (Elysium, chain id 99901)

| Contract | Address |
| --- | --- |
| FeeTierHook | `0x24DB6c3058E518Df626d07A79d7707Cbd804e000` |
| LaunchStageVerifier | `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3` |
| Uniswap v4 PoolManager (external) | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |

The deployed runtime bytecode of both contracts was compared byte for byte with the bytecode compiled from the
reviewed sources, with immutables masked. Both match. The only immutable (`FeeTierHook.poolManager`) holds the
PoolManager address above. To reproduce: build `poc/`, then run `python3 tools/verify_bytecode.py`.

## Methodology

1. **Manual review** of every in-scope line, against the intended design (a Uniswap v4 hook that only gates pool
   creation, a fee grid with a fixed fee to tick spacing ratio, and launchpad graduation as the eligibility rule).
   Focus areas: hook permission bits and address, every path into `beforeInitialize`, fee and tick spacing math,
   eligibility spoofing, privileged roles, reentrancy, rescue functions, currency ordering and the dynamic fee flag.
2. **On-chain verification** of the deployed configuration (owner, listers, verifier, fee grid, pair assets, approved
   launch hooks) and of the deployed bytecode.
3. **Proof of concept and regression tests** in [`poc/`](poc), one or more per finding, run against a real Uniswap v4
   `PoolManager` built from the pinned v4-core sources.
4. **Fuzz and invariant tests** for the fee grid, tick spacing, eligibility and the pool registry.
5. **Static analysis** with Slither. The triaged output is in [`tools/slither.md`](tools/slither.md).

## License

[MIT](LICENSE)
