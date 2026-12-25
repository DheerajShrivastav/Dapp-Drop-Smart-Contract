// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import {CampaignStorage} from "./CampaignStorage.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFeeModule} from "./IFeeModule.sol";
import {INFTSettlementModule} from "./INFTSettlementModule.sol";

// This contract manages campaign creation, task addition, reward setting,
// and campaign status updates. It also handles host role management.
contract CampaignManagement is CampaignStorage {
    using SafeERC20 for IERC20;
    // --- Modifiers ---
    // Override the onlyHost modifier from CampaignStorage
    modifier onlyHost(uint256 _campaignId) virtual override {
        if (_campaigns[_campaignId].id == 0) {
            revert Web3Campaigns__CampaignNotFound();
        }
        if (_campaigns[_campaignId].host != msg.sender) {
            revert Web3Campaigns__CallerIsNotHost();
        }
        _;
    }

    // --- Constructor ---
    constructor() {
        // Grant the deployer (msg.sender) the DEFAULT_ADMIN_ROLE and HOST_ROLE
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(HOST_ROLE, msg.sender);
    }

    /**
     * @dev Grants the HOST_ROLE to an address, allowing them to create campaigns.
     * @param _account The address to grant the HOST_ROLE to.
     */
    function grantHostRole(address _account) public {
        _grantRole(HOST_ROLE, _account);
    }

    /**
     * @dev Revokes the HOST_ROLE from an address, preventing them from creating new campaigns.
     * Only callable by an account with DEFAULT_ADMIN_ROLE.
     * @param _account The address to revoke the HOST_ROLE from.
     */
    function revokeHostRole(address _account) public onlyRole(DEFAULT_ADMIN_ROLE) {
        _revokeRole(HOST_ROLE, _account);
    }

    // --- Campaign Management ---

    /**
     * @dev Creates a new campaign in Draft status. Only accounts with HOST_ROLE can create campaigns.
     * @param _name The name of the campaign.
     * @param _startTime The timestamp when the campaign officially starts.
     * @param _endTime The timestamp when the campaign officially ends.
     * @return The ID of the newly created campaign.
     */
    function createCampaign(string memory _name, uint256 _startTime, uint256 _endTime)
        public
        virtual
        onlyRole(HOST_ROLE)
        returns (uint256)
    {
        if (bytes(_name).length == 0 || bytes(_name).length > 200) revert Web3Campaigns__InvalidTextLength();

        // Rate Limiting
        _checkRateLimit(msg.sender);

        // Parameter Validation using security helper
        _validateCampaignParams(_startTime, _endTime);

        _campaignCounter++;
        uint256 campaignId = _campaignCounter;

        // Initialize campaign with empty reward config
        Campaign storage newCampaign = _campaigns[campaignId];
        newCampaign.id = campaignId;
        newCampaign.name = _name;
        newCampaign.host = msg.sender;
        newCampaign.startTime = _startTime;
        newCampaign.endTime = _endTime;
        newCampaign.status = CampaignStatus.Draft;
        newCampaign.createdAt = uint224(block.timestamp);
        newCampaign.totalParticipants = 0;

        _hostCampaigns[msg.sender].push(campaignId);
        _userCampaignCount[msg.sender]++;

        emit CampaignCreated(campaignId, msg.sender, _name, _startTime, _endTime);
        return campaignId;
    }

    /**
     * @dev Adds a task to an existing campaign. Can only be called by the campaign host in Draft status.
     * @param _campaignId The ID of the campaign.
     * @param _taskType The type of task (e.g., SOCIAL_FOLLOW).
     * @param _description A user-friendly description of the task.
     * @param _verificationData Data needed for verification (e.g., Twitter handle, encoded token data).
     * @param _isOptional If true, this task is not mandatory for claiming.
     */
    function addTaskToCampaign(
        uint256 _campaignId,
        TaskType _taskType,
        string memory _description,
        bytes memory _verificationData, // Parameter type matches struct
        bool _isOptional
    ) public onlyHost(_campaignId) {
        // Add security validation
        if (bytes(_description).length == 0 || bytes(_description).length > 1000) {
            revert Web3Campaigns__InvalidTextLength();
        }

        Campaign storage campaign = _campaigns[_campaignId];

        if (campaign.status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        // Limit tasks per campaign for security
        if (campaign.tasks.length >= 20) revert Web3Campaigns__TooManyTasks();

        campaign.tasks
            .push(
                CampaignTask({
                    taskType: _taskType,
                    description: _description,
                    verificationData: _verificationData,
                    isOptional: _isOptional
                })
            );

        emit TaskAddedToCampaign(_campaignId, campaign.tasks.length - 1, _taskType, _description);
    }

    /**
     * @notice Add multiple tasks to a campaign in a single transaction
     * @param _campaignId The ID of the campaign
     * @param _taskTypes Array of task types
     * @param _descriptions Array of task descriptions
     * @param _verificationData Array of verification data
     * @param _isOptional Array of optional flags
     */
    function batchAddTasks(
        uint256 _campaignId,
        TaskType[] calldata _taskTypes,
        string[] calldata _descriptions,
        bytes[] calldata _verificationData,
        bool[] calldata _isOptional
    ) external onlyHost(_campaignId) {
        uint256 length = _taskTypes.length;
        if (length == 0 || length > MAX_BATCH_SIZE) {
            revert Web3Campaigns__BatchTooLarge();
        }
        if (_descriptions.length != length || _verificationData.length != length || _isOptional.length != length) {
            revert Web3Campaigns__ArrayLengthMismatch();
        }

        Campaign storage campaign = _campaigns[_campaignId];

        if (campaign.status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        if (campaign.tasks.length + length > 20) revert Web3Campaigns__TooManyTasks();

        for (uint256 i; i < length; ++i) {
            if (bytes(_descriptions[i]).length == 0 || bytes(_descriptions[i]).length > 1000) {
                revert Web3Campaigns__InvalidTextLength();
            }

            campaign.tasks
                .push(
                    CampaignTask({
                        taskType: _taskTypes[i],
                        description: _descriptions[i],
                        verificationData: _verificationData[i],
                        isOptional: _isOptional[i]
                    })
                );

            emit TaskAddedToCampaign(_campaignId, campaign.tasks.length - 1, _taskTypes[i], _descriptions[i]);
        }

        emit BatchTasksAdded(_campaignId, length);
    }

    // ============================================
    // FLEXIBLE REWARD CONFIGURATION FUNCTIONS
    // ============================================

    /**
     * @notice Configure the ERC20 reward token for a campaign.
     * @dev This setter only records WHICH token will be paid; the host must escrow it with
     *      fundCampaignERC20 before opening the campaign. It deliberately does NOT commit the
     *      campaign to a settlement mode -- token configuration is common to ALL three ERC20
     *      settlement paths (MERKLE, RANK_TIERED, SCORE_TIERED), so committing MERKLE here would
     *      wrongly foreclose the on-chain-tiered paths. The mode is committed later by the action
     *      specific to each path: setERC20MerkleRoot for MERKLE, or the module's
     *      setRankTiers/setScoreTiers (via the setSettlementMode callback) for the tiered paths.
     * @dev Draft only. The token can be changed until the campaign is funded, then it is fixed
     *      (RewardAlreadyFunded): escrow is counted in units of this one token, so every payout and
     *      refund is in the token that was really received. Setting the same token again stays
     *      allowed, so a host app can repeat configure-then-fund.
     * @param _campaignId Campaign ID
     * @param _tokenAddress ERC20 token contract address
     */
    function configureERC20Reward(uint256 _campaignId, address _tokenAddress) public virtual onlyHost(_campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];

        if (campaign.status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        if (_tokenAddress == address(0)) {
            revert Web3Campaigns__InvalidTokenAddress();
        }
        _requireContract(_tokenAddress);
        if (_erc20Escrowed[_campaignId] != 0 && _erc20RewardToken[_campaignId] != _tokenAddress) {
            revert Web3Campaigns__RewardAlreadyFunded();
        }

        _erc20RewardToken[_campaignId] = _tokenAddress;

        emit ERC20RewardConfigured(_campaignId, _tokenAddress);
    }

    /**
     * @notice Set (or clear) a cap on this campaign's total participant count.
     * @dev Draft only. 0 means unlimited (the default -- a campaign that never calls this is
     *      uncapped). `_maxParticipants` above MAX_PARTICIPANTS_LIMIT is rejected as a sanity
     *      bound, not a policy choice. Enforced in ParticipantManagement's completeTask/
     *      verifyTaskCompletionWithSignature: a wallet's first-ever completion on this campaign
     *      reverts ParticipantLimitReached once totalParticipants has reached the cap. Does not
     *      affect participants already counted -- lowering the cap below the current
     *      totalParticipants simply blocks any further new participants, it never removes existing
     *      ones.
     * @param _campaignId Campaign ID
     * @param _cap The new cap (0 = unlimited), must be <= MAX_PARTICIPANTS_LIMIT
     */
    function setMaxParticipants(uint256 _campaignId, uint256 _cap) external onlyHost(_campaignId) {
        if (_campaigns[_campaignId].status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        if (_cap > MAX_PARTICIPANTS_LIMIT) {
            revert Web3Campaigns__InvalidParticipantLimit();
        }
        _maxParticipants[_campaignId] = _cap;
        emit MaxParticipantsUpdated(_campaignId, _cap);
    }

    /// @dev Commits a campaign to an ERC20 settlement mode (MERKLE / RANK_TIERED / SCORE_TIERED).
    /// A campaign may only ever commit to one mode: the first configuration call after
    /// creation sets it from UNSET, and re-configuring the SAME mode while still Draft is allowed
    /// (e.g. re-publishing tiers), but switching to a DIFFERENT mode once one has been chosen is
    /// rejected -- this is what makes the three settlement paths mutually exclusive per campaign.
    function _lockSettlementMode(uint256 _campaignId, ERC20SettlementMode _mode) internal {
        ERC20SettlementMode current = _erc20SettlementMode[_campaignId];
        if (current != ERC20SettlementMode.UNSET && current != _mode) {
            revert Web3Campaigns__SettlementModeAlreadySet();
        }
        _erc20SettlementMode[_campaignId] = _mode;
    }

    /**
     * @notice Escrow ERC20 reward tokens into the contract for a campaign.
     * @dev Pulls tokens from the caller (host) into the contract. Allowed in Draft, Open,
     *      or Ended (so the host can top up if the published allocation needs more than was
     *      initially escrowed). The host must approve this contract first.
     * @dev At least 2 units must arrive (NoFundsReceived otherwise), so an ERC721 contract is refused
     *      as the reward token: its transferFrom moves the balance by exactly 1. NFTs go through
     *      depositERC721Rewards, which records the token id.
     * @param _campaignId Campaign ID
     * @param _amount Amount of the configured reward token to escrow
     */
    function fundCampaignERC20(uint256 _campaignId, uint256 _amount) public virtual onlyHost(_campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];

        address token = _erc20RewardToken[_campaignId];
        if (token == address(0)) {
            revert Web3Campaigns__ERC20RewardNotConfigured();
        }
        if (_amount == 0) {
            revert Web3Campaigns__InvalidAmount();
        }
        if (
            campaign.status != CampaignStatus.Draft && campaign.status != CampaignStatus.Open
                && campaign.status != CampaignStatus.Ended
        ) {
            revert Web3Campaigns__CampaignAlreadyEnded();
        }

        // Fee-on-transfer support: pull _amount but measure what actually landed via
        // balanceOf-before/after, rather than trusting _amount. A fee-on-transfer token can skim
        // its own cut in transit, so crediting escrow with the nominal _amount would silently
        // over-credit beyond what the contract can ever pay out. This necessarily runs the
        // transfer-in (an interaction) before escrow accounting (an effect) can be computed, since
        // the received amount isn't knowable until after the transfer completes -- the
        // nonReentrant guard on the Web3Campaigns wrapper is what makes this safe, the same
        // balance-diff pattern used throughout DeFi for the same reason.
        uint256 balanceBefore = IERC20(token).balanceOf(address(this));
        IERC20(token).safeTransferFrom(msg.sender, address(this), _amount);
        uint256 received = IERC20(token).balanceOf(address(this)) - balanceBefore;
        if (received < 2) {
            revert Web3Campaigns__NoFundsReceived();
        }

        // Optional protocol-fee skim, computed on what was actually RECEIVED (not the nominal
        // _amount a fee-on-transfer token may have already skimmed from before it reached here).
        // No fee module registered (the default) means feeAmount is always 0 and behavior is
        // unchanged. computeFee is a `view` call -- Solidity emits a STATICCALL for it, so a
        // malicious module cannot reenter with a state-changing call from inside this computation.
        uint256 feeAmount;
        address treasury;
        if (_feeModule != address(0)) {
            (feeAmount, treasury) = IFeeModule(_feeModule).computeFee(_campaignId, received);
            // Hard 10% ceiling enforced HERE, not only inside the module (FeeModule.MAX_FEE_BPS): a
            // rotated-in rogue module could otherwise skim up to 100% of every new funding. Floor
            // division matches the reference module's own rounding at its 1,000 bps cap.
            if (feeAmount > received / 10) {
                revert Web3Campaigns__FeeExceedsAmount();
            }
            // The reference FeeModule can never return a zero treasury alongside a nonzero fee (both
            // its constructor and setTreasury reject address(0)), but a DIFFERENT module registered
            // via setFeeModule could -- guard it explicitly rather than letting safeTransfer(0, ...)
            // either revert (a self-inflicted funding DoS on standard tokens) or silently burn the
            // skimmed fee (on a permissive/non-standard token).
            if (feeAmount > 0 && treasury == address(0)) {
                revert Web3Campaigns__InvalidFeeTreasury();
            }
        }
        uint256 escrowAmount = received - feeAmount;

        _erc20Escrowed[_campaignId] += escrowAmount;

        if (feeAmount > 0) {
            IERC20(token).safeTransfer(treasury, feeAmount);
            emit ProtocolFeeCollected(_campaignId, treasury, feeAmount);
        }

        emit CampaignFundedERC20(_campaignId, msg.sender, escrowAmount);
    }

    /**
     * @notice Publish (or update) the ERC20 reward Merkle root for settlement.
     * @dev Only after the campaign has Ended. The root commits to leaves of
     *      keccak256(bytes.concat(keccak256(abi.encode(account, amount)))) — the
     *      OpenZeppelin StandardMerkleTree format. Updatable while Ended (e.g. to fix an
     *      allocation); frozen once the campaign is Closed. Publishing a NEW root value rearms
     *      ROOT_DISPUTE_WINDOW (claimERC20 rejects claims against it until the window elapses); a
     *      no-op republish of the byte-identical root does not rearm, since there is nothing new
     *      for participants to review.
     * @dev Callable by the host at any time (Ended), OR by SETTLER_ROLE strictly as a fallback for
     *      an abandoned campaign -- see _requireSettlerFallbackEligible. A settler can only ever
     *      fill a settlement VACUUM (no root ever published for this campaign): it can never
     *      override, correct, or race a root the host already set, and the host retains full
     *      authority at all times, including publishing/correcting a root AFTER a settler has
     *      acted (same rearm-on-change / no-rearm-on-republish rule applies either way).
     * @param _campaignId Campaign ID
     * @param _merkleRoot The settlement Merkle root
     */
    function setERC20MerkleRoot(uint256 _campaignId, bytes32 _merkleRoot) public {
        Campaign storage campaign = _campaigns[_campaignId];
        _requireExistsAndEnded(campaign);

        bool isSettlerFallback = campaign.host != msg.sender;
        if (isSettlerFallback) {
            _requireSettlerRoleAndTiming(campaign);
            if (_erc20MerkleRoot[_campaignId] != bytes32(0)) {
                revert Web3Campaigns__RootAlreadyPublished();
            }
        }
        // Publishing a Merkle root is the MERKLE-path-specific action, so it is what commits the
        // campaign to MERKLE settlement (from UNSET) -- or, if the campaign already committed to a
        // tiered mode via the module, reverts SettlementModeAlreadySet, keeping the Merkle and
        // on-chain-tiered paths mutually exclusive on any single campaign.
        _lockSettlementMode(_campaignId, ERC20SettlementMode.MERKLE);
        if (_erc20RewardToken[_campaignId] == address(0)) {
            revert Web3Campaigns__ERC20RewardNotConfigured();
        }
        if (_merkleRoot == bytes32(0)) {
            revert Web3Campaigns__MerkleRootNotSet();
        }

        // Only rearm the dispute window if the root is actually changing -- a no-op republish of
        // the byte-identical root gives participants nothing new to review, so it must not let a
        // host indefinitely push out claimableAt while a real root sits published.
        if (_erc20MerkleRoot[_campaignId] != _merkleRoot) {
            _erc20RootSetAt[_campaignId] = uint64(block.timestamp);
        }
        _erc20MerkleRoot[_campaignId] = _merkleRoot;
        emit ERC20MerkleRootSet(_campaignId, _merkleRoot);
        if (isSettlerFallback) {
            emit FallbackRootPublished(_campaignId, msg.sender);
        }
    }

    /// @dev Shared by setERC20MerkleRoot/closeCampaign (both dropped their onlyHost modifier to make
    /// room for the settler-fallback branch): campaign must exist and be Ended. Applies to host and
    /// settler callers alike, checked once per entrypoint rather than once per branch -- the
    /// existence check is what onlyHost used to give for free (see endCampaign's identical explicit
    /// re-add when it went permissionless, docs/SECURITY_FINDINGS.md).
    function _requireExistsAndEnded(Campaign storage campaign) internal view {
        if (campaign.id == 0) {
            revert Web3Campaigns__CampaignNotFound();
        }
        if (campaign.status != CampaignStatus.Ended) {
            revert Web3Campaigns__CampaignNotYetEnded();
        }
    }

    /// @dev The two checks common to BOTH settler-fallback entrypoints (setERC20MerkleRoot,
    /// closeCampaign), beyond the shared _requireEnded above: caller must hold SETTLER_ROLE, and
    /// SETTLEMENT_FALLBACK_DELAY must have elapsed since endTime. Each call site additionally
    /// enforces its own "is there a vacuum to fill" condition with its own distinct error
    /// (RootAlreadyPublished vs SettlementNotPublished) immediately around this call, since that
    /// check differs by entrypoint and cannot be folded in here without losing the specific error.
    function _requireSettlerRoleAndTiming(Campaign storage campaign) internal view {
        if (!hasRole(SETTLER_ROLE, msg.sender)) {
            revert Web3Campaigns__CallerIsNotHost();
        }
        if (block.timestamp < campaign.endTime + SETTLEMENT_FALLBACK_DELAY) {
            revert Web3Campaigns__FallbackDelayNotElapsed();
        }
    }

    /**
     * @notice Trusted callback: the registered OnChainRewardModule reports that a campaign has
     *         committed to a settlement mode (RANK_TIERED or SCORE_TIERED), so Web3Campaigns can
     *         cheaply gate claimERC20's Merkle-path check locally without a cross-contract call.
     * @dev Restricted to msg.sender == the registered module. Reuses the same mutual-exclusion guard
     *      (_lockSettlementMode) as setERC20MerkleRoot's MERKLE commitment, so a campaign already
     *      committed to one mode can never be silently switched to another from either side.
     * @param _campaignId Campaign ID
     * @param _mode The mode the module has committed this campaign to
     */
    function setSettlementMode(uint256 _campaignId, ERC20SettlementMode _mode) external {
        if (msg.sender != _onChainRewardModule) {
            revert Web3Campaigns__NotOnChainRewardModule();
        }
        _lockSettlementMode(_campaignId, _mode);

        // Pin the authoritative module for this campaign the first time it adopts an on-chain
        // (tiered) settlement mode. Pinning is idempotent: the same-mode re-config that legitimately
        // re-invokes this callback (e.g. a host re-publishing tiers while Draft) leaves an existing
        // pin untouched and does not re-emit. Because the pin is captured once, a later rotation of
        // the global _onChainRewardModule cannot retroactively reassign an already-adopted campaign.
        if (_mode == ERC20SettlementMode.RANK_TIERED || _mode == ERC20SettlementMode.SCORE_TIERED) {
            if (_campaignRewardModule[_campaignId] == address(0)) {
                _campaignRewardModule[_campaignId] = _onChainRewardModule;
                emit RewardModulePinned(_campaignId, _onChainRewardModule);
            }
        }
    }

    /**
     * @notice Reclaim ERC20 escrow that was never claimed, after the grace period.
     * @dev Callable by the host once the campaign is Closed and CLAIM_GRACE_PERIOD has
     *      elapsed since closing. Transfers the unclaimed remainder back to the host.
     * @param _campaignId Campaign ID
     */
    function withdrawUnclaimedERC20(uint256 _campaignId) public virtual onlyHost(_campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];

        if (campaign.status != CampaignStatus.Closed) {
            revert Web3Campaigns__CampaignNotYetEnded();
        }
        if (block.timestamp < _campaignClosedAt[_campaignId] + CLAIM_GRACE_PERIOD) {
            revert Web3Campaigns__GracePeriodActive();
        }
        if (_erc20Swept[_campaignId]) {
            revert Web3Campaigns__AlreadySwept();
        }

        uint256 remaining = _erc20Escrowed[_campaignId] - _erc20Distributed[_campaignId];
        if (remaining == 0) {
            revert Web3Campaigns__NothingToSweep();
        }

        _erc20Swept[_campaignId] = true;

        IERC20(_erc20RewardToken[_campaignId]).safeTransfer(campaign.host, remaining);

        emit UnclaimedERC20Swept(_campaignId, campaign.host, remaining);
    }

    /**
     * @notice Escrow ERC721 NFTs into the campaign for later Merkle-settled distribution.
     * @dev Pulls each tokenId from the host into the contract via safeTransferFrom and records
     *      per-campaign ownership (so one campaign's settlement cannot drain another's escrow).
     *      Allowed in Draft/Open/Ended. The host must approve this contract first.
     * @param _campaignId Campaign ID
     * @param _token ERC721 contract address
     * @param _tokenIds Token IDs to escrow (max 100 per call)
     */
    function depositERC721Rewards(uint256 _campaignId, address _token, uint256[] calldata _tokenIds)
        public
        virtual
        onlyHost(_campaignId)
    {
        _requireFundingStatus(_campaignId);
        if (_token == address(0)) {
            revert Web3Campaigns__InvalidTokenAddress();
        }
        _requireContract(_token);
        uint256 len = _tokenIds.length;
        if (len == 0 || len > 100) {
            revert Web3Campaigns__BatchTooLarge();
        }
        // Entrypoint-side custody ledger (see _nftCustody), written before any external call.
        for (uint256 i; i < len; ++i) {
            ++_nftCustody[_campaignId][_token][_tokenIds[i]];
        }

        // Pin the module BEFORE recording escrow bookkeeping in it -- see _pinNFTModule.
        address module = _pinNFTModule(_campaignId);
        INFTSettlementModule(module)
            .recordERC721Deposit(_campaignId, _token, _tokenIds, _campaigns[_campaignId].endTime);

        emit NFTRewardsDeposited(_campaignId, _token, NFTStandard.ERC721, len);

        for (uint256 i; i < len; ++i) {
            IERC721(_token).safeTransferFrom(msg.sender, address(this), _tokenIds[i]);
        }
    }

    /**
     * @notice Escrow ERC1155 tokens into the campaign for later Merkle-settled distribution.
     * @param _campaignId Campaign ID
     * @param _token ERC1155 contract address
     * @param _ids Token ids
     * @param _amounts Amounts per id (parallel array)
     */
    function depositERC1155Rewards(
        uint256 _campaignId,
        address _token,
        uint256[] calldata _ids,
        uint256[] calldata _amounts
    ) public virtual onlyHost(_campaignId) {
        _requireFundingStatus(_campaignId);
        if (_token == address(0)) {
            revert Web3Campaigns__InvalidTokenAddress();
        }
        _requireContract(_token);
        uint256 len = _ids.length;
        if (len == 0 || len > 100) {
            revert Web3Campaigns__BatchTooLarge();
        }
        if (_amounts.length != len) {
            revert Web3Campaigns__ArrayLengthMismatch();
        }
        for (uint256 i; i < len; ++i) {
            if (_amounts[i] == 0) {
                revert Web3Campaigns__InvalidAmount();
            }
            _nftCustody[_campaignId][_token][_ids[i]] += _amounts[i];
        }

        address module = _pinNFTModule(_campaignId);
        INFTSettlementModule(module)
            .recordERC1155Deposit(_campaignId, _token, _ids, _amounts, _campaigns[_campaignId].endTime);

        emit NFTRewardsDeposited(_campaignId, _token, NFTStandard.ERC1155, len);

        IERC1155(_token).safeBatchTransferFrom(msg.sender, address(this), _ids, _amounts, "");
    }

    /// @dev Pin the campaign's NFT settlement module the first time it receives a deposit (either
    /// standard) -- this is the first point persistent per-campaign escrow bookkeeping starts
    /// accumulating, unlike the reward module (which pins at settlement-mode adoption). Idempotent:
    /// subsequent deposits, even after a later global-module rotation, keep using the SAME pinned
    /// module, so a rotation can never desync escrow bookkeeping already recorded elsewhere.
    function _pinNFTModule(uint256 _campaignId) internal returns (address module) {
        module = _campaignNFTModule[_campaignId];
        if (module == address(0)) {
            module = _nftModule;
            _campaignNFTModule[_campaignId] = module;
            emit NFTModulePinned(_campaignId, module);
        }
    }

    // setNFTMerkleRoot / withdrawUnclaimedERC721 / withdrawUnclaimedERC1155 now live on
    // NFTSettlementModule (called directly by hosts, not through Web3Campaigns) -- see
    // NFTSettlementModule.sol. Web3Campaigns retains custody and executes their transfers via the
    // trusted executeNFTTransferOut callback (ParticipantManagement.sol), but no longer performs
    // the validation itself.

    /// @dev Shared status guard for reward deposits (Draft/Open/Ended top-up).
    function _requireFundingStatus(uint256 _campaignId) internal view {
        CampaignStatus s = _campaigns[_campaignId].status;
        if (s != CampaignStatus.Draft && s != CampaignStatus.Open && s != CampaignStatus.Ended) {
            revert Web3Campaigns__CampaignAlreadyEnded();
        }
    }

    /// @dev Reject a reward-token address with no deployed code (an EOA, or an address whose contract
    /// has self-destructed). Catches a fat-fingered/wrong-address configuration at the boundary
    /// rather than letting it fail opaquely later inside a transfer. Callers must ALSO keep their own
    /// `== address(0)` check: a zero address trivially has no code, but the dedicated
    /// InvalidTokenAddress error is the clearer diagnostic for that specific mistake. NOTE: this only
    /// proves code exists NOW -- it is not a guarantee the address is a well-behaved ERC20/ERC721
    /// (that trust boundary is unchanged), only that it is not an EOA/empty address.
    function _requireContract(address _token) internal view {
        if (_token.code.length == 0) {
            revert Web3Campaigns__NotAContract();
        }
    }

    /**
     * @notice Cancel a campaign before any settlement has been committed to, refunding escrowed
     *         ERC20 rewards.
     * @dev Allowed while status is Draft, Open, or Ended, AND totalParticipants == 0, AND no
     *      Merkle root has been published for this campaign on either the ERC20 or NFT path.
     *      Tiered (RANK_TIERED/SCORE_TIERED) campaigns lock their mode at Draft (setRankTiers/
     *      setScoreTiers), so they are NOT excluded by mode alone -- every tiered claim requires the
     *      participant be currently qualified, which only a real completion can set, and the first
     *      completion increments totalParticipants. So for tiered, totalParticipants == 0 already
     *      proves nothing is claimable. This relies on the pinned OnChainRewardModule enforcing
     *      qualification on BOTH tiered paths (the fixed module does; a pre-fix module did not on
     *      SCORE_TIERED).
     *      totalParticipants == 0 alone is NOT sufficient once Ended is in scope: totalParticipants
     *      only tracks completeTask engagement and is entirely decoupled from Merkle settlement --
     *      a campaign that allocates purely from an off-chain allowlist can have real, claimable
     *      (even partially-claimed) rewards while totalParticipants stays 0 forever. Without the
     *      settlement-commitment checks below, a host could publish a root, let some participants
     *      legitimately claim, then cancel to instantly reclaim the remainder (no dispute window,
     *      no grace period) and permanently lock out everyone who had not yet claimed -- a rug pull.
     *      The moment a single participant has genuinely engaged via completeTask (unrelated to
     *      settlement), the campaign is also locked in (`CampaignHasParticipants`) -- this closes a
     *      separate bait-and-switch griefing path where a host could let participants do free work
     *      and then cancel right before Ended to dodge paying out.
     *      Ended is included in the status check because endCampaign is permissionless: anyone (in
     *      practice a keeper) can move a past-deadline campaign to Ended regardless of whether it
     *      ever had a single participant or any settlement committed. Without Ended here, a keeper
     *      sweeping expired campaigns would strip the host of their immediate-refund option on a
     *      campaign that never had anyone or anything to protect, forcing them into the 30-day
     *      closeCampaign -> CLAIM_GRACE_PERIOD -> withdrawUnclaimedERC20 path for an identical
     *      refund. Once nothing has been committed, the Ended and Draft/Open refund amounts are
     *      always the same -- only the timing differs.
     *      Closed is deliberately NOT included: once the host has closed the campaign, they've
     *      chosen the 30-day path and closeCampaign has already frozen the Merkle root/started the
     *      grace clock, so there is no immediate-refund case left to restore.
     *      Escrowed NFTs (if any) are NOT auto-refunded here since there is no on-chain enumerable
     *      inventory list per campaign -- call NFTSettlementModule.withdrawUnclaimedERC721/1155
     *      afterward (they become immediately callable once Cancelled, no grace period -- see that
     *      module's _requireSweepable). The NFT settlement-commitment check below only guards
     *      against cancelling out from under an already-published NFT root; it does not change
     *      that reclaim path.
     * @param _campaignId Campaign ID
     */
    function cancelCampaign(uint256 _campaignId) public virtual onlyHost(_campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];

        if (
            campaign.status != CampaignStatus.Draft && campaign.status != CampaignStatus.Open
                && campaign.status != CampaignStatus.Ended
        ) {
            revert Web3Campaigns__CampaignNotCancellable();
        }
        if (campaign.totalParticipants != 0) {
            revert Web3Campaigns__CampaignHasParticipants();
        }
        // Merkle allocations are decoupled from totalParticipants, so a published root (host or
        // settler) blocks cancel outright. MERKLE only locks via root publication, which requires
        // Ended. Tiered modes fall through to the totalParticipants gate above.
        if (_erc20SettlementMode[_campaignId] == ERC20SettlementMode.MERKLE) {
            revert Web3Campaigns__CampaignNotCancellable();
        }
        if (_nftSettlementPublished(_campaignId)) {
            revert Web3Campaigns__CampaignNotCancellable();
        }

        campaign.status = CampaignStatus.Cancelled;
        emit CampaignStatusUpdated(_campaignId, CampaignStatus.Cancelled);

        uint256 refunded = _refundERC20IfAny(_campaignId);
        emit CampaignCancelled(_campaignId, campaign.host, refunded);
    }

    /// @dev Silently refunds any escrowed-but-undistributed ERC20 to the host and marks the
    /// campaign swept, without reverting if there's nothing configured/escrowed to refund (unlike
    /// the explicit withdrawUnclaimedERC20, which is meant to be called standalone and should be
    /// noisy about a no-op). Distributed is 0 here: cancelCampaign rejects a published Merkle root,
    /// and a tiered claim requires a qualified (hence counted) participant, which cancel also
    /// rejects. Refunding escrowed - distributed stays solvent regardless.
    function _refundERC20IfAny(uint256 _campaignId) internal returns (uint256 refunded) {
        if (_erc20Swept[_campaignId]) {
            return 0;
        }
        _erc20Swept[_campaignId] = true;
        address token = _erc20RewardToken[_campaignId];
        if (token == address(0)) {
            return 0;
        }
        refunded = _erc20Escrowed[_campaignId] - _erc20Distributed[_campaignId];
        if (refunded == 0) {
            return 0;
        }

        address host = _campaigns[_campaignId].host;
        IERC20(token).safeTransfer(host, refunded);
    }

    /**
     * @notice Configure off-chain/other reward
     * @dev Used for whitelist spots, physical prizes, etc.
     * @param _campaignId Campaign ID
     * @param _description Description of the reward
     * @param _metadata Additional metadata (can be JSON encoded)
     */
    function setOffChainReward(uint256 _campaignId, string memory _description, bytes memory _metadata)
        public
        onlyHost(_campaignId)
    {
        if (_campaigns[_campaignId].status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        if (bytes(_description).length == 0 || bytes(_description).length > 500) {
            revert Web3Campaigns__InvalidTextLength();
        }

        OffChainReward storage offChain = _offChainReward[_campaignId];
        offChain.enabled = true;
        offChain.rewardDescription = _description;
        offChain.rewardMetadata = _metadata;

        emit OffChainRewardConfigured(_campaignId, _description);
    }

    /**
     * @notice Sets the campaign status to Open. Host-only, deliberately, and refused
     *         (CampaignHasNoReward) until the campaign has a reward in place.
     * @dev Kept host-gated (unlike endCampaign, which is permissionless) because opening is a
     *      judgment call, not a mechanical time transition: it is the host asserting "configuration
     *      is complete -- tasks added, reward funded -- go live." Draft is the host's private
     *      staging area, and auto-opening a half-configured or unfunded campaign (e.g. the moment a
     *      startTime passed) would expose participants to a campaign that can never actually pay
     *      out. Opening host-only does not reintroduce the abandoned-host lockup endCampaign fixes:
     *      that lockup happens AFTER a campaign is already Open, so requiring the host to be present
     *      for the open step is harmless to it.
     * @dev The contract checks the "reward" half of that assertion itself. One of these must hold:
     *      - ERC20 is escrowed. A configured token or a set of tiers is not enough: only
     *        fundCampaignERC20 credits escrow, always at least 2 units of what was really received.
     *        Nothing leaves escrow in Draft, and the reward token is fixed once funded (see
     *        configureERC20Reward), so a non-zero amount is always held in that token.
     *      - An NFT is deposited. A pinned module means exactly that: only a deposit of at least
     *        one NFT sets the pin, and NFTSettlementModule releases NFTs only once a campaign is
     *        Ended, Closed or Cancelled -- never in Draft.
     *      - The host set an off-chain reward (setOffChainReward), e.g. a whitelist spot or a
     *        physical prize. Allowed because it is a supported reward the contract cannot hold: the
     *        host commits to it explicitly, in a non-empty on-chain description anyone can read
     *        (getOffChainReward) before taking part. Nothing is locked for it, and apps must say so.
     *      This proves a reward exists, not that it is large enough: tier amounts and the number of
     *      winners are not compared with the escrow.
     * @param _campaignId The ID of the campaign.
     */
    function openCampaign(uint256 _campaignId) public virtual onlyHost(_campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];
        if (campaign.status != CampaignStatus.Draft) {
            revert Web3Campaigns__CampaignAlreadyStarted();
        }
        if (
            _erc20Escrowed[_campaignId] == 0 && _campaignNFTModule[_campaignId] == address(0)
                && !_offChainReward[_campaignId].enabled
        ) {
            revert Web3Campaigns__CampaignHasNoReward();
        }

        campaign.status = CampaignStatus.Open;
        emit CampaignStatusUpdated(_campaignId, CampaignStatus.Open);
    }

    /**
     * @notice Transition an Open campaign to Ended once its scheduled endTime has passed.
     * @dev PERMISSIONLESS -- deliberately NOT host-gated (unlike openCampaign/closeCampaign). This
     *      is a purely time-triggered transition: the only precondition a caller cannot influence is
     *      `block.timestamp >= endTime`, which the host themselves set. Anyone (in practice the
     *      platform's keeper/automation, but also any participant) may call it, so a campaign always
     *      ends on schedule even if the host has gone offline or abandoned the project. This closes
     *      a real fund-lockup: without it, a host who opens a campaign and then disappears would
     *      leave it stuck in Open forever -- participants could never reach Ended, so could never
     *      claim, and the escrow could never move. There is no way to end EARLY (the endTime gate is
     *      unchanged), so opening this up costs participants nothing: no one can cut a campaign short.
     *      Note this only unblocks the TIME-based transition; for a MERKLE campaign whose host
     *      vanished before publishing an allocation root, claims still require that root -- see
     *      docs/REWARD_SYSTEM.md for why tiered mode is the fully host-independent option.
     * @param _campaignId The ID of the campaign.
     */
    function endCampaign(uint256 _campaignId) public virtual {
        Campaign storage campaign = _campaigns[_campaignId];

        if (campaign.id == 0) {
            revert Web3Campaigns__CampaignNotFound();
        }
        if (campaign.status != CampaignStatus.Open) {
            revert Web3Campaigns__CampaignNotOpen();
        }
        // A campaign can only be ended at or after its scheduled endTime. Early
        // conclusion is intentionally NOT supported, so that participants always
        // have the full advertised window to complete tasks.
        if (block.timestamp < campaign.endTime) {
            revert Web3Campaigns__CampaignNotYetEnded();
        }

        campaign.status = CampaignStatus.Ended;
        emit CampaignStatusUpdated(_campaignId, CampaignStatus.Ended);
    }

    /**
     * @notice Ended -> Closed, starting the unclaimed-sweep grace window. Host-only for a normal
     *         campaign; SETTLER_ROLE may close as a last-resort fallback for an abandoned one.
     * @dev Kept host-gated for the normal path, on purpose. Closing freezes the Merkle root (roots
     *      are updatable while Ended, frozen at Closed), so a permissionlessly-open close would let
     *      a griefer close the instant a campaign ends and lock the host out of publishing or
     *      correcting an allocation root during the dispute window. Closing is also purely a host
     *      convenience -- it starts the 30-day clock after which the HOST reclaims unclaimed escrow.
     *      The settler-fallback branch exists for the case that convenience never gets exercised: an
     *      abandoned campaign whose host never returns to close it would otherwise sit in Ended
     *      forever with its unclaimed dust permanently unreclaimable by anyone. SETTLER_ROLE may
     *      close only once ALL of: status is Ended, a Merkle root has been published on EITHER path
     *      (by the host or by a settler fallback publish -- never by a settler closing an
     *      unsettled campaign, which would let a griefer lock in Closed with nothing ever claimable),
     *      AND SETTLEMENT_FALLBACK_DELAY has elapsed since endTime. Sweep functions
     *      (withdrawUnclaimedERC20/withdrawUnclaimedERC721/withdrawUnclaimedERC1155) remain
     *      host-only and pay only the host -- a settler-triggered close merely starts the grace
     *      clock, it never redirects where the eventual sweep goes; unswept leftover dust of a truly
     *      abandoned host is that host's own loss, unchanged from before this feature.
     *      Any caller (host included) is refused while a Merkle settlement is still owed: escrowed
     *      ERC20 with no settlement mode committed, or deposited NFTs with no NFT root. Closing then
     *      would freeze roots forever (they're Ended-only), block the settler fallback, and let the
     *      host sweep everything after the grace period -- participants did the work, nobody can
     *      claim. A zero-participant campaign that never settled uses cancelCampaign instead.
     * @param _campaignId The ID of the campaign.
     */
    function closeCampaign(uint256 _campaignId) public virtual {
        Campaign storage campaign = _campaigns[_campaignId];
        _requireExistsAndEnded(campaign);

        bool isSettlerFallback = campaign.host != msg.sender;
        bool nftPublished = _nftSettlementPublished(_campaignId);
        if (isSettlerFallback) {
            _requireSettlerRoleAndTiming(campaign);
            if (_erc20MerkleRoot[_campaignId] == bytes32(0) && !nftPublished) {
                revert Web3Campaigns__SettlementNotPublished();
            }
        }
        if (
            (_erc20SettlementMode[_campaignId] == ERC20SettlementMode.UNSET && _erc20Escrowed[_campaignId] != 0)
                || (_campaignNFTModule[_campaignId] != address(0) && !nftPublished)
        ) {
            revert Web3Campaigns__SettlementNotPublished();
        }

        campaign.status = CampaignStatus.Closed;
        _campaignClosedAt[_campaignId] = uint64(block.timestamp); // start of the unclaimed-sweep grace window
        emit CampaignStatusUpdated(_campaignId, CampaignStatus.Closed);
        if (isSettlerFallback) {
            emit FallbackClosed(_campaignId, msg.sender);
        }
    }

    /// @dev True if this campaign has a published NFT settlement root on its pinned
    /// NFTSettlementModule (false if never pinned, i.e. never deposited an NFT). Shared by
    /// cancelCampaign's settlement-commitment guard and closeCampaign's settler-fallback gate.
    function _nftSettlementPublished(uint256 _campaignId) internal view returns (bool) {
        address nftModule = _campaignNFTModule[_campaignId];
        return nftModule != address(0) && INFTSettlementModule(nftModule).getNFTMerkleRoot(_campaignId) != bytes32(0);
    }
}
