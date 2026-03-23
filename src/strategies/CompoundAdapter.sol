// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategyAdapter.sol";

/**
 * @title IComet
 * @notice Minimal interface for Compound V3 (Comet)
 */
interface IComet {
    function supply(address asset, uint256 amount) external;
    function withdraw(address asset, uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function baseToken() external view returns (address);
    function getSupplyRate(uint256 utilization) external view returns (uint64);
    function getUtilization() external view returns (uint256);
}

/**
 * @title CompoundAdapter
 * @notice Strategy adapter for Compound V3 (Comet)
 * @dev Supplies base asset to Compound and earns supply interest
 */
contract CompoundAdapter is BaseStrategyAdapter {
    using SafeERC20 for IERC20;

    /// @notice Compound V3 Comet address
    address public immutable override protocol;

    /// @notice Cached APY in basis points
    uint256 private _cachedAPY;

    constructor(
        address _asset,
        address _vault,
        address _owner,
        address _comet
    ) BaseStrategyAdapter("Compound V3", _asset, _vault, _owner) {
        require(_comet != address(0), "Invalid comet");
        protocol = _comet;
    }

    function totalAssets() external view override returns (uint256) {
        return IComet(protocol).balanceOf(address(this));
    }

    function estimatedAPY() external view override returns (uint256) {
        return _cachedAPY;
    }

    function deposit(uint256 amount) external override onlyVault returns (uint256) {
        IERC20(asset).safeTransferFrom(vault, address(this), amount);
        IERC20(asset).approve(protocol, amount);
        
        uint256 balBefore = IComet(protocol).balanceOf(address(this));
        IComet(protocol).supply(asset, amount);
        uint256 balAfter = IComet(protocol).balanceOf(address(this));
        
        return balAfter - balBefore;
    }

    function withdraw(uint256 amount) external override onlyVault returns (uint256) {
        uint256 balBefore = IERC20(asset).balanceOf(vault);
        IComet(protocol).withdraw(asset, amount);
        IERC20(asset).safeTransfer(vault, IERC20(asset).balanceOf(address(this)));
        uint256 balAfter = IERC20(asset).balanceOf(vault);
        
        return balAfter - balBefore;
    }

    function harvest() external override onlyVault returns (uint256) {
        // Compound V3 auto-compounds
        _updateAPY();
        return 0;
    }

    function emergencyWithdraw() external override onlyVault returns (uint256) {
        uint256 balance = IComet(protocol).balanceOf(address(this));
        if (balance > 0) {
            IComet(protocol).withdraw(asset, balance);
            uint256 recovered = IERC20(asset).balanceOf(address(this));
            IERC20(asset).safeTransfer(vault, recovered);
            return recovered;
        }
        return 0;
    }

    function isHealthy() external view override returns (bool) {
        return IComet(protocol).balanceOf(address(this)) > 0 || 
               IERC20(asset).balanceOf(address(this)) > 0;
    }

    function _updateAPY() internal {
        try IComet(protocol).getUtilization() returns (uint256 utilization) {
            try IComet(protocol).getSupplyRate(utilization) returns (uint64 supplyRate) {
                // Convert per-second rate to annual bps
                // supplyRate is in 1e18 per second
                _cachedAPY = (uint256(supplyRate) * 365 days) / 1e14;
            } catch {}
        } catch {}
    }
}
