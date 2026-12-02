// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Base} from "../utils/Base.sol";
import {TestToken} from "../utils/Mocks.sol";

/// MP-04: Gating checks apply only at pool creation.
contract MP04_CreationTimeChecksTest is Base {
    /// Blocking or delisting a token does not affect pools that already exist; they stay registered and tradable.
    function test_MP04_blockedTokenPoolStaysRegisteredAndTradable() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        manager.initialize(key, SQRT_1_1);
        TestToken t0 = TestToken(Currency.unwrap(key.currency0));
        TestToken t1 = TestToken(Currency.unwrap(key.currency1));
        fund(alice, t0, 10 ether);
        fund(alice, t1, 10 ether);
        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        addLiquidity(alice, key, lo, hi, 1 ether, 0);

        block_(address(meme));
        assertFalse(hook.isEligible(address(meme)));
        assertTrue(hook.isRegistered(key.toId()));
        assertEq(hook.tokenPoolCount(address(meme)), 1);

        fund(attacker, t0, 1 ether);
        swapExactIn(attacker, key, true, 0.1 ether, 0, 0);
    }

    /// A fee tier removed from the grid keeps its pools: isFeeAllowed is about new pools only.
    function test_MP04_feeGridChangeLeavesOffGridPools() public {
        PoolKey memory key = keyFor(address(meme), address(0), 4000);
        manager.initialize(key, SQRT_1_1);
        vm.prank(owner);
        hook.setFeeConfig(5000, 30000, 5000);
        assertFalse(hook.isFeeAllowed(4000));
        assertTrue(hook.isRegistered(key.toId()));
        assertEq(hook.poolRecord(key.toId()).fee, 4000);
    }

    /// The hook only gates pools keyed with its own address. Pools for the same tokens can exist without the
    /// hook (or with another hook) and never appear in the registry, including pools for blocked tokens.
    function test_MP04_poolsOutsideTheRegistryAreUnaffected() public {
        block_(address(meme));
        PoolKey memory unhooked =
            PoolKey(Currency.wrap(address(0)), Currency.wrap(address(meme)), 3000, 60, IHooks(address(0)));
        manager.initialize(unhooked, SQRT_1_1);
        assertFalse(hook.isRegistered(unhooked.toId()));
        assertEq(hook.poolCount(), 0);
    }
}
