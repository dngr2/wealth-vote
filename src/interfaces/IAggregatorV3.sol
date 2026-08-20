// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IAggregatorV3
/// @notice Minimal Chainlink-style price feed interface consumed by {AssetRegistry}.
/// @dev Only the members the registry needs are declared. `answer` is the asset
///      price expressed in `decimals()` fixed-point units; `updatedAt` is the unix
///      timestamp of the round used for the staleness guard.
interface IAggregatorV3 {
    /// @notice Number of decimals in the returned `answer`.
    function decimals() external view returns (uint8);

    /// @notice Latest price round.
    /// @return roundId The round identifier.
    /// @return answer The price, in `decimals()` units (may be <= 0 for a faulty feed).
    /// @return startedAt Round start timestamp.
    /// @return updatedAt Timestamp the answer was written (used for staleness checks).
    /// @return answeredInRound The round in which the answer was computed.
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}
