// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {Rescuable} from "../../src/base/Rescuable.sol";
import {Base} from "../utils/Base.sol";
import {TestToken} from "../utils/Mocks.sol";

/// MP-02: Privileged roles are held by a single externally owned account.
/// These tests document exactly what the owner and the lister can and cannot do.
contract MP02_PrivilegedRolesTest is Base {
    function _openAndSeed() internal returns (PoolKey memory key) {
        key = keyFor(address(meme), address(kntq), 10000);
        manager.initialize(key, SQRT_1_1);
        TestToken t0 = TestToken(Currency.unwrap(key.currency0));
        TestToken t1 = TestToken(Currency.unwrap(key.currency1));
        fund(alice, t0, 100 ether);
        fund(alice, t1, 100 ether);
        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        addLiquidity(alice, key, lo, hi, 10 ether, 0);
    }

    /// The owner cannot freeze, tax or drain an existing pool, whatever it reconfigures.
    function test_MP02_ownerCannotAffectExistingPools() public {
        PoolKey memory key = _openAndSeed();
        address[] memory a = new address[](1);
        a[0] = address(meme);

        vm.startPrank(owner);
        hook.setOpeningPaused(true);
        hook.setVerifier(address(0));
        hook.setPairAsset(address(kntq), false);
        hook.setFeeConfig(5000, 20000, 5000);
        hook.setBlocked(a, true);
        hook.setListed(a, false);
        vm.stopPrank();

        TestToken t0 = TestToken(Currency.unwrap(key.currency0));
        fund(attacker, t0, 1 ether);
        swapExactIn(attacker, key, true, 1 ether, 0, 0);

        (int24 lo, int24 hi) = fullRange(key.tickSpacing);
        removeLiquidity(alice, key, lo, hi, 10 ether);
        assertGt(TestToken(Currency.unwrap(key.currency1)).balanceOf(alice), 99 ether);
        assertTrue(hook.isRegistered(key.toId()));
    }

    /// A compromised owner key can make any token openable and therefore listed in the registry.
    function test_MP02_compromisedOwnerCanOpenRegistryToAnyToken() public {
        TestToken scam = new TestToken("SCAM");
        PoolKey memory key = keyFor(address(scam), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);

        vm.prank(owner);
        hook.setOpenMode(true);
        manager.initialize(key, SQRT_1_1);
        assertTrue(hook.isRegistered(key.toId()));

        // or add an arbitrary pair asset
        TestToken fakePair = new TestToken("FAKE");
        vm.prank(owner);
        hook.setPairAsset(address(fakePair), true);
        manager.initialize(keyFor(address(meme), address(fakePair), 3000), SQRT_1_1);
    }

    /// A compromised owner can also halt new pool openings indefinitely.
    function test_MP02_ownerCanHaltNewOpenings() public {
        vm.prank(owner);
        hook.setOpeningPaused(true);
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        expectHookRevert(FeeTierHook.OpeningPaused.selector);
        manager.initialize(key, SQRT_1_1);
    }

    /// The lister can list or block any token and pause, but cannot unpause or change configuration.
    function test_MP02_listerPowersAreBounded() public {
        TestToken t = new TestToken("ANY");
        address[] memory a = new address[](1);
        a[0] = address(t);
        vm.startPrank(lister);
        hook.setListed(a, true);
        hook.setBlocked(a, true);
        hook.pauseOpening();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.setOpeningPaused(false);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.setOpenMode(true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.setLister(attacker, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.emergencyWithdrawEth(payable(lister), 0);
        vm.stopPrank();
    }

    function test_MP02_strangersHaveNoPowers() public {
        address[] memory a = new address[](1);
        a[0] = address(meme);
        vm.startPrank(attacker);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.setListed(a, true);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.setBlocked(a, true);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.pauseOpening();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        hook.setVerifier(attacker);
        vm.stopPrank();
    }

    /// Ownership cannot be renounced, and transfers are two-step.
    function test_MP02_renounceDisabledAndTransferIsTwoStep() public {
        vm.prank(owner);
        vm.expectRevert(Rescuable.RenounceDisabled.selector);
        hook.renounceOwnership();

        address next = makeAddr("multisig");
        vm.prank(owner);
        hook.transferOwnership(next);
        assertEq(hook.owner(), owner);
        vm.prank(next);
        hook.acceptOwnership();
        assertEq(hook.owner(), next);

        LaunchStageVerifier v = new LaunchStageVerifier(owner, new address[](0));
        vm.prank(owner);
        vm.expectRevert(Rescuable.RenounceDisabled.selector);
        v.renounceOwnership();
    }

    /// The hook never holds pool funds: all value stays in the PoolManager.
    function test_MP02_hookHoldsNoFunds() public {
        PoolKey memory key = _openAndSeed();
        TestToken t0 = TestToken(Currency.unwrap(key.currency0));
        TestToken t1 = TestToken(Currency.unwrap(key.currency1));
        fund(attacker, t0, 1 ether);
        swapExactIn(attacker, key, true, 1 ether, 0, 0);
        assertEq(t0.balanceOf(address(hook)), 0);
        assertEq(t1.balanceOf(address(hook)), 0);
        assertEq(address(hook).balance, 0);
    }
}
