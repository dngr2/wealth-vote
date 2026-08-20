// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {VoteTallier} from "../src/VoteTallier.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockAggregator} from "../src/mocks/MockAggregator.sol";
import {MockMessenger} from "../src/mocks/MockMessenger.sol";

/// @notice Two WealthVote instances (modeling two chains) report finalized tallies through their
///         respective bridge endpoints to a single home-chain VoteTallier that SUMS them.
contract CrossChainTest is Test {
    uint256 constant T0 = 1_000_000;
    uint256 constant WINDOW = 7 days;
    uint256 constant HOME_CHAIN = 1;
    uint256 constant CHAIN_A = 10;
    uint256 constant CHAIN_B = 20;

    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    // Two independent deployments, one per "chain".
    AssetRegistry regA;
    AssetRegistry regB;
    WealthVote govA;
    WealthVote govB;
    MockERC20 tokA;
    MockERC20 tokB;
    MockAggregator feedA;
    MockAggregator feedB;

    MockMessenger bridgeA; // endpoint stamping CHAIN_A
    MockMessenger bridgeB; // endpoint stamping CHAIN_B
    VoteTallier tallier;

    function setUp() public {
        vm.warp(T0);

        // Chain A stack.
        tokA = new MockERC20("A", "A", 18);
        feedA = new MockAggregator(8, 1e8, T0); // $1
        vm.prank(owner);
        regA = new AssetRegistry(owner, 1 hours);
        vm.prank(owner);
        regA.registerAsset(address(tokA), feedA, 18);
        govA = new WealthVote(regA);

        // Chain B stack.
        tokB = new MockERC20("B", "B", 18);
        feedB = new MockAggregator(8, 1e8, T0); // $1
        vm.prank(owner);
        regB = new AssetRegistry(owner, 1 hours);
        vm.prank(owner);
        regB.registerAsset(address(tokB), feedB, 18);
        govB = new WealthVote(regB);

        bridgeA = new MockMessenger(CHAIN_A);
        bridgeB = new MockMessenger(CHAIN_B);

        vm.startPrank(owner);
        tallier = new VoteTallier(owner);
        tallier.setMessenger(address(bridgeA), true);
        tallier.setMessenger(address(bridgeB), true);
        tallier.setSource(CHAIN_A, address(govA), true);
        tallier.setSource(CHAIN_B, address(govB), true);
        vm.stopPrank();
    }

    function _voteAndFinalize(WealthVote gov, MockERC20 tok, address voter, uint256 whole, WealthVote.Support support)
        internal
        returns (uint256 id)
    {
        tok.mint(voter, whole * 1e18);
        id = gov.propose(keccak256("d"), uint64(T0), uint64(T0 + WINDOW), 0);
        vm.warp(T0 + 1);
        vm.prank(voter);
        gov.castVote(id, support);
        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        vm.warp(T0 + 1); // reset for any further proposals in the same test
    }

    function test_aggregateEqualsSumAcrossChains() public {
        // Chain A: 1000 For. Chain B: 3000 For, 500 Against.
        uint256 id = govA.propose(keccak256("p"), uint64(T0), uint64(T0 + WINDOW), 0);
        assertEq(id, 1);
        uint256 idB = govB.propose(keccak256("p"), uint64(T0), uint64(T0 + WINDOW), 0);
        assertEq(idB, 1);

        tokA.mint(alice, 1000e18);
        tokB.mint(alice, 3000e18);
        tokB.mint(bob, 500e18);

        vm.warp(T0 + 1);
        vm.prank(alice);
        govA.castVote(1, WealthVote.Support.For);
        vm.prank(alice);
        govB.castVote(1, WealthVote.Support.For);
        vm.prank(bob);
        govB.castVote(1, WealthVote.Support.Against);

        vm.warp(T0 + WINDOW + 1);
        govA.finalize(1);
        govB.finalize(1);

        govA.reportTally(bridgeA, HOME_CHAIN, address(tallier), 1);
        govB.reportTally(bridgeB, HOME_CHAIN, address(tallier), 1);

        (uint256 f, uint256 a, uint256 ab, uint256 reports) = tallier.aggregate(1);
        assertEq(f, 4000e18); // 1000 + 3000
        assertEq(a, 500e18);
        assertEq(ab, 0);
        assertEq(reports, 2);
    }

    function test_unregisteredSourceChainRejected() public {
        uint256 id = _voteAndFinalize(govA, tokA, alice, 100, WealthVote.Support.For);
        // Send through bridgeB (stamps CHAIN_B) but govA is only registered for CHAIN_A.
        vm.expectRevert(abi.encodeWithSelector(VoteTallier.SourceNotAllowed.selector, CHAIN_B, address(govA)));
        govA.reportTally(bridgeB, HOME_CHAIN, address(tallier), id);
    }

    function test_unregisteredSenderRejected() public {
        // A third, unregistered governor on chain A.
        WealthVote rogue = new WealthVote(regA);
        tokA.mint(alice, 100e18);
        uint256 id = rogue.propose(keccak256("d"), uint64(T0), uint64(T0 + WINDOW), 0);
        vm.warp(T0 + 1);
        vm.prank(alice);
        rogue.castVote(id, WealthVote.Support.For);
        vm.warp(T0 + WINDOW + 1);
        rogue.finalize(id);

        vm.expectRevert(abi.encodeWithSelector(VoteTallier.SourceNotAllowed.selector, CHAIN_A, address(rogue)));
        rogue.reportTally(bridgeA, HOME_CHAIN, address(tallier), id);
    }

    function test_untrustedMessengerRejected() public {
        MockMessenger rogueBridge = new MockMessenger(CHAIN_A);
        uint256 id = _voteAndFinalize(govA, tokA, alice, 100, WealthVote.Support.For);
        vm.expectRevert(abi.encodeWithSelector(VoteTallier.UntrustedMessenger.selector, address(rogueBridge)));
        govA.reportTally(rogueBridge, HOME_CHAIN, address(tallier), id);
    }

    function test_doubleReportRejected() public {
        uint256 id = _voteAndFinalize(govA, tokA, alice, 100, WealthVote.Support.For);
        govA.reportTally(bridgeA, HOME_CHAIN, address(tallier), id);
        vm.expectRevert(abi.encodeWithSelector(VoteTallier.AlreadyReported.selector, id, CHAIN_A, address(govA)));
        govA.reportTally(bridgeA, HOME_CHAIN, address(tallier), id);
    }

    function test_reportBeforeFinalizeReverts() public {
        tokA.mint(alice, 100e18);
        uint256 id = govA.propose(keccak256("d"), uint64(T0), uint64(T0 + WINDOW), 0);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotFinalized.selector, id));
        govA.reportTally(bridgeA, HOME_CHAIN, address(tallier), id);
    }
}
