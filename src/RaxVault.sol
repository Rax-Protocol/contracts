// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "./interfaces/IStrategyAdapter.sol";
import "./interfaces/IRaxVault.sol";

/**
 * @title RaxVault
 * @notice AI-Managed ERC-4626 Vault with multi-strategy allocation
 * @dev Implements fee collection, keeper-based rebalancing, and emergency controls
 * @author RAX Protocol
 */
contract RaxVault is ERC4626, Ownable2Step, ReentrancyGuard, Pausable, IRaxVault {
    using SafeERC20 for IERC20;

    // ========== STATE VARIABLES ==========

    /// @notice Fee configuration
    FeeConfig private _feeConfig;

    /// @notice High watermark for performance fee (share price)
    uint256 public highWatermark;

    /// @notice Last recorded share price for fee calculation
    uint256 public lastSharePrice;

    /// @notice Timestamp of last fee collection
    uint256 public lastFeeCollection;

    /// @notice Authorized keeper for rebalancing
    address public keeper;

    /// @notice Max drawdown threshold in bps (1500 = 15%)
    uint256 public maxDrawdownBps = 1500;

    /// @notice Initial share price at vault creation
    uint256 public initialSharePrice;

    /// @notice Treasury address for fee collection
    address public treasury;

    /// @notice Registered strategies
    address[] private _strategies;
    mapping(address => bool) public isStrategy;
    mapping(address => StrategyAllocation) private _allocations;

    // ========== CONSTANTS ==========

    uint256 private constant BPS = 10000;
    uint256 private constant YEAR = 365 days;
    uint256 private constant SHARE_DECIMALS = 1e18;

    // ========== CONSTRUCTOR ==========

    constructor(
        IERC20 asset_,
        string memory name_,
        string memory symbol_,
        address owner_,
        address keeper_,
        address treasury_,
        FeeConfig memory feeConfig_
    ) ERC4626(asset_) ERC20(name_, symbol_) Ownable(owner_) {
        require(keeper_ != address(0), "Invalid keeper");
        require(treasury_ != address(0), "Invalid treasury");
        require(feeConfig_.managementFeeBps <= 500, "Mgmt fee too high"); // Max 5%
        require(feeConfig_.performanceFeeBps <= 3000, "Perf fee too high"); // Max 30%

        keeper = keeper_;
        treasury = treasury_;
        _feeConfig = feeConfig_;
        lastFeeCollection = block.timestamp;
        highWatermark = SHARE_DECIMALS; // Start at 1:1
        lastSharePrice = SHARE_DECIMALS;
        initialSharePrice = SHARE_DECIMALS;

        emit KeeperUpdated(address(0), keeper_);
    }

    // ========== MODIFIERS ==========

    modifier onlyKeeper() {
        require(msg.sender == keeper || msg.sender == owner(), "Not keeper");
        _;
    }

    modifier checkDrawdown() {
        _;
        _checkMaxDrawdown();
    }

    // ========== ERC-4626 OVERRIDES ==========

    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        uint256 deployed = 0;
        
        for (uint256 i = 0; i < _strategies.length; i++) {
            deployed += IStrategyAdapter(_strategies[i]).totalAssets();
        }
        
        return idle + deployed;
    }

    function deposit(uint256 assets, address receiver) 
        public 
        override(ERC4626, IERC4626) 
        nonReentrant 
        whenNotPaused 
        returns (uint256 shares) 
    {
        // Apply deposit fee
        uint256 fee = (assets * _feeConfig.depositFeeBps) / BPS;
        uint256 netAssets = assets - fee;
        
        shares = super.deposit(netAssets, receiver);
        
        if (fee > 0) {
            SafeERC20.safeTransferFrom(IERC20(asset()), msg.sender, treasury, fee);
        }
        
        return shares;
    }

    function withdraw(uint256 assets, address receiver, address owner_)
        public
        override(ERC4626, IERC4626)
        nonReentrant
        whenNotPaused
        checkDrawdown
        returns (uint256 shares)
    {
        // Calculate shares needed
        shares = previewWithdraw(assets);
        
        // Apply withdrawal fee
        uint256 fee = (assets * _feeConfig.withdrawFeeBps) / BPS;
        uint256 netAssets = assets - fee;
        
        // Handle allowance if not owner
        if (msg.sender != owner_) {
            _spendAllowance(owner_, msg.sender, shares);
        }
        
        _burn(owner_, shares);
        
        // Ensure enough idle assets
        _ensureLiquidity(assets);
        
        SafeERC20.safeTransfer(IERC20(asset()), receiver, netAssets);
        
        if (fee > 0) {
            SafeERC20.safeTransfer(IERC20(asset()), treasury, fee);
        }
        
        emit Withdraw(msg.sender, receiver, owner_, netAssets, shares);
        
        return shares;
    }

    function redeem(uint256 shares, address receiver, address owner_)
        public
        override(ERC4626, IERC4626)
        nonReentrant
        whenNotPaused
        checkDrawdown
        returns (uint256 assets)
    {
        assets = previewRedeem(shares);
        
        // Apply withdrawal fee
        uint256 fee = (assets * _feeConfig.withdrawFeeBps) / BPS;
        uint256 netAssets = assets - fee;
        
        if (msg.sender != owner_) {
            _spendAllowance(owner_, msg.sender, shares);
        }
        
        _burn(owner_, shares);
        
        _ensureLiquidity(assets);
        
        SafeERC20.safeTransfer(IERC20(asset()), receiver, netAssets);
        
        if (fee > 0) {
            SafeERC20.safeTransfer(IERC20(asset()), treasury, fee);
        }
        
        emit Withdraw(msg.sender, receiver, owner_, netAssets, shares);
        
        return netAssets;
    }

    // ========== KEEPER FUNCTIONS ==========

    function rebalance(
        address[] calldata strategies,
        uint256[] calldata targetWeights
    ) external onlyKeeper nonReentrant whenNotPaused {
        require(strategies.length == targetWeights.length, "Length mismatch");
        
        uint256 totalWeight = 0;
        for (uint256 i = 0; i < targetWeights.length; i++) {
            require(isStrategy[strategies[i]], "Unknown strategy");
            require(targetWeights[i] <= _allocations[strategies[i]].maxExposure, "Exceeds max exposure");
            totalWeight += targetWeights[i];
        }
        require(totalWeight <= BPS, "Weights exceed 100%");
        
        // First, collect all fees before rebalancing
        _collectFees();
        
        uint256 totalValue = totalAssets();
        
        // Withdraw from overweight strategies
        for (uint256 i = 0; i < strategies.length; i++) {
            uint256 targetValue = (totalValue * targetWeights[i]) / BPS;
            uint256 currentValue = IStrategyAdapter(strategies[i]).totalAssets();
            
            if (currentValue > targetValue) {
                uint256 toWithdraw = currentValue - targetValue;
                IStrategyAdapter(strategies[i]).withdraw(toWithdraw);
            }
            
            _allocations[strategies[i]].targetWeight = targetWeights[i];
        }
        
        // Deposit to underweight strategies
        for (uint256 i = 0; i < strategies.length; i++) {
            uint256 targetValue = (totalValue * targetWeights[i]) / BPS;
            uint256 currentValue = IStrategyAdapter(strategies[i]).totalAssets();
            
            if (currentValue < targetValue) {
                uint256 toDeposit = targetValue - currentValue;
                uint256 available = IERC20(asset()).balanceOf(address(this));
                
                if (toDeposit > available) {
                    toDeposit = available;
                }
                
                if (toDeposit > 0) {
                    IERC20(asset()).approve(strategies[i], toDeposit);
                    IStrategyAdapter(strategies[i]).deposit(toDeposit);
                }
            }
        }
        
        // Update current weights
        _updateCurrentWeights();
        
        // Create allocation hash for event
        bytes32 allocHash = keccak256(abi.encode(strategies, targetWeights));
        
        emit Rebalanced(msg.sender, block.timestamp, allocHash);
    }

    function harvestAll() external onlyKeeper nonReentrant returns (uint256 totalHarvested) {
        for (uint256 i = 0; i < _strategies.length; i++) {
            if (IStrategyAdapter(_strategies[i]).isHealthy()) {
                totalHarvested += IStrategyAdapter(_strategies[i]).harvest();
            }
        }
        return totalHarvested;
    }

    // ========== FEE FUNCTIONS ==========

    function collectFees() external onlyKeeper returns (uint256 managementFee, uint256 performanceFee) {
        return _collectFees();
    }

    function _collectFees() internal returns (uint256 managementFee, uint256 performanceFee) {
        uint256 supply = totalSupply();
        if (supply == 0) return (0, 0);
        
        uint256 currentSharePrice = _sharePrice();
        
        // Management fee: accrued since last collection
        uint256 timePassed = block.timestamp - lastFeeCollection;
        uint256 totalValue = totalAssets();
        managementFee = (totalValue * _feeConfig.managementFeeBps * timePassed) / (BPS * YEAR);
        
        // Performance fee: only on gains above high watermark
        if (currentSharePrice > highWatermark) {
            uint256 gain = currentSharePrice - highWatermark;
            uint256 gainValue = (gain * supply) / SHARE_DECIMALS;
            performanceFee = (gainValue * _feeConfig.performanceFeeBps) / BPS;
            
            // Update high watermark
            uint256 oldWatermark = highWatermark;
            highWatermark = currentSharePrice;
            emit HighWatermarkUpdated(oldWatermark, highWatermark);
        }
        
        uint256 totalFee = managementFee + performanceFee;
        
        if (totalFee > 0 && totalFee <= IERC20(asset()).balanceOf(address(this))) {
            SafeERC20.safeTransfer(IERC20(asset()), treasury, totalFee);
            emit FeesCollected(managementFee, performanceFee, treasury);
        }
        
        lastFeeCollection = block.timestamp;
        lastSharePrice = currentSharePrice;
        
        return (managementFee, performanceFee);
    }

    function _sharePrice() internal view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return SHARE_DECIMALS;
        return (totalAssets() * SHARE_DECIMALS) / supply;
    }

    // ========== STRATEGY MANAGEMENT ==========

    function addStrategy(address strategy, uint256 maxExposure) external onlyOwner {
        require(strategy != address(0), "Invalid strategy");
        require(!isStrategy[strategy], "Already added");
        require(maxExposure <= BPS, "Max exposure > 100%");
        require(IStrategyAdapter(strategy).asset() == asset(), "Asset mismatch");
        
        _strategies.push(strategy);
        isStrategy[strategy] = true;
        _allocations[strategy] = StrategyAllocation({
            strategy: strategy,
            targetWeight: 0,
            currentWeight: 0,
            maxExposure: maxExposure
        });
        
        emit StrategyAdded(strategy, maxExposure);
    }

    function removeStrategy(address strategy) external onlyOwner {
        require(isStrategy[strategy], "Not a strategy");
        require(_allocations[strategy].currentWeight == 0, "Has allocation");
        
        // Remove from array
        for (uint256 i = 0; i < _strategies.length; i++) {
            if (_strategies[i] == strategy) {
                _strategies[i] = _strategies[_strategies.length - 1];
                _strategies.pop();
                break;
            }
        }
        
        isStrategy[strategy] = false;
        delete _allocations[strategy];
        
        emit StrategyRemoved(strategy);
    }

    function updateMaxExposure(address strategy, uint256 newMaxExposure) external onlyOwner {
        require(isStrategy[strategy], "Not a strategy");
        require(newMaxExposure <= BPS, "Max exposure > 100%");
        
        _allocations[strategy].maxExposure = newMaxExposure;
        
        emit StrategyExposureUpdated(strategy, newMaxExposure);
    }

    // ========== ADMIN FUNCTIONS ==========

    function setKeeper(address newKeeper) external onlyOwner {
        require(newKeeper != address(0), "Invalid keeper");
        address oldKeeper = keeper;
        keeper = newKeeper;
        emit KeeperUpdated(oldKeeper, newKeeper);
    }

    function setTreasury(address newTreasury) external onlyOwner {
        require(newTreasury != address(0), "Invalid treasury");
        treasury = newTreasury;
    }

    function setMaxDrawdown(uint256 newMaxDrawdownBps) external onlyOwner {
        require(newMaxDrawdownBps <= 5000, "Max drawdown too high"); // Max 50%
        maxDrawdownBps = newMaxDrawdownBps;
    }

    function emergencyPause() external onlyOwner {
        _pause();
        emit EmergencyPaused(msg.sender, block.timestamp);
    }

    function emergencyUnpause() external onlyOwner {
        _unpause();
        emit EmergencyUnpaused(msg.sender, block.timestamp);
    }

    function emergencyWithdrawAll() external onlyOwner {
        for (uint256 i = 0; i < _strategies.length; i++) {
            try IStrategyAdapter(_strategies[i]).emergencyWithdraw() {} catch {}
        }
    }

    // ========== VIEW FUNCTIONS ==========

    function feeConfig() external view returns (FeeConfig memory) {
        return _feeConfig;
    }

    function getStrategies() external view returns (address[] memory) {
        return _strategies;
    }

    function getStrategyAllocation(address strategy) external view returns (StrategyAllocation memory) {
        return _allocations[strategy];
    }

    function getSharePrice() external view returns (uint256) {
        return _sharePrice();
    }

    function paused() public view override(Pausable, IRaxVault) returns (bool) {
        return super.paused();
    }

    // ========== INTERNAL FUNCTIONS ==========

    function _ensureLiquidity(uint256 amount) internal {
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        if (idle >= amount) return;
        
        uint256 needed = amount - idle;
        
        // Withdraw from strategies proportionally
        for (uint256 i = 0; i < _strategies.length && needed > 0; i++) {
            uint256 available = IStrategyAdapter(_strategies[i]).totalAssets();
            uint256 toWithdraw = available > needed ? needed : available;
            
            if (toWithdraw > 0) {
                uint256 withdrawn = IStrategyAdapter(_strategies[i]).withdraw(toWithdraw);
                needed -= withdrawn;
            }
        }
    }

    function _updateCurrentWeights() internal {
        uint256 total = totalAssets();
        if (total == 0) return;
        
        for (uint256 i = 0; i < _strategies.length; i++) {
            uint256 strategyValue = IStrategyAdapter(_strategies[i]).totalAssets();
            _allocations[_strategies[i]].currentWeight = (strategyValue * BPS) / total;
        }
    }

    function _checkMaxDrawdown() internal {
        uint256 currentPrice = _sharePrice();
        uint256 threshold = (initialSharePrice * (BPS - maxDrawdownBps)) / BPS;
        
        if (currentPrice < threshold) {
            _pause();
            emit MaxDrawdownHalt(currentPrice, threshold);
        }
    }
}
