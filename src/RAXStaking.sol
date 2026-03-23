// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title RAXStaking
 * @notice Stake RAX tokens with lock durations to earn boosted rewards.
 * @dev Based on the Synthetix StakingRewards pattern — the most battle-tested
 *      staking design in DeFi. Extended with time-locked positions and boost multipliers.
 *
 * Lock durations & boosts:
 *   - 7 days:   1.0x (base)
 *   - 30 days:  1.5x
 *   - 90 days:  2.0x
 *   - 180 days: 3.0x
 *
 * Rewards are distributed per-second across all stakers, weighted by their
 * boosted stake amount. The owner funds reward periods by calling notifyRewardAmount().
 */
contract RAXStaking is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    /* ══════════ State ══════════ */

    IERC20 public immutable stakingToken;   // RAX token
    IERC20 public immutable rewardsToken;   // RAX token (same token for self-staking)

    // Reward accounting (Synthetix pattern)
    uint256 public rewardRate;              // Rewards per second
    uint256 public rewardsDuration;         // Current reward period length
    uint256 public periodFinish;            // When current reward period ends
    uint256 public lastUpdateTime;          // Last time rewards were calculated
    uint256 public rewardPerTokenStored;    // Accumulated reward per boosted token

    // Global totals
    uint256 public totalBoostedSupply;      // Sum of all (amount * boost) across all stakes

    // Lock duration options: index => seconds
    uint256 public constant LOCK_7D   = 7 days;
    uint256 public constant LOCK_30D  = 30 days;
    uint256 public constant LOCK_90D  = 90 days;
    uint256 public constant LOCK_180D = 180 days;

    // Boost multipliers (basis points, 10000 = 1.0x)
    uint256 public constant BOOST_7D   = 10000;  // 1.0x
    uint256 public constant BOOST_30D  = 15000;  // 1.5x
    uint256 public constant BOOST_90D  = 20000;  // 2.0x
    uint256 public constant BOOST_180D = 30000;  // 3.0x

    // Per-user state
    struct StakePosition {
        uint256 amount;         // RAX staked
        uint256 boostedAmount;  // amount * boost / 10000
        uint256 lockEnd;        // Timestamp when lock expires
        uint256 lockDuration;   // Duration chosen (seconds)
        uint256 boostBps;       // Boost multiplier in bps
    }

    mapping(address => StakePosition[]) public positions;
    mapping(address => uint256) public userRewardPerTokenPaid;
    mapping(address => uint256) public rewards;          // Accumulated unclaimed rewards
    mapping(address => uint256) public userBoostedTotal;  // Sum of boosted amounts for user

    // Stats
    uint256 public totalStaked;       // Raw total RAX staked (without boost)
    uint256 public totalStakers;      // Number of unique stakers
    mapping(address => bool) private isStaker;

    /* ══════════ Events ══════════ */

    event Staked(address indexed user, uint256 amount, uint256 lockDuration, uint256 boostBps, uint256 positionIndex);
    event Withdrawn(address indexed user, uint256 amount, uint256 positionIndex);
    event RewardPaid(address indexed user, uint256 reward);
    event RewardAdded(uint256 reward, uint256 duration);
    event EmergencyWithdrawn(address indexed user, uint256 amount, uint256 positionIndex);

    /* ══════════ Constructor ══════════ */

    constructor(address _stakingToken, address _rewardsToken) Ownable(msg.sender) {
        require(_stakingToken != address(0), "Invalid staking token");
        require(_rewardsToken != address(0), "Invalid rewards token");
        stakingToken = IERC20(_stakingToken);
        rewardsToken = IERC20(_rewardsToken);
    }

    /* ══════════ Views ══════════ */

    function lastTimeRewardApplicable() public view returns (uint256) {
        return block.timestamp < periodFinish ? block.timestamp : periodFinish;
    }

    function rewardPerToken() public view returns (uint256) {
        if (totalBoostedSupply == 0) {
            return rewardPerTokenStored;
        }
        return rewardPerTokenStored + (
            (lastTimeRewardApplicable() - lastUpdateTime) * rewardRate * 1e18 / totalBoostedSupply
        );
    }

    function earned(address account) public view returns (uint256) {
        return (
            userBoostedTotal[account] * (rewardPerToken() - userRewardPerTokenPaid[account]) / 1e18
        ) + rewards[account];
    }

    function getPositionCount(address account) external view returns (uint256) {
        return positions[account].length;
    }

    function getPosition(address account, uint256 index) external view returns (
        uint256 amount, uint256 boostedAmount, uint256 lockEnd, uint256 lockDuration, uint256 boostBps
    ) {
        StakePosition storage pos = positions[account][index];
        return (pos.amount, pos.boostedAmount, pos.lockEnd, pos.lockDuration, pos.boostBps);
    }

    function getAllPositions(address account) external view returns (StakePosition[] memory) {
        return positions[account];
    }

    function getUserTotalStaked(address account) external view returns (uint256) {
        uint256 total = 0;
        for (uint256 i = 0; i < positions[account].length; i++) {
            total += positions[account][i].amount;
        }
        return total;
    }

    function getBoostForDuration(uint256 lockDuration) public pure returns (uint256) {
        if (lockDuration >= LOCK_180D) return BOOST_180D;
        if (lockDuration >= LOCK_90D) return BOOST_90D;
        if (lockDuration >= LOCK_30D) return BOOST_30D;
        return BOOST_7D;
    }

    function getAPR() external view returns (uint256) {
        if (totalBoostedSupply == 0 || rewardRate == 0) return 0;
        // APR = (rewardRate * 365 days * 10000) / totalBoostedSupply
        return (rewardRate * 365 days * 10000) / totalBoostedSupply;
    }

    /* ══════════ Staking ══════════ */

    function stake(uint256 amount, uint256 lockDuration) external nonReentrant whenNotPaused updateReward(msg.sender) {
        require(amount > 0, "Cannot stake 0");
        require(
            lockDuration == LOCK_7D || lockDuration == LOCK_30D ||
            lockDuration == LOCK_90D || lockDuration == LOCK_180D,
            "Invalid lock duration"
        );

        uint256 boostBps = getBoostForDuration(lockDuration);
        uint256 boostedAmount = amount * boostBps / 10000;

        stakingToken.safeTransferFrom(msg.sender, address(this), amount);

        positions[msg.sender].push(StakePosition({
            amount: amount,
            boostedAmount: boostedAmount,
            lockEnd: block.timestamp + lockDuration,
            lockDuration: lockDuration,
            boostBps: boostBps
        }));

        totalBoostedSupply += boostedAmount;
        userBoostedTotal[msg.sender] += boostedAmount;
        totalStaked += amount;

        if (!isStaker[msg.sender]) {
            isStaker[msg.sender] = true;
            totalStakers++;
        }

        emit Staked(msg.sender, amount, lockDuration, boostBps, positions[msg.sender].length - 1);
    }

    function withdraw(uint256 positionIndex) external nonReentrant updateReward(msg.sender) {
        require(positionIndex < positions[msg.sender].length, "Invalid position");
        StakePosition storage pos = positions[msg.sender][positionIndex];
        require(pos.amount > 0, "Nothing to withdraw");
        require(block.timestamp >= pos.lockEnd, "Still locked");

        uint256 amount = pos.amount;
        uint256 boostedAmount = pos.boostedAmount;

        // Update totals
        totalBoostedSupply -= boostedAmount;
        userBoostedTotal[msg.sender] -= boostedAmount;
        totalStaked -= amount;

        // Clear position (don't delete to preserve indices)
        pos.amount = 0;
        pos.boostedAmount = 0;

        stakingToken.safeTransfer(msg.sender, amount);

        emit Withdrawn(msg.sender, amount, positionIndex);
    }

    function claimReward() external nonReentrant updateReward(msg.sender) {
        uint256 reward = rewards[msg.sender];
        if (reward > 0) {
            rewards[msg.sender] = 0;
            rewardsToken.safeTransfer(msg.sender, reward);
            emit RewardPaid(msg.sender, reward);
        }
    }

    /// @notice Withdraw + claim in one transaction (for unlocked positions)
    function exit(uint256 positionIndex) external nonReentrant updateReward(msg.sender) {
        require(positionIndex < positions[msg.sender].length, "Invalid position");
        StakePosition storage pos = positions[msg.sender][positionIndex];
        require(pos.amount > 0, "Nothing to withdraw");
        require(block.timestamp >= pos.lockEnd, "Still locked");

        uint256 amount = pos.amount;
        uint256 boostedAmount = pos.boostedAmount;

        totalBoostedSupply -= boostedAmount;
        userBoostedTotal[msg.sender] -= boostedAmount;
        totalStaked -= amount;

        pos.amount = 0;
        pos.boostedAmount = 0;

        stakingToken.safeTransfer(msg.sender, amount);

        uint256 reward = rewards[msg.sender];
        if (reward > 0) {
            rewards[msg.sender] = 0;
            rewardsToken.safeTransfer(msg.sender, reward);
            emit RewardPaid(msg.sender, reward);
        }

        emit Withdrawn(msg.sender, amount, positionIndex);
    }

    /// @notice Emergency withdraw — forfeits all unclaimed rewards
    function emergencyWithdraw(uint256 positionIndex) external nonReentrant {
        require(positionIndex < positions[msg.sender].length, "Invalid position");
        StakePosition storage pos = positions[msg.sender][positionIndex];
        require(pos.amount > 0, "Nothing to withdraw");

        uint256 amount = pos.amount;
        uint256 boostedAmount = pos.boostedAmount;

        totalBoostedSupply -= boostedAmount;
        userBoostedTotal[msg.sender] -= boostedAmount;
        totalStaked -= amount;
        rewards[msg.sender] = 0; // Forfeit rewards

        pos.amount = 0;
        pos.boostedAmount = 0;

        stakingToken.safeTransfer(msg.sender, amount);

        emit EmergencyWithdrawn(msg.sender, amount, positionIndex);
    }

    /* ══════════ Owner: Reward Management ══════════ */

    /// @notice Fund a new reward period. Call this to start or extend rewards.
    /// @param reward Total reward tokens for this period
    /// @param duration Duration of the reward period in seconds
    function notifyRewardAmount(uint256 reward, uint256 duration) external onlyOwner updateReward(address(0)) {
        require(duration > 0, "Duration must be > 0");
        require(reward > 0, "Reward must be > 0");

        rewardsToken.safeTransferFrom(msg.sender, address(this), reward);

        if (block.timestamp >= periodFinish) {
            rewardRate = reward / duration;
        } else {
            uint256 remaining = periodFinish - block.timestamp;
            uint256 leftover = remaining * rewardRate;
            rewardRate = (reward + leftover) / duration;
        }

        require(rewardRate > 0, "Reward rate = 0");

        lastUpdateTime = block.timestamp;
        periodFinish = block.timestamp + duration;
        rewardsDuration = duration;

        emit RewardAdded(reward, duration);
    }

    /// @notice Recover accidentally sent tokens (not staking/reward token while active)
    function recoverERC20(address tokenAddress, uint256 tokenAmount) external onlyOwner {
        require(tokenAddress != address(stakingToken), "Cannot recover staking token");
        IERC20(tokenAddress).safeTransfer(owner(), tokenAmount);
    }

    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }

    /* ══════════ Modifier ══════════ */

    modifier updateReward(address account) {
        rewardPerTokenStored = rewardPerToken();
        lastUpdateTime = lastTimeRewardApplicable();
        if (account != address(0)) {
            rewards[account] = earned(account);
            userRewardPerTokenPaid[account] = rewardPerTokenStored;
        }
        _;
    }
}
