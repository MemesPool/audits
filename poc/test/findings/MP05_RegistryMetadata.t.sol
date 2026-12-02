// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Base} from "../utils/Base.sol";

contract Opener {
    function open(IPoolManager pm, PoolKey calldata key, uint160 p) external {
        pm.initialize(key, p);
    }
}

/// MP-05: Registry metadata is descriptive, not authoritative.
contract MP05_RegistryMetadataTest is Base {
    /// When a pool is opened through a router (for example PositionManager.multicall), the recorded initializer
    /// is the router, not the user; the event's origin is tx.origin.
    function test_MP05_initializerIsTheDirectCaller() public {
        Opener router = new Opener();
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        vm.expectEmit(true, true, true, true, address(hook));
        emit FeeTierHook.PoolOpened(key.toId(), address(meme), address(0), 3000, 60, SQRT_1_1, address(router), alice);
        vm.prank(alice, alice);
        router.open(manager, key, SQRT_1_1);
        assertEq(hook.poolRecord(key.toId()).initializer, address(router));
    }

    /// The opening price recorded in PoolOpened is whatever the first caller chose (see MP-01).
    function test_MP05_openingPriceIsCallerChosen() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        uint160 absurd = 4295128740;
        vm.expectEmit(true, true, true, true, address(hook));
        emit FeeTierHook.PoolOpened(key.toId(), address(meme), address(0), 3000, 60, absurd, attacker, attacker);
        vm.prank(attacker, attacker);
        manager.initialize(key, absurd);
    }

    /// For a pool between two pair assets, the token label goes to the side with stronger eligibility;
    /// on a tie it goes to currency1. The label is not a statement about which asset is the launch token.
    function test_MP05_pairPairLabelling() public {
        list(address(montra));
        PoolKey memory key = keyFor(address(kntq), address(montra), 3000);
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolRecord(key.toId()).token, address(montra));

        list(address(kntq));
        PoolKey memory key2 = keyFor(address(kntq), address(montra), 4000);
        manager.initialize(key2, SQRT_1_1);
        assertEq(hook.poolRecord(key2.toId()).token, Currency.unwrap(key2.currency1));
    }
}
