// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.31;

import {Test} from "forge-std/Test.sol";
import {Web3Campaigns} from "../../src/Web3Campaigns.sol";
import {CampaignStorage} from "../../src/CampaignStorage.sol";
import {NFTSettlementModule} from "../../src/NFTSettlementModule.sol";
import {OnChainRewardModule} from "../../src/OnChainRewardModule.sol";
import {ERC721Holder} from "@openzeppelin/contracts/token/ERC721/utils/ERC721Holder.sol";
import {MockERC721} from "../NFTSettlement.t.sol";
import {CallbackToken, ITokensToSend} from "../utils/CallbackToken.sol";

/// @notice Stateful-fuzz handler for the reward-in-place rule. Three hosts (two wallets and this
/// contract) run many campaigns side by side on two reward tokens, and configure, fund, tier, deposit,
/// open, end, settle, sweep and cancel them in any order. Both tokens call a paying contract back, so
/// for its own campaigns this contract also configures, opens or cancels in the middle of a payment.
///
/// A handler action never reverts to report a problem: `fail_on_revert = false` would discard it (see
/// docs/TEST_AND_BUILD.md). Every contract call is a try/catch, and an outcome that must not happen is
/// counted in a ghost the invariant contract asserts to be zero.
contract RewardInPlaceHandler is Test, ERC721Holder, ITokensToSend {
    Web3Campaigns public campaigns;
    OnChainRewardModule internal rewardModule;
    NFTSettlementModule internal nftModule;
    CallbackToken[2] public tokens;
    MockERC721 internal nft = new MockERC721();

    address[3] public hosts;
    address internal constant WINNER = address(0xA11CE);

    uint256[] public ids;
    mapping(uint256 => uint256[]) internal nftIds; // campaignId => NFTs its host deposited
    uint256 internal nextNftId;

    // What this contract does when its tokens are being pulled for one of its own campaigns.
    uint256 internal payingId;
    uint256 internal callbackSeed;

    // --- must stay zero ---
    uint256 public ghost_openedWithoutReward;
    uint256 public ghost_refusedDespiteReward;
    uint256 public ghost_refusedWithAnotherError;

    // --- activity, so a run can be shown not to be vacuous ---
    uint256 public ghost_opened;
    uint256 public ghost_refusedForNoReward;
    uint256 public ghost_configured;
    uint256 public ghost_configureRefused;
    uint256 public ghost_callbacks;
    uint256 public ghost_claimed;
    uint256 public ghost_swept;
    uint256 public ghost_cancelled;

    constructor(Web3Campaigns _campaigns, OnChainRewardModule _rewardModule, NFTSettlementModule _nftModule) {
        campaigns = _campaigns;
        rewardModule = _rewardModule;
        nftModule = _nftModule;
        tokens = [new CallbackToken(), new CallbackToken()];
        hosts = [vm.addr(0xA1), vm.addr(0xA2), address(this)];
    }

    // --- actions ---

    function create(uint256 hostSeed) external {
        vm.warp(block.timestamp + campaigns.RATE_LIMIT_COOLDOWN() + 1); // per-host createCampaign cooldown
        uint256 startTime = block.timestamp + 1;
        uint256 endTime = startTime + campaigns.MIN_CAMPAIGN_DURATION();
        vm.prank(hosts[hostSeed % hosts.length]);
        ids.push(campaigns.createCampaign("C", startTime, endTime));
    }

    function configure(uint256 idSeed, uint256 tokenSeed) external {
        _configure(_pick(idSeed), tokenSeed);
    }

    /// @dev Configures a token first if the campaign has none, so runs get past this step more often.
    function fund(uint256 idSeed, uint256 amount, uint256 _callbackSeed) external {
        uint256 id = _pick(idSeed);
        (address token,,,,,) = campaigns.getERC20Settlement(id);
        if (token == address(0)) {
            _configure(id, amount);
            (token,,,,,) = campaigns.getERC20Settlement(id);
            if (token == address(0)) return;
        }
        address host = _host(id);
        amount = bound(amount, 1, 1e24);
        CallbackToken(token).mint(host, amount);
        vm.prank(host);
        CallbackToken(token).approve(address(campaigns), amount);

        payingId = id;
        callbackSeed = _callbackSeed;
        vm.prank(host);
        try campaigns.fundCampaignERC20(id, amount) {} catch {}
    }

    /// @dev Called by a CallbackToken in the middle of fundCampaignERC20.
    function tokensToSend() external {
        ++ghost_callbacks;
        uint256 action = callbackSeed % 4;
        if (action == 0) _open(payingId);
        else if (action == 1) _cancel(payingId);
        else _configure(payingId, callbackSeed / 4);
    }

    function setTiers(uint256 idSeed) external {
        uint256 id = _pick(idSeed);
        uint256[] memory one = new uint256[](1);
        one[0] = 1;
        vm.prank(_host(id));
        try rewardModule.setRankTiers(id, one, one, one) {} catch {}
    }

    /// @dev Deposits 0, 1 or 2 NFTs; an empty deposit is refused.
    function depositNFTs(uint256 idSeed, uint256 count) external {
        uint256 id = _pick(idSeed);
        address host = _host(id);
        uint256[] memory newIds = new uint256[](count % 3);
        for (uint256 i; i < newIds.length; ++i) {
            newIds[i] = nextNftId++;
            nft.mint(host, newIds[i]);
        }
        vm.prank(host);
        nft.setApprovalForAll(address(campaigns), true);
        vm.prank(host);
        try campaigns.depositERC721Rewards(id, address(nft), newIds) {
            for (uint256 i; i < newIds.length; ++i) {
                nftIds[id].push(newIds[i]);
            }
        } catch {}
    }

    function setOffChainReward(uint256 idSeed) external {
        uint256 id = _pick(idSeed);
        vm.prank(_host(id));
        try campaigns.setOffChainReward(id, "Whitelist spot", "") {} catch {}
    }

    function open(uint256 idSeed) external {
        _open(_pick(idSeed));
    }

    function end(uint256 idSeed) external {
        _end(_pick(idSeed));
    }

    /// @dev End, publish a one-winner allocation and claim it once the dispute window is over.
    function settleAndClaim(uint256 idSeed, uint256 amount) external {
        uint256 id = _pick(idSeed);
        _end(id);
        (, uint256 escrowed,,,,) = campaigns.getERC20Settlement(id);
        if (escrowed == 0) return;
        amount = bound(amount, 1, escrowed);
        vm.prank(_host(id));
        try campaigns.setERC20MerkleRoot(id, keccak256(bytes.concat(keccak256(abi.encode(WINNER, amount))))) {
            vm.warp(block.timestamp + campaigns.ROOT_DISPUTE_WINDOW());
            try campaigns.claimERC20For(id, WINNER, amount, new bytes32[](0)) {
                ++ghost_claimed;
            } catch {}
        } catch {}
    }

    function closeAndSweep(uint256 idSeed) external {
        uint256 id = _pick(idSeed);
        address host = _host(id);
        vm.prank(host);
        try campaigns.closeCampaign(id) {
            vm.warp(block.timestamp + campaigns.CLAIM_GRACE_PERIOD());
            vm.prank(host);
            try campaigns.withdrawUnclaimedERC20(id) {
                ++ghost_swept;
            } catch {}
        } catch {}
    }

    /// @dev Cancel and, if that worked, take the NFTs back. Acts on one call in three: cancelling is
    /// possible from almost any state and would otherwise cut most campaigns short.
    function cancel(uint256 idSeed, uint256 chance) external {
        if (chance % 3 != 0) return;
        uint256 id = _pick(idSeed);
        _cancel(id);
        vm.prank(_host(id));
        try nftModule.withdrawUnclaimedERC721(id, address(nft), nftIds[id]) {} catch {}
    }

    // --- shared by the actions and the callback ---

    function _configure(uint256 id, uint256 tokenSeed) internal {
        vm.prank(_host(id));
        try campaigns.configureERC20Reward(id, address(tokens[tokenSeed % tokens.length])) {
            ++ghost_configured;
        } catch {
            ++ghost_configureRefused;
        }
    }

    function _open(uint256 id) internal {
        bool draft = campaigns.getCampaign(id).status == CampaignStorage.CampaignStatus.Draft;
        bool rewarded = holdsReward(id);
        vm.prank(_host(id));
        try campaigns.openCampaign(id) {
            ++ghost_opened;
            if (!rewarded) ++ghost_openedWithoutReward;
        } catch (bytes memory err) {
            if (!draft) return;
            if (rewarded) {
                ++ghost_refusedDespiteReward;
            } else if (bytes4(err) == CampaignStorage.Web3Campaigns__CampaignHasNoReward.selector) {
                ++ghost_refusedForNoReward;
            } else {
                ++ghost_refusedWithAnotherError;
            }
        }
    }

    function _end(uint256 id) internal {
        uint256 endTime = campaigns.getCampaign(id).endTime;
        if (block.timestamp < endTime) vm.warp(endTime);
        try campaigns.endCampaign(id) {} catch {}
    }

    function _cancel(uint256 id) internal {
        vm.prank(_host(id));
        try campaigns.cancelCampaign(id) {
            ++ghost_cancelled;
        } catch {}
    }

    function _pick(uint256 seed) internal view returns (uint256) {
        return ids[seed % ids.length];
    }

    function _host(uint256 id) internal view returns (address) {
        return campaigns.getCampaign(id).host;
    }

    // --- views for the invariant contract ---

    /// @notice Whether a campaign has a reward, measured from outside: the tokens and NFTs the contract
    /// really holds, or the published off-chain reward.
    function holdsReward(uint256 id) public view returns (bool) {
        (address token, uint256 escrowed,,,,) = campaigns.getERC20Settlement(id);
        if (escrowed != 0 && CallbackToken(token).balanceOf(address(campaigns)) >= escrowed) return true;
        for (uint256 i; i < nftIds[id].length; ++i) {
            if (nft.ownerOf(nftIds[id][i]) == address(campaigns)) return true;
        }
        return campaigns.getOffChainReward(id).enabled;
    }

    function campaignCount() external view returns (uint256) {
        return ids.length;
    }
}
