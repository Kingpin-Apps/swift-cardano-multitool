# Download

Download Cardano node configuration files and blockchain database snapshots.

## Overview

The `download` command simplifies the setup of a new Cardano node by fetching official network configuration files and, optionally, a pre-synced database snapshot so the node doesn't have to sync from genesis.

```bash
scm download <subcommand> [options]
scm download --help
```

## Subcommands

### configuration-files

Download the official node configuration files for a Cardano network from `book.world.dev.cardano.org`.

```bash
scm download configuration-files
scm download configuration-files --network preprod --db-sync
```

**Options:**

| Option | Description |
|--------|-------------|
| `--network`, `-n` | Network to download configs for: `mainnet`, `preprod`, `preview`, `guildnet`, `sanchonet`. |
| `--block-producer` | Download the block-producer node config instead of the relay config. |
| `--db-sync` | Also download configs for cardano-db-sync. |
| `--submit-api` | Also download configs for cardano-submit-api. |

Any missing parameters (like the output directory) are collected interactively.

Files downloaded:

| File | Description |
|------|-------------|
| `config.json` | Main node configuration |
| `topology.json` | Peer topology |
| `shelley-genesis.json` | Shelley era genesis parameters |
| `byron-genesis.json` | Byron era genesis parameters |
| `alonzo-genesis.json` | Alonzo era genesis parameters |
| `conway-genesis.json` | Conway era genesis parameters |

The files are written only when every download succeeded and the Shelley, Alonzo and Conway genesis files have the hashes named in `config.json`. Otherwise the command fails and the folder stays as it was. A file that the network does not publish, such as `checkpoints.json`, is skipped when no other file refers to it.

After downloading, point your config at the directory:

```bash
# In your scm config file:
# "node_config_path": "/path/to/config/mainnet/config.json"
```

### database-snapshot

Download a Mithril-certified blockchain snapshot to bootstrap a node without syncing from genesis.

```bash
scm download database-snapshot
scm download database-snapshot --network preprod --download-dir /data/preprod
```

Mithril is a stake-based threshold multi-signature scheme that certifies snapshots of the Cardano chain state. Downloading a certified snapshot lets you start a node fully synced in minutes rather than days.

**Options:**

| Option | Description |
|--------|-------------|
| `--network`, `-n` | Network to download the snapshot for (defaults to the configured network). |
| `--download-dir`, `-d` | Directory to download into. Defaults to `download_dir` in the `mithril` section, then to the parent of `cardano.database` when that ends in `db`. Required when `--network` is not the configured network. |
| `--yes`, `-y` | Delete a database that is already there without asking for confirmation. |
| `--ignore-node-version` | Download the snapshot even if the installed `cardano-node` is too old for its ledger state. The node then rebuilds it from the first block. |

The client unpacks the snapshot into a `db` directory inside the download directory. If a node database is already there, `scm` asks before it deletes it. In a script, where it cannot ask, it stops unless you pass `--yes`.

Nothing is deleted, even with `--yes`, when:

- a running node is using the database;
- the installed `cardano-node` is of an older release than the one that made the snapshot, such as 11.1 and 11.2 (in a terminal without `--yes`, `scm` asks instead; `--ignore-node-version` skips the check);
- the snapshot would not fit on the disk, also counting the space that the existing database frees (on an exFAT disk, a download can need two to three times the size of the database);
- Mithril has no snapshot to offer or cannot be reached;
- the `db` directory holds something other than a node database.

When `mithril-client` runs in a container (`mithril.container`), `download_dir` and `--download-dir` are paths inside that container, and `scm` makes the same checks there. The default comes from `cardano.database`, translated with the `volumes` of the containers.

The aggregator endpoint and verification keys come from the `mithril` section of your config file. Any that are missing are taken from [Mithril's network configurations](https://mithril.network/doc/manual/getting-started/network-configurations) for mainnet, preprod and preview; the genesis and ancillary keys are downloaded from Mithril's GitHub repository.

> **Important:** Verify your Mithril aggregator endpoint and genesis verification key in your config before downloading. Using an untrusted aggregator could result in a corrupt database.

After extraction, configure your `cardano-node` to use the downloaded database directory.

## Notes

- An internet connection is required for both subcommands.
- The `download database-snapshot` subcommand requires Mithril client to be installed. Install it with `scm install mithril` first.
- Downloaded configuration files are pinned to a specific network. Do not mix mainnet config files with a preprod node or vice versa.
