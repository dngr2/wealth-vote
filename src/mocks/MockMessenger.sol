// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ICrossChainMessenger, IMessageReceiver} from "../interfaces/ICrossChainMessenger.sol";

/// @title MockMessenger
/// @notice Synchronous, in-process cross-chain messenger for tests: `sendMessage` immediately
///         delivers to the target's `receiveMessage`, stamping the configured local chain id as
///         the source chain and the caller as the source sender.
/// @dev Real bridges are asynchronous and trusted; this mock models honest, instant delivery so
///      aggregation logic can be tested deterministically.
contract MockMessenger is ICrossChainMessenger {
    /// @notice Chain id reported as the message source.
    uint256 public immutable localChainId;

    event MessageSent(uint256 indexed dstChainId, address indexed target, address indexed sender, bytes payload);

    constructor(uint256 localChainId_) {
        localChainId = localChainId_;
    }

    /// @inheritdoc ICrossChainMessenger
    function sendMessage(uint256 dstChainId, address target, bytes calldata payload) external override {
        emit MessageSent(dstChainId, target, msg.sender, payload);
        IMessageReceiver(target).receiveMessage(localChainId, msg.sender, payload);
    }
}
