// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./utils/Base.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

contract SmokeTest is Base {
    function test_harness_opensListedPool() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolCount(), 1);
    }
}
