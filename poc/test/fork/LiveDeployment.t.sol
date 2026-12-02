// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";

/// Read-only checks against the live Elysium deployment. Opt in with:
///   ELYSIUM_RPC_URL=https://rpc.elysium.kinetiq.xyz forge test --match-path test/fork/LiveDeployment.t.sol
/// Without ELYSIUM_RPC_URL the tests are skipped. Nothing is broadcast.
contract LiveDeploymentTest is Test {
    FeeTierHook internal constant HOOK = FeeTierHook(payable(0x24DB6c3058E518Df626d07A79d7707Cbd804e000));
    LaunchStageVerifier internal constant VERIFIER =
        LaunchStageVerifier(payable(0xaB249c3bf80027139f5318350E9bC6d33f12D7f3));
    address internal constant POOL_MANAGER = 0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1;
    address internal constant LAUNCH_HOOK = 0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC;
    address internal constant KNTQ = 0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0;
    address internal constant MONTRA = 0x063F7Cc5339f92a5FD7BaF3D22233044FdA1F327;
    address internal constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;

    function setUp() public {
        string memory rpc = vm.envOr("ELYSIUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
    }

    function test_live_configuration() public {
        assertEq(block.chainid, 99901);
        assertEq(address(HOOK.poolManager()), POOL_MANAGER);
        assertEq(HOOK.verifier(), address(VERIFIER));
        assertEq(HOOK.minFee(), 3000);
        assertEq(HOOK.maxFee(), 30000);
        assertEq(HOOK.feeStep(), 1000);
        assertFalse(HOOK.openMode());
        address[] memory pairs = HOOK.pairAssets();
        assertEq(pairs.length, 3);
        assertTrue(HOOK.isPairAsset(address(0)));
        assertTrue(HOOK.isPairAsset(KNTQ));
        assertTrue(HOOK.isPairAsset(MONTRA));
        assertFalse(HOOK.isPairAsset(WHYPE));
        address[] memory lh = VERIFIER.launchHooks();
        assertEq(lh.length, 1);
        assertEq(lh[0], LAUNCH_HOOK);
        assertEq(HOOK.owner(), VERIFIER.owner());
        emit log_named_address("owner (hook and verifier)", HOOK.owner());
        emit log_named_uint("registered pools", HOOK.poolCount());
        emit log_named_uint("listed tokens", HOOK.listedTokenCount());
    }

    function test_live_permissionBits() public pure {
        assertEq(uint160(address(HOOK)) & Hooks.ALL_HOOK_MASK, uint160(Hooks.BEFORE_INITIALIZE_FLAG));
    }

    function test_live_eligibilityOfKnownAssets() public view {
        assertTrue(VERIFIER.isEligible(MONTRA)); // graduated launch token
        assertFalse(VERIFIER.isEligible(KNTQ)); // not a launch token
        assertFalse(VERIFIER.isEligible(WHYPE));
    }

    /// Simulated on the fork only: an ineligible token cannot open a pool.
    function test_live_ineligibleTokenCannotOpen() public {
        PoolKey memory key = HOOK.buildPoolKey(WHYPE, address(0), 3000);
        if (HOOK.isEligible(WHYPE)) return;
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(HOOK),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(FeeTierHook.TokenNotEligible.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        IPoolManager(POOL_MANAGER).initialize(key, 79228162514264337593543950336);
    }
}
