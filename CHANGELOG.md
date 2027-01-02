## 0.24.1 (2027-01-01)

### Fix

- **deps**: require the latest swift-cardano packages

## 0.24.0 (2026-12-31)

### Note

This release makes scm stricter about money, keys and downloads. Check your scripts before you update:

- Submitting without a prompt needs `--yes`, also when `CARDANO_MULTITOOL_SKIP_PROMPT` is set. Unusual values from a provider need `--accept-provider-values`.
- Anchor documents are downloaded and checked against their hash; `--skip-anchor-verify` turns this off. `file://` anchors no longer work, and documents are limited to 2 MB.
- Downloads from private addresses need `--allow-private-hosts`, and unverified tool releases need `--allow-unverified`.
- A misspelt network or mode is an error instead of mainnet. Amounts such as `1,5` are refused.
- An existing operational certificate is not overwritten, and a missing or wrong counter stops the command.
- `asset mint` and `asset burn` refuse `--use-cardano-cli`. `--passphrase` needs `--encryption basic`.

Also new:

- scm reads the node configuration files that come with cardano-node 11.2, and starts Ogmios with them.
- `scm run` stops the node, Ogmios and Kupo when you stop scm, and waits until they have shut down. Another Ctrl-C does not cut the shutdown short.
- `scm download database-snapshot` checks the disk space and your node version before it replaces a database.
- `scm install` updates tools that are already installed.

Known limit: scm does not support the Dijkstra era yet, which the preview network entered on 2026-12-28. Some commands may fail there.

### Feat

- **install**: update installed tools and verify downloads

### Fix

- **install**: do not take a date in a folder name for a release
- **run**: stop services on Linux and wait for them after a second Ctrl-C
- merge the security audit fixes and require the audited packages
- require the audited packages, show remote text safely and keep redirects from crashing on linux
- **work-offline**: show file labels without control characters
- check amounts, recipients and inputs before moving funds
- protect key files, certificate counters and configs
- verify anchors, downloads and proposals before they are used
- **download**: pass the mithril config and replace databases safely
- **run**: start ogmios with the enveloped node config
- **run**: stop the node, ogmios and kupo when scm is stopped
- **config**: find genesis files in the enveloped node config
- **run**: keep API keys out of the missing-config error

### Refactor

- **run**: stop services with swift-cardano-utils 0.6.2

## 0.23.4 (2026-12-23)

### Note

- Koios: addresses with more than 1,000 UTxOs are now read in full, and the stake pool list works again.
- Demeter: transaction evaluation works, and addresses holding many reference scripts no longer fail. The same addresses read faster on Blockfrost and Iagon Insight.
- Iagon Insight: looking up a single UTxO now keeps its reference script.
- cardano-cli: UTxOs carrying native or Plutus V3 reference scripts can be read.

### Fix

- **deps**: require swift-cardano-chain 0.19.3 and swift-cardano-wallet 2.1.1

## 0.23.3 (2026-12-09)

### Note

- Submitting no longer looks hung under `op run`. `op run` masks secrets by piping the output, which held back the confirmation question; it is now asked on the terminal as a plain `[y/N]` line. Pass `--yes` (`-y` on `transaction submit`) with `--submit` to skip the question. The question title typo "Confim" is gone.
- Balances of addresses that never had a transaction now show 0 on Blockfrost and Demeter instead of "Failed to retrieve UTXOs".

### Fix

- **deps**: resolve swift-cardano-chain 0.19.1 for unused addresses
- **submit**: show the confirm prompt under op run and add --yes

## 0.23.2 (2026-12-08)

### Fix

- **deps**: resolve swift-nexus-api 0.1.2 so Nexus submits report success

## 0.23.1 (2026-12-08)

### Note

- `blockfrost_provider = "iagon_insight"` now works on preview too: Iagon Insight serves mainnet, preprod and preview with one key. Picks up swift-cardano-chain 0.19.0 and swift-iagon-insight-api 0.3.0.

### Fix

- **deps**: require swift-cardano-chain 0.19.0 for Iagon Insight on preview

## 0.23.0 (2026-12-08)

### Note

- Every command that reads an encrypted signing key now takes its password from `--decrypt-password` or `CARDANO_MULTITOOL_DECRYPT_PASSWORD`. This covers all send, asset, governance and certificate commands, `transaction build`/`sign`/`witness`, `sign cip*`, the pool, DRep and committee queries, `gen node-operational-certificate` and `gen key-rotation`. Every command that creates an encrypted key (`protect encrypt` and `gen` with an `enc` method) takes `--encrypt-password` or `CARDANO_MULTITOOL_ENCRYPT_PASSWORD`. Prefer the variables, for example through `op run`: a flag value shows in the process list.
- A weak or empty password from the flag or variable stops the command instead of prompting. A wrong one fails instead of asking again.
- With the SwiftCardano backend, encrypted keys are decrypted in memory. cardano-cli needs a file, so it gets the decrypted key in a private temporary folder (0700, file 0600) for that one call; a folder left by a killed scm is deleted on the next run.
- Pool, DRep and stake-key IDs come from the `.vkey` beside an encrypted `.skey`, so they need no password.
- `protect encrypt` gains `--yes`.
- Fixed: generating keys with an `enc` method failed for payment-and-stake-address, payment-address-only, policy, node cold, KES and VRF keys, and DRep keys. `payment-and-stake-address` also left the stake key unencrypted.
- New `blockfrost_provider` setting (`blockfrost`, `demeter`, `iagon_insight` or `nexus`) and `blockfrost_base_url` for any Blockfrost-compatible server. Blockfrost.io itself closes on 2027-01-31.
- Picks up swift-cardano-chain 0.18.0, with native Iagon Insight and Nexus contexts, and swift-blockfrost-api 0.4.0.

### Feat

- password flags and env vars for encrypted keys on every command
- choose a Blockfrost-compatible provider or base URL

## 0.22.14 (2026-11-18)

### Fix

- require swift-cardano-txvalidator 0.6.5

## 0.22.13 (2026-11-08)

## 0.22.12 (2026-11-08)

## 0.22.11 (2026-11-08)

## 0.22.10 (2026-11-08)

## 0.22.9 (2026-11-08)

## 0.22.8 (2026-11-07)

## 0.22.7 (2026-11-07)

## 0.22.6 (2026-11-07)

## 0.22.5 (2026-11-07)

### Fix

- adapt KES period and raw extended keys to swift-cardano-core 0.11

## 0.22.4 (2026-11-06)

### Fix

- sort UTxOs by lovelace for the UTxO limit

## 0.22.3 (2026-11-06)

## 0.22.2 (2026-11-04)

### Fix

- sign, witness and assemble offline without the offline transfer file
- assemble witness files in the older cardano-cli `[0, witness]` form (swift-cardano-core 0.10.1)

## 0.22.1 (2026-11-03)

### Note

- With `[utxorpc]` in front of cardano-cli or a node socket, commands that need that backend now find it behind the UTxO RPC server. In 0.22.0, `scm query leadership-schedule` refused to run ("requires an online cardano-cli context"), `scm query tip` lost its full output, the details panel lost the cardano-cli and node versions, stake delegation skipped its check that the pool is registered, and DRep info lost the node-socket handling of delegated stake.

### Fix

- look past the UTxO RPC server for backend-specific commands

## 0.22.0 (2026-11-03)

### Note

- New optional `[utxorpc]` config block: a UTxO RPC server (cardano-node 11.x `rpc.sock`, Demeter, Dolos, or cardano-node-api with `api_version = "v1alpha"`) goes in front of the chain context in `auto`, `online` and `lite` mode. It answers UTxO lookups, protocol parameters, the tip, submission and evaluation. The usual context still answers stake, pool and governance queries.
- The API key can come from `UTXORPC_API_KEY` instead of the config file.
- Before each command, the server is skipped with a warning if it doesn't answer within 5 seconds or its tip is more than 600 slots behind. The result is kept in `~/.scm/utxorpc-health.json` for 20 seconds.
- `scm config init` fills in `[utxorpc]` when it finds `rpc.sock` next to the node socket.
- Picks up swift-cardano-chain 0.16.1 and swift-utxorpc 0.1.0.

### Feat

- put a UTxO RPC server in front of the chain context

### Perf

- reuse the UTxO RPC health check for 20 seconds
- reuse the UTxO RPC health check for 60 seconds

## 0.21.0 (2026-10-30)

### Feat

- build against swift-cardano-core 0.10 with exact pool, vote and KES arithmetic

## 0.20.1 (2026-10-19)

### Note

- `scm ping` times the TCP connect and the handshake separately: `connected: tcp 56 ms, handshake 4038 ms`. A busy relay can accept the connection at once and take many seconds to answer the handshake; before, that showed up as "No answer … within 10s".
- New `--handshake-timeout` (default 30 s) bounds the handshake on its own. `--timeout` (10 s) still bounds the connect and each answer after it.
- Errors now name the step that failed: the connection was refused, the host never answered, it closed the connection during the handshake, or the handshake took too long (with a suggested `--handshake-timeout`).
- Picks up swift-cardano-network 1.3.0.

### Fix

- **ping**: time TCP connect and handshake apart, with a 30 s handshake timeout and clear errors

## 0.20.0 (2026-10-19)

### Note

- New `scm ping`, modelled on `cardano-cli ping`, with three modes:
  - `ping` (default) connects once, shows the handshake time, then times `--count` keep-alive round trips.
  - `--mode tip` reads a node's chain tip.
  - `--mode query` lists every protocol version the node supports, with diffusion mode, peer sharing and Peras flags.
- `scm ping` reaches relays as `host:port`, and a local node over its socket when given a path. It needs no API key and no config (it uses mainnet unless `--network-magic` or your config says otherwise). `--json` is supported, and a node that never answers makes it exit 1, so it works as a health check.
- Picks up swift-cardano-network 1.2.2: NtN v15, the handshake version query, one-shot keep-alive, and library logs on stderr.

### Feat

- **ping**: keep-alive round trips, full version query and socket targets
- **ping**: ping remote nodes with ping, tip and query modes

### Fix

- clear unused-variable and needless-try build warnings

## 0.19.1 (2026-10-08)

### Fix

- **deps**: show pool and DRep delegations from newer cardano-cli via swift-cardano-utils 0.5.8

## 0.19.0 (2026-10-07)

### Note

- Every build wizard asks for the transaction TTL, with `--ttl-extra`, `--ttl-override` and `--no-ttl`.
- `scm transaction validate` checks the fee as the node will charge it once the transaction is signed. An unsigned transaction whose fee covers its unsigned bytes, but not the signatures still to be added, now fails with **Fee Too Small** (the node's `FeeTooSmallUTxO`) before anyone signs.
- `scm transaction validate` now exits 1 when the transaction is invalid, as text or `--json`, so scripts can stop on it.
- Fees are the node's minimum exactly: the transaction is sized without its one-byte validity flag, as the ledger sizes it, 44 lovelace less than before. Certificates are written as a tagged set, like the inputs.
- Picks up swift-cardano-txbuilder 1.2.0, txvalidator 0.5.0, swift-cardano-cips 0.4.0 and swift-cose 1.3.3.

### Feat

- ask for the transaction TTL in every build wizard, with --ttl-extra, --ttl-override and --no-ttl

### Fix

- **tx validate**: exit with failure when the transaction is invalid
- **deps**: exact fees and hardware wallet builds from swift-cardano-txbuilder 1.2.0, and the signed-size fee check from swift-cardano-txvalidator 0.5.0

## 0.18.0 (2026-10-06)

### Note

- Every command that builds a transaction now asks **Sign the transaction?** before **Submit?**, and only asks to submit when you sign. `--no-sign` builds without reading any signing key, so keys can stay offline; the unsigned transaction is kept for `scm transaction sign`. Pool registration and retirement, votes and mint/burn no longer need the cold, owner, voter or policy signing keys unless you sign.
- Unsigned transactions are saved as `<name>.unwitnessed.tx`; `sign` and `assemble` name their output `<name>.signed.tx`.
- `transaction witness` saves each witness where you choose (`--out-file`, one per signing key, or the wizard), defaulting to `<transaction-name>.<key-role>.witness`, e.g. `qwe1.node.witness`. It no longer crashes with `--use-cardano-cli`, and `--submit` now submits.
- New `scm generate pool-id` writes `<name>.pool.id` and `<name>.pool.id-bech` from a pool ID, cold key or pool file.
- Picks up swift-cardano-core 0.8.5, swift-cardano-chain 0.12.0, txvalidator 0.4.3, txbuilder 1.1.2 and swift-cardano-explorers 0.1.2.

### Feat

- ask whether to sign before submitting and save unsigned txs as .unwitnessed.tx
- add generate pool-id

### Fix

- save witnesses where chosen, named <tx>.<role>.witness

## 0.17.0 (2026-09-29)

### Note

- Explorer links now come from [swift-cardano-explorers](https://github.com/Kingpin-Apps/swift-cardano-explorers). `blockchain_explorer` also takes `dreptalk` and `poolpm`.
- Links were checked against the live sites and several were corrected: Cardanoscan blocks use `/block/`, Cexplorer governance actions use `txhash#index` and committee members `/gov/cc/`, and DReps are written as CIP-129 ids everywhere.
- Where the chosen explorer has no page for something, or no site on the network, the link is left out.

### Feat

- explorer links from swift-cardano-explorers, adding DRepTalk and Pool PM

## 0.16.0 (2026-09-27)

### Note

- Tab completion for zsh, bash and fish: Homebrew and the `.deb` install it; for other installs run `scm install completions`.
- With an `[ogmios]` backend, `scm` now reads addresses and outputs from Kupo when the `[kupo]` server answers its health check, and uses Ogmios alone otherwise.
- `--tool` now lists `swift-cardano` and `cardano-cli` in help; the old spellings still work.
- Picks up the stack fixes from swift-cardano-core 0.8, txvalidator 0.4 and txbuilder 1.1: transaction IDs and re-encoding keep the original CBOR bytes, and fees are sized as the ledger does.

### Feat

- add scm install completions
- complete paths, install methods and key names in shell completions
- read outputs from Kupo when it is running alongside Ogmios

### Fix

- offer only parseable values for tool, network, period and language

### Refactor

- parse install --method and cip129 --prefix as enums

## 0.15.2 (2026-09-24)

### Note

- An absolute `--name` (e.g. `/keys/k`) is now used as given; previously it was created inside the current directory.

### Fix

- resolve key-rotation upload dir and latest-file search next to the name prefix
- honour absolute paths in protocol-parameters prompt, claim-to-self lookup and config path display
- resolve absolute --name prefixes as-is instead of under cwd

## 0.15.1 (2026-09-24)

### Fix

- pick up the tag-258 indefinite-array decode fix from core 0.7.1 and txvalidator 0.3.4

## 0.15.0 (2026-09-24)

### Feat

- publish scm as a multi-arch container image

## 0.14.2 (2026-09-24)

## 0.14.1 (2026-09-24)

## 0.14.0 (2026-09-23)

### Feat

- validate certificate, vote and proposal redeemers, and hash bodies faithfully

## 0.13.2 (2026-09-23)

### Fix

- pick up reward redeemer support and Plutus Data equality fix from uplc 0.5.0

## 0.13.1 (2026-09-23)

### Fix

- label the redeemer table as remaining budget and mark unmeasured budgets
- skip gpg tests unless gpg actually works, so CI cannot hang

## 0.13.0 (2026-09-23)

### Feat

- add --yes to protect decrypt for non-interactive use
- honor CARDANO_MULTITOOL_DECRYPT_PASSWORD in protect decrypt
- suggest .json files in envelope file prompts

### Fix

- read the stored envelope in protect encrypt and decrypt
- drop the plaintext cborHex when encrypting a signing key

## 0.12.0 (2026-09-22)

### Feat

- accept versatile address inputs when building transactions
- add yaci devkit chain context and devkit mode

## 0.11.0 (2026-09-16)

### Feat

- use the file path prompt for file and directory selection across commands
- add file path prompt with completion for file selection
- add hash and text-view commands

### Fix

- honor --tool in build and generate wizards
- honor --tool in hash command wizards
- use invalidHereAfter for policy time locks and reject mismatched policy IDs (core 0.5.2)

## 0.10.3 (2026-09-16)

### Fix

- require swift-cardano-utils 0.5.6 (cardano-cli query stake-pools JSON)
- detect pool registration status per pool and never guess the deposit

## 0.10.2 (2026-09-16)

### Fix

- register pools from pool.json hashes when key files are unavailable

## 0.10.1 (2026-09-16)

### Feat

- fetch registered pool params for pool-json and pool-registration

### Fix

- require swift-cardano-chain 0.7.4 (Koios pool metadata mismatch, relay ports)
- pass absolute paths to cardano-cli

## 0.9.1 (2026-09-16)

### Fix

- allow pool retirement without a pool.json via --pool-operator and --cold-signing-key

## 0.9.0 (2026-09-14)

### Feat

- accept enterprise <name>.addr files wherever a payment address name is given

### Fix

- require swift-cardano-chain 0.7.3 (Koios protocol parameters crash)
- bump swift-cardano-core to 0.5.1 to fix redeemer decode crash

## 0.8.3 (2026-09-03)

### Fix

- correct zero ADA balances when using the Koios backend

## 0.8.2 (2026-06-25)

### Fix

- make CODESIGN_IDENTITY lazy so release-universal builds without it

## 0.8.1 (2026-06-25)

### Feat

- config init autodetects node socket (CARDANO_NODE_SOCKET_PATH) and share/<network> config+topology; dry-run no longer requires a config path

### Fix

- use fflush(nil) so Submit builds on Linux (global 'stdout' var is not concurrency-safe under strict concurrency)
- rewards-withdraw usage example shows --stake-address (not the nonexistent --stake-address-name)

## 0.8.0 (2026-06-25)

### Feat

- add 'query stake-pool --strict' for off-chain metadata verification (lenient by default)
- add send ada command (amount denominated in ADA)
- add config node-config, genesis, and topology subcommands

### Fix

- config show degrades gracefully in non-interactive sessions instead of fatalError on the wizard prompt
- sign cip36 accepts the extended .vote.vkey from generate vote-key (unwrap 64-byte key to 32-byte voting key)
- key-rotation builds sub-commands via parse([]) so opcert generation runs (was: unset-arg trap, no opcert)
- build stake-address via cli uses stake-address builder (not payment) and avoids double-write
- absolutize pool.json key paths and build-address vkey paths passed to cardano-cli
- absolutize file paths passed to cardano-cli (cli runs in cardano.working_dir, not user cwd)
- node opcert generation — JSON-safe KES expire date + use temp file path (not file:// URL)
- match witness output file by full name (transaction witness crashed on force-unwrap)
- don't reject send-all sweep on zero fee-payment change output
- make pool.json round-trip robust (optional FilePath keys, ISO-8601 dates)
- sign pool registration with each owner's stake key (MissingVKeyWitnessesUTXOW)
- parse always-abstain/always-no-confidence for --drep arguments
- always surface transaction submission failures (emit to stderr before exit)
- correct asset mint/burn usage examples to use --amount
- add --cold-signing-key to committee auth/resign certificate commands
- add --drep-signing-key to update and unregister drep commands
- join credential file paths with a separator in argument parsers
- add --drep-signing-key and resolve .drep.vkey credential file path
- don't fail delegation when on-chain pool-list check errors
- load Conway Unregister cert in stake deregistration tx flow
- lovelace amount units, payment-address-only addr file, cli stake addr build, blockfrost 404 empty
- load Conway Register cert and use --signing-keys in certificate tx flow
- auto-proceed transaction submission confirmations when non-interactive
- gate certificate prompts behind isInteractiveSession to avoid non-interactive crashes
- remove leftover try after path-helper refactor
- route query/governance/transaction prompts through isInteractiveSession to avoid non-interactive crashes
- tolerate relative paths in path-styled output via pathComponent helper
- replace non-interactive prompt crashes with clean errors and relative-path support
- resolve tool and apply key-gen defaults so generate/build don't crash non-interactively
- accept advertised --tool value and correct certificate usage strings
- ignore empty blockfrost/koios config values and emit placeholders
- avoid spurious offline fallback and duplicate lite-mode retry

### Refactor

- rename config show/set type 'node-config' to 'node'
- unify config show/set with a type argument and wizards

## 0.7.0 (2026-06-13)

### Feat

- derive DRep and policy mnemonic keys via swift-cardano-signer

## 0.6.0 (2026-06-12)

### Feat

- support message encryption on Linux via swift-crypto

### Fix

- correct misspelled --block-poducer flag to --block-producer
- replace Apple-only APIs with cross-platform equivalents
- guard Apple-only imports for Linux compatibility
- update dependencies

## 0.5.0 (2026-06-09)

### Feat

- add Query PoolCalidusKey command
- add Governance CIP-129 encode/decode and Canonize commands
- add Byron, Calidus, BIP-32 derived, Ed25519, and CIP-36 vote keys
- add Sign and Verify commands with CIP-8/30/36/88/100 subcommands
- add SignerUtils shared signing helpers
- Add VoteUtils for governance voting logic and MintBurnUtils tests

### Fix

- parse govActionDeposits keys via GovActionID(argument:)
- align asset usage strings and error messages with --fee-payment-address
- expose singular --message and --witness-file CLI flags
- make PoolJSON --overwrite a proper boolean flag
- register transaction id subcommand as txid with id alias
- correct rewards-wirhdraw enum rawValue typo
- dispatch StakePoolDeregistrationCertificate for pool-deregistration
- add DRep key generation
- add more query commands

## 0.4.2 (2026-05-31)

### Feat

- **generate**: add mnemonics method to payment-address-only

### Fix

- update dependencies to remove OpenSSL linking error
- add more tests
- **certs**: resolve $adahandle in pool-registration cert
- **certs**: resolve $adahandle in pool-deregistration cert
- **certs**: resolve $adahandle in resign-committee-cold cert
- **certs**: resolve $adahandle in update-drep cert
- **certs**: resolve $adahandle in unregister-drep cert
- **certs**: resolve $adahandle in register-drep cert
- **certs**: resolve $adahandle in move-instantaneous-rewards cert
- **certs**: resolve $adahandle in genesis-key-delegation cert
- **certs**: resolve $adahandle in auth-committee-hot cert
- **certs**: resolve $adahandle in vote-register-delegate cert
- **certs**: resolve $adahandle in stake-vote-register-delegate cert
- **certs**: resolve $adahandle in stake-vote-delegate cert
- **certs**: resolve $adahandle in stake-register-delegate cert
- **certs**: resolve $adahandle in vote-delegation cert
- **certs**: resolve $adahandle in stake-address-deregistration cert
- **certs**: resolve $adahandle in stake-address-delegation cert
- **certs**: resolve $adahandle in stake-address-registration cert
- **rewards-withdraw**: resolve $adahandle before dereferencing addresses
- **send**: resolve $adahandle before dereferencing destination/fee address

### Refactor

- **adahandle**: add resolveStakeAdaHandle helper for stake-side arguments
- **generate**: route mnemonic keygen through wallet pkg; add hybrid payment coverage

## 0.3.1 (2026-05-29)

### Fix

- regenerate Version.swift after 0.3.0 bump

## 0.3.0 (2026-05-29)

### Feat

- widen money/slot/epoch types for core 0.4.x
- drop Lib suffix from library product

### Fix

- refactor transaction validation and error handling

## 0.2.0 (2026-05-15)

### Feat

- implement `install` command for Cardano ecosystem tools and update dependencies

### Fix

- improve swift version compatibility
- add more chain context
- improve validate display and use Utils struct
- Implement the `query stake-pool` command, update `query tip` configuration with usage and discussion, and refactor `query address` to use an argument.
- add generate pool json wizardry
- updated packages and new commands
- Implement node KES key generation command, add SwiftKES dependency, and update SwiftCardanoCore.
- latest changes
- add config show and select
- rename and add more commands

### Refactor

- add some better text and rename for easier use
- Replace boolean `useCardanoCLI` flag with a `tool` option for selecting address building method.
- Replace boolean `useCardanoCLI` flag with a `tool` option for selecting the key generation method in VRF and payment/stake address subcommands.
- Replace `useCardanoCLI` flag with a generic `tool` option and `getToolToUse()` method for key generation.
