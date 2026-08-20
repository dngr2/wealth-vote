// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Attestation, IAttestationValuer} from "./interfaces/IAttestationValuer.sol";

/// @title AttestationValuer
/// @notice Verifies {Attestation}s signed by an owner-managed M-of-N valuer set, using EIP-712.
///         This is how holdings that cannot be priced on-chain — arbitrary coins on arbitrary
///         chains (priced off-chain via CMC + block explorers) — enter the voting weight.
/// @dev TRUSTED ORACLE. The valuer key(s) are a trust surface: whoever holds `requiredSignatures`
///      of the valuer keys can attest ANY value for ANY wallet. The attested path deliberately
///      trades trustlessness for coverage. Mitigations, all enforced elsewhere or here:
///      - `expiry`   — an attestation is short-lived (verified here);
///      - threshold  — `requiredSignatures` distinct valuer signatures required (verified here);
///      - `nonce`    — per-wallet monotonic replay guard (enforced by the consuming {WealthVote});
///      - fee gate   — only a wallet that paid the ownership fee can spend an attestation to vote;
///      - lower-refresh — anyone can submit a fresher, LOWER attestation to cut an inflated weight.
contract AttestationValuer is EIP712, Ownable, IAttestationValuer {
    /// @notice EIP-712 type hash for {Attestation}.
    bytes32 public constant ATTESTATION_TYPEHASH =
        keccak256("Attestation(address wallet,uint256 value,uint256 srcChainId,uint256 nonce,uint256 expiry)");

    /// @notice Whether an address is an authorized valuer signer.
    mapping(address signer => bool isValuer) public isValuer;

    /// @notice Number of authorized valuer signers.
    uint256 public valuerCount;

    /// @notice Number of distinct valuer signatures required to accept an attestation (M in M-of-N).
    uint256 public requiredSignatures;

    event ValuerSet(address indexed signer, bool authorized);
    event RequiredSignaturesSet(uint256 required);

    error ZeroValuer();
    error NotAValuer(address signer);
    error AttestationExpired(uint256 expiry, uint256 nowTs);
    error InsufficientSignatures(uint256 provided, uint256 required);
    error DuplicateOrUnsortedSigner(address signer);
    error InvalidRequiredSignatures(uint256 required, uint256 valuerCount);

    /// @param initialOwner Address allowed to manage the valuer set and threshold.
    constructor(address initialOwner) EIP712("WealthVoteAttestation", "1") Ownable(initialOwner) {}

    // ---------------------------------------------------------------------
    // Owner administration
    // ---------------------------------------------------------------------

    /// @notice Authorize or de-authorize a valuer signer.
    /// @dev De-authorizing below `requiredSignatures` fails closed (verification then always
    ///      reverts with {InsufficientSignatures}) rather than silently lowering the threshold.
    function setValuer(address signer, bool authorized) external onlyOwner {
        if (signer == address(0)) revert ZeroValuer();
        bool cur = isValuer[signer];
        if (cur == authorized) return;
        isValuer[signer] = authorized;
        valuerCount = authorized ? valuerCount + 1 : valuerCount - 1;
        emit ValuerSet(signer, authorized);
    }

    /// @notice Set how many distinct valuer signatures an attestation must carry.
    /// @param required Must be in [1, valuerCount].
    function setRequiredSignatures(uint256 required) external onlyOwner {
        if (required == 0 || required > valuerCount) revert InvalidRequiredSignatures(required, valuerCount);
        requiredSignatures = required;
        emit RequiredSignaturesSet(required);
    }

    // ---------------------------------------------------------------------
    // Verification
    // ---------------------------------------------------------------------

    /// @notice EIP-712 digest for `att` (what each valuer signs).
    function hashAttestation(Attestation calldata att) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(abi.encode(ATTESTATION_TYPEHASH, att.wallet, att.value, att.srcChainId, att.nonce, att.expiry))
        );
    }

    /// @inheritdoc IAttestationValuer
    /// @dev Signatures MUST be ordered by ascending signer address; this both dedupes and makes
    ///      the M-of-N count exact. Every recovered signer must be an authorized valuer.
    function verifyAttestation(Attestation calldata att, bytes[] calldata signatures) external view override {
        if (block.timestamp > att.expiry) revert AttestationExpired(att.expiry, block.timestamp);

        uint256 required = requiredSignatures;
        if (signatures.length < required) revert InsufficientSignatures(signatures.length, required);

        bytes32 digest = hashAttestation(att);
        address last = address(0);
        for (uint256 i = 0; i < signatures.length; ++i) {
            address signer = ECDSA.recover(digest, signatures[i]);
            if (signer <= last) revert DuplicateOrUnsortedSigner(signer);
            last = signer;
            if (!isValuer[signer]) revert NotAValuer(signer);
        }
    }
}
