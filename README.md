# RAX Protocol — Smart Contracts

Solidity smart contracts powering RAX Protocol, an AI-managed DeFi vault on Base.

## Architecture

```
RaxVault (ERC-4626)
├── AaveAdapter      → Aave V3 lending
├── CompoundAdapter  → Compound V3 (Comet)
├── UniswapV3Adapter → Uniswap V3 concentrated liquidity
├── AerodromeAdapter → Aerodrome DEX (Base-native)
└── RAXStaking       → Stake $RAX, earn protocol fees
```

### RaxVault

ERC-4626 tokenized vault that manages USDC across multiple DeFi strategies. Key features:

- **Multi-strategy allocation** — Capital distributed across 4+ protocol adapters via an on-chain keeper
- **Mandate enforcement** — Max exposure limits, drawdown protection, and rebalance constraints enforced on-chain
- **Fee structure** — Management fee (max 5%) + performance fee (max 30%) with high-water mark
- **Emergency controls** — Pausable, max drawdown circuit breaker, owner-controlled strategy allowlist
- **Non-custodial** — Users deposit/withdraw freely via standard ERC-4626 `deposit()` / `withdraw()`

### Strategy Adapters

Each adapter implements `IStrategyAdapter` and handles protocol-specific deposit/withdraw/harvest logic:

| Adapter | Protocol | Asset | Risk Profile |
|---------|----------|-------|-------------|
| AaveAdapter | Aave V3 | USDC → aUSDC | Low |
| CompoundAdapter | Compound V3 | USDC → cUSDCv3 | Low |
| UniswapV3Adapter | Uniswap V3 | USDC LP | Medium |
| AerodromeAdapter | Aerodrome | USDC LP | Medium |

### RAXStaking

Lock $RAX tokens to earn protocol fee revenue. Supports multiple lock durations with boost multipliers.

## Deployed Contracts (Base Sepolia)

| Contract | Address |
|----------|---------|
| RaxVault | [`0x3E6bf646b379C75d47Cf91d5569621FD0df53d78`](https://sepolia.basescan.org/address/0x3E6bf646b379C75d47Cf91d5569621FD0df53d78) |
| MockUSDC | [`0x25b56942824E65B5d83BD57f54e3518CccFcd088`](https://sepolia.basescan.org/address/0x25b56942824E65B5d83BD57f54e3518CccFcd088) |
| MockRAX | [`0xaa73fC3d0d549F7af46aA72E52D05109310E9ad7`](https://sepolia.basescan.org/address/0xaa73fC3d0d549F7af46aA72E52D05109310E9ad7) |
| RAXStaking | [`0x0846e0A059BC623b492Fe00f1ea1ADa30538110b`](https://sepolia.basescan.org/address/0x0846e0A059BC623b492Fe00f1ea1ADa30538110b) |
| AaveAdapter | [`0x54b4dF83594aCc846e96e66F61bd7E3C96974bc4`](https://sepolia.basescan.org/address/0x54b4dF83594aCc846e96e66F61bd7E3C96974bc4) |
| CompoundAdapter | [`0x9d95F74e8cf7BE640563386Aa164Bc1c192E5F8A`](https://sepolia.basescan.org/address/0x9d95F74e8cf7BE640563386Aa164Bc1c192E5F8A) |
| UniswapV3Adapter | [`0x7425Cbe029397F729760a41919B11FE3E9aebeE4`](https://sepolia.basescan.org/address/0x7425Cbe029397F729760a41919B11FE3E9aebeE4) |
| AerodromeAdapter | [`0xC2beBA70238FAb1005625595DB8b771f2D59D9eE`](https://sepolia.basescan.org/address/0xC2beBA70238FAb1005625595DB8b771f2D59D9eE) |

## Security

- Built on audited OpenZeppelin libraries (Ownable2Step, ReentrancyGuard, Pausable, ERC4626, SafeERC20)
- Formal third-party audit planned before mainnet deployment
- Keeper wallet is the only address authorized to execute rebalances
- Emergency pause halts all vault operations immediately
- Max fee caps enforced at contract level (management ≤ 5%, performance ≤ 30%)

## Build & Test

```bash
npm install
npx hardhat compile
npx hardhat test
```

## License

MIT
