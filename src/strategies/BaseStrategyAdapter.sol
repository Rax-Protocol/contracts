// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "../interfaces/IStrategyAdapter.sol";

/**
 * @title BaseStrategyAdapter
 * @notice Base contract for all strategy adapters
 * @dev Provides common functionality for DeFi protocol integrations
 */
abstract contract BaseStrategyAdapter is IStrategyAdapter, Ownable {
    using SafeERC20 for IERC20;

    /// @notice The vault that owns this adapter
    address public vault;

    /// @notice The underlying asset token
    address public immutable override asset;

    /// @notice Strategy name
    string public override name;

    modifier onlyVault() {
        require(msg.sender == vault, "Only vault");
        _;
    }

    constructor(
        string memory _name,
        address _asset,
        address _vault,
        address _owner
    ) Ownable(_owner) {
        require(_asset != address(0), "Invalid asset");
        require(_vault != address(0), "Invalid vault");
        
        name = _name;
        asset = _asset;
        vault = _vault;
    }

    /// @notice Updates the vault address (admin only)
    function setVault(address _vault) external onlyOwner {
        require(_vault != address(0), "Invalid vault");
        vault = _vault;
    }

    /// @notice Recovers stuck tokens (admin only)
    function recoverToken(address token, uint256 amount) external onlyOwner {
        require(token != asset, "Cannot recover asset");
        IERC20(token).safeTransfer(owner(), amount);
    }
}
