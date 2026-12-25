// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.31;

import {Test} from "forge-std/Test.sol";
import {Web3Campaigns} from "../src/Web3Campaigns.sol";
import {CampaignStorage} from "../src/CampaignStorage.sol";
import {FeeModule} from "../src/FeeModule.sol";
import {NFTSettlementModule} from "../src/NFTSettlementModule.sol";
import {OnChainRewardModule} from "../src/OnChainRewardModule.sol";
import {FeeOnTransferMock} from "./FeeOnTransferERC20.t.sol";
import {MockERC721, MockERC1155} from "./NFTSettlement.t.sol";
import {CallbackToken, ITokensToSend} from "./utils/CallbackToken.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @notice Covers the reward-in-place rule: openCampaign needs escrowed ERC20, a deposited NFT or an
/// off-chain reward, and the ERC20 reward token is fixed from the moment it is paid in.
/// test/invariant/RewardInPlace.invariant.t.sol fuzzes the same rule over long random sequences.
contract OpenNeedsRewardTest is Test, ITokensToSend {
    Web3Campaigns public campaigns;
    OnChainRewardModule public rewardModule;
    NFTSettlementModule public nftModule;
    ERC20Mock public token;
    ERC20Mock public otherToken;
    MockERC721 public nft721;
    MockERC1155 public nft1155;

    address public deployer;
    address public host1;
    address public host2;

    uint256 constant START_OFFSET = 1 days;
    uint256 constant CAMPAIGN_DURATION = 7 days;

    // Set by the test in which this contract is the host and pays with a CallbackToken.
    uint256 internal _payingCampaign;
    bytes internal _configureError;

    function setUp() public {
        vm.warp(1_000_000);

        deployer = vm.addr(1);
        host1 = vm.addr(2);
        host2 = vm.addr(3);

        vm.startPrank(deployer);
        campaigns = new Web3Campaigns();
        rewardModule = new OnChainRewardModule(address(campaigns));
        nftModule = new NFTSettlementModule(address(campaigns));
        campaigns.setOnChainRewardModule(address(rewardModule));
        campaigns.setNFTSettlementModule(address(nftModule));
        campaigns.grantHostRole(host1);
        campaigns.grantHostRole(host2);
        vm.stopPrank();

        token = new ERC20Mock();
        otherToken = new ERC20Mock();
        token.mint(host1, 1_000 ether);
        otherToken.mint(host2, 1_000 ether);
        nft721 = new MockERC721();
        nft721.mint(host1, 1);
        nft1155 = new MockERC1155();
        nft1155.mint(host1, 1, 10);
    }

    // --- helpers ---

    function _draft(address host) internal returns (uint256 id) {
        uint256 startTime = block.timestamp + START_OFFSET;
        vm.prank(host);
        id = campaigns.createCampaign("C", startTime, startTime + CAMPAIGN_DURATION);
    }

    function _configureAndFund(address host, uint256 id, ERC20Mock reward, uint256 amount) internal {
        vm.startPrank(host);
        campaigns.configureERC20Reward(id, address(reward));
        reward.approve(address(campaigns), amount);
        campaigns.fundCampaignERC20(id, amount);
        vm.stopPrank();
    }

    function _one(uint256 v) internal pure returns (uint256[] memory a) {
        a = new uint256[](1);
        a[0] = v;
    }

    function _status(uint256 id) internal view returns (CampaignStorage.CampaignStatus) {
        return campaigns.getCampaign(id).status;
    }

    function _assertNeedsReward(uint256 id) internal {
        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignHasNoReward.selector);
        campaigns.openCampaign(id);
        assertEq(uint8(_status(id)), uint8(CampaignStorage.CampaignStatus.Draft));
    }

    function _assertOpens(uint256 id) internal {
        vm.prank(host1);
        campaigns.openCampaign(id);
        assertEq(uint8(_status(id)), uint8(CampaignStorage.CampaignStatus.Open));
    }

    /*//////////////////////////////////////////////////////////////
                          OPENING NEEDS A REWARD
    //////////////////////////////////////////////////////////////*/

    function test_OpenCampaign_NoReward_StaysDraft() public {
        _assertNeedsReward(_draft(host1));
    }

    function test_OpenCampaign_ERC20_NeedsFundingNotJustAToken() public {
        uint256 id = _draft(host1);
        vm.prank(host1);
        campaigns.configureERC20Reward(id, address(token));
        _assertNeedsReward(id);

        _configureAndFund(host1, id, token, 2); // the smallest funding there is
        _assertOpens(id);
    }

    function test_FundCampaignERC20_NeedsAtLeastTwoUnits() public {
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        campaigns.configureERC20Reward(id, address(token));
        token.approve(address(campaigns), 1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__NoFundsReceived.selector);
        campaigns.fundCampaignERC20(id, 1);
        vm.stopPrank();
        assertEq(token.balanceOf(host1), 1_000 ether);
        _assertNeedsReward(id);
    }

    /// @notice An ERC721 contract isn't an ERC20 reward: its NFTs are deposited by token id instead.
    function test_FundCampaignERC20_RefusesAnERC721Contract() public {
        nft721.mint(host1, 100 ether); // a token id that reads like an amount
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        campaigns.configureERC20Reward(id, address(nft721));
        nft721.approve(address(campaigns), 100 ether);
        vm.expectRevert(CampaignStorage.Web3Campaigns__NoFundsReceived.selector);
        campaigns.fundCampaignERC20(id, 100 ether);
        vm.stopPrank();
        assertEq(nft721.ownerOf(100 ether), host1);
        _assertNeedsReward(id);
    }

    function test_OpenCampaign_RankTiers_NeedFunding() public {
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        campaigns.configureERC20Reward(id, address(token));
        rewardModule.setRankTiers(id, _one(1), _one(5), _one(50 ether));
        vm.stopPrank();
        _assertNeedsReward(id);

        _configureAndFund(host1, id, token, 250 ether);
        _assertOpens(id);
    }

    function test_OpenCampaign_ScoreTiers_NeedFunding() public {
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        campaigns.configureERC20Reward(id, address(token));
        rewardModule.setScoreTiers(id, _one(10), _one(50 ether));
        vm.stopPrank();
        _assertNeedsReward(id);

        _configureAndFund(host1, id, token, 250 ether);
        _assertOpens(id);
    }

    function test_OpenCampaign_WithDepositedERC721() public {
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        nft721.approve(address(campaigns), 1);
        campaigns.depositERC721Rewards(id, address(nft721), _one(1));

        // The NFT can't be taken back while the campaign is a Draft, so it is still there on opening.
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotYetEnded.selector);
        nftModule.withdrawUnclaimedERC721(id, address(nft721), _one(1));
        vm.stopPrank();

        _assertOpens(id);
        assertEq(nft721.ownerOf(1), address(campaigns));
    }

    function test_OpenCampaign_WithDepositedERC1155() public {
        uint256 id = _draft(host1);
        vm.startPrank(host1);
        nft1155.setApprovalForAll(address(campaigns), true);
        campaigns.depositERC1155Rewards(id, address(nft1155), _one(1), _one(10));

        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignNotYetEnded.selector);
        nftModule.withdrawUnclaimedERC1155(id, address(nft1155), _one(1), _one(10));
        vm.stopPrank();

        _assertOpens(id);
        assertEq(nft1155.balanceOf(address(campaigns), 1), 10);
    }

    function test_OpenCampaign_WithOffChainReward() public {
        uint256 id = _draft(host1);
        vm.prank(host1);
        campaigns.setOffChainReward(id, "Whitelist spot", "");
        _assertOpens(id);
    }

    /// @notice A deposit that doesn't bring in an NFT doesn't pin a module, so it isn't a reward.
    function test_OpenCampaign_RefusedNFTDeposit_IsNoReward() public {
        uint256 id = _draft(host1);
        uint256[] memory none = new uint256[](0);

        vm.startPrank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__BatchTooLarge.selector);
        campaigns.depositERC721Rewards(id, address(nft721), none);
        vm.expectRevert(CampaignStorage.Web3Campaigns__BatchTooLarge.selector);
        campaigns.depositERC1155Rewards(id, address(nft1155), none, none);

        nft1155.setApprovalForAll(address(campaigns), true);
        vm.expectRevert(CampaignStorage.Web3Campaigns__InvalidAmount.selector);
        campaigns.depositERC1155Rewards(id, address(nft1155), _one(1), _one(0));

        vm.expectRevert(); // the ERC721 itself refuses: not approved
        campaigns.depositERC721Rewards(id, address(nft721), _one(1));
        vm.stopPrank();

        vm.prank(deployer);
        campaigns.setNFTSettlementModule(address(0));
        vm.startPrank(host1);
        nft721.approve(address(campaigns), 1);
        vm.expectRevert(); // no module registered to record the deposit
        campaigns.depositERC721Rewards(id, address(nft721), _one(1));
        vm.stopPrank();

        assertEq(campaigns.getCampaignNFTModule(id), address(0));
        _assertNeedsReward(id);
    }

    /// @notice Whatever a token's own transfer fee and the protocol fee take, a funding that succeeds
    /// leaves tokens in escrow and the campaign opens; one that delivers under 2 units reverts and doesn't.
    function testFuzz_OpenCampaign_AnySuccessfulFundingIsEnough(
        uint256 amount,
        uint256 transferFeeBps,
        uint256 protocolFeeBps
    ) public {
        amount = bound(amount, 1, 1e30);
        FeeOnTransferMock feeToken = new FeeOnTransferMock(bound(transferFeeBps, 0, 10_000));
        FeeModule feeModule = new FeeModule(deployer, bound(protocolFeeBps, 0, 1_000), deployer);
        vm.prank(deployer);
        campaigns.setFeeModule(address(feeModule));

        uint256 id = _draft(host1);
        feeToken.mint(host1, amount);
        vm.startPrank(host1);
        campaigns.configureERC20Reward(id, address(feeToken));
        feeToken.approve(address(campaigns), amount);
        bool delivers = amount - (amount * feeToken.feeBps()) / 10_000 >= 2;
        if (!delivers) {
            vm.expectRevert(CampaignStorage.Web3Campaigns__NoFundsReceived.selector);
        }
        campaigns.fundCampaignERC20(id, amount);
        vm.stopPrank();

        (, uint256 escrowed,,,,) = campaigns.getERC20Settlement(id);
        assertEq(feeToken.balanceOf(address(campaigns)), escrowed);
        if (delivers) {
            assertGt(escrowed, 0);
            _assertOpens(id);
        } else {
            _assertNeedsReward(id);
        }
    }

    function test_OpenCampaign_FundingThatDeliversNothing_IsNoReward() public {
        testFuzz_OpenCampaign_AnySuccessfulFundingIsEnough(100 ether, 10_000, 0);
    }

    function test_OpenCampaign_Cancelled_Reverts() public {
        uint256 id = _draft(host1);
        _configureAndFund(host1, id, token, 100 ether);

        vm.startPrank(host1);
        campaigns.cancelCampaign(id);
        assertEq(token.balanceOf(host1), 1_000 ether);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CampaignAlreadyStarted.selector);
        campaigns.openCampaign(id);
        vm.stopPrank();
    }

    function test_OpenCampaign_HostAndPauseChecksComeFirst() public {
        uint256 id = _draft(host1);
        vm.prank(host2);
        vm.expectRevert(CampaignStorage.Web3Campaigns__CallerIsNotHost.selector);
        campaigns.openCampaign(id);

        vm.prank(deployer);
        campaigns.emergencyPause();
        vm.prank(host1);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        campaigns.openCampaign(id);
    }

    /*//////////////////////////////////////////////////////////////
                    THE REWARD TOKEN IS FIXED ONCE FUNDED
    //////////////////////////////////////////////////////////////*/

    function test_ConfigureERC20Reward_TokenCanChangeUntilFunded() public {
        uint256 id = _draft(host1);
        vm.prank(host1);
        campaigns.configureERC20Reward(id, address(otherToken));

        _configureAndFund(host1, id, token, 100 ether);

        (address reward, uint256 escrowed,,,,) = campaigns.getERC20Settlement(id);
        assertEq(reward, address(token));
        assertEq(escrowed, 100 ether);
    }

    function test_ConfigureERC20Reward_OnceFunded_KeepsItsToken() public {
        uint256 id = _draft(host1);
        _configureAndFund(host1, id, token, 100 ether);

        vm.prank(host1);
        vm.expectRevert(CampaignStorage.Web3Campaigns__RewardAlreadyFunded.selector);
        campaigns.configureERC20Reward(id, address(otherToken));

        // The same token is still accepted, so configure-then-fund can be repeated.
        _configureAndFund(host1, id, token, 50 ether);

        (address reward, uint256 escrowed,,,,) = campaigns.getERC20Settlement(id);
        assertEq(reward, address(token));
        assertEq(escrowed, 150 ether);
    }

    /// @notice Two hosts, two tokens: each campaign is refunded in the token it was funded with.
    function test_CancelCampaign_RefundsEachCampaignInItsOwnToken() public {
        uint256 id1 = _draft(host1);
        uint256 id2 = _draft(host2);
        _configureAndFund(host1, id1, token, 100 ether);
        _configureAndFund(host2, id2, otherToken, 70 ether);

        vm.startPrank(host2);
        vm.expectRevert(CampaignStorage.Web3Campaigns__RewardAlreadyFunded.selector);
        campaigns.configureERC20Reward(id2, address(token));
        campaigns.cancelCampaign(id2);
        vm.stopPrank();

        assertEq(otherToken.balanceOf(host2), 1_000 ether);
        assertEq(token.balanceOf(host2), 0);
        assertEq(token.balanceOf(address(campaigns)), 100 ether);

        vm.prank(host1);
        campaigns.cancelCampaign(id1);
        assertEq(token.balanceOf(host1), 1_000 ether);
    }

    /// @notice The token stays the same for the whole of a payment: a host contract that is called
    /// while its tokens are being pulled can't configure another one.
    function test_ConfigureERC20Reward_DuringFunding_Reverts() public {
        CallbackToken paid = new CallbackToken();
        paid.mint(address(this), 100 ether);
        campaigns.grantHostRole(address(this));
        _payingCampaign = _draft(address(this));
        campaigns.configureERC20Reward(_payingCampaign, address(paid));
        paid.approve(address(campaigns), 100 ether);

        campaigns.fundCampaignERC20(_payingCampaign, 100 ether);

        assertEq(bytes4(_configureError), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        (address reward, uint256 escrowed,,,,) = campaigns.getERC20Settlement(_payingCampaign);
        assertEq(reward, address(paid));
        assertEq(escrowed, 100 ether);

        campaigns.openCampaign(_payingCampaign);
        campaigns.cancelCampaign(_payingCampaign);
        assertEq(paid.balanceOf(address(this)), 100 ether);
    }

    /// @dev Called by CallbackToken in the middle of fundCampaignERC20.
    function tokensToSend() external {
        try campaigns.configureERC20Reward(_payingCampaign, address(token)) {}
        catch (bytes memory err) {
            _configureError = err;
        }
    }
}
