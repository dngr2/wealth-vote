// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice A trusted-valuer statement that `wallet` is worth `value` (18-dec USD-ish) on some
///         source chain, valid until `expiry`, tagged with a per-wallet monotonic `nonce`.
/// @dev The attested path prices holdings that cannot be valued on-chain (arbitrary coins on
///      arbitrary chains). The valuer set is a TRUSTED oracle — see the README trust section.
///      Replay safety is enforced by the consuming contract via the monotonic `nonce`; freshness
///      by `expiry`; and forgery resistance by the M-of-N signature threshold.
struct Attestation {
    address wallet; // wallet whose value is attested (must equal the voter)
    uint256 value; // 18-decimal attested value
    uint256 srcChainId; // informational: chain the value lives on
    uint256 nonce; // per-wallet strictly-increasing nonce (replay guard)
    uint256 expiry; // unix time after which the attestation is void
}

/// @title IAttestationValuer
/// @notice Verifier for {Attestation}s signed by an owner-managed M-of-N valuer set.
interface IAttestationValuer {
    /// @notice Revert unless `att` is unexpired and carries >= `requiredSignatures` valid,
    ///         distinct valuer signatures over its EIP-712 digest. Stateless: nonce replay is the
    ///         caller's responsibility.
    function verifyAttestation(Attestation calldata att, bytes[] calldata signatures) external view;
}
