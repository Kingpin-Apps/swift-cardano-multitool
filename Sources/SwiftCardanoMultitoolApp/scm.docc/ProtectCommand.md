# Protect

Encrypt and decrypt sensitive files.

## Overview

The `protect` command encrypts and decrypts files using a password-based scheme. It is designed to protect sensitive Cardano key files (`.skey`) and configuration files at rest.

```bash
scm protect <subcommand> [options]
scm protect --help
```

## Subcommands

### encrypt

Encrypt a file with a password. The original file is replaced by an encrypted version.

```bash
scm protect encrypt --file-name payment.skey
```

Without a password from the flag or environment, it prompts for a password and a confirmation.

**Options:**

| Option | Description |
|--------|-------------|
| `--file-name`, `-f` | The file to encrypt. Omit to be prompted interactively. |
| `--encrypt-password` | The encryption password, skipping both password prompts. Same as `CARDANO_MULTITOOL_ENCRYPT_PASSWORD`, which it overrides. |
| `--yes`, `-y` | Answer yes to every confirmation. |

**Encrypting without a terminal:**

```bash
CARDANO_MULTITOOL_ENCRYPT_PASSWORD="your-password" scm protect encrypt --file-name payment.skey --yes
```

### decrypt

Decrypt a file that was previously encrypted with `scm protect encrypt`.

```bash
scm protect decrypt --file-name payment.skey
```

**Options:**

| Option | Description |
|--------|-------------|
| `--file-name`, `-f` | The encrypted file to decrypt. Omit to be prompted interactively. |
| `--decrypt-password` | The decryption password, skipping the password prompt. Same as `CARDANO_MULTITOOL_DECRYPT_PASSWORD`, which it overrides. |
| `--yes`, `-y` | Answer yes to every confirmation. |

**Pre-supplying the password in scripts:**

```bash
export CARDANO_MULTITOOL_DECRYPT_PASSWORD="your-password"
scm protect decrypt --file-name payment.skey
```

## Recommended workflow for key protection

1. Generate keys with `scm generate`.
2. Immediately encrypt private key files:
   ```bash
   scm protect encrypt --file-name payment.skey
   scm protect encrypt --file-name stake.skey
   scm protect encrypt --file-name node.skey
   ```
3. Keep the keys encrypted. Signing commands decrypt them in memory when they need them, so there is no need to run `protect decrypt` before signing.

## Notes

- Encryption uses a strong password-based key derivation function. Choose a long, random passphrase.
- There is no key recovery mechanism — if the password is lost, the encrypted file cannot be recovered. Store your password in a secure password manager.
- `CARDANO_MULTITOOL_ENCRYPT_PASSWORD` and `CARDANO_MULTITOOL_DECRYPT_PASSWORD` (or the `--encrypt-password` and `--decrypt-password` flags) let scripts encrypt and decrypt without prompts. A password for encryption supplied this way must still meet the strength rules: at least 10 characters with upper case, lower case, a digit and one of `!@#$%^&*()?`.
- Prefer the variables to the flags: a flag value is visible in the process list and in shell history. A secrets manager can set the variable for one command only, for example the 1Password CLI:
  ```bash
  CARDANO_MULTITOOL_ENCRYPT_PASSWORD="op://Vault/Item/password" op run -- \
    scm generate payment-and-stake-address --address-name owner --key-gen-method enc
  ```
- Any password is accepted for decryption, so files that were encrypted by other tools can be opened.
- When the file name is a symbolic link, the file it points to is encrypted or decrypted, and the link stays. `protect encrypt` refuses a key file with more than one name (hard links), because the other names would keep the unencrypted key.
- `--encrypt-password` works on every command that encrypts keys: `protect encrypt` and the `generate` commands for payment, stake, policy, DRep and node cold, KES and VRF keys, plus `generate key-rotation`. `--decrypt-password` works on every command that reads signing keys, so encrypted keys work wherever plain ones do: `transaction sign`, `witness` and `build`, every `send`, `asset`, `governance` and `certificate` command, `transaction rewards-withdraw`, the `sign` commands (CIP-8, 30, 36, 88, 100), `query leadership-schedule` and the queries and generators that accept a key file, `generate node-operational-certificate`, `asset-meta` and `key-rotation`, and `protect decrypt`.
- Encrypted keys are decrypted in memory and never written back to disk. When cardano-cli does the signing, it needs a file path, so the decrypted key is written to a private temporary folder (folder 0700, file 0600) for the length of that one cardano-cli call and then deleted. If scm is killed during the call, the next scm run deletes the folder. It is also deleted when scm is interrupted, for example with Ctrl-C; scm then exits with 128 plus the signal number (130 for Ctrl-C).
- Commands that only need an ID or key hash from a signing key file (a pool or DRep ID, or matching pool owner keys) read the `.vkey` beside an encrypted `.skey` instead of asking for its password. Keep each `.vkey` next to its encrypted `.skey`.
