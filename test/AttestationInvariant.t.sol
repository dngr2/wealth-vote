// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {AttestationValuer} from "../src/AttestationValuer.sol";
import {Attestation} from "../src/interfaces/IAttestationValuer.sol";
import {MockAggregator} from "../src/mocks/MockAggregator.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";

/// @notice Drives the attested-weight path (behind the fee gate) against one open proposal:
///         registered voters cast via signed attestations and are refreshed DOWN via fresher,
///         higher-nonce attestations. Confirms the running-minimum + tally-sum invariants hold on
///         the attested path exactly as they do on the on-chain path.
contract AttestationHandler is Test {
    WealthVote public gov;
    AttestationValuer public valuer;
    uint256 internal valuerKey;
    uint256 public proposalId;
    uint256 internal constant FAR_EXPIRY = 1_000_000 + 3650 days;

    address[] public voters;
    mapping(address => uint256) public nonceOf;
    mapping(address => uint256) public castWeight; // weight recorded at cast time (the max)

    constructor(WealthVote gov_, AttestationValuer valuer_, uint256 valuerKey_, uint256 id_, address[] memory voters_) {
        gov = gov_;
        valuer = valuer_;
        valuerKey = valuerKey_;
        proposalId = id_;
        voters = voters_;
    }

    function _voter(uint256 seed) internal view returns (address) {
        return voters[seed % voters.length];
    }

    function _sigs(Attestation memory att) internal view returns (bytes[] memory sigs) {
        bytes32 digest = valuer.hashAttestation(att);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(valuerKey, digest);
        sigs = new bytes[](1);
        sigs[0] = abi.encodePacked(r, s, v);
    }

    function castAttested(uint256 seed, uint256 value, uint8 support) external {
        address v = _voter(seed);
        if (gov.getReceipt(proposalId, v).hasVoted) return;
        value = bound(value, 1, 1_000_000e18);
        support = uint8(bound(support, 0, 2));
        uint256 nonce = ++nonceOf[v];
        Attestation memory att = Attestation({wallet: v, value: value, srcChainId: 1, nonce: nonce, expiry: FAR_EXPIRY});
        // _sigs() makes an external call (valuer.hashAttestation); evaluating it inside the argument
        // list would consume the prank below, so the cast would arrive from this handler (not a
        // registered voter) and revert NotRegistered — silently discarded under fail_on_revert=false,
        // leaving the invariant asserting on empty state. Hoist it so the prank targets the cast.
        bytes[] memory sigs = _sigs(att);
        vm.prank(v);
        gov.castVoteWithAttestation(proposalId, WealthVote.Support(support), att, sigs);
        castWeight[v] = value;
    }

    function refreshAttested(uint256 seed, uint256 value) external {
        address v = _voter(seed);
        if (!gov.getReceipt(proposalId, v).hasVoted) return;
        value = bound(value, 0, 2_000_000e18); // may be higher or lower; contract only ever lowers
        uint256 nonce = ++nonceOf[v];
        Attestation memory att = Attestation({wallet: v, value: value, srcChainId: 1, nonce: nonce, expiry: FAR_EXPIRY});
        gov.refreshWithAttestation(proposalId, v, att, _sigs(att));
    }

    function votersLength() external view returns (uint256) {
        return voters.length;
    }
}

contract AttestationInvariantTest is StdInvariant, Test {
    uint256 constant T0 = 1_000_000;
    address owner = makeAddr("owner");
    address feeSink = makeAddr("feeSink");

    AssetRegistry registry;
    WealthVote gov;
    AttestationValuer valuer;
    AttestationHandler handler;
    uint256 id;

    address[] voters;

    function setUp() public {
        vm.warp(T0);

        // A registry is still required by the WealthVote constructor, though the attested path
        // does not read it. Give it one asset so it is a valid deployment.
        MockERC20 tok = new MockERC20("Tok", "TOK", 18);
        MockAggregator feed = new MockAggregator(8, 1e8, T0);
        vm.prank(owner);
        registry = new AssetRegistry(owner, 7 days);
        vm.prank(owner);
        registry.registerAsset(address(tok), feed, 18);

        gov = new WealthVote(registry); // deployer (this) is owner

        (address valuerSigner, uint256 valuerKey) = makeAddrAndKey("valuer");
        valuer = new AttestationValuer(address(this));
        valuer.setValuer(valuerSigner, true);
        valuer.setRequiredSignatures(1);
        gov.setAttestationValuer(valuer);

        // Enable the ownership-fee gate (zero fee keeps the fuzz simple) with a long period, then
        // register every voter so the attested path's registration check is exercised throughout.
        gov.setRegistration(true, address(0), 0, 365 days, feeSink);

        id = gov.propose(keccak256("inv"), uint64(T0), uint64(T0 + 3650 days), 0);

        for (uint256 i = 0; i < 5; ++i) {
            address v = address(uint160(0xB0B + i));
            voters.push(v);
            vm.prank(v);
            gov.register();
        }

        handler = new AttestationHandler(gov, valuer, valuerKey, id, voters);
        targetContract(address(handler));
    }

    /// @dev Each tally equals the sum of the effective weights of the receipts on that side.
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_attestedTalliesEqualSumOfReceipts() public view {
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

    /// @dev Attested weight is a running MINIMUM: it can never exceed the value recorded at cast,
    ///      no matter how many higher attestations a refresh submits.
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_attestedWeightNeverExceedsCastWeight() public view {
        uint256 n = handler.votersLength();
        for (uint256 i = 0; i < n; ++i) {
            address v = handler.voters(i);
            WealthVote.Receipt memory r = gov.getReceipt(id, v);
            if (!r.hasVoted) continue;
            assertLe(r.weight, handler.castWeight(v), "attested weight exceeds cast weight");
        }
    }
}
