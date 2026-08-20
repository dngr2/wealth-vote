// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockTwapPriceSource} from "../src/mocks/MockTwapPriceSource.sol";
import {IPriceSource} from "../src/interfaces/IPriceSource.sol";

/// @notice Tests for the on-chain DEX-TWAP price source path in AssetRegistry.
contract PriceSourceTest is Base {
    MockERC20 dex; // 18-dec token priced via an IPriceSource
    MockTwapPriceSource twap;

    function setUp() public override {
        super.setUp();
        dex = new MockERC20("Dex", "DEX", 18);
        twap = new MockTwapPriceSource(3e18, T0); // $3, fresh at T0
        vm.prank(owner);
        registry.registerAssetWithPriceSource(address(dex), twap, 18);
    }

    function test_priceSourceContributesToValueOf() public {
        dex.mint(alice, 100e18); // 100 * $3 = $300
        assertEq(registry.valueOf(alice), 300e18);
    }

    function test_priceSourceMixesWithFeedPricedAssets() public {
        dex.mint(alice, 10e18); // $30 via TWAP
        _giveGld(alice, 100); // $1000 via Chainlink feed
        assertEq(registry.valueOf(alice), 1030e18);
    }

    function test_priceSource_sixDecimalToken() public {
        MockERC20 dex6 = new MockERC20("Dex6", "DEX6", 6);
        MockTwapPriceSource twap6 = new MockTwapPriceSource(2e18, T0); // $2
        vm.prank(owner);
        registry.registerAssetWithPriceSource(address(dex6), twap6, 6);

        dex6.mint(bob, 1500e6); // 1500 * $2 = $3000
        assertEq(registry.valueOf(bob), 3000e18);
    }

    function test_priceSource_priceMovement() public {
        dex.mint(alice, 100e18);
        assertEq(registry.valueOf(alice), 300e18);

        twap.setPrice(5e18, T0); // $5
        assertEq(registry.valueOf(alice), 500e18);
    }

    function test_staleTwapRevertsForHeldAsset() public {
        dex.mint(alice, 100e18);
        // Push time past the staleness window while the TWAP stays stamped at T0.
        vm.warp(T0 + MAX_STALE + 1);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.StalePrice.selector, address(dex), T0));
        registry.valueOf(alice);
    }

    function test_staleTwapIgnoredWhenAssetNotHeld() public {
        // Alice holds only GLD; the TWAP goes stale but she holds no DEX token.
        _giveGld(alice, 1);
        vm.warp(T0 + MAX_STALE + 1);
        gldFeed.setAnswer(10e8, block.timestamp); // keep GLD fresh
        assertEq(registry.valueOf(alice), 10e18);
    }

    function test_zeroPriceTwapRevertsForHeldAsset() public {
        dex.mint(alice, 100e18);
        twap.setPrice(0, block.timestamp);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.InvalidPrice.selector, address(dex), int256(0)));
        registry.valueOf(alice);
    }

    function test_registerPriceSource_rejectsZero() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        vm.prank(owner);
        vm.expectRevert(AssetRegistry.ZeroPriceSource.selector);
        registry.registerAssetWithPriceSource(address(t), IPriceSource(address(0)), 18);
    }

    function test_registerPriceSource_rejectsDuplicate() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.AssetAlreadyRegistered.selector, address(dex)));
        registry.registerAssetWithPriceSource(address(dex), twap, 18);
    }

    function test_registerPriceSource_onlyOwner() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        MockTwapPriceSource s = new MockTwapPriceSource(1e18, T0);
        vm.expectRevert();
        registry.registerAssetWithPriceSource(address(t), s, 18);
    }

    function test_removePriceSourcedAsset_dropsContribution() public {
        dex.mint(alice, 100e18);
        assertEq(registry.valueOf(alice), 300e18);
        vm.prank(owner);
        registry.removeAsset(address(dex));
        assertEq(registry.valueOf(alice), 0);
    }
}
