// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {Base} from "../utils/Base.sol";
import {TestToken, RawVerifier, MockLaunchHook, MockLaunchToken} from "../utils/Mocks.sol";

/// Fuzz tests for eligibility precedence, verifier answer decoding and stage checks.
contract EligibilityFuzzTest is Base {
    /// blocked overrides everything; then listed; then the verifier; then openMode.
    function testFuzz_precedence(bool blocked, bool listed, bool verified, bool open) public {
        TestToken t = new TestToken("T");
        address[] memory a = new address[](1);
        a[0] = address(t);
        vm.startPrank(owner);
        hook.setBlocked(a, blocked);
        hook.setListed(a, listed);
        hook.setOpenMode(open);
        vm.stopPrank();
        verifier.set(address(t), verified);

        bool expected = !blocked && (listed || verified || open);
        assertEq(hook.isEligible(address(t)), expected);

        PoolKey memory key = keyFor(address(t), address(0), 3000);
        if (!expected) expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.isRegistered(key.toId()), expected);
    }

    /// Only a successful call returning exactly 32 bytes that decode to 1 counts as a yes.
    function testFuzz_verifierAnswerDecoding(bytes calldata payload, bool reverts) public {
        RawVerifier rv = new RawVerifier();
        rv.set(payload, reverts);
        vm.prank(owner);
        hook.setVerifier(address(rv));
        TestToken t = new TestToken("T");
        bool expected = !reverts && payload.length == 32 && abi.decode(payload, (uint256)) == 1;
        assertEq(hook.isEligible(address(t)), expected);
    }

    function test_verifierBoolTrueIsEligible() public {
        RawVerifier rv = new RawVerifier();
        rv.set(abi.encode(true), false);
        vm.prank(owner);
        hook.setVerifier(address(rv));
        TestToken t = new TestToken("T");
        assertTrue(hook.isEligible(address(t)));
    }

    /// Eligibility through the launch stage verifier is exactly stage in [2, 4].
    function testFuzz_stageWindow(uint256 stage) public {
        MockLaunchHook lh = new MockLaunchHook();
        address[] memory hooks = new address[](1);
        hooks[0] = address(lh);
        LaunchStageVerifier v = new LaunchStageVerifier(owner, hooks);
        MockLaunchToken t = new MockLaunchToken();
        bytes32 id = lh.register(address(t), address(0xE45A), 0);
        lh.setWord(id, 11, stage);
        t.set(address(lh), id);
        assertEq(v.isEligible(address(t)), stage >= 2 && stage <= 4);
    }

    /// A token that reports an approved hook and an arbitrary pool id is never eligible unless that id is a
    /// registered launch in which it is the launched currency.
    function testFuzz_spoofedPoolIdNeverEligible(bytes32 claimedId, address otherLaunched) public {
        MockLaunchHook lh = new MockLaunchHook();
        address[] memory hooks = new address[](1);
        hooks[0] = address(lh);
        LaunchStageVerifier v = new LaunchStageVerifier(owner, hooks);
        MockLaunchToken fake = new MockLaunchToken();
        vm.assume(otherLaunched != address(fake) && otherLaunched != address(0xE45A));
        bytes32 genuine = lh.register(otherLaunched, address(0xE45A), 4);
        fake.set(address(lh), claimedId);
        assertFalse(v.isEligible(address(fake)));
        fake.set(address(lh), genuine);
        assertFalse(v.isEligible(address(fake)));
    }

    /// isEligible never reverts, whatever the token is.
    function testFuzz_verifierNeverReverts(address token) public view {
        hook.isEligible(token);
    }
}
