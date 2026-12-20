@~/.claude/includes/verification-policy.md

<!-- Selective-load (Opus 4.8): eager floor = critical-rules + harness-workflow (this repo is
     harness-driven — the OTP dispatch→review→land loop is the active workflow). onchain-workspace
     is the harness workspace add-on (monorepo layout + sibling/3 + dependency shape), eager
     family-wide. Everything else previously imported here (across-instances, worktree, task-prioritization/writing, rmap,
     workflow-philosophy, web-command, elixir-setup, ex-unit-json, dialyzer-json, code-style,
     development-commands/philosophy, agent-economy) is skill-on-demand via the elixir / task-driver
     / dev-lifecycle plugins. The Linear-as-queue + Codex/Cursor delegation flow (delegation +
     onchain-workspace) is retired — harness replaced it. Re-add an @-import per-surface only if
     Opus visibly degrades on it. See ~/.claude/setup-guide.md § "Skills vs Includes". -->
@~/.claude/includes/critical-rules.md
@~/.claude/includes/harness-guardrails.md
@~/.claude/includes/onchain-workspace.md
@~/.claude/includes/node-portability.md

# OnchainTempo

Tempo blockchain primitives for Elixir. Extracted from MPP (Machine Payments Protocol) to provide standalone 0x76 transaction handling, TIP-20 encoding, RPC, and event parsing.

See the root `CLAUDE.md` for the family layout, the sibling/3 mechanism, and
the shared gate adjudications (reach #36, cowlib/gun, sobelow). This file
carries only what's specific to this package.

## Toolchain & check commands

Full post-merge QA: **`mix ci`** (= `mix precommit.full`), same shape as every
other package (root `CLAUDE.md` § Gates). Coverage floor here is **90%**
(`test.json --cover --cover-threshold 90 --exclude integration`, run under
`MIX_ENV=test` since `preferred_envs` in `def cli` is ignored inside alias
steps). `mix precommit` is the fast local loop.

- `mix ci` audits every native crate with `cargo audit` through the root shared
  helper. Vulnerabilities and offline fetch failures fail; warnings pass.
  Missing Cargo skips visibly; missing cargo-audit fails with
  `cargo install cargo-audit --locked`. See root Gates for the ignore policy.
- Like onchain and onchain_evm, onchain_tempo runs `cargo test` and
  `cargo clippy --all-targets -- -D warnings` through the shared helper in
  `precommit.full`. Missing Clippy skips visibly. Production code denies
  `clippy::unwrap_used`, with an exemption for test builds.
  `check.dispatch` only checks formatting and compilation.
- `.reach.exs` carries no `smells.ignore` entries — this package's smell pass
  is clean without any workaround.
- `deps.audit.gated` runs against `.mix_audit_ignore` (symlinked from the
  root file — see root `CLAUDE.md` § Adjudicated findings).

## Commands

```bash
mix test.json --quiet              # Unit tests (AI-friendly JSON)
mix test.json --quiet --failed     # Re-run failures
mix test.json --quiet --include integration  # + integration tests
mix dialyzer.json --quiet          # Type checking
mix credo --strict --format json   # Static analysis
mix sobelow                        # Security scanner
mix doctor                         # Docs/specs coverage
mix format                         # Auto-format (Styler)
```

## Architecture

This is a **library** (not a Phoenix app). It provides Tempo-specific blockchain primitives that any Elixir project can use.

### Module Map

```
OnchainTempo                       — Root module, Discoverable entry point
Onchain.Tempo.TIP20                — TIP-20 selectors, calldata encoders, DEX address
Onchain.Tempo.Transaction          — 0x76 struct, deserialize, payment matching, fee payer co-signing
Onchain.Tempo.Transaction.Builder  — Build + sign 0x76 transactions from scratch
Onchain.Tempo.RPC                  — broadcast_async/sync, fetch_receipt, parse_receipt, simulate (pre-broadcast eth_simulateV1)
Onchain.Tempo.Transfer             — TransferWithMemo event log parsing
Onchain.Tempo.Faucet               — Moderato testnet faucet (tempo_fundAddress) wrapper
```

### Node Portability (constrained, not portable)

The family-wide law is `node-portability.md` (`@`-imported above): our own node is a
privileged environment and consumers run something else. **This repo is the deliberate
exception to its rule 2** — and the exception has to be stated, not assumed:

- **Tempo-specific methods are the product here, not a portability bug.**
  `eth_sendRawTransactionSync` (`lib/onchain/tempo/rpc.ex`) and `tempo_fundAddress`
  (`lib/onchain/tempo/faucet.ex`) are Tempo protocol extensions; a generic Ethereum
  endpoint answers `-32601`. Wrapping them is correct. What rule 2 still demands is that
  you don't reach for an extension where a standard method would do — check first.
- **What varies for the consumer is *which Tempo endpoint*, not which chain.** Mainnet
  (4217, `https://rpc.tempo.xyz`) and Moderato (42431,
  `https://rpc.moderato.tempo.xyz`) do not serve the same surface: **the faucet is
  Moderato-only**. A new function must say which networks serve it, in its `@doc`.
- **`TEMPO_RPC_URL` is a real, consumer-visible override** read by
  `Onchain.Tempo.Faucet.rpc_url/0`. It was undocumented outside the source until
  2026-08-25; keep it in `README.md` § "Tempo Networks" if its behaviour changes.
- **The offline surface is the majority of the package** — `Transaction`, `Builder`,
  `TIP20`, `Transfer` need no node at all. Prefer growing that side; a new function that
  needs a live endpoint should justify why the work can't be done offline.

### Key Design Decisions

- **Signing uses the local secp256k1 backend directly** — `tempo-primitives` supplies the digest; `Onchain.Signer.Secp256k1.sign_payload/2` returns the signature and recovery bit. Native sender recovery rejects high-s secp256k1 signatures, so `Transaction.sender/1` and `Transaction.cosign_fee_payer/3` both return errors for them. `Onchain.Signer` handles EIP-1559 only.
- **TIP20 owns all selectors** — Single source of truth, eliminates duplication.
- **RPC uses plain errors** — `{:error, "message"}` not wrapped error structs.
- **Encoding belongs to tempo-primitives** — The separate `onchain_tempo` NIF owns transaction decoding, signing payloads, fee-payer hashes, and serialization. `Transaction` exposes typed named fields and signature unions; `Codec` is the internal JSON boundary. No public serde map or positional RLP field list is retained. ExRLP remains only in independent verification tests.

### Dependencies

- `onchain` — Core Ethereum utilities (RPC, ABI, signing, logs), via `sibling(:onchain, ...)`
- `req` — HTTP client for RPC calls
- `jason` — JSON encoding for RPC payloads
- `descripex` — Self-describing APIs
- `plug` — Required for Req.Test stubs (dev/test only)

### Tempo Network Chain IDs

| Network | Chain ID | RPC URL |
|---------|----------|---------|
| Mainnet | `4217` | `https://rpc.tempo.xyz` |
| Moderato (testnet) | `42431` | `https://rpc.moderato.tempo.xyz` |

### Dialyzer Notes

`.dialyzer_ignore.exs` carries exactly one entry: `~r/Function ExRLP\./`. ExRLP is transitive (onchain → cartouche → ex_rlp), used only from `test/support`, and transitive deps are not in the `:apps_direct` PLT — a false positive. Everything else (Jason/Req/Cartouche/Onchain/Descripex) resolves via the sibling/3 path branch since the monorepo; the standalone-era suppressions for those were pruned 2026-08-27. If a new unknown-function warning appears, regenerate the file wholesale rather than appending.

### Conventions

- Styler is the formatter plugin (runs automatically via `mix format`)
- `test/support/` is compiled in test env
- Integration tests live under `test/onchain/tempo/integration/`, tagged `:integration`, excluded by default. They self-fund fresh wallets via the Moderato `tempo_fundAddress` faucet RPC — no env var required. Override the endpoint with `TEMPO_RPC_URL`.
- All calldata functions accept raw binaries (20-byte addresses, 32-byte memos), not hex strings
- Error format: `{:ok, result} | {:error, String.t()}`

## Native build

`native/onchain_tempo` pins `tempo-primitives = 1.17.0`, with default features
disabled and only `std` + `serde`. Rust 1.100 or newer and a C/C++ toolchain
are required for source builds (aws-lc/commonware dependencies). No Tempo or
commonware dependency is added to the core ABI NIF.

`Onchain.Precompiled` supplies the shared targets and release naming.
`ONCHAIN_TEMPO_BUILD=1` forces a source build; a checkout without a checksum
also builds locally. Release assets belong under `onchain_tempo-v<VERSION>`.
From the monorepo root, run `bin/nif-release.sh prep onchain_tempo`. It
builds the artifacts and prints the `gh release create` command, which the
human runs (never an agent; root CLAUDE.md publish step 10). Then run
`bin/nif-release.sh finish onchain_tempo`. It verifies the release, writes
`checksum-Elixir.Onchain.Tempo.Native.exs` for commit before publishing Hex,
and prints the commit and publish commands.
The initial Tempo artifacts/checksum are not published by this change.

The native decoder adapts only the fee-payer-service `0x00` marker before
calling the upstream decoder: 1.17.0 emits this marker but its consensus
RLP decoder rejects it. All encodings come from upstream. Our signing remains Secp256k1-only. Decode, serialize, signing/transaction hashes,
fee-payer cosigning and sender recovery support secp256k1, P-256, WebAuthn
and keychain V1/V2. The decoder rejects unsupported signature and key types. Keychain recovery does not prove
on-chain authorization. Malformed signatures, incomplete calls,
and invalid validity windows now fail during decoding.

Focused verification (set `ONCHAIN_BUILD=1` if core release assets are unavailable):

```bash
cargo test --locked --manifest-path native/onchain_tempo/Cargo.toml
mix test test/onchain/tempo/verification/all_signatures_test.exs test/onchain/tempo/transaction_test.exs test/onchain/tempo/transaction test/onchain/tempo/verification/native_test.exs test/onchain/tempo/verification/differential_test.exs test/onchain/tempo/verification/property_test.exs
mix test test/onchain/tempo/integration/native_encoding_test.exs --include integration
mix check.dispatch
```

The live native test requires Moderato chain 42431, a working `tempo_fundAddress`
faucet, `eth_call`, `eth_getTransactionCount`, `eth_sendRawTransaction`, and
`eth_getTransactionReceipt`. Set `TEMPO_RPC_URL` to override the default.
It fails on unavailable setup. A plain run only verifies. The tracked evidence
files (`priv/verification/0x76/native_live_evidence.json` and
`all_signatures_live_evidence.json`: successful receipts plus a rejected
malformed envelope) are rewritten only with `ONCHAIN_TEMPO_RECORD_EVIDENCE=1`.
Do that deliberately and commit the files with the encoding change they prove.

See `docs/native-encoding-verification.md` for versioned parity and build evidence.

## 0.13 typed transaction contract

`fields` is removed. Use named integer quantities, binary addresses/data,
`:placeholder` for fee sponsorship, and typed atom-key maps for key authorizations.
`signature` is a tagged primitive or `{:keychain, version, user_address, inner}`.
The README carries the 0.11/0.12 migration table. Keep the upstream-field parity
test when adding fields or bumping tempo-primitives.

The ox oracle is pinned in `priv/verification/0x76/oracle/package-lock.json`.
Run `npm ci --prefix priv/verification/0x76/oracle` and then
`npm run generate --prefix priv/verification/0x76/oracle` to regenerate vectors.
The live native test uses Node.js plus that install to produce a fresh P-256
transaction and records `all_signatures_live_evidence.json`. Setup failures fail
loudly. `MIX_ENV=test mix run scripts/check-transaction-coverage.exs` grades
Transaction's 95% floor with focused tests.
