// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";

/// @notice Tests for the proof-of-ownership fee gate (the revenue model).
contract RegistrationTest is Base {
    WealthVote.Support constant FOR = WealthVote.Support.For;

    address feeSink = makeAddr("feeSink");
    uint256 constant FEE = 0.01 ether;
    uint256 constant PERIOD = 1 days;

    // gov's owner is this test contract (deployer in Base.setUp).

    function _enableNativeGate() internal {
        gov.setRegistration(true, address(0), FEE, PERIOD, feeSink);
    }

    // --- gate off by default: no regressions to the base flow -------------

    function test_gateOffByDefault_voteWorksWithoutRegistration() public {
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR); // no register() needed
        assertEq(gov.effectiveWeight(id, alice), 1000e18);
        assertTrue(gov.isRegistered(alice)); // "registered" == true when gate disabled
    }

    function test_register_revertsWhenGateDisabled() public {
        vm.deal(alice, FEE);
        vm.prank(alice);
        vm.expectRevert(WealthVote.RegistrationDisabled.selector);
        gov.register{value: FEE}();
    }

    // --- unregistered vote reverts; register -> vote works ----------------

    function test_unregisteredVoteReverts() public {
        _enableNativeGate();
        _giveGld(alice, 100);
        uint256 id = _propose(0);
        vm.warp(T0 + 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotRegistered.selector, alice));
        gov.castVote(id, FOR);
    }

    function test_registerThenVoteWorks() public {
        _enableNativeGate();
        _giveGld(alice, 100);
        uint256 id = _propose(0);

        vm.deal(alice, FEE);
        vm.prank(alice);
        gov.register{value: FEE}();
        assertEq(gov.registeredUntil(alice), T0 + PERIOD);
        assertTrue(gov.isRegistered(alice));

        vm.warp(T0 + 1);
        vm.prank(alice);
        gov.castVote(id, FOR);
        assertEq(gov.effectiveWeight(id, alice), 1000e18);
    }

    // --- expired registration reverts -------------------------------------

    function test_expiredRegistrationReverts() public {
        _enableNativeGate();
        _giveGld(alice, 100);
        uint256 id = _propose(0);

        vm.deal(alice, FEE);
        vm.prank(alice);
        gov.register{value: FEE}(); // active until T0 + PERIOD

        // Warp past expiry but still inside the voting window (WINDOW = 7 days).
        vm.warp(T0 + PERIOD + 1);
        assertFalse(gov.isRegistered(alice));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.NotRegistered.selector, alice));
        gov.castVote(id, FOR);
    }

    // --- renew extends -----------------------------------------------------

    function test_renewExtendsExpiry() public {
        _enableNativeGate();
        vm.deal(alice, 3 * FEE);

        vm.prank(alice);
        gov.register{value: FEE}();
        assertEq(gov.registeredUntil(alice), T0 + PERIOD);

        // Renew while still active: extends from the current expiry by a full period.
        vm.warp(T0 + 100);
        vm.prank(alice);
        gov.register{value: FEE}();
        assertEq(gov.registeredUntil(alice), T0 + 2 * PERIOD);

        // Renew after lapse: starts from now.
        vm.warp(T0 + 10 * PERIOD);
        vm.prank(alice);
        gov.register{value: FEE}();
        assertEq(gov.registeredUntil(alice), T0 + 10 * PERIOD + PERIOD);
    }

    // --- fee forwarded exactly (native + ERC20) ---------------------------

    function test_nativeFeeForwardedExactly() public {
        _enableNativeGate();
        vm.deal(alice, FEE);
        assertEq(feeSink.balance, 0);

        vm.prank(alice);
        gov.register{value: FEE}();

        assertEq(feeSink.balance, FEE); // forwarded exactly
        assertEq(address(gov).balance, 0); // contract holds nothing
        assertEq(alice.balance, 0);
    }

    function test_erc20FeeForwardedExactly() public {
        MockERC20 pay = new MockERC20("Pay", "PAY", 18);
        uint256 fee = 0.5 ether;
        gov.setRegistration(true, address(pay), fee, PERIOD, feeSink);

        pay.mint(alice, fee);
        vm.startPrank(alice);
        pay.approve(address(gov), fee);
        gov.register();
        vm.stopPrank();

        assertEq(pay.balanceOf(feeSink), fee);
        assertEq(pay.balanceOf(address(gov)), 0);
        assertEq(pay.balanceOf(alice), 0);
        assertEq(gov.registeredUntil(alice), T0 + PERIOD);
    }

    function test_erc20Gate_rejectsEthValue() public {
        MockERC20 pay = new MockERC20("Pay", "PAY", 18);
        gov.setRegistration(true, address(pay), 0.5 ether, PERIOD, feeSink);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.IncorrectFee.selector, uint256(1 ether), uint256(0)));
        gov.register{value: 1 ether}();
    }

    function test_nativeGate_wrongValueReverts() public {
        _enableNativeGate();
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(WealthVote.IncorrectFee.selector, uint256(FEE - 1), FEE));
        gov.register{value: FEE - 1}();
    }

    // --- fee cap + config bounds enforced ---------------------------------

    function test_feeCapEnforced() public {
        uint256 tooHigh = gov.MAX_REGISTRATION_FEE() + 1;
        vm.expectRevert(abi.encodeWithSelector(WealthVote.FeeTooHigh.selector, tooHigh));
        gov.setRegistration(true, address(0), tooHigh, PERIOD, feeSink);
    }

    function test_periodBoundsEnforced() public {
        vm.expectRevert(abi.encodeWithSelector(WealthVote.InvalidPeriod.selector, uint256(0)));
        gov.setRegistration(true, address(0), FEE, 0, feeSink);

        uint256 tooLong = gov.MAX_REGISTRATION_PERIOD() + 1;
        vm.expectRevert(abi.encodeWithSelector(WealthVote.InvalidPeriod.selector, tooLong));
        gov.setRegistration(true, address(0), FEE, tooLong, feeSink);
    }

    function test_zeroRecipientRejectedWhenEnabled() public {
        vm.expectRevert(WealthVote.ZeroRecipient.selector);
        gov.setRegistration(true, address(0), FEE, PERIOD, address(0));
    }

    function test_setRegistration_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(); // Ownable: caller is not the owner
        gov.setRegistration(true, address(0), FEE, PERIOD, feeSink);
    }
}
