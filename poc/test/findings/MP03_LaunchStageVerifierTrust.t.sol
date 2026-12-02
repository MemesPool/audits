// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Base} from "../utils/Base.sol";
import {MockLaunchHook, MockLaunchToken} from "../utils/Mocks.sol";

/// Returns a hook() word with dirty upper bits.
contract DirtyToken {
    address internal h;

    constructor(address h_) {
        h = h_;
    }

    function hook() external view returns (uint256) {
        return uint256(uint160(h)) | (1 << 200);
    }

    function poolId() external pure returns (bytes32) {
        return bytes32(0);
    }
}

/// MP-03: The verifier relies on launchpad invariants that it cannot check.
/// The first group shows that spoofing attempts by an attacker who controls only the token contract fail.
/// The last tests show what the verifier does have to trust: the approved launch hook itself.
contract MP03_LaunchStageVerifierTrustTest is Base {
    LaunchStageVerifier internal lsv;
    MockLaunchHook internal launchHook;
    MockLaunchToken internal real;
    bytes32 internal realId;
    address internal constant QUOTE = address(0xE45A);

    function setUp() public override {
        super.setUp();
        launchHook = new MockLaunchHook();
        address[] memory hooks = new address[](1);
        hooks[0] = address(launchHook);
        lsv = new LaunchStageVerifier(owner, hooks);
        real = new MockLaunchToken();
        realId = launchHook.register(address(real), QUOTE, 4);
        real.set(address(launchHook), realId);
    }

    function test_MP03_genuineGraduatedTokenIsEligible() public view {
        (bool found, address h, bytes32 id, uint256 stage) = lsv.inspect(address(real));
        assertTrue(found);
        assertEq(h, address(launchHook));
        assertEq(id, realId);
        assertEq(stage, 4);
        assertTrue(lsv.isEligible(address(real)));
    }

    function test_MP03_stageBoundaries() public {
        for (uint256 s = 0; s < 8; ++s) {
            launchHook.setWord(realId, 11, s);
            assertEq(lsv.isEligible(address(real)), s >= 2 && s <= 4);
        }
    }

    /// A fake token that claims a real graduated pool is rejected: the launched side of that key is another token.
    function test_MP03_fakeTokenPointingAtRealGraduatedPoolIsRejected() public {
        MockLaunchToken fake = new MockLaunchToken();
        fake.set(address(launchHook), realId);
        assertFalse(lsv.isEligible(address(fake)));
    }

    /// The quote asset of a graduated launch is not eligible through that launch.
    function test_MP03_quoteAssetOfAGraduatedLaunchIsRejected() public {
        MockLaunchToken quoteToken = new MockLaunchToken();
        bytes32 id = launchHook.register(address(real), address(quoteToken), 4);
        quoteToken.set(address(launchHook), id);
        assertFalse(lsv.isEligible(address(quoteToken)));
    }

    /// A self-deployed hook that mimics the interface is ignored unless the owner approved it.
    function test_MP03_unapprovedLaunchHookIsRejected() public {
        MockLaunchHook rogue = new MockLaunchHook();
        MockLaunchToken t = new MockLaunchToken();
        bytes32 id = rogue.register(address(t), QUOTE, 4);
        t.set(address(rogue), id);
        assertFalse(lsv.isEligible(address(t)));
    }

    function test_MP03_unknownPoolIdIsRejected() public {
        MockLaunchToken t = new MockLaunchToken();
        t.set(address(launchHook), keccak256("nope"));
        assertFalse(lsv.isEligible(address(t)));
    }

    function test_MP03_dirtyHookWordIsRejected() public {
        DirtyToken t = new DirtyToken(address(launchHook));
        assertFalse(lsv.isEligible(address(t)));
    }

    function test_MP03_nonContractsAndZeroAreRejected() public view {
        assertFalse(lsv.isEligible(address(0)));
        assertFalse(lsv.isEligible(attacker));
        assertFalse(lsv.isEligible(address(4))); // identity precompile echoes calldata
    }

    function test_MP03_notExistingPoolIsRejected() public {
        launchHook.setWord(realId, 3, 0);
        assertFalse(lsv.isEligible(address(real)));
        launchHook.setWord(realId, 3, 1);
        launchHook.setWord(realId, 4, 2); // quoteIsCurrency0 must be a bool
        assertFalse(lsv.isEligible(address(real)));
    }

    /// End to end: wired into the hook, a genuine graduated token opens and a spoof does not.
    function test_MP03_endToEndThroughFeeTierHook() public {
        vm.prank(owner);
        hook.setVerifier(address(lsv));
        manager.initialize(keyFor(address(real), address(0), 3000), SQRT_1_1);
        assertEq(hook.poolRecord(keyFor(address(real), address(0), 3000).toId()).token, address(real));

        MockLaunchToken fake = new MockLaunchToken();
        fake.set(address(launchHook), realId);
        PoolKey memory fakeKey = keyFor(address(fake), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(fakeKey, SQRT_1_1);
    }

    /// What has to be trusted: an approved hook's poolConfig layout and stage values are taken as given.
    /// A future hook generation with a different layout, approved without review, would be misread.
    function test_MP03_approvedHookIsTrustedForLayoutAndStage() public {
        MockLaunchToken t = new MockLaunchToken();
        bytes32 id = launchHook.register(address(t), QUOTE, 0);
        t.set(address(launchHook), id);
        assertFalse(lsv.isEligible(address(t)));
        // the same word now means something else in a hypothetical new layout
        launchHook.setWord(id, 11, 3);
        assertTrue(lsv.isEligible(address(t)));
    }

    /// Removing a hook from the approved set immediately stops automatic eligibility for its tokens.
    function test_MP03_revokingHookRemovesEligibility() public {
        assertTrue(lsv.isEligible(address(real)));
        vm.prank(owner);
        lsv.setLaunchHook(address(launchHook), false);
        assertFalse(lsv.isEligible(address(real)));
    }
}
