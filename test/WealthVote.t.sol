// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {WealthVote} from "../src/WealthVote.sol";

contract WealthVoteTest is Base {
    WealthVote.Support constant AGAINST = WealthVote.Support.Against;
    WealthVote.Support constant FOR = WealthVote.Support.For;
    WealthVote.Support constant ABSTAIN = WealthVote.Support.Abstain;

    // ---------------------------------------------------------------------
    // Basic cast / tally / window
    // ---------------------------------------------------------------------

    function test_castVote_recordsWeightAndTally() public {
        _giveGld(alice, 100); // $1000
        uint256 id = _propose(0);

        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);

        (uint256 f, uint256 a, uint256 ab) = gov.tallies(id);
        assertEq(f, 1000e18);
        assertEq(a, 0);
        assertEq(ab, 0);
        assertEq(gov.effectiveWeight(id, alice), 1000e18);
        assertTrue(gov.getReceipt(id, alice).hasVoted);
    }

    function test_castVote_multipleVotersAllSupports() public {
        _giveGld(alice, 100); // For 1000
        _giveUsdc(bob, 4000); // Against 4000
        vm.deal(carol, 1 ether); // Abstain 2000
        uint256 id = _propose(0);

        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR);
        vm.prank(bob);
        gov.castVote(id, AGAINST);
        vm.prank(carol);
        gov.castVote(id, ABSTAIN);

        (uint256 f, uint256 a, uint256 ab) = gov.tallies(id);
        assertEq(f, 1000e18);
        assertEq(a, 4000e18);
        assertEq(ab, 2000e18);
    }

    function test_castVote_beforeStartReverts() public {
        // Proposal that starts in the future.
        uint256 id = gov.propose(keccak256("d"), uint64(T0 + 100), uint64(T0 + 100 + WINDOW), 0);
        _giveGld(alice, 100);
        vm.warp(T0 + 50);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotActive.selector, id));
        gov.castVote(id, FOR);
    }

    function test_castVote_afterEndReverts() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + WINDOW + 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotActive.selector, id));
        gov.castVote(id, FOR);
    }

    function test_castVote_doubleVoteReverts() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.startPrank(alice);
        gov.castVote(id, FOR);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.AlreadyVoted.selector, id, alice));
        gov.castVote(id, AGAINST);
        vm.stopPrank();
    }

    function test_castVote_zeroWeightReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.prank(alice); // no assets
        vm.expectRevert(abi.encodeWithSelector(WealthVote.ZeroWeight.selector, alice));
        gov.castVote(id, FOR);
    }

    function test_castVote_unknownProposalReverts() public {
        _giveGld(alice, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.UnknownProposal.selector, uint256(999)));
        gov.castVote(999, FOR);
    }

    // ---------------------------------------------------------------------
    // Finalize / quorum
    // ---------------------------------------------------------------------

    function test_finalize_succeedsWhenForBeatsAgainstAndQuorumMet() public {
        _giveUsdc(alice, 6000); // For 6000
        _giveUsdc(bob, 1000); // Against 1000
        uint256 id = _propose(5000e18); // quorum on For+Abstain

        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR);
        vm.prank(bob);
        gov.castVote(id, AGAINST);

        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Succeeded));
    }

    function test_finalize_defeatedWhenQuorumNotMet() public {
        _giveUsdc(alice, 100); // For 100, below quorum
        uint256 id = _propose(5000e18);
        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR);

        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Defeated));
    }

    function test_finalize_defeatedWhenAgainstWins() public {
        _giveUsdc(alice, 1000); // For
        _giveUsdc(bob, 2000); // Against
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR);
        vm.prank(bob);
        gov.castVote(id, AGAINST);

        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Defeated));
    }

    function test_finalize_beforeEndReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + WINDOW - 1);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotEnded.selector, id));
        gov.finalize(id);
    }

    function test_finalize_twiceReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.AlreadyFinalized.selector, id));
        gov.finalize(id);
    }

    function test_state_lifecycle() public {
        uint256 id = gov.propose(keccak256("d"), uint64(T0 + 100), uint64(T0 + 100 + WINDOW), 0);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Pending));
        vm.warp(T0 + 150);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Active));
        vm.warp(T0 + 100 + WINDOW + 1);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Ended));
    }

    function test_propose_invalidWindowReverts() public {
        vm.expectRevert(abi.encodeWithSelector(WealthVote.InvalidWindow.selector, uint64(T0), uint64(T0)));
        gov.propose(keccak256("d"), uint64(T0), uint64(T0), 0);
        // start in the past
        vm.warp(T0 + 100);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.InvalidWindow.selector, uint64(T0), uint64(T0 + WINDOW)));
        gov.propose(keccak256("d"), uint64(T0), uint64(T0 + WINDOW), 0);
    }

    // ---------------------------------------------------------------------
    // HEADLINE: flash-value resistance via running-minimum + permissionless refresh
    // ---------------------------------------------------------------------

    function test_flashValue_refreshDropsWeightAfterAssetsLeave() public {
        _giveGld(alice, 1000); // $10,000 of "borrowed" wealth
        uint256 id = _propose(0);

        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);
        assertEq(gov.effectiveWeight(id, alice), 10_000e18);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 10_000e18);

        // Alice returns the borrowed assets: transfers all GLD out.
        uint256 bal = gld.balanceOf(alice);
        vm.prank(alice);
        gld.transfer(bob, bal);
        assertEq(registry.valueOf(alice), 0);

        // Anyone (here: bob, the opponent) refreshes alice down to her real value.
        vm.prank(bob);
        gov.refresh(id, alice);

        assertEq(gov.effectiveWeight(id, alice), 0);
        (f,,) = gov.tallies(id);
        assertEq(f, 0);
    }

    function test_flashValue_reacquiringDoesNotRestoreWeight() public {
        _giveGld(alice, 1000); // $10,000
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);

        // Dump, refresh to 0.
        uint256 bal = gld.balanceOf(alice);
        vm.prank(alice);
        gld.transfer(bob, bal);
        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 0);

        // Re-acquire even MORE than before.
        _giveGld(alice, 5000); // $50,000 now
        assertEq(registry.valueOf(alice), 50_000e18);

        // Refresh must NOT raise the recorded weight (min-over-window semantics).
        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 0);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 0);
    }

    function test_refresh_partialDumpLowersByExactlyThatAssetValue() public {
        _giveGld(alice, 100); // $1000
        _giveUsdc(alice, 5000); // $5000
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);
        assertEq(gov.effectiveWeight(id, alice), 6000e18);

        // Dump only USDC.
        uint256 bal = usdc.balanceOf(alice);
        vm.prank(alice);
        usdc.transfer(bob, bal);

        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 1000e18); // dropped by exactly $5000
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 1000e18);
    }

    function test_refresh_noopWhenValueUnchanged() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);

        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 1000e18);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 1000e18);
    }

    function test_refresh_appliesToVotersSupportSideOnly() public {
        _giveGld(alice, 100); // Against 1000
        _giveGld(bob, 100); // For 1000
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, AGAINST);
        vm.prank(bob);
        gov.castVote(id, FOR);

        // Alice dumps; refresh should only touch the Against tally.
        uint256 bal = gld.balanceOf(alice);
        vm.prank(alice);
        gld.transfer(carol, bal);
        gov.refresh(id, alice);

        (uint256 f, uint256 a,) = gov.tallies(id);
        assertEq(f, 1000e18);
        assertEq(a, 0);
    }

    function test_refresh_revertsForNonVoter() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.HasNotVoted.selector, id, alice));
        gov.refresh(id, alice);
    }

    function test_refresh_afterCloseReverts() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);
        vm.warp(T0 + WINDOW + 1);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.VotingClosed.selector, id));
        gov.refresh(id, alice);
    }

    // ---------------------------------------------------------------------
    // Oracle price movement: refresh reflects decreases only
    // ---------------------------------------------------------------------

    function test_priceDrop_refreshLowersWeight() public {
        _giveGld(alice, 100); // $1000 at $10
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);
        assertEq(gov.effectiveWeight(id, alice), 1000e18);

        // GLD price halves to $5 (fresh timestamp).
        vm.warp(T0 + 20);
        gldFeed.setAnswer(5e8, block.timestamp);

        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 500e18);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 500e18);
    }

    function test_priceRise_refreshDoesNotRaiseWeight() public {
        _giveGld(alice, 100); // $1000
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);

        // GLD price doubles to $20.
        vm.warp(T0 + 20);
        gldFeed.setAnswer(20e8, block.timestamp);
        assertEq(registry.valueOf(alice), 2000e18);

        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 1000e18); // unchanged
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, 1000e18);
    }

    function test_priceDrop_thenRise_keepsTheMinimum() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 10);
        vm.prank(alice);
        gov.castVote(id, FOR);

        // Drop to $4 and refresh -> 400.
        vm.warp(T0 + 20);
        gldFeed.setAnswer(4e8, block.timestamp);
        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 400e18);

        // Recover to $30 and refresh -> stays at the observed minimum 400.
        vm.warp(T0 + 30);
        gldFeed.setAnswer(30e8, block.timestamp);
        gov.refresh(id, alice);
        assertEq(gov.effectiveWeight(id, alice), 400e18);
    }

    // ---------------------------------------------------------------------
    // Active-list pruning
    // ---------------------------------------------------------------------

    function test_pruneVoter_removesFinalizedProposals() public {
        _giveGld(alice, 100);
        uint256 id1 = _propose(0);
        uint256 id2 = _propose(0);
        vm.warp(T0 + 1);
        vm.startPrank(alice);
        gov.castVote(id1, FOR);
        gov.castVote(id2, FOR);
        vm.stopPrank();
        assertEq(gov.activeProposals(alice).length, 2);

        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id1);
        gov.pruneVoter(alice);
        assertEq(gov.activeProposals(alice).length, 1);
        assertEq(gov.activeProposals(alice)[0], id2);

        gov.finalize(id2);
        gov.pruneVoter(alice);
        assertEq(gov.activeProposals(alice).length, 0);
    }
}
