# Send

Transfer ADA and native assets.

## Overview

The `send` command builds and submits transactions to transfer funds from one address to another. It wraps the full transaction pipeline (build → sign → submit) in a single interactive workflow.

```bash
scm send <subcommand> [options]
scm send --help
```

A valid configuration with a running node (or configured API provider) is required to query UTxOs and submit the transaction.

All `send` subcommands compose with `SharedTransactionOptions`, so flags like `--message`, `--metadata-json`, `--utxo-filter`, `--ttl-extra`, `--no-ttl`, `--use-cardano-cli`, `--no-save`, `--no-sign`, and `--submit` are available on every one. The wizard asks for the time to live (chain tip + extra slots, an absolute slot, or none). `--no-sign` builds the transaction without signing it, for keys kept offline.

### Address files

When an address is given by name (for example `--fee-payment-address owner`), `scm` looks in the current directory for `owner.payment.addr` first and then `owner.addr`, so both `scm`-generated payment addresses and enterprise addresses saved as plain `name.addr` / `name.skey` / `name.vkey` files work. The interactive wizard lists both layouts. Signing keys are resolved the same way: `owner.payment.skey` (or `.hwsfile`) first, then `owner.skey`.

## Subcommands

### ada

Send a specific amount of ADA (denominated in ADA, not lovelace) to a recipient address.

```bash
scm send ada \
  --amount 5 \
  --to-address addr1... \
  --fee-payment-address owner.payment

# Send the protocol-defined minimum UTXO instead of an exact amount
scm send ada \
  --amount min \
  --to-address recipient.payment \
  --fee-payment-address owner.payment
```

**Options:**

| Option | Description |
|--------|-------------|
| `--amount` | ADA amount to send (e.g. `1.5` = 1.5 ₳), or `min` for the protocol minimum UTXO. Add an explicit unit (`100000 lovelace`) to override the denomination. Use a point for decimals; a comma only separates thousands (`1,500`). |
| `--to-address`, `-t` | Recipient address (bech32, file stem like `recipient.payment` or `recipient` resolving to `.payment.addr` then `.addr`, key hash, or `$adahandle`). |
| `--fee-payment-address`, `-f` | Sender's address — used to find UTxOs and pay fees. Same input forms as `--to-address`. |
| `--message`, `-m` | Optional transaction message (CIP-20). Repeatable. |
| `--ttl-extra` / `--ttl-override` / `--no-ttl` | Time to live: chain tip + extra slots (default: the configured `ttl_buffer`), an absolute slot, or no expiry. The wizard asks for this. |
| `--no-sign` | Build without signing, e.g. when the keys are offline. The unsigned transaction is kept for `scm transaction sign`. |
| `--submit` | Broadcast the signed transaction to the chain. |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

Native assets at the source are not affected — only ADA is sent. Change (remaining ADA and any assets) is returned to the source address.

### lovelaces

Send a specific amount of lovelace (1 ADA = 1,000,000 lovelace) to a recipient address.

```bash
scm send lovelaces \
  --amount 5000000 \
  --to-address addr1... \
  --fee-payment-address owner.payment

# Send the protocol-defined minimum UTXO instead of an exact amount
scm send lovelaces \
  --amount min \
  --to-address recipient.payment \
  --fee-payment-address owner.payment
```

**Options:**

| Option | Description |
|--------|-------------|
| `--amount` | Lovelace amount to send, or `min` for the protocol minimum UTXO. |
| `--to-address`, `-t` | Recipient address (bech32, file stem like `recipient.payment` or `recipient` resolving to `.payment.addr` then `.addr`, key hash, or `$adahandle`). |
| `--fee-payment-address`, `-f` | Sender's address — used to find UTxOs and pay fees. Same input forms as `--to-address`. |
| `--message`, `-m` | Optional transaction message (CIP-20). Repeatable. |
| `--ttl-extra` / `--ttl-override` / `--no-ttl` | Time to live: chain tip + extra slots (default: the configured `ttl_buffer`), an absolute slot, or no expiry. The wizard asks for this. |
| `--no-sign` | Build without signing, e.g. when the keys are offline. The unsigned transaction is kept for `scm transaction sign`. |
| `--submit` | Broadcast the signed transaction to the chain. |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

Native assets at the source are not affected — only lovelace is sent. Change (remaining lovelace and any assets) is returned to the source address.

### assets

Send specific native assets (fungible tokens or NFTs) to a recipient address. The lovelace amount bundled with the assets defaults to the protocol minimum UTXO if not specified.

```bash
scm send assets \
  --policy-id d5e6bf0500378d4f0da4e8dde6becec7621cd8cbf5cbb9b87013d4cc \
  --asset-name-hex 534e454b \
  --amount 100 \
  --to-address addr1... \
  --fee-payment-address owner.payment

# Sweep every unit of a specific asset
scm send assets \
  --policy-id <56-char-hex> \
  --asset-name-hex <hex> \
  --amount all \
  --to-address recipient.payment \
  --fee-payment-address owner.payment
```

**Options:**

| Option | Description |
|--------|-------------|
| `--policy-id` | Policy ID of the asset (56-char hex). |
| `--asset-name-hex` | Asset name in hex. |
| `--amount` | Number of asset units to send, `all`, or `min`. |
| `--lovelace-amount` | Lovelaces to bundle with the asset (default: protocol minimum). |
| `--to-address`, `-t` | Recipient address. |
| `--fee-payment-address`, `-f` | Source address. |
| `--message`, `-m` | Optional transaction message (CIP-20). Repeatable. |

### all

Send the entire balance from an address. Useful for consolidating funds or moving a wallet's full contents.

```bash
# Send all ADA and all assets
scm send all \
  --to-address addr1... \
  --fee-payment-address owner.payment

# Send only the native assets (with minimum ADA), keep remaining ADA at source
scm send all \
  --send-mode assets-only \
  --to-address recipient.payment \
  --fee-payment-address owner.payment

# Send all ADA, keep native assets at source (with minimum ADA)
scm send all \
  --send-mode lovelaces-only \
  --to-address addr1... \
  --fee-payment-address owner.payment
```

**Options:**

| Option | Description |
|--------|-------------|
| `--send-mode` | `all` (default), `assets-only`, or `lovelaces-only`. |
| `--to-address`, `-t` | Recipient address. |
| `--fee-payment-address`, `-f` | Source address. |
| `--message`, `-m` | Optional transaction message (CIP-20). Repeatable. |

`all` and `lovelaces-only` require the SwiftCardano builder and are not compatible with `--use-cardano-cli`.

Before it signs, the command checks the built transaction: with `lovelaces-only` every token must stay at the source, and with `assets-only` and `all` the recipient must get every token. It also warns when an input holds a datum or a reference script, which are lost when it is spent. Leave such an input out with `--utxo-filter`.

## Transaction messages

All `send` subcommands accept one or more CIP-20 plaintext messages, stored on-chain in the transaction metadata and visible in blockchain explorers:

```bash
scm send lovelaces \
  --to-address addr1... \
  --amount 2000000 \
  --fee-payment-address owner.payment \
  --message "Payment for invoice #42"
```

Pass `--encryption basic --passphrase <pass>` to encrypt the message payload before it goes on-chain. Without `--passphrase` the public default `cardano` is used, and anyone can read the message. A passphrase given as an option is visible in the process list and in the shell history.

## Notes

- Fees are calculated automatically based on the current protocol parameters. The exact fee is shown in the confirmation prompt before submission.
- If the sending address contains multiple UTxOs, the coin selection algorithm picks the optimal set to minimize fees. Constrain selection with `--utxo-filter`, `--utxo-limit`, `--skip-utxo-with-asset`, or `--only-utxo-with-asset`.
- For more complex transaction requirements (multiple recipients, smart contract interactions, certificates), use `scm transaction build` directly.
- All lovelace amounts are in **lovelace**, not ADA. To send 5 ADA, pass `--amount 5000000`.
- Signing keys are resolved automatically from the same on-disk location as the source address — there is no `--signing-key-file` flag.
