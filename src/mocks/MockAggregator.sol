// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";

/// @title MockAggregator
/// @notice Chainlink-style price feed for tests. Price and `updatedAt` are set explicitly.
contract MockAggregator is IAggregatorV3 {
    uint8 private _decimals;
    int256 private _answer;
    uint256 private _updatedAt;
    uint80 private _roundId;

    /// @param decimals_ Feed decimals.
    /// @param initialAnswer Initial price.
    /// @param initialUpdatedAt Initial `updatedAt` timestamp.
    constructor(uint8 decimals_, int256 initialAnswer, uint256 initialUpdatedAt) {
        _decimals = decimals_;
        _answer = initialAnswer;
        _updatedAt = initialUpdatedAt;
        _roundId = 1;
    }

    function decimals() external view override returns (uint8) {
        return _decimals;
    }

    /// @notice Set the answer and stamp `updatedAt` to the given time.
    function setAnswer(int256 answer, uint256 updatedAt) external {
        _answer = answer;
        _updatedAt = updatedAt;
        _roundId += 1;
    }

    /// @notice Set only the answer, keeping the existing `updatedAt`.
    function setAnswerOnly(int256 answer) external {
        _answer = answer;
        _roundId += 1;
    }

    /// @notice Set only the `updatedAt` timestamp (to simulate staleness).
    function setUpdatedAt(uint256 updatedAt) external {
        _updatedAt = updatedAt;
    }

    function latestRoundData()
        external
        view
        override
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (_roundId, _answer, _updatedAt, _updatedAt, _roundId);
    }
}
