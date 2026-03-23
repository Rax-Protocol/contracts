// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title MockRAX
 * @notice Mock RAX token for testnet staking tests. 18 decimals (standard ERC20).
 */
contract MockRAX is ERC20, Ownable {
    constructor() ERC20("RAX Protocol", "RAX") Ownable(msg.sender) {
        // Mint 10M RAX to deployer (for rewards pool + test distribution)
        _mint(msg.sender, 10_000_000 * 1e18);
    }

    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }

    /// @notice Anyone can mint up to 100K RAX for testnet
    function faucet(uint256 amount) external {
        require(amount <= 100_000 * 1e18, "Max 100k per faucet");
        _mint(msg.sender, amount);
    }
}
