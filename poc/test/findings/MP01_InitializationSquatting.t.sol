// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Base} from "../utils/Base.sol";
import {TestToken} from "../utils/Mocks.sol";

/// @dev Adds liquidity through its own unlock callback and enforces amount0Max / amount1Max on the result,
/// which is what PositionManager MINT_POSITION does with tight slippage limits.
contract GuardedLiquidityAdder is IUnlockCallback {
    IPoolManager internal immutable pm;

    error SlippageExceeded(uint256 spent0, uint256 spent1);

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function add(PoolKey memory key, ModifyLiquidityParams memory p, uint256 max0, uint256 max1) external {
        pm.unlock(abi.encode(key, p, max0, max1));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (PoolKey memory key, ModifyLiquidityParams memory p, uint256 max0, uint256 max1) =
            abi.decode(data, (PoolKey, ModifyLiquidityParams, uint256, uint256));
        (BalanceDelta d,) = pm.modifyLiquidity(key, p, "");
        uint256 spent0 = uint256(uint128(-d.amount0()));
        uint256 spent1 = uint256(uint128(-d.amount1()));
        if (spent0 > max0 || spent1 > max1) revert SlippageExceeded(spent0, spent1);
        _pay(key.currency0, spent0);
        _pay(key.currency1, spent1);
        return "";
    }

    function _pay(Currency c, uint256 amount) internal {
        pm.sync(c);
        IERC20(Currency.unwrap(c)).transfer(address(pm), amount);
        pm.settle();
    }
}

/// MP-01: Pool initialization can be front-run or squatted at an arbitrary price.
contract MP01_InitializationSquattingTest is Base {
    uint160 internal constant SQRT_4_1 = 2 * SQRT_1_1; // price 4 (token1 per token0)
    PoolKey internal key;
    TestToken internal t0;
    TestToken internal t1;

    function setUp() public override {
        super.setUp();
        key = keyFor(address(meme), address(kntq), 3000);
        t0 = TestToken(Currency.unwrap(key.currency0));
        t1 = TestToken(Currency.unwrap(key.currency1));
    }

    function _value(address who) internal view returns (uint256) {
        // both test tokens have 18 decimals; the fair price is 1:1, so value = balance0 + balance1
        return t0.balanceOf(who) + t1.balanceOf(who);
    }

    /// Anyone can initialize any compliant key first, at any price, holding no tokens.
    function test_MP01_squatterNeedsNoTokens_andBlocksHonestOpen() public {
        assertEq(t0.balanceOf(attacker) + t1.balanceOf(attacker), 0);
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);
        assertTrue(hook.isRegistered(key.toId()));
        assertEq(hook.poolRecord(key.toId()).initializer, attacker);

        // the honest opener can no longer initialize this tier at the fair price
        expectHookRevert(FeeTierHook.PoolAlreadyRegistered.selector);
        vm.prank(alice);
        manager.initialize(key, SQRT_1_1);
        assertEq(price(key), SQRT_4_1);
    }

    /// Every tier of every pair can be squatted for gas only. 28 tiers x 3 pairs = 84 pools per token.
    function test_MP01_allTiersOfATokenCanBeSquattedForGasOnly() public {
        address[3] memory pairs = [address(0), address(kntq), address(montra)];
        uint256 gasBefore = gasleft();
        uint256 n;
        vm.startPrank(attacker);
        for (uint256 i = 0; i < 3; ++i) {
            for (uint24 fee = MIN_FEE; fee <= MAX_FEE; fee += FEE_STEP) {
                manager.initialize(keyFor(address(meme), pairs[i], fee), TickMath.MIN_SQRT_PRICE);
                ++n;
            }
        }
        vm.stopPrank();
        uint256 used = gasBefore - gasleft();
        assertEq(n, 84);
        assertEq(hook.tokenPoolCount(address(meme)), 84);
        emit log_named_uint("gas to squat all 84 tiers of one token", used);
        assertLt(used, 84 * 250_000);
    }

    /// An integrator that adds liquidity without slippage limits deposits at the squatter's price
    /// and is arbitraged back to the fair price. The loss goes to the arbitrageur (here, the squatter).
    function test_MP01_unprotectedLiquidityAddLosesValue() public {
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);

        fund(alice, t0, 1_000 ether);
        fund(alice, t1, 1_000 ether);
        fund(attacker, t0, 1_000 ether);
        uint256 aliceBefore = _value(alice);
        uint256 attackerBefore = _value(attacker);

        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        addLiquidity(alice, key, lo, hi, 100 ether, 0); // intended at 1:1, executed at 4:1

        // arbitrage the pool back to the fair price
        swapExactIn(attacker, key, true, 1_000 ether, SQRT_1_1, 0);
        assertEq(price(key), SQRT_1_1);

        removeLiquidity(alice, key, lo, hi, 100 ether);
        uint256 aliceAfter = _value(alice);
        uint256 attackerAfter = _value(attacker);

        emit log_named_decimal_uint("LP loss at fair value", aliceBefore - aliceAfter, 18);
        emit log_named_decimal_uint("arbitrageur gain at fair value", attackerAfter - attackerBefore, 18);
        // alice deposited 50 token0 + 200 token1 (value 250) and leaves with ~100 + ~100 plus fees
        assertGt(aliceBefore - aliceAfter, 40 ether);
        assertGt(attackerAfter, attackerBefore);
    }

    /// Tight amount0Max / amount1Max (as PositionManager MINT_POSITION enforces) make the add revert, with no loss.
    function test_MP01_tightSlippageLimitsPreventTheLoss() public {
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);

        GuardedLiquidityAdder adder = new GuardedLiquidityAdder(manager);
        t0.mint(address(adder), 1_000 ether);
        t1.mint(address(adder), 1_000 ether);
        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        // at 1:1, liquidity 100e18 full range needs ~100e18 of each side; allow 1% slippage
        vm.expectPartialRevert(GuardedLiquidityAdder.SlippageExceeded.selector);
        adder.add(key, ModifyLiquidityParams(lo, hi, 100 ether, bytes32(0)), 101 ether, 101 ether);
        assertEq(t0.balanceOf(address(adder)), 1_000 ether);
        assertEq(t1.balanceOf(address(adder)), 1_000 ether);
    }

    /// Recovery without PoolRepricer: an empty squatted pool can be moved to the fair price for free by any
    /// contract that swaps with a price limit (this is all PoolRepricer did).
    function test_MP01_emptyPoolRepricedForFreeWithPriceLimitedSwap() public {
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);
        fund(alice, t0, 1 ether);
        uint256 before = _value(alice);
        swapExactIn(alice, key, true, 1, SQRT_1_1, 0);
        assertEq(price(key), SQRT_1_1);
        assertEq(_value(alice), before, "moving an empty pool costs nothing");
    }

    /// Recovery with standard tooling only (Universal Router swaps carry no price limit): park a narrow one-sided
    /// position around the fair price, swap a small amount through the empty region into it, then withdraw.
    function test_MP01_emptyPoolRepricedWithStandardToolingOnly() public {
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);
        fund(alice, t0, 10 ether);
        fund(alice, t1, 10 ether);
        uint256 before = _value(alice);

        int24 s = key.tickSpacing;
        addLiquidity(alice, key, -s, s, 1 ether, 0); // entirely token1 while the price is above the range
        swapExactIn(alice, key, true, 0.001 ether, 0, 0); // no price limit, like the Universal Router
        removeLiquidity(alice, key, -s, s, 1 ether);

        uint160 p = price(key);
        assertGe(p, TickMath.getSqrtPriceAtTick(-s));
        assertLe(p, TickMath.getSqrtPriceAtTick(s));
        // the fixer was the only LP in range, so the round trip costs at most rounding dust
        assertApproxEqAbs(_value(alice), before, 10);
    }

    /// A squatter who adds liquidity at a wrong price is simply arbitraged; the fixer profits.
    function test_MP01_dustLiquiditySquatIsArbitragedAtSquattersExpense() public {
        vm.prank(attacker);
        manager.initialize(key, SQRT_4_1);
        fund(attacker, t0, 10 ether);
        fund(attacker, t1, 10 ether);
        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        addLiquidity(attacker, key, lo, hi, 1 ether, 0);

        fund(alice, t0, 10 ether);
        uint256 before = _value(alice);
        swapExactIn(alice, key, true, 10 ether, SQRT_1_1, 0);
        assertEq(price(key), SQRT_1_1);
        assertGt(_value(alice), before, "repricing a mispriced pool is profitable");
    }
}
