// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

/// @dev Finds a CREATE2 salt so that the hook address carries exactly the requested permission bits.
library HookSaltMiner {
    error SaltNotFound();

    function find(address deployer, uint160 flags, bytes32 initCodeHash)
        internal
        view
        returns (address hook, bytes32 salt)
    {
        for (uint256 i = 0; i < 1_000_000; ++i) {
            salt = bytes32(i);
            hook = address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash)))));
            if (uint160(hook) & Hooks.ALL_HOOK_MASK == flags && hook.code.length == 0) return (hook, salt);
        }
        revert SaltNotFound();
    }
}
