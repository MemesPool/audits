// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Base} from "../utils/Base.sol";

/// Fuzz tests for the fee grid and the fee to tick spacing rule.
contract FeeGridFuzzTest is Base {
    function _validConfig(uint24 lo, uint24 hi, uint24 step) internal pure returns (bool) {
        return
            lo >= 100 && hi <= 100_000 && lo <= hi && step != 0 && lo % 50 == 0 && step % 50 == 0
                && (hi - lo) % step == 0;
    }

    /// setFeeConfig accepts exactly the valid configurations.
    function testFuzz_setFeeConfigAcceptsOnlyValid(uint24 lo, uint24 hi, uint24 step) public {
        bool valid = _validConfig(lo, hi, step);
        vm.prank(owner);
        if (!valid) vm.expectRevert(FeeTierHook.InvalidFeeConfig.selector);
        hook.setFeeConfig(lo, hi, step);
        if (valid) {
            assertEq(hook.minFee(), lo);
            assertEq(hook.maxFee(), hi);
            assertEq(hook.feeStep(), step);
        }
    }

    /// Under any valid configuration, an allowed fee is a multiple of 50, its tick spacing is exactly fee / 50,
    /// and that spacing is inside the PoolManager bounds.
    function testFuzz_allowedFeeHasExactSpacingInBounds(uint24 lo, uint24 span, uint24 step, uint24 fee) public {
        lo = uint24(bound(lo, 2, 2000)) * 50;
        step = uint24(bound(step, 1, 2000)) * 50;
        uint24 maxSteps = (100_000 - lo) / step;
        span = uint24(bound(span, 0, maxSteps));
        uint24 hi = lo + span * step;
        vm.prank(owner);
        hook.setFeeConfig(lo, hi, step);

        bool expected = fee != LPFeeLibrary.DYNAMIC_FEE_FLAG && fee >= lo && fee <= hi && (fee - lo) % step == 0;
        assertEq(hook.isFeeAllowed(fee), expected);
        if (expected) {
            int24 s = hook.tickSpacingForFee(fee);
            assertEq(fee % 50, 0);
            assertEq(uint24(s) * 50, fee);
            assertGe(s, TickMath.MIN_TICK_SPACING);
            assertLe(s, TickMath.MAX_TICK_SPACING);
            assertGe(s, 2);
            assertLe(s, 2000);
        }
    }

    /// tickSpacingForFee never reverts for any uint24.
    function testFuzz_tickSpacingForFeeTotal(uint24 fee) public view {
        assertEq(uint24(hook.tickSpacingForFee(fee)), fee / 50);
    }

    /// Through the real PoolManager: a key opens if and only if the fee is allowed and the spacing is fee / 50.
    function testFuzz_initializeAcceptsExactlyTheGrid(uint24 fee, int24 spacing, uint8 mode) public {
        if (mode % 3 == 0) {
            // a grid fee with its own spacing
            fee = MIN_FEE + uint24(bound(fee, 0, 27)) * FEE_STEP;
            spacing = int24(fee / 50);
        } else if (mode % 3 == 1) {
            // a grid fee with an arbitrary spacing
            fee = MIN_FEE + uint24(bound(fee, 0, 27)) * FEE_STEP;
            spacing = int24(bound(spacing, TickMath.MIN_TICK_SPACING, TickMath.MAX_TICK_SPACING));
        } else {
            fee = uint24(bound(fee, 0, LPFeeLibrary.MAX_LP_FEE));
            spacing = int24(bound(spacing, TickMath.MIN_TICK_SPACING, TickMath.MAX_TICK_SPACING));
        }
        PoolKey memory key = rawKey(address(meme), address(0), fee, spacing);
        bool ok = hook.isFeeAllowed(fee) && spacing == hook.tickSpacingForFee(fee);
        (bool checkOk,,,) = hook.checkKey(key);
        assertEq(checkOk, ok);
        if (!ok) vm.expectRevert();
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.isRegistered(key.toId()), ok);
        if (ok) {
            FeeTierHook.PoolRecord memory r = hook.poolRecord(key.toId());
            assertEq(r.fee, fee);
            assertEq(r.tickSpacing * 50, int24(fee));
        }
    }

    /// buildPoolKey is order independent, sorts currencies, and matches the key the hook accepts.
    function testFuzz_buildPoolKeyOrdering(address a, address b, uint24 feeIdx) public view {
        vm.assume(a != b);
        uint24 fee = MIN_FEE + uint24(bound(feeIdx, 0, 27)) * FEE_STEP;
        PoolKey memory k1 = hook.buildPoolKey(a, b, fee);
        PoolKey memory k2 = hook.buildPoolKey(b, a, fee);
        assertEq(_id(k1), _id(k2));
        assertLt(uint160(Currency.unwrap(k1.currency0)), uint160(Currency.unwrap(k1.currency1)));
        assertEq(k1.tickSpacing, int24(fee / 50));
        assertEq(address(k1.hooks), address(hook));
    }

    function _id(PoolKey memory k) internal pure returns (bytes32) {
        return keccak256(abi.encode(k));
    }

    /// The default production grid has exactly 28 tiers, 0.30% to 3.00%, spacing 60 to 600.
    function test_productionGridEnumeration() public view {
        uint256 n;
        for (uint24 f = 0; f <= 100_000; f += 50) {
            if (hook.isFeeAllowed(f)) {
                ++n;
                assertEq(hook.tickSpacingForFee(f), int24(f / 50));
            }
        }
        assertEq(n, 28);
        assertEq(hook.tickSpacingForFee(3000), 60);
        assertEq(hook.tickSpacingForFee(30000), 600);
    }
}
