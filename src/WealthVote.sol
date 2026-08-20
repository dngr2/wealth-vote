// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AssetRegistry} from "./AssetRegistry.sol";
import {ICrossChainMessenger} from "./interfaces/ICrossChainMessenger.sol";
import {Attestation, IAttestationValuer} from "./interfaces/IAttestationValuer.sol";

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
///
///      TWO WEIGHT SOURCES. Weight is either the on-chain {AssetRegistry.valueOf} (trustless) or a
///      trusted-valuer {Attestation} (for holdings that cannot be priced on-chain). Both are
///      subject to the same running-minimum + permissionless-lower-refresh discipline.
///
///      OWNERSHIP-FEE GATE (opt-in). When the owner enables it, a wallet must {register} — paying a
///      bounded fee FROM the wallet itself — before it may vote, and re-register when that lapses.
///      Paying from the wallet proves control of its key; the fee is the revenue model. The gate is
///      disabled by default so nothing changes until an owner turns it on. No admin path reaches
///      voter funds: fees are forwarded to `feeRecipient` in the same call and never held here.
contract WealthVote is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;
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
        bool attested; // true => weight came from an Attestation (refresh only via the attested path)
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

    // --- Ownership-fee gate (revenue model) ------------------------------

    /// @notice Hard cap on the configurable registration fee (bounds owner power).
    uint256 public constant MAX_REGISTRATION_FEE = 1 ether;

    /// @notice Bounds on the configurable registration period.
    uint256 public constant MIN_REGISTRATION_PERIOD = 1 minutes;
    uint256 public constant MAX_REGISTRATION_PERIOD = 365 days;

    /// @notice When true, {castVote} / {castVoteWithAttestation} require an active registration.
    bool public registrationRequired;

    /// @notice Fee token for {register}. address(0) means the fee is paid in native ETH.
    address public feeToken;

    /// @notice Registration fee amount (in `feeToken` units, or wei when native). <= {MAX_REGISTRATION_FEE}.
    uint256 public registrationFee;

    /// @notice How long one {register} keeps a wallet active.
    uint256 public registrationPeriod;

    /// @notice Where fees are forwarded (never held by this contract).
    address public feeRecipient;

    /// @notice Unix time until which a wallet's registration is active.
    mapping(address wallet => uint256 until) public registeredUntil;

    // --- Attested cross-chain valuation ----------------------------------

    /// @notice Trusted valuer verifier for the attested weight path (address(0) => path disabled).
    IAttestationValuer public attestationValuer;

    /// @notice Highest attestation nonce consumed for a wallet (strictly-increasing replay guard).
    mapping(address wallet => uint256 nonce) public attestationNonce;

    event ProposalCreated(
        uint256 indexed id, address indexed proposer, bytes32 descriptionHash, uint64 start, uint64 end, uint256 quorum
    );
    event VoteCast(uint256 indexed id, address indexed voter, Support support, uint256 weight);
    event WeightRefreshed(uint256 indexed id, address indexed voter, uint256 oldWeight, uint256 newWeight);
    event ProposalFinalized(
        uint256 indexed id, bool succeeded, uint256 forVotes, uint256 againstVotes, uint256 abstainVotes
    );
    event TallyReported(uint256 indexed id, uint256 dstChainId, address indexed tallier);
    event RegistrationConfigured(bool required, address feeToken, uint256 fee, uint256 period, address feeRecipient);
    event Registered(address indexed wallet, uint256 registeredUntil, uint256 feePaid);
    event AttestationValuerSet(address indexed valuer);
    event VoteCastWithAttestation(uint256 indexed id, address indexed voter, Support support, uint256 weight);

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
    error NotRegistered(address wallet);
    error RegistrationDisabled();
    error FeeTooHigh(uint256 fee);
    error InvalidPeriod(uint256 period);
    error ZeroRecipient();
    error IncorrectFee(uint256 sent, uint256 expected);
    error FeeTransferFailed();
    error AttestationPathDisabled();
    error AttestationWalletMismatch(address wallet, address expected);
    error StaleNonce(uint256 provided, uint256 current);
    error NotAttested(uint256 id, address voter);
    error IsAttested(uint256 id, address voter);

    /// @param registry_ The asset registry providing `valueOf`.
    /// @dev The deployer becomes owner (controls the fee gate and attested-path config only).
    constructor(AssetRegistry registry_) Ownable(msg.sender) {
        registry = registry_;
    }

    // ---------------------------------------------------------------------
    // Owner configuration: ownership-fee gate + attested valuation
    // ---------------------------------------------------------------------

    /// @notice Configure (and enable/disable) the ownership-fee gate.
    /// @dev Bounded: `fee <= MAX_REGISTRATION_FEE`, and when enabled `period` must be within
    ///      [MIN_REGISTRATION_PERIOD, MAX_REGISTRATION_PERIOD] and `recipient` non-zero.
    /// @param enabled Whether voting requires an active registration.
    /// @param token Fee token; address(0) for native ETH.
    /// @param fee Fee amount (bounded).
    /// @param period Active duration granted per {register}.
    /// @param recipient Fee sink (fees are forwarded here, never held).
    function setRegistration(bool enabled, address token, uint256 fee, uint256 period, address recipient)
        external
        onlyOwner
    {
        if (fee > MAX_REGISTRATION_FEE) revert FeeTooHigh(fee);
        if (enabled) {
            if (period < MIN_REGISTRATION_PERIOD || period > MAX_REGISTRATION_PERIOD) revert InvalidPeriod(period);
            if (recipient == address(0)) revert ZeroRecipient();
        }
        registrationRequired = enabled;
        feeToken = token;
        registrationFee = fee;
        registrationPeriod = period;
        feeRecipient = recipient;
        emit RegistrationConfigured(enabled, token, fee, period, recipient);
    }

    /// @notice Set the trusted valuer verifier used by the attested weight path (address(0) disables it).
    function setAttestationValuer(IAttestationValuer valuer) external onlyOwner {
        attestationValuer = valuer;
        emit AttestationValuerSet(address(valuer));
    }

    // ---------------------------------------------------------------------
    // Proof-of-ownership registration (pay the fee FROM the wallet to vote)
    // ---------------------------------------------------------------------

    /// @notice Open (or renew) the caller's voting rights by paying the registration fee from the
    ///         caller's own wallet. Paying from the wallet proves control of its key; the fee is
    ///         forwarded to `feeRecipient` in this call. Renewing while still active extends the
    ///         existing expiry by a full period; otherwise it starts from now.
    /// @dev Native fee: send exactly `registrationFee` as msg.value. ERC20 fee: send no ETH and
    ///      have approved this contract for `registrationFee` of `feeToken`.
    function register() external payable nonReentrant {
        if (!registrationRequired) revert RegistrationDisabled();

        uint256 fee = registrationFee;
        address token = feeToken;
        address recipient = feeRecipient;

        if (token == address(0)) {
            if (msg.value != fee) revert IncorrectFee(msg.value, fee);
            if (fee > 0) {
                (bool ok,) = payable(recipient).call{value: fee}("");
                if (!ok) revert FeeTransferFailed();
            }
        } else {
            if (msg.value != 0) revert IncorrectFee(msg.value, 0);
            if (fee > 0) IERC20(token).safeTransferFrom(msg.sender, recipient, fee);
        }

        uint256 base = registeredUntil[msg.sender] > block.timestamp ? registeredUntil[msg.sender] : block.timestamp;
        uint256 until = base + registrationPeriod;
        registeredUntil[msg.sender] = until;
        emit Registered(msg.sender, until, fee);
    }

    /// @notice Whether `wallet` currently has an active registration (or the gate is disabled).
    function isRegistered(address wallet) public view returns (bool) {
        return !registrationRequired || registeredUntil[wallet] >= block.timestamp;
    }

    /// @dev Revert unless `wallet` may vote under the current gate configuration.
    function _requireRegistered(address wallet) internal view {
        if (registrationRequired && registeredUntil[wallet] < block.timestamp) revert NotRegistered(wallet);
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
        _requireRegistered(msg.sender);

        uint256 weight = registry.valueOf(msg.sender);
        if (weight == 0) revert ZeroWeight(msg.sender);

        r.hasVoted = true;
        r.support = support;
        r.weight = weight;

        _addWeight(p, support, weight);
        _activeProposals[msg.sender].push(id);

        emit VoteCast(id, msg.sender, support, weight);
    }

    /// @notice Cast a vote whose weight comes from a trusted-valuer {Attestation} rather than
    ///         on-chain holdings — for value that lives on chains/coins this deployment cannot
    ///         price on-chain. The caller IS the attested wallet (so control is proven), must have
    ///         an active registration when the fee gate is on, and the attestation must be
    ///         unexpired, carry the required valuer signatures, and use a fresh (monotonic) nonce.
    /// @param id Proposal id.
    /// @param support Against / For / Abstain.
    /// @param att The signed attestation (its `wallet` must equal msg.sender).
    /// @param signatures Valuer signatures over `att`, ascending by signer address.
    function castVoteWithAttestation(uint256 id, Support support, Attestation calldata att, bytes[] calldata signatures)
        external
        nonReentrant
    {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (block.timestamp < p.start || block.timestamp > p.end) revert NotActive(id);

        Receipt storage r = _receipts[id][msg.sender];
        if (r.hasVoted) revert AlreadyVoted(id, msg.sender);
        _requireRegistered(msg.sender);
        if (att.wallet != msg.sender) revert AttestationWalletMismatch(att.wallet, msg.sender);

        uint256 weight = _consumeAttestation(msg.sender, att, signatures);
        if (weight == 0) revert ZeroWeight(msg.sender);

        r.hasVoted = true;
        r.support = support;
        r.weight = weight;
        r.attested = true;

        _addWeight(p, support, weight);
        _activeProposals[msg.sender].push(id);

        emit VoteCastWithAttestation(id, msg.sender, support, weight);
    }

    /// @dev Verify + replay-guard an attestation, returning the attested value as weight.
    ///      Reverts unless the attested path is enabled, the valuer threshold is met, the
    ///      attestation is unexpired, and its nonce is strictly greater than the last consumed for
    ///      `wallet`. Advances the wallet's nonce so the same (or an older) attestation can't reuse.
    function _consumeAttestation(address wallet, Attestation calldata att, bytes[] calldata signatures)
        internal
        returns (uint256 value)
    {
        IAttestationValuer valuer = attestationValuer;
        if (address(valuer) == address(0)) revert AttestationPathDisabled();

        valuer.verifyAttestation(att, signatures); // expiry + M-of-N threshold + authorized signers

        uint256 current = attestationNonce[wallet];
        if (att.nonce <= current) revert StaleNonce(att.nonce, current);
        attestationNonce[wallet] = att.nonce;

        return att.value;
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
        // Attested votes have no on-chain valuation to compare against; they refresh via the
        // attested path only. Otherwise anyone could zero an attested vote through registry.valueOf.
        if (r.attested) revert IsAttested(id, voter);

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

    /// @notice Permissionlessly lower an attested voter's weight using a FRESHER, LOWER attestation.
    ///         Anyone (e.g. an opponent) can obtain and submit a newer valuer attestation showing
    ///         `voter` is worth less and cut their weight/tally to it. Never raises: a higher
    ///         attested value is ignored (but still consumes the nonce). Callable only while open.
    /// @param id Proposal id.
    /// @param voter Attested voter to re-check.
    /// @param att Fresh attestation for `voter` (its `wallet` must equal `voter`).
    /// @param signatures Valuer signatures over `att`, ascending by signer address.
    function refreshWithAttestation(uint256 id, address voter, Attestation calldata att, bytes[] calldata signatures)
        external
        nonReentrant
    {
        Proposal storage p = _proposals[id];
        if (p.end == 0) revert UnknownProposal(id);
        if (block.timestamp > p.end) revert VotingClosed(id);

        Receipt storage r = _receipts[id][voter];
        if (!r.hasVoted) revert HasNotVoted(id, voter);
        if (!r.attested) revert NotAttested(id, voter);
        if (att.wallet != voter) revert AttestationWalletMismatch(att.wallet, voter);

        uint256 current = _consumeAttestation(voter, att, signatures);
        uint256 old = r.weight;
        // Running minimum: only ever reduce, exactly like the on-chain refresh.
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
