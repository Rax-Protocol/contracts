// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../interfaces/IStrategyAdapter.sol";
import "./BaseStrategyAdapter.sol";

/**
 * @title MockStrategy
 * @notice Mock strategy for testnet deployment
 * @dev Simulates yield by slowly accruing value
 */
contract MockStrategy is BaseStrategyAdapter {
    using SafeERC20 for IERC20;

    address public immutable override protocol;
    uint256 public deposited;
    uint256 public simulatedYield;
    uint256 public lastHarvest;
    uint256 public apyBps;

    constructor(
        string memory _name,
        address _asset,
        address _vault,
        address _owner,
        uint256 _apyBps
    ) BaseStrategyAdapter(_name, _asset, _vault, _owner) {
        protocol = address(this);
        apyBps = _apyBps;
        lastHarvest = block.timestamp;
    }

    function totalAssets() external view override returns (uint256) {
        return deposited + _pendingYield();
    }

    function estimatedAPY() external view override returns (uint256) {
        return apyBps;
    }

    function deposit(uint256 amount) external override onlyVault returns (uint256) {
        IERC20(asset).safeTransferFrom(vault, address(this), amount);
        deposited += amount;
        return amount;
    }

    function withdraw(uint256 amount) external override onlyVault returns (uint256) {
        uint256 pending = _pendingYield();
        uint256 total = deposited + pending;
        uint256 toWithdraw = amount > total ? total : amount;
        
        if (pending > 0) {
            simulatedYield += pending;
            lastHarvest = block.timestamp;
        }
        
        deposited = deposited > toWithdraw ? deposited - toWithdraw : 0;
        IERC20(asset).safeTransfer(vault, toWithdraw);
        
        return toWithdraw;
    }

    function harvest() external override onlyVault returns (uint256) {
        uint256 pending = _pendingYield();
        if (pending > 0) {
            simulatedYield += pending;
            deposited += pending; // Compound the yield
            lastHarvest = block.timestamp;
        }
        return pending;
    }

    function emergencyWithdraw() external override onlyVault returns (uint256) {
        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance > 0) {
            IERC20(asset).safeTransfer(vault, balance);
        }
        deposited = 0;
        return balance;
    }

    function isHealthy() external view override returns (bool) {
        return true;
    }

    function _pendingYield() internal view returns (uint256) {
        if (deposited == 0) return 0;
        uint256 timePassed = block.timestamp - lastHarvest;
        // APY accrual: deposited * apyBps * timePassed / (10000 * 365 days)
        return (deposited * apyBps * timePassed) / (10000 * 365 days);
    }

    function setAPY(uint256 _apyBps) external onlyOwner {
        apyBps = _apyBps;
    }

    // Simulate adding yield (for testing)
    function addYield(uint256 amount) external onlyOwner {
        simulatedYield += amount;
        deposited += amount;
    }
}
