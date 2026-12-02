// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Base} from "../utils/Base.sol";
import {TestToken, StateChangingVerifier} from "../utils/Mocks.sol";

/// Properties verified during the review that did not produce a finding.
contract HookSurfaceTest is Base {
    address internal constant DEPLOYED_HOOK = 0x24DB6c3058E518Df626d07A79d7707Cbd804e000;

    // ---- permission bits vs address

    function test_deployedAddressCarriesOnlyBeforeInitialize() public pure {
        assertEq(uint160(DEPLOYED_HOOK) & Hooks.ALL_HOOK_MASK, uint160(Hooks.BEFORE_INITIALIZE_FLAG));
        assertTrue(Hooks.isValidHookAddress(IHooks(DEPLOYED_HOOK), 3000));
    }

    function test_permissionsMatchAddress() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.beforeInitialize);
        assertFalse(
            p.afterInitialize || p.beforeAddLiquidity || p.afterAddLiquidity || p.beforeRemoveLiquidity
                || p.afterRemoveLiquidity || p.beforeSwap || p.afterSwap || p.beforeDonate || p.afterDonate
                || p.beforeSwapReturnDelta || p.afterSwapReturnDelta || p.afterAddLiquidityReturnDelta
                || p.afterRemoveLiquidityReturnDelta
        );
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, HOOK_FLAGS);
    }

    function test_constructorRejectsAddressWithWrongBits() public {
        vm.expectPartialRevert(Hooks.HookAddressNotValid.selector);
        new FeeTierHook(IPoolManager(address(manager)), owner, address(0), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP);
    }

    /// Swaps, adds, removes and donations never call the hook, so the reverting stubs are unreachable.
    function test_otherCallbacksAreNeverInvoked() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        manager.initialize(key, SQRT_1_1);
        TestToken t0 = TestToken(Currency.unwrap(key.currency0));
        TestToken t1 = TestToken(Currency.unwrap(key.currency1));
        fund(alice, t0, 10 ether);
        fund(alice, t1, 10 ether);
        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        addLiquidity(alice, key, lo, hi, 1 ether, 0);
        swapExactIn(alice, key, true, 0.1 ether, 0, 0);
        swapExactIn(alice, key, false, 0.1 ether, 0, 0);
        PoolDonateTest donor = new PoolDonateTest(manager);
        vm.startPrank(alice);
        t0.approve(address(donor), type(uint256).max);
        t1.approve(address(donor), type(uint256).max);
        donor.donate(key, 1000, 1000, "");
        vm.stopPrank();
        removeLiquidity(alice, key, lo, hi, 1 ether);
    }

    // ---- beforeInitialize entry

    function test_onlyPoolManagerCanCallBeforeInitialize() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        vm.prank(attacker);
        vm.expectRevert(FeeTierHook.OnlyPoolManager.selector);
        hook.beforeInitialize(attacker, key, SQRT_1_1);
        assertEq(hook.poolCount(), 0);
    }

    function test_unimplementedCallbacksRevertIfCalledDirectly() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.beforeSwap(address(this), key, SwapParams(true, 1, 0), "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterInitialize(address(this), key, SQRT_1_1, 0);
    }

    // ---- fee and dynamic fee flag

    function test_dynamicFeeFlagRejected() public {
        PoolKey memory key = rawKey(address(meme), address(0), LPFeeLibrary.DYNAMIC_FEE_FLAG, 60);
        expectHookRevert(FeeTierHook.DynamicFeeNotAllowed.selector);
        manager.initialize(key, SQRT_1_1);
        assertFalse(hook.isFeeAllowed(LPFeeLibrary.DYNAMIC_FEE_FLAG));
    }

    function test_overrideFlagFeeRejectedBeforeHook() public {
        PoolKey memory key = rawKey(address(meme), address(0), LPFeeLibrary.OVERRIDE_FEE_FLAG | 3000, 60);
        vm.expectRevert();
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolCount(), 0);
    }

    function test_offGridAndOutOfRangeFeesRejected() public {
        PoolKey memory k1 = rawKey(address(meme), address(0), 3500, 70);
        expectHookRevert(FeeTierHook.FeeNotOnGrid.selector);
        manager.initialize(k1, SQRT_1_1);
        PoolKey memory k2 = rawKey(address(meme), address(0), 500, 10);
        expectHookRevert(FeeTierHook.FeeOutOfRange.selector);
        manager.initialize(k2, SQRT_1_1);
        PoolKey memory k3 = rawKey(address(meme), address(0), 31000, 620);
        expectHookRevert(FeeTierHook.FeeOutOfRange.selector);
        manager.initialize(k3, SQRT_1_1);
    }

    function test_tickSpacingMustBeFeeOver50() public {
        PoolKey memory k = rawKey(address(meme), address(0), 3000, 1);
        expectHookRevert(FeeTierHook.TickSpacingMismatch.selector);
        manager.initialize(k, SQRT_1_1);
        k = rawKey(address(meme), address(0), 3000, 61);
        expectHookRevert(FeeTierHook.TickSpacingMismatch.selector);
        manager.initialize(k, SQRT_1_1);
    }

    // ---- currency ordering, native vs ERC20

    function test_nativeIsAlwaysCurrency0AndNeverTheToken() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        assertEq(Currency.unwrap(key.currency0), address(0));
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolRecord(key.toId()).token, address(meme));
        assertEq(hook.poolRecord(key.toId()).pair, address(0));
        assertFalse(hook.isEligible(address(0)));
        address[] memory z = new address[](1);
        vm.prank(owner);
        vm.expectRevert();
        hook.setListed(z, true);
    }

    function test_reversedKeyRejectedByPoolManager() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        (key.currency0, key.currency1) = (key.currency1, key.currency0);
        vm.expectPartialRevert(IPoolManager.CurrenciesOutOfOrderOrEqual.selector);
        manager.initialize(key, SQRT_1_1);
        (bool ok, bytes4 reason,,) = hook.checkKey(key);
        assertFalse(ok);
        assertEq(reason, FeeTierHook.CurrenciesOutOfOrder.selector);
    }

    function test_wrappedNativeIsNotAPairAsset() public {
        TestToken wrapped = new TestToken("WHYPE");
        PoolKey memory key = keyFor(address(meme), address(wrapped), 3000);
        expectHookRevert(FeeTierHook.NoPairAsset.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_twoEligibleTokensWithoutPairAssetRejected() public {
        TestToken other = new TestToken("OTHER");
        list(address(other));
        PoolKey memory key = keyFor(address(meme), address(other), 3000);
        expectHookRevert(FeeTierHook.NoPairAsset.selector);
        manager.initialize(key, SQRT_1_1);
    }

    // ---- reentrancy and verifier isolation

    /// The verifier is called with STATICCALL: a verifier that writes state (for example to re-enter
    /// the PoolManager) fails, and the token is treated as not eligible (fail closed).
    function test_stateChangingVerifierFailsClosed() public {
        StateChangingVerifier v = new StateChangingVerifier();
        vm.prank(owner);
        hook.setVerifier(address(v));
        TestToken t = new TestToken("T");
        PoolKey memory key = keyFor(address(t), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
        assertEq(v.calls(), 0);
    }

    /// The hook makes no state-changing external calls in beforeInitialize; double opening is refused.
    function test_duplicateOpenRefused() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        expectHookRevert(FeeTierHook.PoolAlreadyRegistered.selector);
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolCount(), 1);
    }

    function test_checkKeyMatchesInitializeOutcome() public view {
        (bool ok,, address token, address pair) = hook.checkKey(keyFor(address(meme), address(0), 3000));
        assertTrue(ok);
        assertEq(token, address(meme));
        assertEq(pair, address(0));
        PoolKey memory wrong = keyFor(address(meme), address(0), 3000);
        wrong.hooks = IHooks(address(0));
        (ok,,,) = hook.checkKey(wrong);
        assertFalse(ok);
    }
}
