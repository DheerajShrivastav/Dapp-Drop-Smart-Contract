// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test, console} from "forge-std/Test.sol";
import {Web3Campaigns} from "../src/Web3Campaigns.sol";
import {CampaignStorage} from "../src/CampaignStorage.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC721ConsecutiveMock} from "@openzeppelin/contracts/mocks/token/ERC721ConsecutiveMock.sol";
import {RewardHelper} from "./utils/RewardHelper.sol";

contract CampaignLifecycleTest is Test, RewardHelper {
    Web3Campaigns public campaigns;

    address public deployer;
    address public host1;
    address public nonHost;
    address public participant1;
    address public participant2;

    ERC20Mock public mockERC20;
    ERC721ConsecutiveMock public mockERC721;

    bytes32 public constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 public constant HOST_ROLE = keccak256("HOST_ROLE");

    // --- EIP-712 signing helpers (mirrors CampaignStorage's TASK_ATTESTATION_TYPEHASH) ---
    bytes32 constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 constant TASK_ATTESTATION_TYPEHASH = keccak256(
        "TaskAttestation(uint256 campaignId,address participant,uint256 taskIndex,bool completed,uint256 version,uint256 deadline)"
    );

    function _domainSeparator(address verifyingContract) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                EIP712_DOMAIN_TYPEHASH,
                keccak256(bytes("Web3Campaigns")),
                keccak256(bytes("1")),
                block.chainid,
                verifyingContract
            )
        );
    }

    function _signAttestation(
        uint256 signerPk,
        address verifyingContract,
        uint256 campaignId,
        address participant,
        uint256 taskIndex,
        bool completed,
        uint256 version,
        uint256 deadline
    ) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(TASK_ATTESTATION_TYPEHASH, campaignId, participant, taskIndex, completed, version, deadline)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", _domainSeparator(verifyingContract), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);
        return abi.encodePacked(r, s, v);
    }

    // Realistic time offsets
    uint256 constant START_OFFSET = 1 days;
    uint256 constant CAMPAIGN_DURATION = 7 days;

    function setUp() public {
        // Warp to a realistic timestamp so rate limiting doesn't block tests
        vm.warp(1_000_000);

        deployer = vm.addr(1);
        host1 = vm.addr(2);
        nonHost = vm.addr(3);
        participant1 = vm.addr(4);
        participant2 = vm.addr(5);

        vm.startPrank(deployer);
        campaigns = new Web3Campaigns();
        vm.stopPrank();

        mockERC20 = new ERC20Mock();

        address[] memory delegates = new address[](1);
        delegates[0] = host1;
        address[] memory receivers = new address[](1);
        receivers[0] = host1;
        uint96[] memory amounts = new uint96[](1);
        amounts[0] = 1000;
        mockERC721 = new ERC721ConsecutiveMock("MockNFT", "MNFT", 0, delegates, receivers, amounts);

        vm.startPrank(deployer);
        campaigns.grantHostRole(host1);
        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                           CAMPAIGN LIFECYCLE
    //////////////////////////////////////////////////////////////*/

    function test_CreateCampaign_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Test Campaign", startTime, endTime);

        Web3Campaigns.Campaign memory campaign = campaigns.getCampaign(campaignId);

        assertEq(campaign.id, campaignId);
        assertEq(campaign.name, "Test Campaign");
        assertEq(campaign.host, host1);
        assertEq(campaign.startTime, startTime);
        assertEq(campaign.endTime, endTime);
    }

    function test_CreateCampaign_RevertsIfIncorrectTime() public {
        vm.startPrank(host1);

        // Start time in the past
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignStartTimeNotYetStarted.selector);
        campaigns.createCampaign("Invalid Campaign 1", 900, 1200);

        // End time before start time
        vm.expectRevert(CampaignStorage.Web3Campaigns__InvalidCampaignDuration.selector);
        campaigns.createCampaign("Invalid Campaign 2", block.timestamp + START_OFFSET, block.timestamp + 50);
        vm.stopPrank();
    }

    function test_OpenCampaign_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Campaign to Open", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        Web3Campaigns.Campaign memory campaign = campaigns.getCampaign(campaignId);
        assertEq(uint8(campaign.status), uint8(CampaignStorage.CampaignStatus.Open));
    }

    function test_OpenCampaign_RevertsIfNotHost() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Campaign for Revert Test", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CallerIsNotHost.selector);
        campaigns.openCampaign(campaignId);
    }

    function test_OpenCampaign_RevertsIfAlreadyOpen() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Campaign for Time Revert", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        // Try to open again
        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignAlreadyStarted.selector);
        campaigns.openCampaign(campaignId);
    }

    function test_EndCampaign_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Campaign to End", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        vm.warp(endTime + 1);
        vm.prank(host1);
        campaigns.endCampaign(campaignId);

        Web3Campaigns.Campaign memory campaign = campaigns.getCampaign(campaignId);
        assertEq(uint8(campaign.status), uint8(CampaignStorage.CampaignStatus.Ended));
    }

    function test_EndCampaign_RevertsIfTimeNotEnded() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Campaign for Revert End", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        // Try to end before end time
        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotYetEnded.selector);
        campaigns.endCampaign(campaignId);
    }

    /// @dev The core of the permissionless-lifecycle change: a non-host (the platform keeper, or
    /// anyone) can end a campaign once its scheduled endTime has passed. This is what lets a
    /// campaign end on schedule even if the host has gone offline -- the abandoned-host lockup fix.
    function test_EndCampaign_PermissionlessAfterEndTime() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Abandoned host campaign", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        // Host never returns. A stranger (keeper) ends it once endTime has passed.
        vm.warp(endTime + 1);
        vm.prank(nonHost);
        campaigns.endCampaign(campaignId);

        assertEq(uint8(campaigns.getCampaign(campaignId).status), uint8(CampaignStorage.CampaignStatus.Ended));
    }

    /// @dev The endTime gate still binds a non-host caller -- permissionless does not mean "end
    /// early". No one, host or not, can cut a campaign short.
    function test_EndCampaign_NonHostStillCannotEndEarly() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotYetEnded.selector);
        campaigns.endCampaign(campaignId);
    }

    function test_EndCampaign_RevertsOnNonexistentCampaign() public {
        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotFound.selector);
        campaigns.endCampaign(999);
    }

    function test_EndCampaign_RevertsIfNotOpen() public {
        // A freshly-created (Draft) campaign is not Open yet.
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);

        vm.warp(startTime + CAMPAIGN_DURATION + 1); // past endTime, but still Draft
        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotOpen.selector);
        campaigns.endCampaign(campaignId);
    }

    /// @dev openCampaign stays host-only -- a non-host cannot force a campaign live (guards against
    /// a half-configured campaign being opened out from under the host).
    function test_OpenCampaign_StillHostOnly() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);

        vm.warp(startTime + 1);
        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CallerIsNotHost.selector);
        campaigns.openCampaign(campaignId);
    }

    /// @dev closeCampaign stays host-only -- prevents a griefer freezing the Merkle root the instant
    /// a campaign ends.
    function test_CloseCampaign_StillHostOnly() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, endTime);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);
        vm.warp(endTime + 1);
        vm.prank(nonHost);
        campaigns.endCampaign(campaignId); // permissionless end is fine

        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CallerIsNotHost.selector);
        campaigns.closeCampaign(campaignId);
    }

    function test_GrantHostRole_Success() public {
        address newHost = makeAddr("newHost");
        vm.prank(deployer);
        campaigns.grantHostRole(newHost);
        assertTrue(campaigns.hasRole(HOST_ROLE, newHost));
    }

    /*//////////////////////////////////////////////////////////////
                            BATCH OPERATIONS
    //////////////////////////////////////////////////////////////*/

    function test_BatchAddTasks_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Batch Task Campaign", startTime, endTime);

        CampaignStorage.TaskType[] memory taskTypes = new CampaignStorage.TaskType[](3);
        taskTypes[0] = CampaignStorage.TaskType.SOCIAL_FOLLOW;
        taskTypes[1] = CampaignStorage.TaskType.SOCIAL_LIKE;
        taskTypes[2] = CampaignStorage.TaskType.DISCORD_JOIN;

        string[] memory descriptions = new string[](3);
        descriptions[0] = "Follow us on Twitter";
        descriptions[1] = "Like our post";
        descriptions[2] = "Join our Discord";

        bytes[] memory verificationData = new bytes[](3);
        verificationData[0] = "";
        verificationData[1] = "";
        verificationData[2] = "";

        bool[] memory isOptional = new bool[](3);
        isOptional[0] = false;
        isOptional[1] = false;
        isOptional[2] = true;

        vm.prank(host1);
        campaigns.batchAddTasks(campaignId, taskTypes, descriptions, verificationData, isOptional);

        Web3Campaigns.Campaign memory campaign = campaigns.getCampaign(campaignId);
        assertEq(campaign.tasks.length, 3);
    }

    function test_BatchVerifyTaskCompletionWithSignatures_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("Batch Verify Campaign", startTime, endTime);

        // Add a social task
        vm.prank(host1);
        campaigns.addTaskToCampaign(campaignId, CampaignStorage.TaskType.SOCIAL_FOLLOW, "Follow us", "", false);

        vm.warp(startTime + 1);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        // Batch verify for two participants, signed by the deployer (holds SIGNER_ROLE, pk=1)
        address[] memory participants = new address[](2);
        participants[0] = participant1;
        participants[1] = participant2;

        uint256[] memory taskIndices = new uint256[](2);
        taskIndices[0] = 0;
        taskIndices[1] = 0;

        bool[] memory completedFlags = new bool[](2);
        completedFlags[0] = true;
        completedFlags[1] = true;

        uint256 deadline = block.timestamp + 1 hours;
        uint256[] memory deadlines = new uint256[](2);
        deadlines[0] = deadline;
        deadlines[1] = deadline;

        bytes[] memory signatures = new bytes[](2);
        signatures[0] = _signAttestation(1, address(campaigns), campaignId, participant1, 0, true, 1, deadline);
        signatures[1] = _signAttestation(1, address(campaigns), campaignId, participant2, 0, true, 1, deadline);

        campaigns.batchVerifyTaskCompletionWithSignatures(
            campaignId, participants, taskIndices, completedFlags, deadlines, signatures
        );

        assertTrue(campaigns.hasCompletedTask(campaignId, participant1, 0));
        assertTrue(campaigns.hasCompletedTask(campaignId, participant2, 0));
    }

    /*//////////////////////////////////////////////////////////////
                        MAX PARTICIPANTS LIMIT
    //////////////////////////////////////////////////////////////*/

    /// @dev Create -> SOCIAL_FOLLOW task -> open. Returns the campaign id.
    function _openCampaignWithTask() internal returns (uint256 campaignId) {
        uint256 startTime = block.timestamp + START_OFFSET;
        uint256 endTime = startTime + CAMPAIGN_DURATION;

        vm.prank(host1);
        campaignId = campaigns.createCampaign("C", startTime, endTime);
        vm.prank(host1);
        campaigns.addTaskToCampaign(campaignId, CampaignStorage.TaskType.SOCIAL_FOLLOW, "Follow us", "", false);
        vm.prank(host1);
        _addReward(campaigns, campaignId);
    }

    function test_SetMaxParticipants_Success() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);

        vm.prank(host1);
        campaigns.setMaxParticipants(campaignId, 5);

        assertEq(campaigns.getMaxParticipants(campaignId), 5);
    }

    function test_SetMaxParticipants_ZeroMeansUnlimitedAndIsTheDefault() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);

        // Never called -> defaults to 0 (unlimited).
        assertEq(campaigns.getMaxParticipants(campaignId), 0);

        vm.startPrank(host1);
        campaigns.setMaxParticipants(campaignId, 5);
        campaigns.setMaxParticipants(campaignId, 0); // clears it back to unlimited
        vm.stopPrank();

        assertEq(campaigns.getMaxParticipants(campaignId), 0);
    }

    function test_SetMaxParticipants_RevertsIfNotHost() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);

        vm.prank(nonHost);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CallerIsNotHost.selector);
        campaigns.setMaxParticipants(campaignId, 5);
    }

    function test_SetMaxParticipants_RevertsIfNotDraft() public {
        uint256 campaignId = _openCampaignWithTask();
        uint256 startTime = campaigns.getCampaign(campaignId).startTime;
        vm.warp(startTime + 1);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignAlreadyStarted.selector);
        campaigns.setMaxParticipants(campaignId, 5);
    }

    function test_SetMaxParticipants_RevertsIfAboveGlobalCeiling() public {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        uint256 campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);
        uint256 tooHigh = campaigns.MAX_PARTICIPANTS_LIMIT() + 1;

        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__InvalidParticipantLimit.selector);
        campaigns.setMaxParticipants(campaignId, tooHigh);
    }

    function _openCampaignWithHoldTask() internal returns (uint256 campaignId) {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host1);
        campaignId = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);
        vm.prank(host1);
        campaigns.addTaskToCampaign(
            campaignId, CampaignStorage.TaskType.ONCHAIN_HOLD_ERC20, "Hold", abi.encode(address(mockERC20), 1), false
        );
        vm.prank(host1);
        _addReward(campaigns, campaignId);
        mockERC20.mint(participant1, 1);
        mockERC20.mint(participant2, 1);
    }

    function test_CompleteTask_RevertsOncePerCampaignParticipantLimitReached() public {
        uint256 campaignId = _openCampaignWithHoldTask();
        vm.prank(host1);
        campaigns.setMaxParticipants(campaignId, 1);

        uint256 startTime = campaigns.getCampaign(campaignId).startTime;
        vm.warp(startTime + 1);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        vm.prank(participant1);
        campaigns.completeTask(campaignId, 0);
        assertEq(campaigns.getCampaign(campaignId).totalParticipants, 1);

        vm.prank(participant2);
        vm.expectRevert(CampaignStorage.Web3Campaigns__ParticipantLimitReached.selector);
        campaigns.completeTask(campaignId, 0);
    }

    /// @dev The cap blocks NEW participants only -- a wallet already counted can complete further
    /// tasks in the same campaign without being blocked by its own earlier participation.
    function test_CompleteTask_CapDoesNotBlockAnAlreadyCountedParticipant() public {
        uint256 campaignId = _openCampaignWithHoldTask();
        vm.prank(host1);
        campaigns.addTaskToCampaign(
            campaignId,
            CampaignStorage.TaskType.ONCHAIN_HOLD_ERC20,
            "Hold more",
            abi.encode(address(mockERC20), 1),
            false
        );
        vm.prank(host1);
        campaigns.setMaxParticipants(campaignId, 1);

        uint256 startTime = campaigns.getCampaign(campaignId).startTime;
        vm.warp(startTime + 1);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        vm.prank(participant1);
        campaigns.completeTask(campaignId, 0);
        vm.warp(block.timestamp + 31 seconds); // completeTask's own 30s per-participant anti-spam cooldown
        vm.prank(participant1);
        campaigns.completeTask(campaignId, 1); // second task, same (already-counted) participant

        assertEq(campaigns.getCampaign(campaignId).totalParticipants, 1);
        assertTrue(campaigns.hasCompletedTask(campaignId, participant1, 1));
    }

    function test_VerifyTaskCompletionWithSignature_RevertsOnceParticipantLimitReached() public {
        uint256 campaignId = _openCampaignWithTask();
        vm.prank(host1);
        campaigns.setMaxParticipants(campaignId, 1);

        uint256 startTime = campaigns.getCampaign(campaignId).startTime;
        vm.warp(startTime + 1);
        vm.prank(host1);
        campaigns.openCampaign(campaignId);

        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig1 = _signAttestation(1, address(campaigns), campaignId, participant1, 0, true, 1, deadline);
        campaigns.verifyTaskCompletionWithSignature(campaignId, participant1, 0, true, deadline, sig1);
        assertEq(campaigns.getCampaign(campaignId).totalParticipants, 1);

        bytes memory sig2 = _signAttestation(1, address(campaigns), campaignId, participant2, 0, true, 1, deadline);
        vm.expectRevert(CampaignStorage.Web3Campaigns__ParticipantLimitReached.selector);
        campaigns.verifyTaskCompletionWithSignature(campaignId, participant2, 0, true, deadline, sig2);
    }

    /*//////////////////////////////////////////////////////////////
                            ETH WITHDRAWAL
    //////////////////////////////////////////////////////////////*/

    function test_WithdrawETH_Success() public {
        address treasury = vm.addr(99);
        vm.prank(deployer);
        campaigns.setTreasury(treasury);

        // Send ETH to the contract
        vm.deal(address(this), 1 ether);
        (bool sent,) = address(campaigns).call{value: 1 ether}("");
        assertTrue(sent);

        uint256 balBefore = treasury.balance;

        vm.prank(deployer);
        campaigns.withdrawETH();

        assertEq(treasury.balance - balBefore, 1 ether);
    }

    function test_WithdrawETH_RevertsIfTreasuryNotSet() public {
        vm.deal(address(this), 1 ether);
        (bool sent,) = address(campaigns).call{value: 1 ether}("");
        assertTrue(sent);

        vm.prank(deployer);
        vm.expectRevert(CampaignStorage.Web3Campaigns__TreasuryNotSet.selector);
        campaigns.withdrawETH();
    }

    function test_SetTreasury_RevertsOnZeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(CampaignStorage.Web3Campaigns__InvalidTokenAddress.selector);
        campaigns.setTreasury(address(0));
    }

    function test_SetTreasury_OnlyAdmin() public {
        vm.prank(participant1);
        vm.expectRevert();
        campaigns.setTreasury(vm.addr(99));
    }

    function test_SetTreasury_StoresAndRotates() public {
        address t1 = vm.addr(97);
        address t2 = vm.addr(98);

        vm.prank(deployer);
        campaigns.setTreasury(t1);
        assertEq(campaigns.getTreasury(), t1);

        vm.prank(deployer);
        campaigns.setTreasury(t2);
        assertEq(campaigns.getTreasury(), t2);
    }
}
