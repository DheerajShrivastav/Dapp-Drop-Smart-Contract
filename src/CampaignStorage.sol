// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";

// This contract defines all the shared data structures and state variables
// for the Web3Campaigns system. Other logic contracts will inherit from it.
abstract contract CampaignStorage is AccessControl, EIP712 {
    constructor() EIP712("Web3Campaigns", "1") {}

    // --- Roles ---
    bytes32 public constant HOST_ROLE = keccak256("HOST_ROLE");
    // Emergency admin role
    bytes32 public constant EMERGENCY_ADMIN = keccak256("EMERGENCY_ADMIN");
    // Moderator role: can flag accounts for suspicious activity
    bytes32 public constant MODERATOR_ROLE = keccak256("MODERATOR_ROLE");
    // Signer role: backend keys authorized to sign off-chain task-completion attestations
    bytes32 public constant SIGNER_ROLE = keccak256("SIGNER_ROLE");
    // Settler role: platform-controlled keys allowed to fill a settlement vacuum on a Merkle
    // campaign whose host has abandoned it -- see SETTLEMENT_FALLBACK_DELAY below and
    // docs/SECURITY_FINDINGS.md for the trust-model note.
    bytes32 public constant SETTLER_ROLE = keccak256("SETTLER_ROLE");

    // --- Custom Errors ---
    error Web3Campaigns__CampaignNotFound();
    error Web3Campaigns__CallerIsNotHost();
    error Web3Campaigns__CampaignNotOpen();
    error Web3Campaigns__CampaignAlreadyStarted();
    error Web3Campaigns__CampaignAlreadyEnded();
    error Web3Campaigns__TaskAlreadyCompleted();
    error Web3Campaigns__TaskNotVerifiableByHost();
    error Web3Campaigns__CampaignNotYetEnded();
    error Web3Campaigns__CampaignStartTimeNotYetStarted();
    error Web3Campaigns__TransferFailed();
    error Web3Campaigns__TaskNotFound();
    error Web3Campaigns__InvalidVerificationData();
    error Web3Campaigns__NotSelfVerifiable();
    error Web3Campaigns__InsufficientERC20Balance();
    error Web3Campaigns__NotHoldingSpecificERC721();
    error Web3Campaigns__InvalidCampaignDuration();
    error Web3Campaigns__InvalidTokenAddress();
    // Batch Operation Errors
    error Web3Campaigns__ArrayLengthMismatch();
    error Web3Campaigns__BatchTooLarge();
    // Merkle Settlement Errors
    error Web3Campaigns__ERC20RewardNotConfigured();
    error Web3Campaigns__InsufficientEscrow();
    error Web3Campaigns__MerkleRootNotSet();
    error Web3Campaigns__RootDisputeWindowActive(uint256 campaignId, uint256 claimableAt);
    error Web3Campaigns__InvalidMerkleProof();
    error Web3Campaigns__AlreadyClaimedSettlement();
    error Web3Campaigns__GracePeriodActive();
    error Web3Campaigns__AlreadySwept();
    error Web3Campaigns__NothingToSweep();
    error Web3Campaigns__InvalidAmount();
    error Web3Campaigns__NFTNotEscrowed();
    error Web3Campaigns__FeeExceedsAmount();
    error Web3Campaigns__InvalidFeeTreasury();
    error Web3Campaigns__NoFundsReceived();
    error Web3Campaigns__NotAContract();
    error Web3Campaigns__TreasuryNotSet();
    error Web3Campaigns__InvalidParticipantLimit();
    error Web3Campaigns__ParticipantLimitReached();
    // Settler fallback errors
    error Web3Campaigns__FallbackDelayNotElapsed();
    error Web3Campaigns__RootAlreadyPublished();
    error Web3Campaigns__SettlementNotPublished();
    // Signature Verification Errors
    error Web3Campaigns__SignatureExpired();
    error Web3Campaigns__InvalidSigner();
    error Web3Campaigns__TaskManagedBySignature();
    error Web3Campaigns__ZeroAddress();
    // Cancellation Errors
    error Web3Campaigns__CampaignNotCancellable();
    error Web3Campaigns__CampaignHasParticipants();
    // On-Chain Reward Tier Errors
    error Web3Campaigns__SettlementModeAlreadySet();
    error Web3Campaigns__WrongSettlementMode();
    error Web3Campaigns__InvalidTierConfiguration();
    error Web3Campaigns__TooManyTiers();
    error Web3Campaigns__NotFullyCompleted();
    error Web3Campaigns__NoTierMatched();
    error Web3Campaigns__NotOnChainRewardModule();
    // Per-campaign module pinning
    error Web3Campaigns__RewardModuleMismatch(uint256 campaignId, address expected, address caller);
    error Web3Campaigns__NFTModuleMismatch(uint256 campaignId, address expected, address caller);
    error Web3Campaigns__InvalidTextLength();
    error Web3Campaigns__TooManyTasks();
    error Web3Campaigns__RateLimited();
    error Web3Campaigns__AccountFlagged();
    error Web3Campaigns__NotInActivePeriod();
    // Reward-in-place errors (openCampaign / configureERC20Reward)
    error Web3Campaigns__CampaignHasNoReward();
    error Web3Campaigns__RewardAlreadyFunded();

    // Security constants
    uint256 public constant MIN_CAMPAIGN_DURATION = 1 hours;
    uint256 public constant MAX_CAMPAIGN_DURATION = 365 days;
    // MAX_PARTICIPANTS_LIMIT is a sanity ceiling on the per-campaign cap a host can set via
    // setMaxParticipants (see CampaignManagement.sol), not itself an enforced limit -- a campaign
    // with no cap set (0) is unlimited, capped only by this ceiling.
    uint256 public constant MAX_PARTICIPANTS_LIMIT = 100_000;
    uint256 public constant RATE_LIMIT_COOLDOWN = 5 minutes;
    uint256 public constant MAX_SUSPICIOUS_SCORE = 100;
    uint256 public constant MAX_BATCH_SIZE = 50;
    // Grace window after a campaign is Closed before the host may sweep unclaimed escrow
    uint256 public constant CLAIM_GRACE_PERIOD = 30 days;
    // Window after a Merkle root is (re-)published before claims against it are allowed. Gives
    // participants/the community time to verify the off-chain allocation and escalate (e.g. via
    // EMERGENCY_ADMIN's emergencyPause) before any funds move against a potentially unfair root.
    // This is a delay-based mitigation, not a full on-chain dispute-resolution system -- see
    // docs/SECURITY_FINDINGS.md. Publishing a NEW root value rearms the window from scratch,
    // including a host's own correction, since an updated allocation deserves its own review
    // period too -- but a no-op republish of the byte-identical root does NOT rearm, since there is
    // nothing new to review (otherwise a host could indefinitely stall a published root's claims).
    // Must stay well below CLAIM_GRACE_PERIOD: a sweep is only reachable Closed + that grace period
    // after closing, and root updates are only allowed while Ended (frozen at Closed) -- so as long
    // as this ordering holds, the dispute window on the final root has always long since elapsed by
    // the time a sweep is possible.
    uint256 public constant ROOT_DISPUTE_WINDOW = 24 hours;
    // Time after a campaign's endTime before SETTLER_ROLE may fill a Merkle-settlement vacuum on
    // it (publish a fallback root, or close it once a root exists). This is a fallback of LAST
    // RESORT for a genuinely abandoned campaign, not a normal path: the host retains full,
    // unconditional authority at all times, including AFTER a settler has acted (a host republish
    // still works exactly as before -- see setERC20MerkleRoot/NFTSettlementModule.setNFTMerkleRoot).
    // A settler can only ever fill a vacuum (no root yet published) -- it can never override,
    // correct, or race a root the host already set. See docs/SECURITY_FINDINGS.md for the full
    // trust-model note. Internal (not public, unlike ROOT_DISPUTE_WINDOW/CLAIM_GRACE_PERIOD) purely
    // for entrypoint bytecode headroom -- Web3Campaigns was down to a few hundred bytes before this
    // feature; a public constant's auto-generated getter has a real dispatcher-entry cost. The exact
    // same 14-day value is duplicated as its own local constant on NFTSettlementModule (which has
    // ample headroom) rather than read cross-contract, so nothing outside Web3Campaigns' own
    // ERC20-path logic needs this getter. Change both copies together if this value is ever tuned.
    uint256 internal constant SETTLEMENT_FALLBACK_DELAY = 14 days;

    // EIP-712 typehash for a signed task-completion attestation. `version` is the per
    // (participant, campaign, task) attestation counter — it doubles as the leaf's replay
    // guard (a used signature's version can never be reused) AND lets a signer issue a fresh
    // attestation later to update/reverify a completion (e.g. flip completed back to false,
    // or re-affirm it), since each new attestation just targets the next version.
    bytes32 public constant TASK_ATTESTATION_TYPEHASH = keccak256(
        "TaskAttestation(uint256 campaignId,address participant,uint256 taskIndex,bool completed,uint256 version,uint256 deadline)"
    );
    // --- Enums ---
    enum CampaignStatus {
        Draft, // Campaign created, host is adding tasks
        Open, // Campaign active, participants can join and complete tasks
        Ended, // Campaign period over, participants can claim rewards
        Closed, // Campaign fully concluded, no more claims
        Cancelled // Host aborted before anyone participated; escrow refunded, terminal
    }

    enum TaskType {
        SOCIAL_FOLLOW, // e.g., Follow Twitter, Instagram
        SOCIAL_LIKE, // e.g., Like a tweet, post
        SOCIAL_RETWEET, // e.g., Retweet a tweet
        SOCIAL_POST, // e.g., Make a post about the campaign
        DISCORD_JOIN, // e.g., Join a Discord server
        WALLET_CONNECT, // Simple wallet connection (often off-chain, or just a record)
        HUMANITY_VERIFICATION, // e.g., CAPTCHA or other human verification
        ONCHAIN_TX, // Perform a specific on-chain transaction
        ONCHAIN_HOLD_ERC20, // Hold a minimum amount of an ERC-20 token
        ONCHAIN_HOLD_ERC721 // Hold a specific ERC-721 NFT
    }

    // Supported NFT standards for Merkle-settled NFT rewards
    enum NFTStandard {
        ERC721, // tokenId is a specific NFT; amount is implicitly 1
        ERC1155 // tokenId is an id; amount is the quantity
    }

    // How a campaign's ERC20 reward is settled. A campaign commits to exactly one mode
    // (mutually exclusive, chosen once in Draft): UNSET is the initial state before any
    // settlement path has been configured; MERKLE is the existing off-chain-computed +
    // Merkle-proof-claimed path; RANK_TIERED and SCORE_TIERED are on-chain-computed, dispute-free
    // settlement paths requiring no off-chain root at all -- see docs/REWARD_SYSTEM.md.
    enum ERC20SettlementMode {
        UNSET,
        MERKLE,
        RANK_TIERED,
        SCORE_TIERED
    }

    // --- Structs ---
    struct CampaignTask {
        TaskType taskType;
        string description;
        bytes verificationData; // Use bytes for robust encoding/decoding
        bool isOptional;
    }

    // Off-chain / "other" reward (whitelist spot, physical prize, etc.). Informational only —
    // there is no on-chain payout; fulfillment is the host's responsibility off-chain.
    struct OffChainReward {
        bool enabled;
        string rewardDescription; // Description of off-chain reward
        bytes rewardMetadata; // Additional metadata (e.g., JSON)
    }

    // Reward tier keyed by completion rank (1-indexed, inclusive range). Ranks are assigned by
    // completion ORDER (whoever finished all required tasks first), not claim order, so there is
    // no MEV race once claims open post-Ended.
    struct RankTier {
        uint256 startRank;
        uint256 endRank;
        uint256 amount;
    }

    // Reward tier keyed by a minimum participant score (host-defined points-per-task, summed from
    // on-chain-tracked task completions). Tiers form a "staircase": a participant qualifies for the
    // highest-threshold tier their score meets or exceeds. Configured as a strictly-descending list
    // by minScore so the lookup is well-defined and gas-safe regardless of participant count (no
    // global sort needed -- each participant's tier is a pure function of their own score).
    struct ScoreTier {
        uint256 minScore;
        uint256 amount;
    }

    struct Campaign {
        uint256 id;
        string name;
        address host;
        uint256 startTime;
        uint256 endTime;
        CampaignStatus status;
        CampaignTask[] tasks;
        uint224 createdAt;
        uint256 totalParticipants;
    }

    // --- State Variables (Internal to be accessible by inheriting contracts) ---
    uint256 internal _campaignCounter;
    mapping(uint256 => Campaign) internal _campaigns;
    mapping(address => mapping(uint256 => mapping(uint256 => bool))) internal _participantTaskCompletion;
    mapping(address => mapping(uint256 => bool)) internal _participantClaimedReward;
    mapping(address => uint256[]) internal _hostCampaigns;
    mapping(address => mapping(uint256 => bool)) internal _hasParticipated;
    mapping(uint256 => uint256) internal _maxParticipants; // campaignId => cap (0 = unlimited)

    // Security tracking mappings
    mapping(address => uint256) internal _lastActivityTime;
    mapping(address => uint256) internal _userCampaignCount;
    mapping(address => uint256) internal _suspiciousActivityScore;

    // Off-chain reward config (informational; no on-chain payout)
    mapping(uint256 => OffChainReward) internal _offChainReward;

    // Signed task-completion attestation state: participant => campaignId => taskIndex => version.
    // 0 means no attestation has ever been applied; each accepted signature bumps this by 1.
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _taskAttestationVersion;

    // --- Merkle settlement state (post-campaign ERC20 reward distribution) ---
    // Rewards are escrowed in the contract; after the campaign ends, the host publishes a
    // Merkle root of (account => amount) allocations computed off-chain, and participants
    // claim against it. This removes the live-claim front-running/silent-zero/host-pull risks.
    mapping(uint256 => address) internal _erc20RewardToken; // campaignId => ERC20 reward token (0 = none)
    mapping(uint256 => uint256) internal _erc20Escrowed; // campaignId => total ERC20 escrowed
    mapping(uint256 => uint256) internal _erc20Distributed; // campaignId => total ERC20 claimed
    mapping(uint256 => bytes32) internal _erc20MerkleRoot; // campaignId => settlement root
    mapping(uint256 => uint64) internal _erc20RootSetAt; // campaignId => timestamp root was last (re-)published
    mapping(uint256 => mapping(address => bool)) internal _erc20SettlementClaimed; // campaignId => account => claimed
    mapping(uint256 => uint64) internal _campaignClosedAt; // campaignId => close timestamp (grace start)
    mapping(uint256 => bool) internal _erc20Swept; // campaignId => unclaimed funds reclaimed by host

    // --- Multi-standard NFT (ERC721 + ERC1155) Merkle settlement ---
    // All root/leaf-claimed/escrow-bookkeeping STATE lives in the separately-deployed
    // NFTSettlementModule (its own EIP-170 budget). Web3Campaigns retains all NFT CUSTODY (it alone
    // implements ERC721Holder/ERC1155Holder) and pins each campaign to the module instance that was
    // current at its FIRST deposit -- not at first root-set, since escrow bookkeeping starts
    // accumulating at deposit time, which can precede any root ever being published. See
    // IWeb3CampaignsForNFTModule.sol / NFTSettlementModule.sol.
    address internal _nftModule; // trusted contract allowed to call executeNFTTransferOut
    mapping(uint256 => address) internal _campaignNFTModule; // campaignId => pinned module (0 = unpinned)
    // Entrypoint-side NFT custody ledger: campaignId => token => tokenId => units escrowed under that
    // campaign (1 per ERC721 id, the deposited amount per ERC1155 id). Credited on deposit, debited by
    // executeNFTTransferOut with checked arithmetic, so a module -- even a rogue one an admin
    // registers later and pins to a fresh campaign -- can only ever move NFTs escrowed under the
    // campaign it is pinned to. Parity with the ERC20 path's per-campaign _erc20Escrowed ledger.
    mapping(uint256 => mapping(address => mapping(uint256 => uint256))) internal _nftCustody;

    // --- On-chain reward settlement (dispute-free alternative to Merkle settlement) ---
    // All tier/score/rank STATE lives in the separately-deployed OnChainRewardModule (its own
    // EIP-170 budget -- this feature didn't fit in Web3Campaigns' own bytecode alongside everything
    // else; see docs/NEXT_STEPS.md / TEST_AND_BUILD.md for the full story). Web3Campaigns itself
    // only keeps the mode flag (needed cheaply, locally, to gate claimERC20's Merkle-path check) and
    // the module's registered address. A campaign picks exactly one ERC20SettlementMode; the module
    // is the one that actually enforces "one mode per campaign" and pushes the chosen mode here via
    // the trusted setSettlementMode callback.
    mapping(uint256 => ERC20SettlementMode) internal _erc20SettlementMode; // campaignId => mode
    address internal _onChainRewardModule; // trusted contract allowed to call setSettlementMode/payOnChainReward
    // The OnChainRewardModule instance pinned as authoritative for a campaign, recorded the first
    // time on-chain settlement is set up for it. Distinct from the global _onChainRewardModule so a
    // later rotation of the global module cannot retroactively change who governs an existing campaign.
    mapping(uint256 => address) internal _campaignRewardModule; // campaignId => pinned module (0 = unpinned)

    // Trusted contract allowed to compute the protocol fee skimmed at fundCampaignERC20 (0 = no fee,
    // the default). Admin-rotatable, same pattern as _onChainRewardModule -- but unlike that module,
    // NO per-campaign pinning is needed here, since fee computation has no persistent per-campaign
    // state to desync across a rotation (see IFeeModule.sol for the full rationale).
    address internal _feeModule;

    // Destination for withdrawETH -- a stored, admin-settable treasury rather than an arbitrary
    // per-call recipient, so an admin key cannot send contract ETH to an unbounded address (closes
    // the arbitrary-send-eth surface, see docs/SECURITY_FINDINGS.md #10). address(0) until set;
    // withdrawETH reverts while unset.
    address internal _treasury;

    // Events (can be defined here or in the main contract)
    event CampaignCreated(
        uint256 indexed campaignId, address indexed host, string name, uint256 startTime, uint256 endTime
    );
    event TaskAddedToCampaign(
        uint256 indexed campaignId, uint256 indexed taskId, TaskType taskType, string description
    );
    event CampaignStatusUpdated(uint256 indexed campaignId, CampaignStatus newStatus);
    event ParticipantTaskCompleted(uint256 indexed campaignId, address indexed participant, uint256 indexed taskId);

    //Events for Security Purposes
    event EmergencyPause(address indexed admin, uint256 timestamp);
    event EmergencyUnpause(address indexed admin, uint256 timestamp);
    event SecurityViolationDetected(address indexed user, string reason);
    event SuspiciousActivity(address indexed user, string activity);
    event AccountFlagged(address indexed user, uint256 score, address indexed moderator);
    event FundsReceived(address indexed sender, uint256 amount);
    event EtherWithdrawn(address indexed to, uint256 amount);
    event TreasuryUpdated(address indexed treasury);
    event MaxParticipantsUpdated(uint256 indexed campaignId, uint256 maxParticipants);
    // Settler fallback events -- always paired with the normal state-change event they ride along
    // with (ERC20MerkleRootSet / CampaignStatusUpdated), so indexers get both "what changed" and
    // "a settler, not the host, changed it" without a schema fork.
    event FallbackRootPublished(uint256 indexed campaignId, address indexed settler);
    event FallbackClosed(uint256 indexed campaignId, address indexed settler);

    event OffChainRewardConfigured(uint256 indexed campaignId, string description);
    event BatchTasksVerified(uint256 indexed campaignId, uint256 count);
    event BatchTasksAdded(uint256 indexed campaignId, uint256 count);
    event CampaignCancelled(uint256 indexed campaignId, address indexed host, uint256 refundedERC20);
    event TaskVerifiedWithSignature(
        uint256 indexed campaignId,
        address indexed participant,
        uint256 indexed taskIndex,
        bool completed,
        uint256 version,
        address signer
    );

    // Merkle Settlement Events
    event ERC20RewardConfigured(uint256 indexed campaignId, address indexed token);
    event CampaignFundedERC20(uint256 indexed campaignId, address indexed funder, uint256 amount);
    event ERC20MerkleRootSet(uint256 indexed campaignId, bytes32 merkleRoot);
    event ERC20RewardClaimed(uint256 indexed campaignId, address indexed account, uint256 amount);
    event UnclaimedERC20Swept(uint256 indexed campaignId, address indexed to, uint256 amount);
    event NFTRewardsDeposited(uint256 indexed campaignId, address indexed token, NFTStandard standard, uint256 count);
    // NFTMerkleRootSet / NFTRewardClaimed / UnclaimedNFTsWithdrawn now live on NFTSettlementModule.
    event NFTModuleUpdated(address indexed module);
    // Emitted the first time a campaign is bound to a specific NFTSettlementModule instance.
    event NFTModulePinned(uint256 indexed campaignId, address indexed module);

    // On-Chain Reward Tier Events
    event TaskPointsSet(uint256 indexed campaignId, uint256 count);
    event RankTiersConfigured(uint256 indexed campaignId, uint256 tierCount);
    event ScoreTiersConfigured(uint256 indexed campaignId, uint256 tierCount);
    event ERC20RewardClaimedOnChain(
        uint256 indexed campaignId, address indexed account, uint256 amount, uint256 rankOrScore
    );
    event OnChainRewardModuleUpdated(address indexed module);
    // Emitted the first time a campaign is bound to a specific OnChainRewardModule instance.
    event RewardModulePinned(uint256 indexed campaignId, address indexed module);

    // Protocol Fee Events
    event FeeModuleUpdated(address indexed module);
    event ProtocolFeeCollected(uint256 indexed campaignId, address indexed treasury, uint256 feeAmount);

    // --- Modifiers ---
    modifier onlyHost(uint256 _campaignId) virtual {
        if (_campaigns[_campaignId].id == 0) {
            revert Web3Campaigns__CampaignNotFound();
        }
        if (_campaigns[_campaignId].host != msg.sender) {
            revert Web3Campaigns__CallerIsNotHost();
        }
        _;
    }

    modifier campaignTimeValid(uint256 _campaignId) {
        Campaign storage campaign = _campaigns[_campaignId];
        if (block.timestamp < campaign.startTime || block.timestamp > campaign.endTime) {
            revert Web3Campaigns__NotInActivePeriod();
        }
        _;
    }

    /**
     * @notice Validate campaign parameters for security
     */
    function _validateCampaignParams(uint256 _startTime, uint256 _endTime) internal view {
        if (_startTime <= block.timestamp) {
            revert Web3Campaigns__CampaignStartTimeNotYetStarted();
        }
        if (_endTime <= _startTime) {
            revert Web3Campaigns__InvalidCampaignDuration();
        }
        if (_endTime - _startTime < MIN_CAMPAIGN_DURATION) {
            revert Web3Campaigns__InvalidCampaignDuration();
        }
        if (_endTime - _startTime > MAX_CAMPAIGN_DURATION) {
            revert Web3Campaigns__InvalidCampaignDuration();
        }
    }

    /**
     * @notice Rate limiting check
     */
    function _checkRateLimit(address _user) internal {
        if (block.timestamp - _lastActivityTime[_user] < RATE_LIMIT_COOLDOWN) revert Web3Campaigns__RateLimited();
        _lastActivityTime[_user] = block.timestamp;
    }
}
