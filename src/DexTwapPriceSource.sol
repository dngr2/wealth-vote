// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPriceSource} from "./interfaces/IPriceSource.sol";
import {ITwapOracle} from "./interfaces/ITwapOracle.sol";

/// @title DexTwapPriceSource — price a token from an on-chain DEX TWAP oracle.
/// @notice Connects a Uniswap-V2-style DEX TWAP oracle (minimal-dex/TwapOracle) to wealth-vote's
///         AssetRegistry via IPriceSource, so a token that has a DEX pool against a quote asset gets
///         a TRUSTLESS, manipulation-resistant on-chain price — no external oracle or attester needed.
/// @dev    Point this at a `token`/`quote` pair where `quote` is a USD stablecoin (e.g. USDC), so the
///         reported price is USD-denominated. If the quote is WETH the price is ETH-denominated, not
///         USD — the caller is responsible for choosing a USD-quoted pair. The quote's token decimals
///         are supplied so the TWAP quote is normalized to the 18-dec fixed point IPriceSource expects.
///         Manipulation resistance is inherited from the underlying TWAP (a single-block spot spike
///         moves the reported price by only ~one-block/window); a stale oracle is surfaced via
///         `updatedAt` so the registry's staleness guard can reject it.
contract DexTwapPriceSource is IPriceSource {
    /// @notice The token this adapter prices (the non-quote side of the pair).
    address public immutable token;
    /// @notice The DEX TWAP oracle for the token/quote pair.
    ITwapOracle public immutable oracle;
    /// @notice Decimals of the quote token (e.g. 6 for USDC) — used to normalize to 1e18.
    uint8 public immutable quoteDecimals;

    error TokenNotInPair();
    error WrongToken(address requested);

    constructor(ITwapOracle oracle_, address token_, uint8 quoteDecimals_) {
        // token_ must be one side of the oracle's pair; the other side is the quote.
        if (token_ != oracle_.token0() && token_ != oracle_.token1()) revert TokenNotInPair();
        oracle = oracle_;
        token = token_;
        quoteDecimals = quoteDecimals_;
    }

    /// @inheritdoc IPriceSource
    /// @dev Returns the TWAP price of 1e18 of `token` in the quote asset, normalized to 18 decimals,
    ///      plus the oracle's last-checkpoint timestamp for staleness checking.
    function priceOf(address requested) external view returns (uint256 price1e18, uint256 updatedAt) {
        if (requested != token) revert WrongToken(requested);
        // amountOut = quote-token amount for 1e18 of `token`, at the TWAP.
        uint256 amountOut = oracle.consult(token, 1e18);
        // normalize the quote's own decimals up/down to 1e18.
        if (quoteDecimals <= 18) {
            price1e18 = amountOut * (10 ** (18 - quoteDecimals));
        } else {
            price1e18 = amountOut / (10 ** (quoteDecimals - 18));
        }
        updatedAt = uint256(oracle.blockTimestampLast());
    }
}
