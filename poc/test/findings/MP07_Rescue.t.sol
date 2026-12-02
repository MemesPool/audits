// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {Base} from "../utils/Base.sol";
import {TestToken, TestNft} from "../utils/Mocks.sol";

contract NotAReceiver {}

/// MP-07: Rescue surface: payable receive() and ERC721 rescue via transferFrom.
contract MP07_RescueTest is Base {
    function test_MP07_receiveAcceptsNativeThatHasNoPurpose() public {
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        (bool ok,) = address(hook).call{value: 1 ether}("");
        assertTrue(ok);
        LaunchStageVerifier v = new LaunchStageVerifier(owner, new address[](0));
        vm.prank(alice);
        (ok,) = address(v).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(hook).balance, 1 ether);

        address payable to = payable(makeAddr("treasury"));
        vm.prank(owner);
        hook.emergencyWithdrawEth(to, 1 ether);
        assertEq(to.balance, 1 ether);
    }

    function test_MP07_rescueIsOwnerOnly() public {
        TestToken t = new TestToken("X");
        t.mint(address(hook), 5 ether);
        vm.prank(lister);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.emergencyWithdrawERC20(address(t), lister, 5 ether);
        vm.prank(owner);
        hook.emergencyWithdrawERC20(address(t), alice, 5 ether);
        assertEq(t.balanceOf(alice), 5 ether);
    }

    /// NFTs sent with safeTransferFrom are refused (no onERC721Received), so only plain transfers can arrive.
    function test_MP07_safeTransferOfNftToHookReverts() public {
        TestNft nft = new TestNft();
        nft.mint(alice, 1);
        vm.prank(alice);
        vm.expectRevert();
        nft.safeTransferFrom(alice, address(hook), 1);
    }

    /// Rescue uses transferFrom: an owner typo to a contract that cannot handle NFTs strands the NFT there.
    function test_MP07_erc721RescueDoesNotCheckReceiver() public {
        TestNft nft = new TestNft();
        nft.mint(address(hook), 7);
        NotAReceiver sink = new NotAReceiver();
        vm.prank(owner);
        hook.emergencyWithdrawERC721(address(nft), 7, address(sink));
        assertEq(nft.ownerOf(7), address(sink));
    }

    /// The owner's rescue functions make arbitrary-target calls, but none of them can reach
    /// PoolManager.initialize, so they cannot be used to initialize a pool from the hook address
    /// (which would skip beforeInitialize under v4's noSelfCall rule).
    function test_MP07_rescueCannotReachPoolManagerInitialize() public {
        vm.startPrank(owner);
        vm.expectRevert();
        hook.emergencyWithdrawERC20(address(manager), alice, 1);
        vm.expectRevert();
        hook.emergencyWithdrawERC721(address(manager), 1, alice);
        vm.expectRevert();
        hook.emergencyWithdrawEth(payable(address(manager)), 0);
        vm.stopPrank();
        assertEq(hook.poolCount(), 0);
    }
}
