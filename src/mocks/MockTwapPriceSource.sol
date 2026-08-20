// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPriceSource} from "../interfaces/IPriceSource.sol";

/// @title MockTwapPriceSource
/// @notice Stand-in for a DEX TWAP oracle in tests: an 18-decimal price and its `updatedAt` are
///         set explicitly, so staleness and price-movement can be simulated deterministically.
contract MockTwapPriceSource is IPriceSource {
    uint256 private _price1e18;
    uint256 private _updatedAt;

    constructor(uint256 initialPrice1e18, uint256 initialUpdatedAt) {
        _price1e18 = initialPrice1e18;
        _updatedAt = initialUpdatedAt;
    }

    /// @notice Set price and stamp `updatedAt`.
    function setPrice(uint256 price1e18, uint256 updatedAt) external {
        _price1e18 = price1e18;
        _updatedAt = updatedAt;
    }

    /// @notice Set only `updatedAt` (to simulate a stale TWAP).
    function setUpdatedAt(uint256 updatedAt) external {
        _updatedAt = updatedAt;
    }

    /// @inheritdoc IPriceSource
    function priceOf(address) external view override returns (uint256 price1e18, uint256 updatedAt) {
        return (_price1e18, _updatedAt);
    }
}
