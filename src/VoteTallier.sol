// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IMessageReceiver} from "./interfaces/ICrossChainMessenger.sol";

/// @title VoteTallier
/// @notice Home-chain aggregator that SUMS per-chain finalized tallies for a proposal id into a
///         single cross-chain result. Each (sourceChain, sourceSender) may report a given id once.
/// @dev TRUST MODEL: this contract trusts (a) the `messenger` that delivers messages and (b) the
///      owner-registered set of allowed sources. Cross-chain aggregation is only as sound as that
///      messenger and that source allowlist — a dishonest bridge can forge tallies.
contract VoteTallier is Ownable, IMessageReceiver {
    struct Aggregate {
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        uint256 reportCount;
    }

    /// @notice Allowlist of bridge endpoints (home-chain messengers) trusted to deliver messages.
    mapping(address messenger => bool trusted) public trustedMessenger;

    /// @notice Allowlist of source (chainId => sender => allowed).
    mapping(uint256 chainId => mapping(address sender => bool)) public allowedSource;

    /// @notice Whether a (chainId, sender) already reported a given proposal id.
    mapping(uint256 id => mapping(uint256 chainId => mapping(address sender => bool))) public reported;

    /// @notice Aggregated tallies per proposal id.
    mapping(uint256 id => Aggregate) private _aggregates;

    event MessengerSet(address indexed messenger, bool trusted);
    event SourceSet(uint256 indexed chainId, address indexed sender, bool allowed);
    event TallyAggregated(
        uint256 indexed id,
        uint256 indexed srcChainId,
        address indexed srcSender,
        uint256 forVotes,
        uint256 againstVotes,
        uint256 abstainVotes
    );

    error UntrustedMessenger(address messenger);
    error SourceNotAllowed(uint256 chainId, address sender);
    error AlreadyReported(uint256 id, uint256 chainId, address sender);

    /// @param initialOwner Owner allowed to manage the messenger and source allowlists.
    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice Trust or distrust a bridge endpoint (home-chain messenger) as a message deliverer.
    function setMessenger(address messenger, bool trusted) external onlyOwner {
        trustedMessenger[messenger] = trusted;
        emit MessengerSet(messenger, trusted);
    }

    /// @notice Allow or disallow a (chainId, sender) source.
    function setSource(uint256 chainId, address sender, bool allowed) external onlyOwner {
        allowedSource[chainId][sender] = allowed;
        emit SourceSet(chainId, sender, allowed);
    }

    /// @inheritdoc IMessageReceiver
    /// @dev Only a trusted messenger may call. Rejects unregistered sources and double reports.
    function receiveMessage(uint256 srcChainId, address srcSender, bytes calldata payload) external override {
        if (!trustedMessenger[msg.sender]) revert UntrustedMessenger(msg.sender);
        if (!allowedSource[srcChainId][srcSender]) revert SourceNotAllowed(srcChainId, srcSender);

        (uint256 id, uint256 forVotes, uint256 againstVotes, uint256 abstainVotes) =
            abi.decode(payload, (uint256, uint256, uint256, uint256));

        if (reported[id][srcChainId][srcSender]) revert AlreadyReported(id, srcChainId, srcSender);
        reported[id][srcChainId][srcSender] = true;

        Aggregate storage agg = _aggregates[id];
        agg.forVotes += forVotes;
        agg.againstVotes += againstVotes;
        agg.abstainVotes += abstainVotes;
        agg.reportCount += 1;

        emit TallyAggregated(id, srcChainId, srcSender, forVotes, againstVotes, abstainVotes);
    }

    /// @notice Aggregated cross-chain tally for `id`.
    function aggregate(uint256 id)
        external
        view
        returns (uint256 forVotes, uint256 againstVotes, uint256 abstainVotes, uint256 reportCount)
    {
        Aggregate storage agg = _aggregates[id];
        return (agg.forVotes, agg.againstVotes, agg.abstainVotes, agg.reportCount);
    }
}
