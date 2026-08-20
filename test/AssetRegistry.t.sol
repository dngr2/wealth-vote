// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockAggregator} from "../src/mocks/MockAggregator.sol";
import {IAggregatorV3} from "../src/interfaces/IAggregatorV3.sol";

contract AssetRegistryTest is Base {
    function test_valueOf_sumsMultipleAssetsAndNative() public {
        vm.deal(alice, 1 ether); // $2000
        _giveGld(alice, 100); // 100 * $10 = $1000
        _giveUsdc(alice, 5000); // 5000 * $1 = $5000

        assertEq(registry.valueOf(alice), 8000e18);
    }

    function test_valueOf_respectsTokenDecimals() public {
        _giveUsdc(bob, 1234); // 6-dec token, $1 => $1234
        assertEq(registry.valueOf(bob), 1234e18);

        _giveGld(bob, 1); // 18-dec token, $10
        assertEq(registry.valueOf(bob), 1244e18);
    }

    function test_valueOf_nativeOnly() public {
        vm.deal(carol, 3 ether);
        assertEq(registry.valueOf(carol), 6000e18);
    }

    function test_valueOf_unregisteredTokenContributesZero() public {
        MockERC20 rogue = new MockERC20("Rogue", "RGE", 18);
        rogue.mint(alice, 1_000_000e18);
        // No registration => no contribution.
        assertEq(registry.valueOf(alice), 0);
    }

    function test_valueOf_emptyWalletIsZero() public view {
        assertEq(registry.valueOf(alice), 0);
    }

    function test_valueOf_revertsOnStalePriceForHeldAsset() public {
        _giveGld(alice, 100);
        // Push time past the staleness window; GLD feed still stamped at T0.
        vm.warp(T0 + MAX_STALE + 1);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.StalePrice.selector, address(gld), T0));
        registry.valueOf(alice);
    }

    function test_valueOf_staleFeedIgnoredWhenAssetNotHeld() public {
        // Alice holds only USDC; GLD feed goes stale but she holds no GLD.
        _giveUsdc(alice, 10);
        vm.warp(T0 + MAX_STALE + 1);
        usdcFeed.setAnswer(1e8, block.timestamp); // keep USDC fresh
        assertEq(registry.valueOf(alice), 10e18);
    }

    function test_valueOf_revertsOnNonPositivePrice() public {
        _giveGld(alice, 1);
        gldFeed.setAnswer(0, T0);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.InvalidPrice.selector, address(gld), int256(0)));
        registry.valueOf(alice);

        gldFeed.setAnswer(-5, T0);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.InvalidPrice.selector, address(gld), int256(-5)));
        registry.valueOf(alice);
    }

    function test_register_onlyOwner() public {
        MockAggregator f = new MockAggregator(8, 1e8, T0);
        MockERC20 t = new MockERC20("T", "T", 18);
        vm.expectRevert();
        registry.registerAsset(address(t), f, 18);
    }

    function test_register_rejectsDuplicate() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.AssetAlreadyRegistered.selector, address(gld)));
        registry.registerAsset(address(gld), gldFeed, 18);
    }

    function test_register_rejectsZeroOracle() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        vm.prank(owner);
        vm.expectRevert(AssetRegistry.ZeroOracle.selector);
        registry.registerAsset(address(t), IAggregatorV3(address(0)), 18);
    }

    function test_register_nativeMustBe18Decimals() public {
        MockAggregator f = new MockAggregator(8, 1e8, T0);
        AssetRegistry fresh = new AssetRegistry(owner, MAX_STALE);
        vm.prank(owner);
        vm.expectRevert(AssetRegistry.InvalidDecimals.selector);
        fresh.registerAsset(NATIVE, f, 6);
    }

    function test_removeAsset_dropsContribution() public {
        _giveGld(alice, 100); // $1000
        assertEq(registry.valueOf(alice), 1000e18);

        vm.prank(owner);
        registry.removeAsset(address(gld));

        assertEq(registry.valueOf(alice), 0);
        assertFalse(registry.isRegistered(address(gld)));
        assertEq(registry.assetCount(), 2);
    }

    function test_removeAsset_revertsIfNotRegistered() public {
        MockERC20 t = new MockERC20("T", "T", 18);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.AssetNotRegistered.selector, address(t)));
        registry.removeAsset(address(t));
    }

    function test_setMaxStale_bounds() public {
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.InvalidMaxStale.selector, uint256(1)));
        registry.setMaxStale(1);
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.InvalidMaxStale.selector, uint256(8 days)));
        registry.setMaxStale(8 days);
        registry.setMaxStale(2 hours);
        assertEq(registry.maxStale(), 2 hours);
        vm.stopPrank();
    }

    function test_assetList_reflectsRegistrations() public view {
        assertEq(registry.assetCount(), 3);
        address[] memory all = registry.allAssets();
        assertEq(all.length, 3);
    }
}
