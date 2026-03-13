# DividendPulse

**Version:** 1.0.0

DividendPulse is a Stacks smart contract that manages shareholder consensus on dividend policy, payout schedules, and capital-return frameworks. It enables shareholders to register shares, propose dividend policies, vote on proposals using share-weighted ballots, and claim approved payouts -- all in a transparent, on-chain system built with Clarity.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Constants and Configuration](#constants-and-configuration)
- [Contract Functions](#contract-functions)
  - [Admin Functions](#admin-functions)
  - [Proposal Functions](#proposal-functions)
  - [Claim Functions](#claim-functions)
  - [Read-Only Functions](#read-only-functions)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Features

- **Shareholder Registry** -- On-chain registration and management of shareholders and their share counts, administered by the contract owner.
- **Dividend Proposals** -- Any registered shareholder can propose a dividend policy specifying a payout-per-share amount and a distribution schedule (one-time, quarterly, or annual).
- **Share-Weighted Voting** -- Votes are weighted by the number of shares a voter holds, ensuring proportional influence over dividend decisions.
- **Automatic Finalization** -- Proposals are finalized after a configurable voting period (~7 days). Approval requires a 51% supermajority of weighted votes cast.
- **On-Chain Dividend Claims** -- Shareholders claim approved dividends directly from the contract treasury. Each claim is tracked to prevent double payouts.
- **Treasury Management** -- The contract owner funds a dedicated dividend treasury. Payouts are drawn from this balance with built-in sufficiency checks.
- **Pause Mechanism** -- The contract owner can pause and unpause the contract to halt proposals, voting, and claims in an emergency.

---

## Architecture Overview

DividendPulse is structured around four data stores:

| Data Store | Type | Purpose |
|---|---|---|
| `shareholders` | `map(principal -> uint)` | Maps each shareholder address to their share count |
| `proposals` | `map(uint -> proposal-record)` | Stores dividend proposal details indexed by proposal ID |
| `votes` | `map({proposal-id, voter} -> bool)` | Tracks whether a given principal has voted on a specific proposal |
| `claims` | `map({proposal-id, claimer} -> bool)` | Tracks whether a given principal has claimed a dividend for a specific proposal |

Global state is maintained through four data variables: `total-shares`, `proposal-counter`, `treasury-balance`, and `contract-paused`.

---

## Constants and Configuration

| Constant | Value | Description |
|---|---|---|
| `VOTING-PERIOD` | `u1008` | Number of Stacks blocks a proposal remains open for voting (~7 days at ~10 min/block) |
| `APPROVAL-THRESHOLD-BPS` | `u5100` | Minimum approval percentage in basis points (51%) |
| `SCHEDULE-ONETIME` | `u1` | One-time dividend payout |
| `SCHEDULE-QUARTERLY` | `u2` | Quarterly dividend schedule |
| `SCHEDULE-ANNUAL` | `u3` | Annual dividend schedule |
| `STATUS-ACTIVE` | `u1` | Proposal is open for voting |
| `STATUS-APPROVED` | `u2` | Proposal passed the approval threshold |
| `STATUS-REJECTED` | `u3` | Proposal failed to meet the approval threshold |
| `STATUS-EXECUTED` | `u4` | Proposal has been executed (reserved for future use) |

---

## Contract Functions

### Admin Functions

These functions are restricted to the contract owner (the principal that deployed the contract).

#### `register-shareholder`

```
(define-public (register-shareholder (account principal) (shares uint)) -> (response bool uint))
```

Registers a new shareholder with a specified number of shares.

| Parameter | Type | Description |
|---|---|---|
| `account` | `principal` | The address to register as a shareholder |
| `shares` | `uint` | The number of shares to assign (must be greater than zero) |

**Behavior:**
- Fails if the caller is not the contract owner.
- Fails if `shares` is zero.
- Fails if the account is already registered.
- Adds the account to the shareholder map and increments `total-shares`.

---

#### `update-shares`

```
(define-public (update-shares (account principal) (new-shares uint)) -> (response bool uint))
```

Updates the share count for an existing shareholder.

| Parameter | Type | Description |
|---|---|---|
| `account` | `principal` | The shareholder address to update |
| `new-shares` | `uint` | The new share count (must be greater than zero) |

**Behavior:**
- Fails if the caller is not the contract owner.
- Fails if `new-shares` is zero.
- Fails if the account is not a registered shareholder.
- Adjusts `total-shares` by removing the old count and adding the new count.

---

#### `fund-treasury`

```
(define-public (fund-treasury (amount uint)) -> (response uint uint))
```

Transfers STX from the contract owner into the dividend treasury.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | The amount of microSTX to deposit (must be greater than zero) |

**Returns:** The updated treasury balance on success.

**Behavior:**
- Performs an `stx-transfer?` from the caller to the contract.
- Increments `treasury-balance` by the deposited amount.

---

#### `set-paused`

```
(define-public (set-paused (paused bool)) -> (response bool uint))
```

Pauses or unpauses the contract.

| Parameter | Type | Description |
|---|---|---|
| `paused` | `bool` | `true` to pause, `false` to unpause |

**Behavior:**
- When paused, `create-proposal`, `vote`, and `claim-dividend` are blocked.
- `finalize-proposal` and all read-only functions remain available while paused.

---

### Proposal Functions

#### `create-proposal`

```
(define-public (create-proposal
    (title (string-ascii 64))
    (payout-per-share uint)
    (schedule-type uint)
) -> (response uint uint))
```

Creates a new dividend proposal.

| Parameter | Type | Description |
|---|---|---|
| `title` | `string-ascii 64` | A short descriptive title for the proposal |
| `payout-per-share` | `uint` | The microSTX payout per share if the proposal is approved |
| `schedule-type` | `uint` | The distribution schedule: `u1` (one-time), `u2` (quarterly), or `u3` (annual) |

**Returns:** The newly assigned proposal ID on success.

**Behavior:**
- Only registered shareholders can create proposals.
- The contract must not be paused.
- Calculates `total-payout` as `payout-per-share * total-shares`.
- Sets the voting window from the current block height to `current + VOTING-PERIOD`.
- Initializes vote tallies to zero and status to `STATUS-ACTIVE`.

---

#### `vote`

```
(define-public (vote (proposal-id uint) (in-favor bool)) -> (response bool uint))
```

Casts a share-weighted vote on an active proposal.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The ID of the proposal to vote on |
| `in-favor` | `bool` | `true` to vote for, `false` to vote against |

**Behavior:**
- Only registered shareholders can vote.
- The contract must not be paused.
- The proposal must be in `STATUS-ACTIVE` and within its voting window.
- Each shareholder may only vote once per proposal.
- Votes are weighted by the voter's share count: the voter's shares are added to either `votes-for` or `votes-against`.

---

#### `finalize-proposal`

```
(define-public (finalize-proposal (proposal-id uint)) -> (response uint uint))
```

Finalizes a proposal after its voting period has ended.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The ID of the proposal to finalize |

**Returns:** The resulting status (`STATUS-APPROVED` or `STATUS-REJECTED`).

**Behavior:**
- Anyone can call this function (no restriction to owner or shareholders).
- The proposal must be in `STATUS-ACTIVE` and its voting period must have elapsed.
- Calculates the approval percentage as `(votes-for * 10000) / (votes-for + votes-against)`.
- If the approval percentage meets or exceeds `APPROVAL-THRESHOLD-BPS` (51%), the status is set to `STATUS-APPROVED`. Otherwise, it is set to `STATUS-REJECTED`.
- If no votes were cast, the proposal is rejected (0% approval).

---

### Claim Functions

#### `claim-dividend`

```
(define-public (claim-dividend (proposal-id uint)) -> (response uint uint))
```

Claims a dividend payout from an approved proposal.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The ID of the approved proposal to claim against |

**Returns:** The payout amount in microSTX on success.

**Behavior:**
- Only registered shareholders can claim.
- The contract must not be paused.
- The proposal must have `STATUS-APPROVED`.
- Each shareholder may only claim once per proposal.
- Payout is calculated as `payout-per-share * claimer's shares`.
- The treasury balance must be sufficient to cover the payout.
- Transfers STX from the contract to the claimer and decrements `treasury-balance`.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-shareholder-shares` | `(account principal)` | `(response uint)` | Returns the share count for a given principal (0 if not registered) |
| `get-total-shares` | -- | `(response uint)` | Returns the total shares across all registered shareholders |
| `get-proposal` | `(proposal-id uint)` | `(response (optional proposal))` | Returns the full proposal record for a given ID, or `none` if not found |
| `get-proposal-count` | -- | `(response uint)` | Returns the current number of proposals created |
| `has-voted` | `(proposal-id uint, voter principal)` | `(response bool)` | Returns `true` if the voter has voted on the specified proposal |
| `has-claimed` | `(proposal-id uint, claimer principal)` | `(response bool)` | Returns `true` if the claimer has claimed the dividend for the specified proposal |
| `get-treasury-balance` | -- | `(response uint)` | Returns the current treasury balance in microSTX |
| `is-contract-paused` | -- | `(response bool)` | Returns `true` if the contract is currently paused |
| `get-expected-payout` | `(proposal-id uint, account principal)` | `(response uint)` | Calculates the expected payout for a shareholder on a given proposal |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR-NOT-AUTHORIZED` | Caller is not the contract owner, or the contract is paused |
| `u101` | `ERR-ALREADY-REGISTERED` | The account is already registered as a shareholder |
| `u102` | `ERR-NOT-SHAREHOLDER` | The caller is not a registered shareholder |
| `u103` | `ERR-INVALID-AMOUNT` | The provided amount is zero or invalid |
| `u104` | `ERR-PROPOSAL-NOT-FOUND` | No proposal exists with the given ID |
| `u105` | `ERR-PROPOSAL-EXPIRED` | The proposal is no longer active or the voting window has closed |
| `u106` | `ERR-ALREADY-VOTED` | The caller has already voted on this proposal |
| `u107` | `ERR-PROPOSAL-NOT-APPROVED` | The proposal has not been approved (cannot claim) |
| `u108` | `ERR-ALREADY-CLAIMED` | The caller has already claimed this dividend |
| `u109` | `ERR-INSUFFICIENT-TREASURY` | The treasury does not have enough funds to cover the payout |
| `u110` | `ERR-PROPOSAL-STILL-ACTIVE` | The voting period has not yet ended (cannot finalize) |
| `u111` | `ERR-ZERO-SHARES` | Share count must be greater than zero |
| `u112` | `ERR-INVALID-SCHEDULE` | The schedule type is not one of the accepted values |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) (v2.0 or later)
- [Stacks CLI](https://docs.stacks.co/references/stacks-cli) (for mainnet/testnet deployment)
- Node.js 18+ (optional, for integration testing)

### Project Setup

1. **Install Clarinet:**

   ```bash
   brew install clarinet
   ```

   Or download from the [Clarinet releases page](https://github.com/hirosystems/clarinet/releases).

2. **Create a new Clarinet project:**

   ```bash
   clarinet new dividend-pulse
   cd dividend-pulse
   ```

3. **Add the contract to the project:**

   Copy the contract source into the contracts directory:

   ```bash
   cp /path/to/dividend-pulse.clar contracts/dividend-pulse.clar
   ```

4. **Register the contract in `Clarinet.toml`:**

   Ensure the following entry exists under `[contracts]`:

   ```toml
   [contracts.dividend-pulse]
   path = "contracts/dividend-pulse.clar"
   clarity_version = 2
   epoch = 2.5
   ```

5. **Validate the contract syntax:**

   ```bash
   clarinet check
   ```

---

## Testing

### Running Tests with Clarinet

1. **Create test files** in the `tests/` directory:

   ```bash
   touch tests/dividend-pulse_test.ts
   ```

2. **Run the test suite:**

   ```bash
   clarinet test
   ```

3. **Launch an interactive console for manual testing:**

   ```bash
   clarinet console
   ```

### Manual Testing in the Console

Register a shareholder and create a proposal:

```clarity
;; Register a shareholder with 1000 shares
(contract-call? .dividend-pulse register-shareholder 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM u1000)

;; Fund the treasury with 1,000,000 microSTX
(contract-call? .dividend-pulse fund-treasury u1000000)

;; Switch to the shareholder principal and create a proposal
;; (In console, use ::set_tx_sender to switch principals)
(contract-call? .dividend-pulse create-proposal "Q1 Dividend" u100 u2)

;; Vote in favor
(contract-call? .dividend-pulse vote u1 true)

;; After the voting period, finalize the proposal
(contract-call? .dividend-pulse finalize-proposal u1)

;; Claim the dividend
(contract-call? .dividend-pulse claim-dividend u1)
```

---

## Deployment

### Deploy to Testnet

1. **Configure your deployment plan:**

   Generate a deployment plan for testnet:

   ```bash
   clarinet deployments generate --testnet
   ```

   This creates a file at `deployments/default.testnet-plan.yaml`. Review and edit it to confirm the deployer address and contract settings.

2. **Set your deployer credentials:**

   Ensure your testnet account mnemonic or private key is configured in `settings/Testnet.toml`:

   ```toml
   [accounts.deployer]
   mnemonic = "<your-testnet-mnemonic>"
   ```

3. **Execute the deployment:**

   ```bash
   clarinet deployments apply --testnet
   ```

4. **Verify the deployment** by checking the contract on the [Stacks Explorer (testnet)](https://explorer.stacks.co/?chain=testnet).

### Deploy to Mainnet

1. **Generate the mainnet deployment plan:**

   ```bash
   clarinet deployments generate --mainnet
   ```

2. **Configure your mainnet credentials** in `settings/Mainnet.toml`:

   ```toml
   [accounts.deployer]
   mnemonic = "<your-mainnet-mnemonic>"
   ```

   Keep this file out of version control. Add it to `.gitignore`.

3. **Execute the mainnet deployment:**

   ```bash
   clarinet deployments apply --mainnet
   ```

4. **Verify** on the [Stacks Explorer (mainnet)](https://explorer.stacks.co/).

---

## Usage Examples

### End-to-End Workflow

1. **Contract owner registers shareholders:**

   ```clarity
   (contract-call? .dividend-pulse register-shareholder 'SP1ADDR... u5000)
   (contract-call? .dividend-pulse register-shareholder 'SP2ADDR... u3000)
   (contract-call? .dividend-pulse register-shareholder 'SP3ADDR... u2000)
   ```

2. **Contract owner funds the treasury:**

   ```clarity
   (contract-call? .dividend-pulse fund-treasury u10000000)
   ```

3. **A shareholder creates a dividend proposal:**

   ```clarity
   (contract-call? .dividend-pulse create-proposal "Annual Dividend 2026" u500 u3)
   ```

4. **Shareholders vote during the voting period:**

   ```clarity
   ;; Shareholder 1 votes in favor
   (contract-call? .dividend-pulse vote u1 true)

   ;; Shareholder 2 votes in favor
   (contract-call? .dividend-pulse vote u1 true)

   ;; Shareholder 3 votes against
   (contract-call? .dividend-pulse vote u1 false)
   ```

5. **After the voting period (~1008 blocks), finalize the proposal:**

   ```clarity
   (contract-call? .dividend-pulse finalize-proposal u1)
   ;; Returns (ok u2) indicating STATUS-APPROVED
   ```

6. **Shareholders claim their dividends:**

   ```clarity
   ;; Shareholder 1 claims: 500 * 5000 = 2,500,000 microSTX
   (contract-call? .dividend-pulse claim-dividend u1)

   ;; Shareholder 2 claims: 500 * 3000 = 1,500,000 microSTX
   (contract-call? .dividend-pulse claim-dividend u1)
   ```

### Querying Contract State

```clarity
;; Check total shares outstanding
(contract-call? .dividend-pulse get-total-shares)

;; Check the treasury balance
(contract-call? .dividend-pulse get-treasury-balance)

;; Get proposal details
(contract-call? .dividend-pulse get-proposal u1)

;; Check expected payout before claiming
(contract-call? .dividend-pulse get-expected-payout u1 'SP1ADDR...)
```

---

## Security Considerations

- **Owner Privilege:** The contract owner has sole authority to register shareholders, update share counts, fund the treasury, and pause the contract. Ensure the deployer key is secured appropriately.
- **Pause Mechanism:** The `set-paused` function provides an emergency stop. When paused, proposal creation, voting, and claims are all blocked.
- **Double-Vote and Double-Claim Prevention:** The `votes` and `claims` maps ensure each shareholder can only vote once and claim once per proposal.
- **Treasury Sufficiency:** The `claim-dividend` function verifies that the treasury has sufficient funds before executing any transfer.
- **No Share Removal:** The contract does not include a function to remove a shareholder or set shares to zero. Share counts can only be updated to a non-zero value.
- **Voting Period Enforcement:** Votes are only accepted within the defined block window. Proposals cannot be finalized until the voting period has elapsed.

---

## License

This project is unlicensed. All rights reserved unless otherwise specified.