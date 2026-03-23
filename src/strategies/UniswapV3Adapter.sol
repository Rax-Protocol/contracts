// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import "./BaseStrategyAdapter.sol";

/**
 * @title INonfungiblePositionManager
 * @notice Minimal interface for Uniswap V3 Position Manager
 */
interface INonfungiblePositionManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function mint(MintParams calldata params) external payable returns (
        uint256 tokenId,
        uint128 liquidity,
        uint256 amount0,
        uint256 amount1
    );

    function decreaseLiquidity(DecreaseLiquidityParams calldata params) external payable returns (
        uint256 amount0,
        uint256 amount1
    );

    function collect(CollectParams calldata params) external payable returns (
        uint256 amount0,
        uint256 amount1
    );

    function positions(uint256 tokenId) external view returns (
        uint96 nonce,
        address operator,
        address token0,
        address token1,
        uint24 fee,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 feeGrowthInside0LastX128,
        uint256 feeGrowthInside1LastX128,
        uint128 tokensOwed0,
        uint128 tokensOwed1
    );

    function burn(uint256 tokenId) external;
}

/**
 * @title UniswapV3Adapter
 * @notice Strategy adapter for Uniswap V3 liquidity provision
 * @dev Manages a single concentrated liquidity position
 */
contract UniswapV3Adapter is BaseStrategyAdapter, IERC721Receiver {
    using SafeERC20 for IERC20;

    /// @notice Uniswap V3 Position Manager
    address public immutable override protocol;

    /// @notice Second token in the pair
    address public token1;

    /// @notice Pool fee tier (500 = 0.05%, 3000 = 0.3%, 10000 = 1%)
    uint24 public fee;

    /// @notice Current position token ID
    uint256 public positionId;

    /// @notice Position tick range
    int24 public tickLower;
    int24 public tickUpper;

    /// @notice Cached APY estimate
    uint256 private _cachedAPY;

    constructor(
        address _asset,
        address _token1,
        address _vault,
        address _owner,
        address _positionManager,
        uint24 _fee,
        int24 _tickLower,
        int24 _tickUpper
    ) BaseStrategyAdapter("Uniswap V3", _asset, _vault, _owner) {
        require(_positionManager != address(0), "Invalid manager");
        require(_token1 != address(0), "Invalid token1");
        
        protocol = _positionManager;
        token1 = _token1;
        fee = _fee;
        tickLower = _tickLower;
        tickUpper = _tickUpper;
    }

    function totalAssets() external view override returns (uint256) {
        if (positionId == 0) return IERC20(asset).balanceOf(address(this));
        
        // Get position liquidity and estimate value
        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(protocol).positions(positionId);
        
        // Simplified: assume liquidity translates roughly to token0 amount
        // In production, use proper price calculation
        return uint256(liquidity) + IERC20(asset).balanceOf(address(this));
    }

    function estimatedAPY() external view override returns (uint256) {
        return _cachedAPY;
    }

    function deposit(uint256 amount) external override onlyVault returns (uint256) {
        IERC20(asset).safeTransferFrom(vault, address(this), amount);
        
        // For simplicity, we hold as idle until rebalanced
        // In production, mint or increase liquidity position
        return amount;
    }

    function withdraw(uint256 amount) external override onlyVault returns (uint256) {
        uint256 idle = IERC20(asset).balanceOf(address(this));
        
        if (idle >= amount) {
            IERC20(asset).safeTransfer(vault, amount);
            return amount;
        }
        
        // Need to decrease liquidity
        if (positionId > 0) {
            _decreaseLiquidity(amount - idle);
        }
        
        uint256 available = IERC20(asset).balanceOf(address(this));
        uint256 toSend = available > amount ? amount : available;
        IERC20(asset).safeTransfer(vault, toSend);
        
        return toSend;
    }

    function harvest() external override onlyVault returns (uint256) {
        if (positionId == 0) return 0;
        
        // Collect fees
        INonfungiblePositionManager.CollectParams memory params = INonfungiblePositionManager.CollectParams({
            tokenId: positionId,
            recipient: address(this),
            amount0Max: type(uint128).max,
            amount1Max: type(uint128).max
        });
        
        (uint256 amount0, uint256 amount1) = INonfungiblePositionManager(protocol).collect(params);
        
        // Transfer harvested asset to vault
        if (amount0 > 0) {
            IERC20(asset).safeTransfer(vault, amount0);
        }
        
        return amount0;
    }

    function emergencyWithdraw() external override onlyVault returns (uint256) {
        if (positionId > 0) {
            _decreaseLiquidity(type(uint128).max);
            try INonfungiblePositionManager(protocol).burn(positionId) {} catch {}
            positionId = 0;
        }
        
        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance > 0) {
            IERC20(asset).safeTransfer(vault, balance);
        }
        
        return balance;
    }

    function isHealthy() external view override returns (bool) {
        return IERC20(asset).balanceOf(address(this)) > 0 || positionId > 0;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure override returns (bytes4) {
        return this.onERC721Received.selector;
    }

    function _decreaseLiquidity(uint256 amount) internal {
        if (positionId == 0) return;
        
        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(protocol).positions(positionId);
        
        uint128 toRemove = amount > liquidity ? liquidity : uint128(amount);
        
        if (toRemove > 0) {
            INonfungiblePositionManager.DecreaseLiquidityParams memory params = INonfungiblePositionManager.DecreaseLiquidityParams({
                tokenId: positionId,
                liquidity: toRemove,
                amount0Min: 0,
                amount1Min: 0,
                deadline: block.timestamp
            });
            
            INonfungiblePositionManager(protocol).decreaseLiquidity(params);
            
            // Collect the tokens
            INonfungiblePositionManager.CollectParams memory collectParams = INonfungiblePositionManager.CollectParams({
                tokenId: positionId,
                recipient: address(this),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            });
            
            INonfungiblePositionManager(protocol).collect(collectParams);
        }
    }

    /// @notice Updates tick range (admin only)
    function setTickRange(int24 _tickLower, int24 _tickUpper) external onlyOwner {
        tickLower = _tickLower;
        tickUpper = _tickUpper;
    }

    /// @notice Sets estimated APY (admin only, for display)
    function setEstimatedAPY(uint256 apyBps) external onlyOwner {
        _cachedAPY = apyBps;
    }
}
