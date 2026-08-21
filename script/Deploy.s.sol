// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {AssetRegistry} from "../src/AssetRegistry.sol";
import {WealthVote} from "../src/WealthVote.sol";
import {AttestationValuer} from "../src/AttestationValuer.sol";
import {VoteTallier} from "../src/VoteTallier.sol";

/// @title Deploy
/// @notice Deploys the wealth-vote core stack: {AssetRegistry}, {WealthVote}, and the two optional
///         satellites {AttestationValuer} (off-chain attested valuation) and {VoteTallier}
///         (cross-chain tally aggregation). Constructor args mirror the contracts exactly:
///           - AssetRegistry(initialOwner, initialMaxStale)
///           - WealthVote(registry)               // deployer (the broadcaster) becomes owner
///           - AttestationValuer(initialOwner)
///           - VoteTallier(initialOwner)
/// @dev Config comes from env vars (see DEPLOY.md). All params have safe defaults except the
///      deployer key. Nothing here registers assets, wires a messenger, or turns on the fee gate —
///      those are owner actions performed after deploy (see DEPLOY.md "post-deploy steps").
contract Deploy is Script {
    function run()
        external
        returns (AssetRegistry registry, WealthVote vote, AttestationValuer valuer, VoteTallier tallier)
    {
        // Deployer key (required). The broadcaster becomes WealthVote's owner.
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        // Owner for the contracts that take an explicit initialOwner. Defaults to the deployer.
        address owner = vm.envOr("OWNER", deployer);

        // Initial oracle-staleness window for AssetRegistry. Must be within
        // [MIN_MAX_STALE = 1 minutes, MAX_MAX_STALE = 7 days]. Default: 1 hour.
        uint256 maxStale = vm.envOr("MAX_STALE", uint256(1 hours));

        // Whether to also deploy the optional satellites. Default: true.
        bool deployValuer = vm.envOr("DEPLOY_VALUER", true);
        bool deployTallier = vm.envOr("DEPLOY_TALLIER", true);

        console2.log("Deployer:", deployer);
        console2.log("Owner:", owner);
        console2.log("MaxStale:", maxStale);

        vm.startBroadcast(deployerKey);

        // Core: registry first, then the vote reads valueOf from it.
        registry = new AssetRegistry(owner, maxStale);
        vote = new WealthVote(registry); // owner == deployer (msg.sender in constructor)

        // Optional satellites.
        if (deployValuer) {
            valuer = new AttestationValuer(owner);
        }
        if (deployTallier) {
            tallier = new VoteTallier(owner);
        }

        vm.stopBroadcast();

        console2.log("AssetRegistry:", address(registry));
        console2.log("WealthVote:", address(vote));
        console2.log("AttestationValuer:", address(valuer));
        console2.log("VoteTallier:", address(tallier));
    }
}
