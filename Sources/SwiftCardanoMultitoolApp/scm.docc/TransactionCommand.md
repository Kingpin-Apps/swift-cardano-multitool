# Transaction

Build, sign, inspect, and submit Cardano transactions.

## Overview

The `transaction` command provides granular control over the full Cardano transaction lifecycle. Use it when the higher-level `send` command doesn't cover your use case — smart-contract interactions, certificates, multi-sig, governance votes, or custom metadata.

```bash
scm transaction <subcommand> [options]
scm transaction --help
```

The `tx` alias is also accepted.

Several subcommands accept either `--tx-file` (a Cardano text-envelope file) or `--cbor-hex` (a raw CBOR hex string) as input; the rest of the docs use `--tx-file` for brevity.

## Transaction construction

### build

Build a balanced transaction body from explicit inputs and outputs. Fees are automatically calculated.

```bash
scm transaction build \
  --tx-in <64-hex-tx-hash>#0 \
  --tx-out addr1...+2000000 \
  --change-address addr1... \
  --out-file tx.body
```

`--tx-in` validates as `txHash#index` where `txHash` is exactly 64 hex characters and `index` is a non-negative integer.

**Common options:**

| Option | Description |
|--------|-------------|
| `--tx-in` | Input UTxO (`txhash#index`). Repeatable. |
| `--tx-out` | Output as `ADDRESS VALUE`. Repeatable. |
| `--change-address` | Address where ADA in excess of the tx fee will go. |
| `--read-only-tx-in-reference` | Read-only reference input. Repeatable. |
| `--tx-in-collateral` | Collateral input. Repeatable. |
| `--required-signer` | Required signer key file path. Repeatable. |
| `--required-signer-hash` | Required signer verification key hash. Repeatable. |
| `--certificate-file` | Include a certificate. Repeatable. |
| `--withdrawal` | Include a reward withdrawal as `StakeAddress+Lovelace`. Repeatable. |
| `--mint` | Mint value in multi-asset syntax. Repeatable. |
| `--metadata-json-file` | Attach JSON metadata. Repeatable. |
| `--metadata-cbor-file` | Attach CBOR metadata. Repeatable. |
| `--vote-file` | Include a governance vote. Repeatable. |
| `--invalid-before` / `--invalid-hereafter` | Validity slot window. |
| `--ttl-extra` | Set `invalid-hereafter` to the chain tip plus this many slots (cannot be combined with `--invalid-hereafter`). |
| `--witness-override` | Override the witness count used in fee estimation. |
| `--out-file`, `-o` | Output filepath of the JSON transaction body. |
| `--sign` | Sign the transaction after building (prompts for the signing keys). |
| `--submit` | Sign and submit the transaction after building. |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

The wizard always asks for the time to live: chain tip plus extra slots (default 500, queried when the transaction is built), an absolute slot, or none so the transaction never expires. The wizard asks whether to sign the transaction, and only asks whether to submit it when you sign. When signing, it then prompts for the signing keys.

For advanced Plutus script options (`--spending-tx-in-reference`, `--tx-in-script-file`, etc.), pass `--use-cardano-cli` and any extra cardano-cli arguments through `--extra-args`.

Without `--use-cardano-cli`, `build` supports outputs in lovelace, certificates, withdrawals, a treasury donation, metadata files, `--required-signer-hash` and the validity window. It refuses what only cardano-cli can build: tokens in outputs, `--mint`, `--required-signer`, collateral and reference inputs, `--script-invalid`, vote, proposal and auxiliary script files, `--json-metadata-detailed-schema`, `--out-canonical-cbor` and `--extra-args`. A value that cannot be read stops the command, and nothing is built.

### sign

Sign a transaction body with one or more software (`.skey`) or hardware (`.hwsfile`) signing keys.

```bash
scm transaction sign \
  --tx-file tx.body \
  --signing-keys payment.skey \
  --signing-keys stake.skey \
  --out-file tx.signed
```

| Option | Description |
|--------|-------------|
| `--tx-file`, `-t` | Path to the transaction to sign. |
| `--cbor-hex` | Alternative to `--tx-file`: raw transaction CBOR hex. |
| `--signing-keys`, `-s` | Path to a signing key. Repeat for multi-witness transactions. |
| `--out-file`, `-o` | Output path (default: `<input>.signed.tx`). |
| `--use-cardano-cli` | Delegate signing to cardano-cli instead of the native builder. |
| `--no-save` | Don't write the signed transaction to disk. |
| `--submit` | Broadcast the signed transaction immediately. |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

### witness

Create a transaction witness (a signature) from a signing key without fully assembling the transaction. Used in multi-party signing workflows.

```bash
scm transaction witness \
  --tx-file tx.body \
  --signing-keys payment.skey \
  --out-file payment.witness

# Several keys: one witness file each, --out-file in the same order as --signing-keys
scm transaction witness \
  --tx-file tx.body \
  --signing-keys payment.skey --signing-keys stake.skey \
  --out-file payment.witness --out-file stake.witness
```

| Option | Description |
|--------|-------------|
| `--tx-file`, `-t` / `--cbor-hex` | The transaction to witness. |
| `--signing-keys`, `-s` | Signing key (`.skey` or `.hwsfile`). Repeat for several witnesses. |
| `--out-file`, `-o` | Witness file for the matching signing key. Repeat once per key, or leave out to write `<transaction-name>.<key-role>.witness` in the current directory. |
| `--use-cardano-cli` | Create the witnesses with cardano-cli instead of SwiftCardano. |
| `--no-save` | Print the witnesses instead of saving them. |
| `--submit` | Assemble the transaction with these witnesses and submit it (only when they are all the witnesses it needs). |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

The wizard asks where to save each witness, with the default name below, and prints the `scm transaction assemble` command to finish the transaction.

Default witness names combine the transaction name (without `.unwitnessed.tx`, `.signed.tx` or `.tx`) with the key's role, the last part of the signing key name. For example, witnessing `qwe1-stake-reg-deleg.unwitnessed.tx` with `owner.payment.skey`, `owner.stake.skey` and `pool.node.skey` writes:

```
qwe1-stake-reg-deleg.payment.witness
qwe1-stake-reg-deleg.stake.witness
qwe1-stake-reg-deleg.node.witness
```

If two keys share a role (two payment keys), their full key names are used instead, e.g. `qwe1-stake-reg-deleg.alice.payment.witness`. With `--cbor-hex`, the transaction ID takes the place of the transaction name.

### assemble

Combine a transaction body with one or more witness files to produce a signed transaction.

```bash
scm transaction assemble \
  --tx-file tx.body \
  --witness-file payment.witness \
  --witness-file stake.witness \
  --out-file tx.signed
```

| Option | Description |
|--------|-------------|
| `--tx-file`, `-t` | Path to the transaction body. |
| `--cbor-hex` | Alternative: raw CBOR hex. |
| `--witness-file`, `-w` | Witness file. Repeat for multi-witness assembly. |
| `--out-file`, `-o` | Output path (default: `<input>.signed.tx`). |

### submit

Submit a signed transaction to the network.

```bash
scm transaction submit --tx-file tx.signed

# Or submit raw CBOR hex
scm transaction submit --cbor-hex 84a40081825820...
```

`submit` asks for confirmation first. Pass `--yes` (`-y`) to skip the question,
for example in scripts: without a terminal to ask on, `submit` stops with an error
unless `--yes` is given. When only the output is piped, the question is asked on the
terminal as a plain `[y/N]` line instead.

The transaction ID is computed from the transaction itself. If the provider answers
with another ID, `submit` warns about it.

In offline mode nothing is submitted: the transaction is saved to the offline transfer
file, for `scm work-offline execute` on the online machine.

On success, the transaction ID is printed, and linked to the configured blockchain
explorer on networks that have one. A devnet has no public explorer, so the link is
omitted there — the submission itself still succeeds.

## Fee and balance utilities

### calculate-min-fee

Calculate the minimum fee for a transaction body given the current protocol parameters. The `min-fee` alias is also accepted.

```bash
scm transaction calculate-min-fee --tx-file tx.body --witness-count 1

# Include reference script size (Plutus V3 reference-script fee)
scm transaction calculate-min-fee \
  --cbor-hex 84a5... \
  --witness-count 2 \
  --reference-script-size 512
```

| Option | Description |
|--------|-------------|
| `--tx-file`, `-t` | Transaction body file. |
| `--cbor-hex` | Alternative: raw CBOR hex. |
| `--witness-count`, `-w` | Number of Shelley key witnesses that will sign. |
| `--reference-script-size` | Total size in bytes of reference scripts (default `0`). |
| `--tool` | `swift-cardano` (default) or `cardano-cli`. |
| `--json`, `-j` | Output as JSON instead of formatted text. |

### calculate-min-required-utxo

Calculate the minimum ADA required for a UTxO output — mandatory when outputs carry native assets. The `min-utxo` alias is also accepted.

```bash
scm transaction calculate-min-required-utxo \
  --tx-out-address addr1... \
  --tx-out-value "2000000 lovelace"

# With an attached datum
scm transaction calculate-min-required-utxo \
  --tx-out-address addr1... \
  --tx-out-value "5000000 lovelace + 100 <policyId>.<assetNameHex>" \
  --tx-out-datum-hash <hex>
```

| Option | Description |
|--------|-------------|
| `--tx-out-address` | Recipient address (bech32). |
| `--tx-out-value` | Output value in multi-asset syntax. |
| `--tx-out-datum-hash` | Datum hash (hex). |
| `--tx-out-datum-hash-file` | JSON datum file to hash. |
| `--tx-out-inline-datum-file` / `--tx-out-inline-datum-value` | Inline datum. |
| `--tx-out-reference-script-file` | Attached reference script. |
| `--tool` | `swift-cardano` or `cardano-cli`. |
| `--json`, `-j` | JSON output. |

## Script utilities

### hash-script-data

Calculate the blake2b-256 hash of Plutus script data (datums and redeemers). The `hsd` alias is also accepted.

```bash
scm transaction hash-script-data --script-data-file datum.json
scm transaction hash-script-data --script-data-cbor-file datum.cbor
scm transaction hash-script-data --script-data-value '{"int": 42}'
scm transaction hash-script-data --script-data-cbor-hex 1864
```

| Option | Description |
|--------|-------------|
| `--script-data-file` | JSON file in Cardano detailed-schema format. |
| `--script-data-cbor-file` | CBOR file. |
| `--script-data-value` | Inline JSON value. |
| `--script-data-cbor-hex` | Raw CBOR hex string. |
| `--tool` | `swift-cardano` or `cardano-cli`. |
| `--json`, `-j` | JSON output. |

## Rewards

### rewards-withdraw

Build a transaction that withdraws accumulated staking rewards. The stake address is identified by its file base name (without the `.stake.addr` suffix). All shared transaction options apply (`--fee-payment-address`, `--message`, `--submit`, …).

```bash
scm transaction rewards-withdraw \
  --stake-address owner \
  --to-address owner.payment

# Pay fees from a different address, attach a CIP-20 message
scm transaction rewards-withdraw \
  --stake-address owner.stake \
  --to-address addr1... \
  --fee-payment-address fees.payment \
  --message "Rewards for epoch 450" \
  --submit
```

| Option | Description |
|--------|-------------|
| `--stake-address`, `-s` | Stake address file base name (e.g. `owner` for `owner.stake.addr`), bech32 stake address, or `$adahandle`. |
| `--to-address`, `-t` | Where to send the withdrawn rewards. |
| `--fee-payment-address`, `-f` | Address that pays the transaction fee. Defaults to the rewards destination. |
| `--message`, `-m` | CIP-20 transaction message. Repeatable. |
| `--ttl-extra` / `--ttl-override` / `--no-ttl` | Time to live: chain tip + extra slots (default: the configured `ttl_buffer`), an absolute slot, or no expiry. The wizard asks for this. |
| `--no-sign` | Build without signing, e.g. when the keys are offline. |
| `--submit` | Broadcast the signed transaction. |
| `--yes` | With `--submit`, submit without asking for confirmation. Required when there is no terminal to ask on. |

The full available rewards balance is withdrawn automatically. The wizard shows the current rewards balance before proceeding.

> **Conway-era requirement:** A DRep delegation must already exist for the stake address before rewards can be withdrawn.

## Inspection

### txid

Compute the transaction ID (hash) from a transaction body or signed transaction. The `id` alias is also accepted.

```bash
scm transaction txid --tx-file tx.signed
scm transaction txid --cbor-hex 84a40081...
scm transaction txid --tx-file tx.signed --json
```

### view

Display a human-readable summary of a transaction.

```bash
scm transaction view --tx-file tx.signed
```

### inspect

Inspect the detailed CBOR structure of a transaction.

```bash
scm transaction inspect --tx-file tx.signed
scm transaction inspect --tx-file tx.signed --json
```

### validate

Validate a transaction against current ledger rules without submitting.

```bash
scm transaction validate --tx-file tx.signed
scm transaction validate --tx-file tx.signed --json
```

Reports validation errors — fee shortfalls, missing witnesses, script failures, etc.
Phase-1 ledger rules run first, then Plutus scripts are executed if a chain context is
available.

The `Redeemer Evaluation` table reports the budget **remaining** after each script ran,
not the units it consumed. When the evaluator has no real cost model the columns read
`not measured`, since a placeholder model's budget means nothing.

Validating a transaction that is already on chain needs a backend with historical UTxO
lookup — BlockFrost or Koios. `cardano-cli`, Ogmios and a node socket only report
unspent outputs, so the spent inputs cannot be resolved and both the script data hash
and Plutus evaluation are reported against an incomplete picture.

## Typical workflow

```bash
# 1. Build the transaction (queries chain for UTxOs + protocol params)
scm transaction build \
  --tx-in <64-hex-tx-hash>#0 \
  --tx-out addr1...+2000000 \
  --change-address addr1... \
  --out-file tx.body

# 2. Review the transaction
scm transaction view --tx-file tx.body

# 3. Sign
scm transaction sign \
  --tx-file tx.body \
  --signing-keys payment.skey \
  --out-file tx.signed

# 4. Inspect the signed transaction ID before broadcasting
scm transaction txid --tx-file tx.signed

# 5. Submit
scm transaction submit --tx-file tx.signed
```

## Notes

- Transactions built by `scm` are saved unsigned as `<name>.unwitnessed.tx`, and signed as `<name>.signed.tx`. `sign` and `assemble` name their output after the input, so `qwe1.unwitnessed.tx` becomes `qwe1.signed.tx`.
- For air-gapped (offline) signing workflows, use <doc:WorkOfflineCommand> instead of running `sign` and `submit` individually.
- `build` requires chain access (via node socket or API) to query UTxOs and protocol parameters. `sign`, `witness`, `assemble`, `id`, `view`, and `inspect` can run fully offline.
- All amounts are in **lovelace** (1 ADA = 1,000,000 lovelace).
- `scm text-view` decodes transaction files as well as the certificates, votes, proposals and witnesses they carry. See <doc:TextViewCommand>.
- `scm hash script` (alias `policy-id`) is the equivalent of `cardano-cli transaction policyid`. See <doc:HashCommand>.
