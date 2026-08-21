// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {DexTwapPriceSource} from "../src/DexTwapPriceSource.sol";
import {ITwapOracle} from "../src/interfaces/ITwapOracle.sol";
import {IPriceSource} from "../src/interfaces/IPriceSource.sol";

/// A stand-in TWAP oracle: token0/token1 fixed, consult returns a configured quote amount.
contract MockTwapOracle is ITwapOracle {
    address public token0;
    address public token1;
    uint256 public quotePer1e18; // quote-token amount for 1e18 of token0
    uint32 public blockTimestampLast;

    constructor(address t0, address t1, uint256 quotePer1e18_, uint32 ts) {
        token0 = t0;
        token1 = t1;
        quotePer1e18 = quotePer1e18_;
        blockTimestampLast = ts;
    }

    function set(uint256 q, uint32 ts) external {
        quotePer1e18 = q;
        blockTimestampLast = ts;
    }

    function consult(address token, uint256 amountIn) external view returns (uint256) {
        require(token == token0, "only token0 priced");
        return quotePer1e18 * amountIn / 1e18;
    }
}

contract DexTwapPriceSourceTest is Test {
    address tok = makeAddr("TOKEN");
    address usdc = makeAddr("USDC");

    function test_pricesTokenViaDexTwap_usdcQuote_normalizedTo18() public {
        // 1 TOKEN = 2.5 USDC (USDC has 6 decimals) => consult returns 2_500_000 (2.5 * 1e6)
        MockTwapOracle o = new MockTwapOracle(tok, usdc, 2_500_000, 1000);
        DexTwapPriceSource src = new DexTwapPriceSource(ITwapOracle(address(o)), tok, 6);
        (uint256 price, uint256 updatedAt) = src.priceOf(tok);
        assertEq(price, 2.5e18, "2.5 USD normalized to 1e18");
        assertEq(updatedAt, 1000, "oracle checkpoint time passed through for staleness");
    }

    function test_18decQuote_passesThrough() public {
        // quote is an 18-dec token; 1 TOKEN = 3 quote => consult returns 3e18
        MockTwapOracle o = new MockTwapOracle(tok, usdc, 3e18, 500);
        DexTwapPriceSource src = new DexTwapPriceSource(ITwapOracle(address(o)), tok, 18);
        (uint256 price,) = src.priceOf(tok);
        assertEq(price, 3e18);
    }

    function test_priceMoves_whenTwapMoves() public {
        MockTwapOracle o = new MockTwapOracle(tok, usdc, 1_000_000, 1000); // 1.0 USDC
        DexTwapPriceSource src = new DexTwapPriceSource(ITwapOracle(address(o)), tok, 6);
        (uint256 p0,) = src.priceOf(tok);
        o.set(1_200_000, 2000); // TWAP rose to 1.2
        (uint256 p1, uint256 t1) = src.priceOf(tok);
        assertEq(p0, 1e18);
        assertEq(p1, 1.2e18);
        assertEq(t1, 2000);
    }

    function test_wrongToken_reverts() public {
        MockTwapOracle o = new MockTwapOracle(tok, usdc, 1_000_000, 1000);
        DexTwapPriceSource src = new DexTwapPriceSource(ITwapOracle(address(o)), tok, 6);
        vm.expectRevert(abi.encodeWithSelector(DexTwapPriceSource.WrongToken.selector, usdc));
        src.priceOf(usdc);
    }

    function test_construct_tokenNotInPair_reverts() public {
        MockTwapOracle o = new MockTwapOracle(tok, usdc, 1_000_000, 1000);
        vm.expectRevert(DexTwapPriceSource.TokenNotInPair.selector);
        new DexTwapPriceSource(ITwapOracle(address(o)), makeAddr("OTHER"), 6);
    }
}
