// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.31;

import {Web3Campaigns} from "../../src/Web3Campaigns.sol";

/// @notice Gives a Draft campaign the reward openCampaign asks for, in tests that are about something
/// else. An off-chain one, so it adds nothing to escrow, settlement or cancellation. It makes a single
/// external call, so the caller's vm.prank(host) covers it.
abstract contract RewardHelper {
    function _addReward(Web3Campaigns target, uint256 campaignId) internal {
        target.setOffChainReward(campaignId, "Whitelist spot", "");
    }
}
