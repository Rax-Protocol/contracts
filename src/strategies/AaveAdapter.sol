// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategyAdapter.sol";

/**
 * @title MockAavePool
 * @notice Minimal interface for Aave V3 Pool
 */
interface IAavePool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
    function getReserveData(address asset) external view returns (
        uint256 configuration,
        uint128 liquidityIndex,
        uint128 currentLiquidityRate,
        uint128 variableBorrowIndex,
        uint128 currentVariableBorrowRate,
        uint128 currentStableBorrowRate,
        uint40 lastUpdateTimestamp,
        uint16 id,
        address aTokenAddress,
        address stableDebtTokenAddress,
        address variableDebtTokenAddress,
        address interestRateStrategyAddress,
        uint128 accruedToTreasury,
        uint128 unbacked,
        uint128 isolationModeTotalDebt
    );
}

/**
 * @title AaveAdapter
 * @notice Strategy adapter for Aave V3 lending
 * @dev Deposits assets into Aave and earns supply APY
 */
contract AaveAdapter is BaseStrategyAdapter {
    using SafeERC20 for IERC20;

    /// @notice Aave V3 Pool address
    address public immutable override protocol;

    /// @notice aToken address for the asset
    address public aToken;

    /// @notice Last recorded APY (in basis points)
    uint256 private _cachedAPY;

    constructor(
        address _asset,
        address _vault,
        address _owner,
        address _aavePool,
        address _aToken
    ) BaseStrategyAdapter("Aave V3", _asset, _vault, _owner) {
        require(_aavePool != address(0), "Invalid pool");
        require(_aToken != address(0), "Invalid aToken");
        protocol = _aavePool;
        aToken = _aToken;
    }

    function totalAssets() external view override returns (uint256) {
        if (aToken == address(0)) return 0;
        return IERC20(aToken).balanceOf(address(this));
    }

    function estimatedAPY() external view override returns (uint256) {
        // In production, calculate from currentLiquidityRate
        return _cachedAPY;
    }

    function deposit(uint256 amount) external override onlyVault returns (uint256) {
        IERC20(asset).safeTransferFrom(vault, address(this), amount);
        IERC20(asset).approve(protocol, amount);
        
        uint256 balBefore = IERC20(aToken).balanceOf(address(this));
        IAavePool(protocol).supply(asset, amount, address(this), 0);
        uint256 balAfter = IERC20(aToken).balanceOf(address(this));
        
        return balAfter - balBefore;
    }

    function withdraw(uint256 amount) external override onlyVault returns (uint256) {
        uint256 balBefore = IERC20(asset).balanceOf(vault);
        IAavePool(protocol).withdraw(asset, amount, vault);
        uint256 balAfter = IERC20(asset).balanceOf(vault);
        
        return balAfter - balBefore;
    }

    function harvest() external override onlyVault returns (uint256) {
        // Aave auto-compounds, no explicit harvest needed
        // But we update APY cache here
        _updateAPY();
        return 0;
    }

    function emergencyWithdraw() external override onlyVault returns (uint256) {
        uint256 balance = IERC20(aToken).balanceOf(address(this));
        if (balance > 0) {
            return IAavePool(protocol).withdraw(asset, type(uint256).max, vault);
        }
        return 0;
    }

    function isHealthy() external view override returns (bool) {
        return aToken != address(0) && IERC20(aToken).balanceOf(address(this)) > 0;
    }

    function _updateAPY() internal {
        try IAavePool(protocol).getReserveData(asset) returns (
            uint256,
            uint128,
            uint128 currentLiquidityRate,
            uint128, uint128, uint128, uint40, uint16,
            address, address, address, address, uint128, uint128, uint128
        ) {
            // Convert ray (1e27) to bps
            _cachedAPY = currentLiquidityRate / 1e23;
        } catch {
            // Keep existing cache
        }
    }
}
