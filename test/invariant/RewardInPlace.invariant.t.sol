// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.31;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Web3Campaigns} from "../../src/Web3Campaigns.sol";
import {CampaignStorage} from "../../src/CampaignStorage.sol";
import {NFTSettlementModule} from "../../src/NFTSettlementModule.sol";
import {OnChainRewardModule} from "../../src/OnChainRewardModule.sol";
import {CallbackToken} from "../utils/CallbackToken.sol";
import {RewardInPlaceHandler} from "./RewardInPlaceHandler.sol";

/// @notice Invariant suite for the reward-in-place rule: an Open campaign always has a reward, and
/// every campaign's escrow is held in the token that campaign pays out. See RewardInPlaceHandler for
/// the hosts, tokens and actions it runs over.
contract RewardInPlaceInvariant is StdInvariant, Test {
    Web3Campaigns public campaigns;
    RewardInPlaceHandler public handler;

    function setUp() public {
        vm.warp(1_000_000);

        campaigns = new Web3Campaigns();
        OnChainRewardModule rewardModule = new OnChainRewardModule(address(campaigns));
        NFTSettlementModule nftModule = new NFTSettlementModule(address(campaigns));
        campaigns.setOnChainRewardModule(address(rewardModule));
        campaigns.setNFTSettlementModule(address(nftModule));

        handler = new RewardInPlaceHandler(campaigns, rewardModule, nftModule);
        for (uint256 i; i < 3; ++i) {
            campaigns.grantHostRole(handler.hosts(i));
            handler.create(i); // one Draft per host to start from
        }

        bytes4[] memory selectors = new bytes4[](11);
        selectors[0] = RewardInPlaceHandler.create.selector;
        selectors[1] = RewardInPlaceHandler.configure.selector;
        selectors[2] = RewardInPlaceHandler.fund.selector;
        selectors[3] = RewardInPlaceHandler.setTiers.selector;
        selectors[4] = RewardInPlaceHandler.depositNFTs.selector;
        selectors[5] = RewardInPlaceHandler.setOffChainReward.selector;
        selectors[6] = RewardInPlaceHandler.open.selector;
        selectors[7] = RewardInPlaceHandler.end.selector;
        selectors[8] = RewardInPlaceHandler.settleAndClaim.selector;
        selectors[9] = RewardInPlaceHandler.closeAndSweep.selector;
        selectors[10] = RewardInPlaceHandler.cancel.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice An Open campaign holds a reward: nothing can leave before it has Ended.
    function invariant_openCampaignsHoldAReward() public view {
        uint256 n = handler.campaignCount();
        for (uint256 i; i < n; ++i) {
            uint256 id = handler.ids(i);
            if (campaigns.getCampaign(id).status == CampaignStorage.CampaignStatus.Open) {
                assertTrue(handler.holdsReward(id), "an Open campaign has no reward");
            }
        }
    }

    /// @notice openCampaign decides by the reward alone: it never accepts a Draft without one, never
    /// refuses a Draft that has one, and names the reason.
    function invariant_openingFollowsTheReward() public view {
        assertEq(handler.ghost_openedWithoutReward(), 0, "opened without a reward");
        assertEq(handler.ghost_refusedDespiteReward(), 0, "refused although a reward is in place");
        assertEq(handler.ghost_refusedWithAnotherError(), 0, "refused with an unexpected error");
    }

    /// @notice Per token, the contract holds exactly what the campaigns paying in that token still owe
    /// (escrowed - distributed, nothing once swept or cancelled). Exact, not just "at least": these
    /// tokens take no fee and nobody sends any directly.
    function invariant_everyTokenCoversItsCampaigns() public view {
        uint256 n = handler.campaignCount();
        for (uint256 t; t < 2; ++t) {
            CallbackToken token = handler.tokens(t);
            uint256 owed;
            for (uint256 i; i < n; ++i) {
                (address reward, uint256 escrowed, uint256 distributed,,, bool swept) =
                    campaigns.getERC20Settlement(handler.ids(i));
                if (reward == address(token) && !swept) owed += escrowed - distributed;
            }
            assertEq(token.balanceOf(address(campaigns)), owed, "token balance differs from what its campaigns owe");
        }
    }

    /// @notice One fixed walk through the handler, so the suite can't pass by never getting anywhere.
    /// ids: 1 and 2 belong to the two wallets, 3 to the handler itself.
    function test_NonVacuous_HandlerReachesEveryOutcome() public {
        handler.open(0);
        assertEq(handler.ghost_refusedForNoReward(), 1, "an unfunded Draft should have been refused");

        for (uint256 i; i < 3; ++i) {
            handler.configure(i, 0);
            handler.configure(i, i); // still unfunded: any token goes
        }
        assertEq(handler.ghost_configured(), 6);

        handler.fund(0, 100 ether, 0);
        handler.fund(1, 200 ether, 0);
        handler.fund(2, 300 ether, 2 + 4); // the handler pays: mid-payment it configures the other token
        assertEq(handler.ghost_callbacks(), 1, "the paying contract should have been called back");
        assertEq(handler.ghost_configureRefused(), 1, "the mid-payment configure should have been refused");

        handler.configure(0, 1); // funded: another token is refused, the same one is not
        assertEq(handler.ghost_configureRefused(), 2);
        handler.configure(0, 0);
        assertEq(handler.ghost_configured(), 7);
        invariant_everyTokenCoversItsCampaigns();

        for (uint256 i; i < 3; ++i) {
            handler.open(i);
        }
        assertEq(handler.ghost_opened(), 3);
        invariant_openCampaignsHoldAReward();

        handler.cancel(2, 0);
        assertEq(handler.ghost_cancelled(), 1);
        handler.settleAndClaim(0, 1 ether);
        handler.settleAndClaim(1, 1 ether);
        assertEq(handler.ghost_claimed(), 2);
        handler.closeAndSweep(0);
        assertEq(handler.ghost_swept(), 1);

        invariant_everyTokenCoversItsCampaigns();
        invariant_openingFollowsTheReward();
    }
}
