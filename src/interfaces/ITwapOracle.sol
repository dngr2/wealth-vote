// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Minimal view surface of a Uniswap-V2-style TWAP oracle (e.g. minimal-dex/TwapOracle)
///         that a price adapter needs. `consult` returns the time-weighted quote of `amountIn` of
///         `token` in the paired token; `blockTimestampLast` is when the TWAP was last checkpointed.
interface ITwapOracle {
    function consult(address token, uint256 amountIn) external view returns (uint256 amountOut);
    function blockTimestampLast() external view returns (uint32);
    function token0() external view returns (address);
    function token1() external view returns (address);
}
