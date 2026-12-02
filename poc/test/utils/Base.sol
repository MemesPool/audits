// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {HookSaltMiner} from "./HookSaltMiner.sol";
import {TestToken, MockVerifier, MockLaunchHook, MockLaunchToken} from "./Mocks.sol";

/// @dev Shared fixture. A real v4 PoolManager built from the pinned sources, the v4-core test routers
/// (which have no slippage protection, like a careless integrator), three pair assets
/// (native, KNTQ, MONTRA stand-ins), and the hook deployed at a mined address carrying only the
/// beforeInitialize flag, configured like production (3000..30000 step 1000).
abstract contract Base is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint24 internal constant MIN_FEE = 3000;
    uint24 internal constant MAX_FEE = 30000;
    uint24 internal constant FEE_STEP = 1000;
    uint160 internal constant HOOK_FLAGS = uint160(Hooks.BEFORE_INITIALIZE_FLAG);
    uint160 internal constant SQRT_1_1 = 79228162514264337593543950336;

    PoolManager internal manager;
    PoolModifyLiquidityTest internal lpRouter;
    PoolSwapTest internal swapRouter;
    FeeTierHook internal hook;
    MockVerifier internal verifier;
    TestToken internal kntq;
    TestToken internal montra;
    TestToken internal meme;

    address internal owner = makeAddr("owner");
    address internal lister = makeAddr("lister");
    address internal attacker = makeAddr("attacker");
    address internal alice = makeAddr("alice");

    function setUp() public virtual {
        manager = new PoolManager(address(this));
        lpRouter = new PoolModifyLiquidityTest(manager);
        swapRouter = new PoolSwapTest(manager);
        verifier = new MockVerifier();
        kntq = new TestToken("KNTQ");
        montra = new TestToken("MONTRA");
        meme = new TestToken("MEME");
        hook = deployHook(address(verifier), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP);
        vm.prank(owner);
        hook.setLister(lister, true);
        list(address(meme));
    }

    function defaultPairs() internal view returns (address[] memory pairs) {
        pairs = new address[](3);
        pairs[0] = address(0);
        pairs[1] = address(kntq);
        pairs[2] = address(montra);
    }

    function deployHook(address verifier_, address[] memory pairs, uint24 lo, uint24 hi, uint24 step)
        internal
        returns (FeeTierHook h)
    {
        bytes memory code = abi.encodePacked(
            type(FeeTierHook).creationCode,
            abi.encode(IPoolManager(address(manager)), owner, verifier_, pairs, lo, hi, step)
        );
        (address predicted, bytes32 salt) = HookSaltMiner.find(address(this), HOOK_FLAGS, keccak256(code));
        h = new FeeTierHook{salt: salt}(IPoolManager(address(manager)), owner, verifier_, pairs, lo, hi, step);
        assertEq(address(h), predicted);
    }

    function list(address t) internal {
        address[] memory a = new address[](1);
        a[0] = t;
        vm.prank(lister);
        hook.setListed(a, true);
    }

    function block_(address t) internal {
        address[] memory a = new address[](1);
        a[0] = t;
        vm.prank(lister);
        hook.setBlocked(a, true);
    }

    function keyFor(address a, address b, uint24 fee) internal view returns (PoolKey memory) {
        return hook.buildPoolKey(a, b, fee);
    }

    function rawKey(address a, address b, uint24 fee, int24 spacing) internal view returns (PoolKey memory) {
        (address c0, address c1) = a < b ? (a, b) : (b, a);
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(address(hook)));
    }

    function hookRevert(bytes4 err) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            IHooks.beforeInitialize.selector,
            abi.encodeWithSelector(err),
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    function expectHookRevert(bytes4 err) internal {
        vm.expectRevert(hookRevert(err));
    }

    function price(PoolKey memory key) internal view returns (uint160 p) {
        (p,,,) = IPoolManager(address(manager)).getSlot0(key.toId());
    }

    function fund(address who, TestToken t, uint256 amount) internal {
        t.mint(who, amount);
        vm.startPrank(who);
        t.approve(address(lpRouter), type(uint256).max);
        t.approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }

    function addLiquidity(address who, PoolKey memory key, int24 lower, int24 upper, int256 liquidity, uint256 value)
        internal
    {
        vm.prank(who);
        lpRouter.modifyLiquidity{value: value}(key, ModifyLiquidityParams(lower, upper, liquidity, bytes32(0)), "");
    }

    function removeLiquidity(address who, PoolKey memory key, int24 lower, int24 upper, int256 liquidity) internal {
        vm.prank(who);
        lpRouter.modifyLiquidity(key, ModifyLiquidityParams(lower, upper, -liquidity, bytes32(0)), "");
    }

    function swapExactIn(
        address who,
        PoolKey memory key,
        bool zeroForOne,
        uint256 amountIn,
        uint160 limit,
        uint256 value
    ) internal {
        if (limit == 0) limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        vm.prank(who);
        swapRouter.swap{value: value}(
            key, SwapParams(zeroForOne, -int256(amountIn), limit), PoolSwapTest.TestSettings(false, false), ""
        );
    }

    function fullRange(int24 spacing) internal pure returns (int24 lo, int24 hi) {
        lo = TickMath.minUsableTick(spacing);
        hi = TickMath.maxUsableTick(spacing);
    }
}
