# AffectEngine

A synthetic asset protocol on the Stacks blockchain that provides exposure to a hypothetical emotion-AI sector index. Users deposit STX as collateral to mint synthetic AFFECT tokens, manage leveraged positions, earn yield on locked collateral, and participate in liquidations.

---

## Features

- **Synthetic minting** — Deposit STX collateral and mint AFFECT tokens tracking an emotion-AI sector index price.
- **Collateral management** — Add collateral to existing positions or burn AFFECT to proportionally unlock STX.
- **Yield accrual** — Earn STX yield on locked collateral, accrued per block at a fixed rate (~5% annualized).
- **Liquidation engine** — Undercollateralized positions can be liquidated by any holder with sufficient AFFECT; liquidators receive a 10% bonus on seized collateral.
- **Oracle price feed** — A designated oracle updater publishes the emotion-AI sector index price; staleness protection rejects prices older than ~1 hour (360 blocks).
- **SIP-010-compatible transfers** — Transfer, approve, and delegated transfer support for AFFECT tokens.
- **Protocol fees** — A 0.5% fee is applied on STX inflows and outflows and routed to a configurable treasury address.
- **Emergency controls** — Owner can pause all user-facing actions and, while paused, execute an emergency withdrawal of contract funds.

---

## Contract Functions

### Initialization

#### `initialize`
| Parameter | Type | Description |
|---|---|---|
| `bootstrap-price` | `uint` | Initial emotion-AI index price in micro-STX per AFFECT unit |
| `oracle` | `principal` | Address authorized to push price updates |
| `treasury-addr` | `principal` | Address that receives accumulated protocol fees |

Sets the starting index price, assigns the oracle updater and treasury, and marks the contract as initialized. Can only be called once by the contract owner.

---

### Oracle

#### `update-price`
| Parameter | Type | Description |
|---|---|---|
| `new-price` | `uint` | New index price in micro-STX per AFFECT unit |

Updates the emotion-AI sector index price. Only callable by the designated oracle updater. Fails if the contract is paused or the price is zero.

#### `set-oracle-updater`
| Parameter | Type | Description |
|---|---|---|
| `new-oracle` | `principal` | Address of the new oracle updater |

Transfers the oracle updater role to a new principal. Owner only.

---

### Token Functions (SIP-010-like)

#### `transfer`
| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of AFFECT tokens to transfer |
| `from` | `principal` | Sending address (must be `tx-sender`) |
| `to` | `principal` | Receiving address |
| `memo` | `(optional (buff 34))` | Optional memo field |

Transfers AFFECT tokens directly between principals. The caller must be the `from` address.

#### `transfer-from`
| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of AFFECT tokens to transfer |
| `from` | `principal` | Token owner who previously approved the caller |
| `to` | `principal` | Receiving address |

Executes a delegated transfer on behalf of `from`, consuming from the caller's approved allowance.

#### `approve`
| Parameter | Type | Description |
|---|---|---|
| `spender` | `principal` | Address being granted the allowance |
| `amount` | `uint` | Maximum number of AFFECT tokens the spender may transfer |

Sets the allowance for a spender to act on the caller's AFFECT balance.

---

### Collateral and Minting

#### `deposit-and-mint`
| Parameter | Type | Description |
|---|---|---|
| `stx-amount` | `uint` | Micro-STX to deposit as collateral (minimum 1 STX = 1,000,000) |
| `mint-amount` | `uint` | Number of AFFECT tokens to mint |

Opens or extends a collateral position. Validates that the resulting collateral ratio meets the 150% minimum. Charges a 0.5% protocol fee on the deposited STX. Subject to per-user action cooldown (6 blocks).

Returns: `{ minted, collateral-locked, ratio }`

#### `add-collateral`
| Parameter | Type | Description |
|---|---|---|
| `stx-amount` | `uint` | Micro-STX to add to an existing position (minimum 1 STX) |

Adds STX to an existing position without minting additional AFFECT tokens. Improves the position's collateral ratio. Charges the 0.5% protocol fee. Subject to cooldown.

Returns: net collateral added (after fee).

#### `burn-and-withdraw`
| Parameter | Type | Description |
|---|---|---|
| `burn-amount` | `uint` | Number of AFFECT tokens to burn |

Burns AFFECT tokens and releases a proportional share of the position's STX collateral. The remaining position must still satisfy the 150% collateral ratio unless the entire debt is cleared. Charges a 0.5% protocol fee on released collateral. Subject to cooldown.

Returns: `{ burned, released, new-ratio }`

#### `claim-yield`

No parameters.

Accrues all outstanding block-based yield for the caller's position and transfers it as STX. Subject to cooldown. Fails if the caller has no open position or zero pending yield.

Returns: micro-STX yield paid out.

---

### Liquidation

#### `liquidate`
| Parameter | Type | Description |
|---|---|---|
| `target` | `principal` | Address of the undercollateralized position to liquidate |

Liquidates a position whose collateral ratio has fallen below the 120% liquidation threshold. The caller must hold AFFECT tokens equal to the full debt of the target position. Those tokens are burned, the target's position is wiped, and the liquidator receives the seized collateral plus a 10% bonus. Self-liquidation is blocked. Oracle must be fresh.

Returns: `{ liquidated, debt-burned, collateral-seized }`

---

### Governance and Admin

#### `set-paused`
| Parameter | Type | Description |
|---|---|---|
| `paused` | `bool` | `true` to pause, `false` to unpause |

Pauses or unpauses all user-facing public functions. Owner only.

#### `set-treasury`
| Parameter | Type | Description |
|---|---|---|
| `new-treasury` | `principal` | New address to receive protocol fees |

Updates the treasury address. Owner only.

#### `collect-fees`

No parameters.

Transfers all accumulated protocol fees to the treasury address. Owner only. Fails if there are no accumulated fees.

Returns: micro-STX amount transferred.

#### `emergency-withdraw`

No parameters.

Transfers the entire STX balance of the contract to the contract owner. Only callable by the owner and only when the contract is paused.

Returns: micro-STX amount withdrawn.

---

### Read-Only Functions

| Function | Parameters | Returns |
|---|---|---|
| `get-balance` | `who: principal` | AFFECT token balance |
| `get-total-supply` | — | Total AFFECT in circulation |
| `get-index-price` | — | Current emotion-AI index price (micro-STX per AFFECT) |
| `get-position` | `who: principal` | Position tuple `{ collateral, minted, last-yield-block }` or `none` |
| `get-pending-yield` | `who: principal` | Estimated claimable yield in micro-STX |
| `get-collateral-ratio` | `who: principal` | Current collateral ratio in basis points |
| `is-oracle-stale` | — | `true` if the price feed has not been updated within 360 blocks |
| `get-total-collateral` | — | Total STX locked across all positions |
| `get-allowance` | `owner: principal`, `spender: principal` | Approved AFFECT allowance |
| `is-liquidatable` | `who: principal` | `true` if the position is below the liquidation threshold |
| `get-stats` | — | Contract summary `{ total-supply, total-collateral, index-price, protocol-fees, is-paused }` |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-OWNER` | Caller is not the contract owner or oracle updater |
| u101 | `ERR-PAUSED` | Contract is currently paused |
| u102 | `ERR-ZERO-AMOUNT` | Amount is zero or below the minimum deposit |
| u103 | `ERR-INSUFFICIENT-BALANCE` | Insufficient AFFECT balance or allowance |
| u104 | `ERR-BELOW-MIN-COLLATERAL` | Resulting collateral ratio is below the 150% minimum |
| u105 | `ERR-POSITION-NOT-FOUND` | No collateral position exists for the caller |
| u106 | `ERR-ALREADY-INITIALIZED` | Contract has already been initialized |
| u107 | `ERR-ORACLE-STALE` | Oracle price has not been updated within the allowed window |
| u108 | `ERR-UNDERCOLLATERALIZED` | Remaining position would fall below the minimum collateral ratio |
| u109 | `ERR-COOLDOWN-ACTIVE` | Caller must wait for the 6-block action cooldown to expire |
| u110 | `ERR-EXCEEDS-CAP` | Mint would exceed the global AFFECT supply cap (100 million) |
| u111 | `ERR-INVALID-RATIO` | Collateral ratio is invalid |
| u112 | `ERR-NOT-LIQUIDATABLE` | Target position is above the liquidation threshold |
| u113 | `ERR-SELF-LIQUIDATION` | A position owner cannot liquidate their own position |
| u114 | `ERR-TRANSFER-FAILED` | STX transfer failed |

---

## Key Parameters

| Parameter | Value | Description |
|---|---|---|
| Minimum collateral ratio | 150% (15000 bps) | Required collateral-to-debt ratio when minting or withdrawing |
| Liquidation threshold | 120% (12000 bps) | Ratio below which a position is eligible for liquidation |
| Liquidation bonus | 10% (1000 bps) | Extra collateral awarded to the liquidator |
| Protocol fee | 0.5% (50 bps) | Applied to all STX inflows (mint) and outflows (withdrawal) |
| Yield rate | 1 bps per block | Approximately 5% APY on locked collateral |
| Oracle staleness limit | 360 blocks | Roughly 1 hour at a 10-second block time |
| Minimum deposit | 1,000,000 micro-STX | 1 STX minimum for any deposit action |
| Global supply cap | 100,000,000 AFFECT | Hard cap on total AFFECT token supply |
| Action cooldown | 6 blocks | Roughly 1 minute between actions per address |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for deployment scripts)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (optional)

### Install Clarinet

```bash
# macOS / Linux via Homebrew
brew install clarinet

# Or via cargo
cargo install clarinet
```

### Clone and Set Up the Project

```bash
git clone <repository-url>
cd affect-engine
clarinet check
```

`clarinet check` will validate the contract syntax and run static analysis.

### Run Tests

```bash
clarinet test
```

### Launch a Local Development Console

```bash
clarinet console
```

Within the console you can call any public function against a local simnet:

```clarity
(contract-call? .affect-engine initialize u1000000 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)
```

---

## Deployment

### 1. Configure the Clarinet Project

Ensure `Clarinet.toml` references the contract:

```toml
[contracts.affect-engine]
path = "contracts/affect-engine.clar"
clarity_version = 2
epoch = "2.5"
```

### 2. Deploy to Testnet

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

Clarinet will broadcast the deployment transaction using the account configured in `settings/Testnet.toml`.

### 3. Initialize the Contract

After deployment, call `initialize` once as the contract owner:

```bash
stx call <contract-address>.affect-engine initialize \
  --arg u1000000 \
  --arg <oracle-address> \
  --arg <treasury-address> \
  --network testnet \
  --fee 2000
```

Replace `<contract-address>`, `<oracle-address>`, and `<treasury-address>` with your actual Stacks principal addresses.

### 4. Deploy to Mainnet

```bash
clarinet deployments generate --mainnet
clarinet deployments apply --mainnet
```

Confirm the transaction on-chain using a Stacks explorer (e.g., [explorer.hiro.so](https://explorer.hiro.so)) before calling `initialize`.

### 5. Start the Oracle Feed

Set up an automated process to call `update-price` from the designated oracle address before every 360 blocks (~1 hour) to prevent the oracle staleness guard from blocking user operations.

---

## Security Considerations

- The contract owner key controls pausing, treasury address, oracle updater, fee collection, and emergency withdrawal. Secure this key accordingly.
- Emergency withdrawal drains all contract STX, including user collateral and accrued yield. It is intended only for critical incidents and requires the contract to be paused first.
- The oracle is a trusted off-chain component. A compromised or manipulated oracle price can enable unfair liquidations. Consider a multi-party or on-chain oracle for production use.
- The yield model is unbacked beyond the collateral already locked in the contract. If aggregate pending yield exceeds the contract's STX balance, payouts are capped at the available balance.
- All monetary values use micro-STX (1 STX = 1,000,000 micro-STX) and AFFECT tokens with 6 decimal places of precision. Validate amounts at the integration layer before submission.

---

## License

MIT