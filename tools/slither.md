# Slither triage

| Item | Value |
| --- | --- |
| Tool | Slither 0.11.6 (all 102 detectors, default configuration) |
| Target | `poc/` (an exact copy of the in-scope sources) |
| Command | `slither . --filter-paths "lib/\|test/" --exclude-dependencies` run inside `poc/` |
| Raw output | [`slither-output.txt`](slither-output.txt) |
| Results | 14 (1 High, 6 Low, 7 Informational by Slither's own classification) |

Slither reported that it could not generate its intermediate representation for `FeeTierHook.tickSpacingForFee`
(a known limitation with the overloaded OpenZeppelin `SafeCast` helpers). That function is pure arithmetic and is
covered by `testFuzz_tickSpacingForFeeTotal` and `testFuzz_allowedFeeHasExactSpacingInBounds` instead.

None of the results is a vulnerability. Two of them relate to items that are discussed in the report (MP-07).

| # | Detector | Slither impact | Location | Triage |
| --- | --- | --- | --- | --- |
| 1 | `arbitrary-send-erc20` | High | `Rescuable.emergencyWithdrawERC721` | **False positive.** The `from` argument is hard-coded to `address(this)`, and the function is `onlyOwner`. It can only move NFTs that the contract itself holds. The use of `transferFrom` instead of `safeTransferFrom` is noted in MP-07. |
| 2 | `missing-zero-check` | Low | `FeeTierHook` constructor, `verifier_` | **By design.** A zero verifier disables automatic eligibility, and `_eligibility` checks for it explicitly. |
| 3 | `missing-zero-check` | Low | `FeeTierHook.setVerifier` | **By design.** Same as 2. Setting zero is the documented way to switch the verifier off. |
| 4 | `reentrancy-events` | Low | `Rescuable.emergencyWithdrawERC721` | **Not exploitable.** Owner-only, no state is written after the call, and the event order has no security meaning. |
| 5 | `reentrancy-events` | Low | `Rescuable.emergencyWithdrawEth` | **Not exploitable.** Same as 4. |
| 6 | `return-bomb` | Low | `LaunchStageVerifier.inspect` (calls to the launch hook) | **Not exploitable.** The launch hook must be in the owner-approved set before these calls are made, so it is trusted code. |
| 7 | `return-bomb` | Low | `LaunchStageVerifier._word` (calls to the token) | **Not exploitable.** A token can return a large buffer within its 30,000 gas cap, which costs the verifier memory gas. The total stays well inside the 500,000 gas the hook forwards, and any failure, including running out of gas, makes the token ineligible. A malicious token can only make itself ineligible (fail closed). |
| 8 | `assembly` | Informational | `FeeTierHook.beforeInitialize` | Reviewed. Re-raises the stored 4-byte custom error selector. Correct and memory-safe. |
| 9 | `assembly` | Informational | `LaunchStageVerifier._at` | Reviewed. Reads word `index` of a `bytes` buffer. Every call site checks the buffer length first (`== 32`, `== 160`, `>= 384`), so no read goes past the returned data. |
| 10 | `low-level-calls` | Informational | `LaunchStageVerifier.inspect` | Intended. Static calls with gas caps, with length checks on the return data. |
| 11 | `low-level-calls` | Informational | `FeeTierHook._eligibility` | Intended. A static call with a gas cap; only an exact 32-byte value of 1 counts as yes (fuzzed in `testFuzz_verifierAnswerDecoding`). |
| 12 | `low-level-calls` | Informational | `LaunchStageVerifier._word` | Intended. Same as 10. |
| 13 | `low-level-calls` | Informational | `Rescuable.emergencyWithdrawEth` | Intended. Native transfer with a success check. |
| 14 | `missing-inheritance` | Informational | `FeeTierHook` vs `IEligibilityVerifier` | False positive. `FeeTierHook.isEligible` shares the signature, but the hook is not meant to be a verifier. |

To reproduce:

    python3 -m venv .venv && .venv/bin/pip install slither-analyzer
    cd poc && ../.venv/bin/slither . --filter-paths "lib/|test/" --exclude-dependencies
