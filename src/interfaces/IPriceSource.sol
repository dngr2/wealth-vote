// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IPriceSource
/// @notice Trustless, on-chain price source (e.g. a DEX TWAP oracle) consumed by {AssetRegistry}
///         as an alternative to a Chainlink-style {IAggregatorV3} feed.
/// @dev Unlike {IAggregatorV3}, the price is already normalized to 18 decimals, so an asset priced
///      via an {IPriceSource} is registered with a cached `priceDecimals` of 18. `updatedAt` feeds
///      the same staleness guard the feed path uses: a TWAP that has not advanced past the
///      staleness window is rejected exactly like a stale feed.
interface IPriceSource {
    /// @notice Latest 18-decimal price for `token` and the timestamp it was observed.
    /// @param token Token whose price is requested (matches the registry key).
    /// @return price1e18 Price in 18-decimal fixed point (USD-ish). Non-positive is treated as bad.
    /// @return updatedAt Unix timestamp of the observation, used for the staleness check.
    function priceOf(address token) external view returns (uint256 price1e18, uint256 updatedAt);
}
