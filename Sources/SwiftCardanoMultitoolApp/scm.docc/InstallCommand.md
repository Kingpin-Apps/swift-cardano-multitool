# Install

Install and update Cardano ecosystem tools.

## Overview

The `install` command downloads and installs tools from the Cardano ecosystem. It supports fetching pre-built binaries from GitHub Releases and pulling Docker / Apple Container images.

```bash
scm install <subcommand> [options]
scm install --help
```

If the tool is not installed, the interactive wizard asks for:
- Install method (binary, Docker, or Apple Container where supported)
- Installation directory (default: `~/.local/bin`) or container image

If the tool is installed, the same command updates it. `scm` always installs the latest release.

| Option | Description |
|--------|-------------|
| `-u`, `--update` | Update the installed tool without asking for confirmation. Fails if the tool is not installed. |
| `-d`, `--install-dir` | The directory to install into, or to update the tool in. |
| `-m`, `--method` | `binary`, `docker` or `apple-container`. |
| `-i`, `--image` | The container image to pull. |
| `--allow-unverified` | Install a release file even when GitHub gives no SHA-256 digest to check it with. |

## Update a tool

```bash
scm install mithril            # asks before it replaces an older version
scm install mithril --update   # does not ask
```

`scm` updates the binary where it is. It looks for it in this order:

1. The directory given with `--install-dir`, and nowhere else
2. The path in your `scm` config file, for `cardano-node`, `cardano-cli`, `cardano-hw-cli`, `cardano-signer`, `kupo`, `ogmios` and `mithril-client`
3. Your `PATH`
4. `~/.local/bin`

It compares the version that the binary prints with the latest release, and does nothing if the binary is as new. Before it replaces anything, it checks that the new binary runs on your machine. If a step fails, the old binary stays. Without a terminal, for example in a script, it updates without asking.

Some binaries are not changed:

- **Homebrew and Nix**: update the tool with the package manager that installed it. For Homebrew, `scm` prints the command.
- **Release directories**, such as `cardano-node-11.1.2-macos-arm64/bin`: these hold several tools of one release. Install the new version somewhere else with `--install-dir`, and set its path in your `scm` config file. To replace the binary in the release directory anyway, name that directory with `--install-dir`.

An update does not restart a tool that is running. Restart it to use the new version. A new `cardano-node` can change the format of its database, so read its release notes first.

To update a container image, pull it again with `--method docker` or `--method apple-container`.

## Verification

Each release file is compared with the SHA-256 digest that GitHub publishes for it, and the digest is printed. A file with another digest is never installed. A release without a digest is refused; `--allow-unverified` installs it anyway.

The digest comes from the same place as the file, so it catches a damaged or replaced download, not a compromised project. For container images, pass `--image` with a tag or a digest to pin what is pulled.

## Subcommands

### cardano-node

The core Cardano node — validates blocks, maintains the chain state, and provides the Unix socket used by most other tools.

- **GitHub source:** `IntersectMBO/cardano-node`
- **Docker image:** `ghcr.io/intersectmbo/cardano-node`

```bash
scm install cardano-node
```

### cardano-cli

The official Cardano command-line interface. `scm` uses `cardano-cli` internally when the `CARDANO_MULTITOOL_USE_CARDANO_CLI` backend is active.

- **GitHub source:** `IntersectMBO/cardano-cli`

```bash
scm install cardano-cli
```

### cardano-db-sync

Synchronizes the Cardano blockchain to a PostgreSQL database, enabling rich SQL queries over on-chain data.

- **GitHub source:** `IntersectMBO/cardano-db-sync`

```bash
scm install cardano-db-sync
```

### cardano-wallet

The Cardano Wallet backend — provides a REST API for managing wallet funds, constructing transactions, and delegating stake.

- **GitHub source:** `cardano-foundation/cardano-wallet`

```bash
scm install cardano-wallet
```

### cardano-hw-cli

Command-line interface for Ledger and Trezor hardware wallets. Used to sign transactions with hardware keys without exposing private key material to the host machine.

- **GitHub source:** `vacuumlabs/cardano-hw-cli`

```bash
scm install cardano-hw-cli
```

### cardano-signer

A standalone tool for signing transactions, messages, and CIP-8/CIP-30 payloads using Cardano keys. Useful for off-chain signing workflows.

- **GitHub source:** `gitmachtl/cardano-signer`

```bash
scm install cardano-signer
```

### cardano-submit-api

A lightweight HTTP API for submitting signed transactions to the network via a local `cardano-node` socket.

- **GitHub source:** `IntersectMBO/cardano-node` (distributed as part of the node release)

```bash
scm install cardano-submit-api
```

### kupo

A lightweight Cardano chain indexer optimized for UTxO lookups. Kupo watches specific address patterns and maintains an indexed set of UTxOs accessible via an HTTP API.

- **GitHub source:** `CardanoSolutions/kupo`
- **Docker image:** `cardanosolutions/kupo`

```bash
scm install kupo
```

### ogmios

A WebSocket bridge interface for `cardano-node`. Ogmios exposes the node's mini-protocols (local chain sync, local tx submission, local state query) over a JSON/WebSocket API, enabling web applications and other non-Haskell clients to interact with the node.

- **GitHub source:** `CardanoSolutions/ogmios`
- **Docker image:** `cardanosolutions/ogmios`

```bash
scm install ogmios
```

### mithril

The Mithril client — downloads and verifies certified snapshots of the Cardano chain state, enabling fast node bootstrapping without syncing from genesis.

- **GitHub source:** `IntersectMBO/mithril`
- **Docker image:** `ghcr.io/intersectmbo/mithril-client`

```bash
scm install mithril
```

## Install methods

| Method | Description | macOS | Linux |
|--------|-------------|-------|-------|
| Binary | Pre-built binary from GitHub Releases | ✓ | ✓ |
| Docker | Pull and run via Docker Engine | ✓ | ✓ |
| Apple Container | macOS-native container runtime | ✓ | — |

The binary method installs the tool, with the libraries it comes with, directly to the target directory. Docker and Apple Container methods pull images for containerized deployment.

## Default install directory

Binaries are installed to `~/.local/bin` by default. Ensure this directory is on your `PATH`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

To override the install directory interactively, the wizard prompts for a custom path.

## Notes

- Binary downloads come from each tool's official GitHub Releases page.
- Platform detection is automatic — `scm` selects the appropriate binary for your CPU architecture (arm64 or x86_64) and OS.
- After installing tools, use `scm run` to start them with the correct configuration from your `scm` config file.
