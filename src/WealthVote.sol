// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AssetRegistry} from "./AssetRegistry.sol";
import {ICrossChainMessenger} from "./interfaces/ICrossChainMessenger.sol";

/// @title WealthVote
/// @notice Non-custodial, wealth-weighted governor. A wallet's voting weight on a proposal is
///         the oracle-priced value of the assets it *holds* (via {AssetRegistry.valueOf}) — no
///         deposit, no staking. The recorded weight is the MINIMUM value the wallet sustains
///         from the moment it votes until the proposal closes: a permissionless {refresh} lowers
///         a voter's weight (and the running tally) toward its current value, never raising it.
/// @dev This makes flash-value inflation useless: borrow assets, vote big, return them — anyone
///      can then {refresh} the voter down to its post-return value.
///
///      PLUTOCRATIC BY DESIGN. Weight is proportional to wealth; a richer wallet has a louder
///      vote. That is the intended model, not an accident. It is Sybil-resistant (splitting a
///      wallet does not create value) but not egalitarian.
contract WealthVote is ReentrancyGuard {
    /// @notice Vote options.
    enum Support {
        Against,
        For,
        Abstain
    }

    /// @notice Lifecycle state of a proposal.
    enum ProposalState {
        Pending, // now < start
        Active, // start <= now <= end
        Ended, // now > end, not yet finalized
        Succeeded, // finalized, passed
        Defeated // finalized, failed (quorum or votes)
    }

    struct Proposal {
        bytes32 descriptionHash;
        uint64 start;
        uint64 end;
        uint256 quorum; // min (forVotes + abstainVotes) required to pass
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        bool finalized;
        bool succeeded;
    }

    struct Receipt {
        bool hasVoted;
        Support support;
        uint256 weight; // effective (running-minimum) weight
    }

    /// @notice Value oracle: maps wallets to their live holdings value.
    AssetRegistry public immutable registry;

    /// @notice Proposal store, 1-indexed by id.
    mapping(uint256 id => Proposal) private _proposals;

    /// @notice Per-proposal, per-voter receipts.
    mapping(uint256 id => mapping(address voter => Receipt)) private _receipts;

    /// @notice Proposals a voter has an outstanding (not-yet-pruned) vote on.
    mapping(address voter => uint256[] ids) private _activeProposals;

    /// @notice Total number of proposals created.
    uint256 public proposalCount;

    event ProposalCreated(
        uint256 indexed id, address indexed proposer, bytes32 descriptionHash, uint64 start, uint64 end, uint256 quorum
    );
    event VoteCast(uint256 indexed id, address indexed voter, Support support, uint256 weight);
    event WeightRefreshed(uint256 indexed id, address indexed voter, uint256 oldWeight, uint256 newWeight);
    event ProposalFinalized(
        uint256 indexed id, bool succeeded, uint256 forVotes, uint256 againstVotes, uint256 abstainVotes
    );
    event TallyReported(uint256 indexed id, uint256 dstChainId, address indexed tallier);

    error InvalidWindow(uint64 start, uint64 end);
    error UnknownProposal(uint256 id);
    error NotActive(uint256 id);
    error VotingClosed(uint256 id);
    error AlreadyVoted(uint256 id, address voter);
    error HasNotVoted(uint256 id, address voter);
    error ZeroWeight(address voter);
    error NotEnded(uint256 id);
    error AlreadyFinalized(uint256 id);
    error NotFinalized(uint256 id);

    /// @param registry_ The asset registry providing `valueOf`.
    constructor(AssetRegistry registry_) {
        registry = registry_;
    }

    // ---------------------------------------------------------------------
    // Proposals
    // ---------------------------------------------------------------------

    /// @notice Create a proposal.
    /// @param descriptionHash Hash of the (off-chain) proposal text.
    /// @param start Unix time voting opens (>= now).
    /// @param end Unix time voting closes (> start).
    /// @param quorum Minimum (forVotes + abstainVotes) at finalize for the proposal to pass.
    /// @return id The new proposal id.
    function propose(bytes32 descriptionHash, uint64 start, uint64 end, uint256 quorum) external returns (uint256 id) {
        if (start < block.timestamp || end <= start) revert InvalidWindow(start, end);

        id = ++proposalCount;
        Proposal storage p = _proposals[id];
        p.descriptionHash = descriptionHash;
        p.start = start;
        p.end = end;
        p.quorum = quorum;

        emit ProposalCreated(id, msg.sender, descriptionHash, start, end, quorum);
    }

    // ---------------------------------------------------------------------
    // Voting
    // ---------------------------------------------------------------------

    /// @notice Cast a vote on `id`. Weight is the caller's live `valueOf` at cast time and is
    ///         recorded as the starting (maximum) effective weight for the voting window.
    /// @param id Proposal id.
    /// @param support Against / For / Abstain.
    function castVote(uint256 id, Support support) external nonReentrant {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (block.timestamp < p.start || block.timestamp > p.end) revert NotActive(id);

        Receipt storage r = _receipts[id][msg.sender];
        if (r.hasVoted) revert AlreadyVoted(id, msg.sender);

        uint256 weight = registry.valueOf(msg.sender);
        if (weight == 0) revert ZeroWeight(msg.sender);

        r.hasVoted = true;
        r.support = support;
        r.weight = weight;

        _addWeight(p, support, weight);
        _activeProposals[msg.sender].push(id);

        emit VoteCast(id, msg.sender, support, weight);
    }

    /// @notice Permissionlessly re-check `voter`'s value and lower their recorded weight (and the
    ///         running tally) to it if it has fallen. Never raises. Callable only while the vote is
    ///         open — the window's closing weight relies on someone refreshing near close.
    /// @param id Proposal id.
    /// @param voter Voter to re-check.
    function refresh(uint256 id, address voter) external nonReentrant {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (block.timestamp > p.end) revert VotingClosed(id);

        Receipt storage r = _receipts[id][voter];
        if (!r.hasVoted) revert HasNotVoted(id, voter);

        uint256 current = registry.valueOf(voter);
        uint256 old = r.weight;
        // Running minimum: only ever reduce. Re-acquiring assets cannot restore weight.
        if (current < old) {
            uint256 delta = old - current;
            _subWeight(p, r.support, delta);
            r.weight = current;
            emit WeightRefreshed(id, voter, old, current);
        }
    }

    /// @notice Finalize `id` after its window closes and record the outcome.
    /// @dev Passes iff `forVotes + abstainVotes >= quorum` AND `forVotes > againstVotes`.
    /// @param id Proposal id.
    function finalize(uint256 id) external {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (block.timestamp <= p.end) revert NotEnded(id);
        if (p.finalized) revert AlreadyFinalized(id);

        bool quorumReached = (p.forVotes + p.abstainVotes) >= p.quorum;
        bool passed = quorumReached && p.forVotes > p.againstVotes;

        p.finalized = true;
        p.succeeded = passed;

        emit ProposalFinalized(id, passed, p.forVotes, p.againstVotes, p.abstainVotes);
    }

    // ---------------------------------------------------------------------
    // Active-list pruning (gas hygiene)
    // ---------------------------------------------------------------------

    /// @notice Remove finalized proposals from `voter`'s active list (permissionless, swap-and-pop).
    /// @dev Bounded by the voter's own participation, never by the global voter set.
    /// @param voter Voter whose list to prune.
    function pruneVoter(address voter) external {
        uint256[] storage list = _activeProposals[voter];
        uint256 i = 0;
        while (i < list.length) {
            if (_proposals[list[i]].finalized) {
                uint256 last = list.length - 1;
                if (i != last) list[i] = list[last];
                list.pop();
            } else {
                ++i;
            }
        }
    }

    // ---------------------------------------------------------------------
    // Cross-chain reporting
    // ---------------------------------------------------------------------

    /// @notice Ship this instance's finalized tally for `id` to a home-chain tallier via `messenger`.
    /// @param messenger Cross-chain transport (trusted component).
    /// @param dstChainId Home chain id.
    /// @param tallier Aggregator contract on the home chain.
    /// @param id Proposal id (must be finalized).
    function reportTally(ICrossChainMessenger messenger, uint256 dstChainId, address tallier, uint256 id) external {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (!p.finalized) revert NotFinalized(id);

        bytes memory payload = abi.encode(id, p.forVotes, p.againstVotes, p.abstainVotes);
        messenger.sendMessage(dstChainId, tallier, payload);

        emit TallyReported(id, dstChainId, tallier);
    }

    // ---------------------------------------------------------------------
    // Tally math
    // ---------------------------------------------------------------------

    function _addWeight(Proposal storage p, Support support, uint256 weight) internal {
        if (support == Support.For) {
            p.forVotes += weight;
        } else if (support == Support.Against) {
            p.againstVotes += weight;
        } else {
            p.abstainVotes += weight;
        }
    }

    function _subWeight(Proposal storage p, Support support, uint256 weight) internal {
        if (support == Support.For) {
            p.forVotes -= weight;
        } else if (support == Support.Against) {
            p.againstVotes -= weight;
        } else {
            p.abstainVotes -= weight;
        }
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    /// @notice Current lifecycle state of `id`.
    function state(uint256 id) external view returns (ProposalState) {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (p.finalized) return p.succeeded ? ProposalState.Succeeded : ProposalState.Defeated;
        if (block.timestamp < p.start) return ProposalState.Pending;
        if (block.timestamp <= p.end) return ProposalState.Active;
        return ProposalState.Ended;
    }

    /// @notice Full proposal struct.
    function getProposal(uint256 id) external view returns (Proposal memory) {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        return p;
    }

    /// @notice Current tallies for `id`.
    function tallies(uint256 id) external view returns (uint256 forVotes, uint256 againstVotes, uint256 abstainVotes) {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        return (p.forVotes, p.againstVotes, p.abstainVotes);
    }

    /// @notice A voter's receipt on `id`.
    function getReceipt(uint256 id, address voter) external view returns (Receipt memory) {
        return _receipts[id][voter];
    }

    /// @notice A voter's recorded (running-minimum) effective weight on `id`.
    function effectiveWeight(uint256 id, address voter) external view returns (uint256) {
        return _receipts[id][voter].weight;
    }

    /// @notice A voter's live holdings value right now (what a refresh would compare against).
    function liveValueOf(address voter) external view returns (uint256) {
        return registry.valueOf(voter);
    }

    /// @notice Proposal ids in a voter's active list (may include finalized until pruned).
    function activeProposals(address voter) external view returns (uint256[] memory) {
        return _activeProposals[voter];
    }
}
