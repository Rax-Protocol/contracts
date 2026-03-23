// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategyAdapter.sol";

/**
 * @title IAerodromeRouter
 * @notice Minimal interface for Aerodrome Router
 */
interface IAerodromeRouter {
    struct Route {
        address from;
        address to;
        bool stable;
        address factory;
    }

    function addLiquidity(
        address tokenA,
        address tokenB,
        bool stable,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);

    function removeLiquidity(
        address tokenA,
        address tokenB,
        bool stable,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB);
}

/**
 * @title IAerodromeGauge
 * @notice Minimal interface for Aerodrome Gauge
 */
interface IAerodromeGauge {
    function deposit(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function getReward(address account) external;
    function balanceOf(address account) external view returns (uint256);
    function earned(address account) external view returns (uint256);
}

/**
 * @title AerodromeAdapter
 * @notice Strategy adapter for Aerodrome (Base chain DEX)
 * @dev Provides liquidity to Aerodrome pools and stakes in gauges
 */
contract AerodromeAdapter is BaseStrategyAdapter {
    using SafeERC20 for IERC20;

    /// @notice Aerodrome Router
    address public immutable override protocol;

    /// @notice Aerodrome Gauge for staking LP tokens
    address public gauge;

    /// @notice LP token address
    address public lpToken;

    /// @notice Second token in the pair
    address public token1;

    /// @notice Is stable pool
    bool public stable;

    /// @notice AERO reward token
    address public rewardToken;

    /// @notice Cached APY
    uint256 private _cachedAPY;

    constructor(
        address _asset,
        address _token1,
        address _vault,
        address _owner,
        address _router,
        address _gauge,
        address _lpToken,
        address _rewardToken,
        bool _stable
    ) BaseStrategyAdapter("Aerodrome", _asset, _vault, _owner) {
        require(_router != address(0), "Invalid router");
        
        protocol = _router;
        gauge = _gauge;
        lpToken = _lpToken;
        token1 = _token1;
        rewardToken = _rewardToken;
        stable = _stable;
    }

    function totalAssets() external view override returns (uint256) {
        uint256 idle = IERC20(asset).balanceOf(address(this));
        uint256 staked = 0;
        
        if (gauge != address(0)) {
            // LP tokens staked in gauge
            uint256 lpBalance = IAerodromeGauge(gauge).balanceOf(address(this));
            // Simplified: assume LP value ≈ 2x single token contribution
            // In production, calculate from pool reserves
            staked = lpBalance;
        }
        
        return idle + staked;
    }

    function estimatedAPY() external view override returns (uint256) {
        return _cachedAPY;
    }

    function deposit(uint256 amount) external override onlyVault returns (uint256) {
        IERC20(asset).safeTransferFrom(vault, address(this), amount);
        
        // Hold as idle - liquidity provision requires paired tokens
        // In production, implement swap logic or require paired deposits
        return amount;
    }

    function withdraw(uint256 amount) external override onlyVault returns (uint256) {
        uint256 idle = IERC20(asset).balanceOf(address(this));
        
        if (idle >= amount) {
            IERC20(asset).safeTransfer(vault, amount);
            return amount;
        }
        
        // Need to unstake and remove liquidity
        if (gauge != address(0)) {
            uint256 staked = IAerodromeGauge(gauge).balanceOf(address(this));
            if (staked > 0) {
                IAerodromeGauge(gauge).withdraw(staked);
                _removeLiquidity();
            }
        }
        
        uint256 available = IERC20(asset).balanceOf(address(this));
        uint256 toSend = available > amount ? amount : available;
        IERC20(asset).safeTransfer(vault, toSend);
        
        return toSend;
    }

    function harvest() external override onlyVault returns (uint256) {
        if (gauge == address(0)) return 0;
        
        // Claim AERO rewards
        uint256 pending = IAerodromeGauge(gauge).earned(address(this));
        if (pending > 0) {
            IAerodromeGauge(gauge).getReward(address(this));
        }
        
        // Rewards are in AERO token, need to swap to asset in production
        // For now, just return the pending amount as indication
        return pending;
    }

    function emergencyWithdraw() external override onlyVault returns (uint256) {
        // Unstake all from gauge
        if (gauge != address(0)) {
            uint256 staked = IAerodromeGauge(gauge).balanceOf(address(this));
            if (staked > 0) {
                IAerodromeGauge(gauge).withdraw(staked);
            }
        }
        
        // Remove all liquidity
        _removeLiquidity();
        
        // Transfer all asset to vault
        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance > 0) {
            IERC20(asset).safeTransfer(vault, balance);
        }
        
        return balance;
    }

    function isHealthy() external view override returns (bool) {
        return IERC20(asset).balanceOf(address(this)) > 0 || 
               (gauge != address(0) && IAerodromeGauge(gauge).balanceOf(address(this)) > 0);
    }

    function _removeLiquidity() internal {
        if (lpToken == address(0)) return;
        
        uint256 lpBalance = IERC20(lpToken).balanceOf(address(this));
        if (lpBalance == 0) return;
        
        IERC20(lpToken).approve(protocol, lpBalance);
        
        IAerodromeRouter(protocol).removeLiquidity(
            asset,
            token1,
            stable,
            lpBalance,
            0, // amountAMin
            0, // amountBMin
            address(this),
            block.timestamp
        );
    }

    /// @notice Updates gauge address (admin only)
    function setGauge(address _gauge) external onlyOwner {
        gauge = _gauge;
    }

    /// @notice Sets estimated APY (admin only)
    function setEstimatedAPY(uint256 apyBps) external onlyOwner {
        _cachedAPY = apyBps;
    }
}
