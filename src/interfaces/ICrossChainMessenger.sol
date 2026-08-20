// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ICrossChainMessenger
/// @notice Abstract cross-chain transport used to ship finalized tallies home.
/// @dev This is a TRUSTED component. The security of any cross-chain aggregation is
///      bounded by the honesty and liveness of the messenger implementation plugged in.
interface ICrossChainMessenger {
    /// @notice Send `payload` to `target` on chain `dstChainId`.
    /// @param dstChainId Destination chain id.
    /// @param target Receiving contract on the destination chain.
    /// @param payload ABI-encoded message.
    function sendMessage(uint256 dstChainId, address target, bytes calldata payload) external;
}

/// @title IMessageReceiver
/// @notice Endpoint a messenger calls on delivery.
interface IMessageReceiver {
    /// @notice Handle a message delivered by the messenger.
    /// @param srcChainId Chain the message originated from.
    /// @param srcSender The account that invoked `sendMessage` on the source chain.
    /// @param payload ABI-encoded message.
    function receiveMessage(uint256 srcChainId, address srcSender, bytes calldata payload) external;
}
