// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockAggregator} from "../src/mocks/MockAggregator.sol";

/// @notice Shared fixture: a registry priced in ETH + an 18-dec token + a 6-dec token, and a
///         governor over it. All timestamps are absolute offsets from {T0}.
abstract contract Base is Test {
    // Absolute time anchor. Every warp in the suite is vm.warp(T0 + n).
    uint256 internal constant T0 = 1_000_000;
    uint256 internal constant MAX_STALE = 1 hours;
    uint256 internal constant WINDOW = 7 days;

    address internal constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    AssetRegistry internal registry;
    WealthVote internal gov;

    MockERC20 internal gld; // 18 decimals
    MockERC20 internal usdc; // 6 decimals

    MockAggregator internal ethFeed; // 8 dec, $2000
    MockAggregator internal gldFeed; // 8 dec, $10
    MockAggregator internal usdcFeed; // 8 dec, $1

    function setUp() public virtual {
        vm.warp(T0);

        gld = new MockERC20("Gold", "GLD", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);

        ethFeed = new MockAggregator(8, 2000e8, T0);
        gldFeed = new MockAggregator(8, 10e8, T0);
        usdcFeed = new MockAggregator(8, 1e8, T0);

        vm.startPrank(owner);
        registry = new AssetRegistry(owner, MAX_STALE);
        registry.registerAsset(NATIVE, ethFeed, 18);
        registry.registerAsset(address(gld), gldFeed, 18);
        registry.registerAsset(address(usdc), usdcFeed, 6);
        vm.stopPrank();

        gov = new WealthVote(registry);
    }

    // --- helpers ---------------------------------------------------------

    function _giveGld(address to, uint256 whole) internal {
        gld.mint(to, whole * 1e18);
    }

    function _giveUsdc(address to, uint256 whole) internal {
        usdc.mint(to, whole * 1e6);
    }

    function _propose(uint256 quorum) internal returns (uint256) {
        return gov.propose(keccak256("desc"), uint64(T0), uint64(T0 + WINDOW), quorum);
    }
}
