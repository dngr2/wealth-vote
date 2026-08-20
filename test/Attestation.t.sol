// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {AttestationValuer} from "../src/AttestationValuer.sol";
import {Attestation} from "../src/interfaces/IAttestationValuer.sol";

/// @notice Tests for the off-chain attested valuation path (trusted valuer set).
/// @dev NOTE: signatures are always built into a local BEFORE any `vm.prank`, because building a
///      signature makes an external `hashAttestation` call that would otherwise consume the prank.
contract AttestationTest is Base {
    WealthVote.Support constant FOR = WealthVote.Support.For;
    WealthVote.Support constant AGAINST = WealthVote.Support.Against;

    AttestationValuer valuer;

    address v1;
    uint256 k1;
    address v2;
    uint256 k2;
    address v3;
    uint256 k3;
    address rogue;
    uint256 kRogue;

    uint256 constant SRC_CHAIN = 999;
    uint256 constant BIG = 1_000_000e18; // a large cross-chain holding, unpriceable on-chain

    function setUp() public override {
        super.setUp();
        (v1, k1) = makeAddrAndKey("valuer1");
        (v2, k2) = makeAddrAndKey("valuer2");
        (v3, k3) = makeAddrAndKey("valuer3");
        (rogue, kRogue) = makeAddrAndKey("rogue");

        valuer = new AttestationValuer(address(this));
        valuer.setValuer(v1, true);
        valuer.setValuer(v2, true);
        valuer.setValuer(v3, true);
        valuer.setRequiredSignatures(1);

        gov.setAttestationValuer(valuer);
    }

    // --- helpers ----------------------------------------------------------

    function _att(address wallet, uint256 value, uint256 nonce, uint256 expiry)
        internal
        pure
        returns (Attestation memory)
    {
        return Attestation({wallet: wallet, value: value, srcChainId: SRC_CHAIN, nonce: nonce, expiry: expiry});
    }

    function _sig(uint256 key, Attestation memory att) internal view returns (bytes memory) {
        bytes32 digest = valuer.hashAttestation(att);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _one(uint256 key, Attestation memory att) internal view returns (bytes[] memory sigs) {
        sigs = new bytes[](1);
        sigs[0] = _sig(key, att);
    }

    function _sortedTwo(uint256 ka, uint256 kb, Attestation memory att) internal view returns (bytes[] memory sigs) {
        sigs = new bytes[](2);
        if (vm.addr(ka) < vm.addr(kb)) {
            sigs[0] = _sig(ka, att);
            sigs[1] = _sig(kb, att);
        } else {
            sigs[0] = _sig(kb, att);
            sigs[1] = _sig(ka, att);
        }
    }

    // --- valid attestation votes ------------------------------------------

    function test_validAttestationVotes() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);

        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        assertEq(gov.effectiveWeight(id, alice), BIG);
        assertTrue(gov.getReceipt(id, alice).attested);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, BIG);
        assertEq(gov.attestationNonce(alice), 1);
    }

    function test_mOfN_twoSignersRequired() public {
        valuer.setRequiredSignatures(2);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _sortedTwo(k1, k2, att);

        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);
        assertEq(gov.effectiveWeight(id, alice), BIG);
    }

    // --- expired reverts ---------------------------------------------------

    function test_expiredAttestationReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 100);
        Attestation memory att = _att(alice, BIG, 1, T0 + 50); // already past
        bytes[] memory sigs = _one(k1, att);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AttestationValuer.AttestationExpired.selector, T0 + 50, T0 + 100));
        gov.castVoteWithAttestation(id, FOR, att, sigs);
    }

    // --- wrong / insufficient signers -------------------------------------

    function test_wrongSignerReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(kRogue, att);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AttestationValuer.NotAValuer.selector, rogue));
        gov.castVoteWithAttestation(id, FOR, att, sigs);
    }

    function test_insufficientSignersReverts() public {
        valuer.setRequiredSignatures(2);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(AttestationValuer.InsufficientSignatures.selector, uint256(1), uint256(2))
        );
        gov.castVoteWithAttestation(id, FOR, att, sigs);
    }

    function test_duplicateSignerReverts() public {
        valuer.setRequiredSignatures(2);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);

        // Same signer twice: not strictly ascending.
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sig(k1, att);
        sigs[1] = _sig(k1, att);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AttestationValuer.DuplicateOrUnsortedSigner.selector, v1));
        gov.castVoteWithAttestation(id, FOR, att, sigs);
    }

    // --- replayed nonce reverts -------------------------------------------

    function test_replayedNonceReverts() public {
        uint256 id = _propose(0);
        uint256 id2 = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);

        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        // Same nonce reused on another proposal -> rejected (monotonic per wallet).
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.StaleNonce.selector, uint256(1), uint256(1)));
        gov.castVoteWithAttestation(id2, FOR, att, sigs);
    }

    // --- fresher LOWER attestation lowers weight; higher never raises ------

    function test_fresherLowerAttestationLowersWeight() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);
        assertEq(gov.effectiveWeight(id, alice), BIG);

        // Opponent (bob) submits a fresher, lower attestation for alice.
        Attestation memory lower = _att(alice, BIG / 4, 2, T0 + 1 days);
        bytes[] memory lowerSigs = _one(k1, lower);
        vm.prank(bob);
        gov.refreshWithAttestation(id, alice, lower, lowerSigs);

        assertEq(gov.effectiveWeight(id, alice), BIG / 4);
        (uint256 f,,) = gov.tallies(id);
        assertEq(f, BIG / 4);
        assertEq(gov.attestationNonce(alice), 2);
    }

    function test_higherAttestationNeverRaisesWeight() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        // Drop via refresh to BIG/2.
        Attestation memory lower = _att(alice, BIG / 2, 2, T0 + 1 days);
        gov.refreshWithAttestation(id, alice, lower, _one(k1, lower));
        assertEq(gov.effectiveWeight(id, alice), BIG / 2);

        // A higher attestation must NOT raise the running minimum (but still consumes the nonce).
        Attestation memory higher = _att(alice, BIG * 10, 3, T0 + 1 days);
        gov.refreshWithAttestation(id, alice, higher, _one(k1, higher));
        assertEq(gov.effectiveWeight(id, alice), BIG / 2);
        assertEq(gov.attestationNonce(alice), 3);
    }

    // --- path guards -------------------------------------------------------

    function test_attestationPathDisabledReverts() public {
        // Fresh gov with no valuer set.
        WealthVote gov2 = new WealthVote(registry);
        uint256 id = gov2.propose(keccak256("d"), uint64(T0), uint64(T0 + WINDOW), 0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        vm.expectRevert(WealthVote.AttestationPathDisabled.selector);
        gov2.castVoteWithAttestation(id, FOR, att, sigs);
    }

    function test_walletMismatchReverts() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(bob, BIG, 1, T0 + 1 days); // wallet=bob, caller=alice
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.AttestationWalletMismatch.selector, bob, alice));
        gov.castVoteWithAttestation(id, FOR, att, sigs);
    }

    function test_normalRefreshRejectsAttestedVote() public {
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        vm.expectRevert(abi.encodeWithSelector(WealthVote.IsAttested.selector, id, alice));
        gov.refresh(id, alice);
    }

    function test_attestedRefreshRejectsOnChainVote() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR); // on-chain vote

        Attestation memory att = _att(alice, 1, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotAttested.selector, id, alice));
        gov.refreshWithAttestation(id, alice, att, sigs);
    }

    // --- attested path also honors the fee gate ---------------------------

    function test_attestedVoteHonorsFeeGate() public {
        address feeSink = makeAddr("feeSink");
        gov.setRegistration(true, address(0), 0.01 ether, 1 days, feeSink);

        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);

        // Unregistered attested vote reverts.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotRegistered.selector, alice));
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        // Register, then it works.
        vm.deal(alice, 0.01 ether);
        vm.prank(alice);
        gov.register{value: 0.01 ether}();
        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);
        assertEq(gov.effectiveWeight(id, alice), BIG);
    }

    function test_attestedWeightCountsInFinalize() public {
        uint256 id = _propose(BIG); // quorum exactly the attested weight
        vm.warp(T0 + 1);
        Attestation memory att = _att(alice, BIG, 1, T0 + 1 days);
        bytes[] memory sigs = _one(k1, att);
        vm.prank(alice);
        gov.castVoteWithAttestation(id, FOR, att, sigs);

        vm.warp(T0 + WINDOW + 1);
        gov.finalize(id);
        assertEq(uint256(gov.state(id)), uint256(WealthVote.ProposalState.Succeeded));
    }
}
