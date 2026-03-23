// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

/**
 * @title IStrategyAdapter
 * @notice Interface for DeFi protocol strategy adapters
 * @dev Each adapter wraps a specific DeFi protocol (Aave, Compound, etc.)
 */
interface IStrategyAdapter {
    /// @notice Returns the name of the strategy/protocol
    function name() external view returns (string memory);

    /// @notice Returns the address of the underlying protocol
    function protocol() external view returns (address);

    /// @notice Returns the asset token this strategy accepts
    function asset() external view returns (address);

    /// @notice Returns the current value of assets deployed in this strategy
    function totalAssets() external view returns (uint256);

    /// @notice Returns the current APY estimate (in basis points, e.g., 500 = 5%)
    function estimatedAPY() external view returns (uint256);

    /// @notice Deposits assets into the strategy
    /// @param amount Amount of asset tokens to deposit
    /// @return sharesOrReceipt Amount of shares/receipt tokens received
    function deposit(uint256 amount) external returns (uint256 sharesOrReceipt);

    /// @notice Withdraws assets from the strategy
    /// @param amount Amount of assets to withdraw
    /// @return actualAmount Actual amount withdrawn (may differ due to slippage)
    function withdraw(uint256 amount) external returns (uint256 actualAmount);

    /// @notice Harvests any pending rewards and reinvests
    /// @return harvested Amount of rewards harvested (in asset terms)
    function harvest() external returns (uint256 harvested);

    /// @notice Emergency withdrawal - pulls all funds regardless of losses
    /// @return recovered Amount of assets recovered
    function emergencyWithdraw() external returns (uint256 recovered);

    /// @notice Checks if the strategy is healthy and operational
    function isHealthy() external view returns (bool);
}
