// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockAggregator} from "../src/mocks/MockAggregator.sol";

/// @notice Drives cast / refresh / asset-dump / price-drop against one open proposal and tracks
///         every voter, so invariants can compare the on-chain tallies to the sum of receipts.
contract Handler is Test {
    WealthVote public gov;
    AssetRegistry public registry;
    MockERC20 public tok;
    MockAggregator public feed;
    uint256 public proposalId;

    address[] public voters;
    mapping(address => bool) internal _known;

    constructor(WealthVote gov_, AssetRegistry registry_, MockERC20 tok_, MockAggregator feed_, uint256 id_) {
        gov = gov_;
        registry = registry_;
        tok = tok_;
        feed = feed_;
        proposalId = id_;

        for (uint256 i = 0; i < 5; ++i) {
            address v = address(uint160(0xA11CE + i));
            voters.push(v);
            _known[v] = true;
        }
    }

    function _voter(uint256 seed) internal view returns (address) {
        return voters[seed % voters.length];
    }

    function castVote(uint256 seed, uint256 amount, uint8 support) external {
        address v = _voter(seed);
        amount = bound(amount, 0, 1_000_000e18);
        support = uint8(bound(support, 0, 2));
        if (amount > 0) tok.mint(v, amount);
        if (gov.getReceipt(proposalId, v).hasVoted) return;
        if (registry.valueOf(v) == 0) return;
        vm.prank(v);
        gov.castVote(proposalId, WealthVote.Support(support));
    }

    /// @dev Any value-lowering action immediately refreshes the affected voter(s), modeling the
    ///      permissionless-refresh assumption so that `effWeight <= currentValue` holds after each.
    function dumpAssets(uint256 seed, uint256 amount) external {
        address v = _voter(seed);
        uint256 bal = tok.balanceOf(v);
        if (bal == 0) return;
        amount = bound(amount, 1, bal);
        vm.prank(v);
        tok.transfer(address(0xdead), amount);
        if (gov.getReceipt(proposalId, v).hasVoted) gov.refresh(proposalId, v);
    }

    function refreshVoter(uint256 seed) external {
        address v = _voter(seed);
        if (!gov.getReceipt(proposalId, v).hasVoted) return;
        gov.refresh(proposalId, v);
    }

    function dropPrice(uint256 newPrice) external {
        // Only drops (or holds) the price; always fresh so valueOf never reverts on staleness.
        int256 cur = _currentPrice();
        newPrice = bound(newPrice, 1, uint256(cur));
        feed.setAnswer(int256(newPrice), block.timestamp);
        // A price drop affects every holder; refresh all voters to restore the bound.
        for (uint256 i = 0; i < voters.length; ++i) {
            if (gov.getReceipt(proposalId, voters[i]).hasVoted) gov.refresh(proposalId, voters[i]);
        }
    }

    function _currentPrice() internal view returns (int256 answer) {
        (, answer,,,) = feed.latestRoundData();
    }

    function votersLength() external view returns (uint256) {
        return voters.length;
    }
}

contract WealthVoteInvariantTest is StdInvariant, Test {
    uint256 constant T0 = 1_000_000;
    address owner = makeAddr("owner");

    AssetRegistry registry;
    WealthVote gov;
    MockERC20 tok;
    MockAggregator feed;
    Handler handler;
    uint256 id;

    function setUp() public {
        vm.warp(T0);
        tok = new MockERC20("Tok", "TOK", 18);
        feed = new MockAggregator(8, 100e8, T0); // $100, generous room to drop
        vm.prank(owner);
        registry = new AssetRegistry(owner, 7 days); // max staleness; handler never warps anyway
        vm.prank(owner);
        registry.registerAsset(address(tok), feed, 18);
        gov = new WealthVote(registry);

        // Long-lived open proposal so cast/refresh stay valid without warping.
        id = gov.propose(keccak256("inv"), uint64(T0), uint64(T0 + 3650 days), 0);

        handler = new Handler(gov, registry, tok, feed, id);
        targetContract(address(handler));
    }

    /// @dev Each tally equals the sum of the effective weights of the receipts on that side.
    function invariant_talliesEqualSumOfReceipts() public view {
        uint256 sumFor;
        uint256 sumAgainst;
        uint256 sumAbstain;
        uint256 n = handler.votersLength();
        for (uint256 i = 0; i < n; ++i) {
            address v = handler.voters(i);
            WealthVote.Receipt memory r = gov.getReceipt(id, v);
            if (!r.hasVoted) continue;
            if (r.support == WealthVote.Support.For) sumFor += r.weight;
            else if (r.support == WealthVote.Support.Against) sumAgainst += r.weight;
            else sumAbstain += r.weight;
        }
        (uint256 f, uint256 a, uint256 ab) = gov.tallies(id);
        assertEq(f, sumFor, "For tally != sum of For receipts");
        assertEq(a, sumAgainst, "Against tally != sum of Against receipts");
        assertEq(ab, sumAbstain, "Abstain tally != sum of Abstain receipts");
    }

    /// @dev Every recorded effective weight is <= that voter's current live value. This holds
    ///      because the handler only ever lowers value (dumps / price drops), so any stale
    ///      recorded weight is an upper bound only until the next refresh — but since value never
    ///      rises here, a recorded weight can never exceed the current value.
    function invariant_effWeightNeverExceedsCurrentValue() public view {
        uint256 n = handler.votersLength();
        for (uint256 i = 0; i < n; ++i) {
            address v = handler.voters(i);
            WealthVote.Receipt memory r = gov.getReceipt(id, v);
            if (!r.hasVoted) continue;
            assertLe(r.weight, registry.valueOf(v), "effWeight exceeds current value");
        }
    }
}
