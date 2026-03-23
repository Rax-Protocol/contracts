// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/interfaces/IERC4626.sol";

/**
 * @title IRaxVault
 * @notice Interface for the RAX AI-Managed Vault
 * @dev Extends ERC-4626 with keeper functionality and fee management
 */
interface IRaxVault is IERC4626 {
    // ========== EVENTS ==========
    
    event StrategyAdded(address indexed strategy, uint256 maxExposure);
    event StrategyRemoved(address indexed strategy);
    event StrategyExposureUpdated(address indexed strategy, uint256 newMaxExposure);
    event Rebalanced(address indexed keeper, uint256 timestamp, bytes32 allocationHash);
    event FeesCollected(uint256 managementFee, uint256 performanceFee, address recipient);
    event HighWatermarkUpdated(uint256 oldWatermark, uint256 newWatermark);
    event KeeperUpdated(address indexed oldKeeper, address indexed newKeeper);
    event EmergencyPaused(address indexed by, uint256 timestamp);
    event EmergencyUnpaused(address indexed by, uint256 timestamp);
    event MaxDrawdownHalt(uint256 currentValue, uint256 threshold);

    // ========== STRUCTS ==========

    struct StrategyAllocation {
        address strategy;
        uint256 targetWeight;  // In basis points (10000 = 100%)
        uint256 currentWeight; // Actual current allocation
        uint256 maxExposure;   // Maximum allowed exposure
    }

    struct FeeConfig {
        uint256 managementFeeBps;   // Annual management fee in bps (200 = 2%)
        uint256 performanceFeeBps;  // Performance fee in bps (2000 = 20%)
        uint256 depositFeeBps;      // Entry fee in bps
        uint256 withdrawFeeBps;     // Exit fee in bps (10 = 0.1%)
    }

    // ========== VIEW FUNCTIONS ==========

    /// @notice Returns the current fee configuration
    function feeConfig() external view returns (FeeConfig memory);

    /// @notice Returns the high watermark for performance fee calculation
    function highWatermark() external view returns (uint256);

    /// @notice Returns the authorized keeper address
    function keeper() external view returns (address);

    /// @notice Returns all registered strategies
    function getStrategies() external view returns (address[] memory);

    /// @notice Returns allocation details for a strategy
    function getStrategyAllocation(address strategy) external view returns (StrategyAllocation memory);

    /// @notice Returns the share price at last fee collection
    function lastSharePrice() external view returns (uint256);

    /// @notice Returns timestamp of last fee collection
    function lastFeeCollection() external view returns (uint256);

    /// @notice Checks if the vault is paused
    function paused() external view returns (bool);

    /// @notice Returns the max drawdown threshold (in bps)
    function maxDrawdownBps() external view returns (uint256);

    // ========== KEEPER FUNCTIONS ==========

    /// @notice Rebalances the vault according to new target allocations
    /// @param strategies Array of strategy addresses
    /// @param targetWeights Array of target weights in bps (must sum to 10000)
    function rebalance(
        address[] calldata strategies,
        uint256[] calldata targetWeights
    ) external;

    /// @notice Harvests rewards from all strategies
    function harvestAll() external returns (uint256 totalHarvested);

    // ========== ADMIN FUNCTIONS ==========

    /// @notice Adds a new strategy
    function addStrategy(address strategy, uint256 maxExposure) external;

    /// @notice Removes a strategy (must have 0 allocation first)
    function removeStrategy(address strategy) external;

    /// @notice Updates the keeper address
    function setKeeper(address newKeeper) external;

    /// @notice Collects accrued fees
    function collectFees() external returns (uint256 managementFee, uint256 performanceFee);

    /// @notice Emergency pause - halts all deposits/withdrawals/rebalancing
    function emergencyPause() external;

    /// @notice Resumes operations after pause
    function emergencyUnpause() external;
}
