# Changelog

Completed roadmap tasks. For upcoming work, see [ROADMAP.md](ROADMAP.md).

---

## [Unreleased]

### Added

- `Onchain.EVM.simulate_batch/2` and `simulate_batch!/2` accept per-call `:from` and `:value` in `{address, data, options}` tuples. Existing pairs still use the batch sender and zero wei. Each sender advances its own nonce on the shared fork.

## [0.9.0] — 2026-12-21

### Added

- `Onchain.Solidity.compile/2` (and `compile!/2`) compiles Solidity source natively to ABI JSON and bytecode via `solar-compiler 0.3.1` inside `onchain_solidity`, supporting `:root_contract` selection and bounded source/AST depth checks on `DirtyCpu`.

### Changed

- Requires `rustler_precompiled ~> 0.10` (was `~> 0.9`). 0.9.x overwrote an already-loaded NIF file in place instead of removing it first. In a consumer that compiles this package in two environments (dev, then a test child sharing the path dependency's `priv/`), the first VM segfaulted at halt on Linux (exit 139). This was the onchain_aave and onchain_aerodrome `mix ci` crash. Fixed upstream in rustler_precompiled 0.10.0. The committed lock already resolves 0.10.1.
- Native (`onchain_evm`): upgraded `revm` to `43.0.3`, `revm-database` to `43.0.1`, `alloy` to `2.9.0`, and `alloy-primitives` to `1.8.1`; switched the fork Tokio runtime to a single-worker multi-thread runtime required by `revm-database 43`, added URL redaction, timeout classification, fork panic guards, and Cancun/EIP-6780 `SELFDESTRUCT` regression coverage.
- Native (`onchain_solidity`): upgraded `solar-parse` to `0.3.1` and added `solar-compiler 0.3.1`, with 1 MiB source bounds, lexer delimiter depth caps, bounded AST depth validation before lowering, `DirtyCpu` scheduling, and `catch_unwind` guards.
- Native: `native/onchain_evm/Cargo.lock` refreshed for RUSTSEC-2026-0338/0340/0343/0523/0524 (quinn-proto 0.11.19), 0538 (quinn-udp 0.5.16), 0346/0347/0348/0349 (rustls 0.23.46), 0382 (rustls-webpki 0.103.17), 0383 (webpki-root-certs 1.0.12), 0592 (url 2.5.9) and 0386 (tokio 1.54.1). No Cargo.toml change; published precompiled NIFs pick this up at the next release. RUSTSEC-2026-0387 (crypto-bigint 0.5.5 via alloy/revm → k256 0.13 → elliptic-curve 0.13) remains: no fixed 0.5.x release exists and no alloy/revm release has moved to k256 0.14.
- Native: `native/onchain_evm/Cargo.lock` and `native/onchain_solidity/Cargo.lock` refreshed for RUSTSEC-2026-0649/0650/0659 (`serde_json` 1.0.151 → 1.0.157). Added commented per-advisory ignores for RUSTSEC-2026-0387 (`crypto-bigint` 0.5.5: public-input precompiles only in `onchain_evm`, lockfile-only in `onchain_solidity`) in each crate's `.cargo/audit.toml`, tracked for removal in roadmap task 9056.

## [0.8.0] — 2026-10-01

### Changed

- Requires onchain `~> 0.16`, where `ABI.*` and `Cartouche.*` are renamed to `Onchain.*` (onchain's CHANGELOG has the full module map). Calls into the core now use the new names; this package's own public API is unchanged. `Onchain.Trace` stays onchain_evm's `debug_*` wrapper; the core's former `Cartouche.Trace` struct is `Onchain.RPC.Trace`.
- `Onchain.Trace.storage_at/3` reads `eth_getStorageAt` through
  `Onchain.RPC.eth_get_storage_at/3`. The public result is still a 32-byte
  hex string, and node errors stay `{:error, {:rpc_error, map}}`.
- Widened `rustler_precompiled` from `~> 0.9.0` to `~> 0.9`, admitting 0.10.0
  (adds NIF 2.18 support; onchain_evm still ships NIF 2.15 artifacts).

## [0.7.1] — 2026-09-16

### Fixed

- Run the offline test suite in `mix check.dispatch`, so a failing test blocks harness review.

- Preserve the RPC chain ID in the EVM and transaction environments for calls,
  transactions and batches, including explicit `spec_id` overrides. L2 forks
  now return their own `CHAINID` instead of Ethereum mainnet's `1`. Regression
  coverage executes the opcode on Ethereum, Optimism and Base forks.

## [0.7.0] — 2026-08-27

### Changed

- **`{:descripex, "~> 0.12"}` → `{:descripex, "~> 1.0"}`.** descripex 1.0.0 is
  the stable major line, behaviourally equal to 0.13.0 per its own CHANGELOG
  ("No behavioural change over 0.13.0"). A requirement narrowing, hence this
  minor.

- **Repo moved into the `onchain-stack` monorepo.** Source, issue tracker and
  release tags now live at `github.com/ZenHive/onchain-stack`, under
  `packages/onchain_evm/`; the tag scheme is `onchain_evm-v<version>` (was a
  bare `v<version>` in the standalone repo). The standalone
  `ZenHive/onchain_evm` GitHub repo is archived. The Hex package name and
  public API are unchanged. Starting with this version, precompiled NIF
  downloads are served from `onchain-stack` release tags
  (`onchain_evm-v<version>`); older published versions keep loading their
  artifacts from the archived standalone repo's release tags.

### Documentation

- **`README.md` § "Node compatibility"** — separates the two node requirements
  that were previously conflated: `Onchain.Trace` needs the `debug_*` namespace
  (gated behind a paid tier on most hosted plans), while forked simulation needs
  only standard state reads but at the fork block, so a historical fork needs an
  archive node. Points consumers at `Onchain.Trace.available?/1` to probe rather
  than guess.

  Companion change outside the package: `CLAUDE.md` gains a **Node Portability**
  section (and imports the shared `node-portability.md` include), so the rule that
  our archive node is a privileged environment rather than the reference one is
  ambient for every agent working in this checkout, not folklore.

## [0.6.0] — 2026-08-23

### Added

- **`mix ci` gates the Rust half.** The comprehensive gate now runs `cargo test`
  and `cargo clippy --all-targets -- -D warnings` over both native crates after
  the Elixir suite, so a Rust regression or a new clippy diagnostic fails the
  same gate Elixir does. Each crate denies `clippy::unwrap_used` in its
  `Cargo.toml`, with a crate-root `#![cfg_attr(test, allow(...))]` so test code
  keeps its unwraps; `expect_used` stays allowed. The dispatch-scale
  `mix check.dispatch` and the fast `mix precommit` loop are unchanged — neither
  pays the cargo cost. A host without `cargo`, or without the clippy component,
  is reported as a skip rather than failed.

- **Independent EVM semantics verification against official `ethereum/tests`.**
  A test-only harness replays official Istanbul and Frontier vectors
  (CALL/CREATE/revert, SSTORE/LOG/gas, and a top-level create transaction)
  through revm, with KEVM/Kontrol on a pinned image as the independent oracle.
  Each vector's assertion set is derived from the fixture rather than written
  per case, so a vector cannot silently be checked on fewer keys than the
  oracle checks; negative controls confirm that corrupted output, post-state,
  and storage are each rejected. The fixtures, the verification ledger and
  the pinned Kontrol runner stay out of the package; the `#[cfg(test)]`
  Rust module ships with `native/*/src` but compiles into nothing.

- **Precompiled NIF artifacts via `rustler_precompiled`.** Both native crates
  ship prebuilt for five targets (`aarch64`/`x86_64-apple-darwin`,
  `x86_64`/`aarch64-unknown-linux-gnu`, `x86_64-unknown-linux-musl`), so a
  consumer no longer needs a Rust toolchain. The GNU targets are built against
  glibc 2.28 so they load on older distributions. Windows is deliberately
  absent — `cargo-zigbuild` cannot produce `x86_64-pc-windows-msvc` — and
  Windows consumers compile from source, as does anyone setting
  `RUSTLER_PRECOMPILED_FORCE_BUILD_ALL=1` or `ONCHAIN_EVM_BUILD=1`. Artifacts
  are cross-built locally by `scripts/build-precompiled.sh`; there is no CI to
  build them. A checksum *mismatch* always fails the load, while a *missing*
  `checksum-*.exs` fails only for a Hex-installed package — where `files:`
  guarantees it ships — and source-builds in this repository's own checkout.
  Both checksum files are committed as of this release, so the download path is
  what a consumer actually takes.

- **Per-contract `Multicall` helpers from `Onchain.Contract.Generator`.** Each
  generated module now emits a nested `Multicall` with typed call builders and
  result decoders for view/pure functions, targeting
  `Onchain.Multicall.aggregate3/2`.
- **Elixir-boundary validation of the documented `Onchain.EVM` option surface.**
  Malformed `:rpc_url`, `:block`, `:from`, `:value`, `:gas_limit`,
  `:timeout_ms`, `:state_overrides`, and `simulate_batch/2` `calls` return a
  tagged `{:error, {atom, term}}` without crossing the NIF.
- **Fork block environment and state-override fidelity.** Simulations populate
  `BlockEnv` from the forked block header (number, timestamp, basefee, gas
  limit, coinbase, prevrandao). State overrides load the account from the fork
  before amending, so an override no longer clobbers un-fetched code, balance,
  or nonce.
- **Fork-aware EVM revision selection.** Simulations select the mainnet `SpecId`
  active at the resolved fork block. Unknown chain ids return `:fork_error`
  instead of silently executing under mainnet rules; an archive-node test pins
  `TLOAD` behavior on both sides of the Cancun boundary.
- **Solidity parser-frontend spike.**
  `native/onchain_solidity/PARSER_FRONTEND_SPIKE.md` evaluated frontends against
  Solidity 0.8.36 and recommended `solar-parse` as the successor to
  `solang-parser` 0.3.5, after measuring four post-0.8.24 syntax failures
  (transient storage and custom storage layouts). Implemented below.

### Changed

- **Per-call tokio runtime construction was measured and left alone.** Against
  an archive node at fork block 20,000,000, constructing the `current_thread`
  runtime costs a median 1.0 µs while the simulate calls it serves take
  2.906 s (cheap) to 4.079 s (expensive) — at most 0.000034% of wall time.
  Sharing a runtime would also serialize `block_on` callers. Recorded in
  `native/onchain_evm/RUNTIME_SPIKE.md` with a regression tripwire.
- **Solidity source parsing migrated from `solang-parser` 0.3.5 to
  `solar-parse` 0.2.0.** `Onchain.Solidity.parse_sol/1` and
  `Onchain.Contract.Generator` now accept Solidity 0.8.27+ forms that previously
  failed at compile time (`transient` state variables; literal, constant, and
  `erc7201` custom storage layouts). Parse errors cross the NIF as rustc-style
  diagnostics (file position and expected tokens) rather than Debug dumps of
  parser types. Deeply nested expressions return `{:error, {:parse_error, _}}`
  instead of aborting the BEAM. The crate requires Rust 1.95+. JSON-ABI parsing
  stays on `alloy-json-abi`.

## [0.5.1] — 2026-08-22

### Changed

- **Widened `{:descripex, "~> 0.12.0"}` → `{:descripex, "~> 0.12"}`.** The
  three-segment cap propagated into every consumer's graph — because descripex
  is a runtime requirement, this package's bound capped *its* consumers too,
  regardless of what they declared — and made every descripex minor a forced
  release here. In-family it guarded nothing: `mix.lock` is committed, so a new
  descripex only arrives through a deliberate `mix deps.update` behind
  `mix ci`. Widening is not a narrowing; nothing that resolved before can fail
  to resolve now.
- **Locks refreshed to onchain 0.13.0 and descripex 0.13.0.**
- **`ex_ast` raised to 0.13.1** via `override: true` over reach 2.8.2's
  `~> 0.12.0`, matching the rest of the family. Dev/test only, never shipped.

### Security

- Lock carries `bandit` 1.12.5, the patched release for GHSA-xj8g-532w-jv94
  and GHSA-x3gh-xhj4-3vq8 (`{:bandit, "~> 1.12"}`, `{:tidewave, "~> 0.9"}`).

## [0.5.0] — 2026-08-17

No public Elixir API changed. The native execution engine now follows REVM 42,
whose updated hardfork and gas-accounting behavior can change simulation
results; this is therefore a minor rather than a patch release.

### Changed

- Updated both native Rust dependency graphs completely. The EVM NIF now uses
  REVM 42.0.1 / `revm-database` 42.0.0 and Alloy 2.4.1; the Solidity NIF uses
  Alloy 1.6.1. Both direct dependency sets are current.
- Resolved `onchain 0.12.1`, `cartouche 0.7.0`, `descripex 0.12.1`,
  `hieroglyph 1.6.1`, and `zen_websocket 0.6.1` within the existing runtime
  requirements.
- Updated development tooling: `sobelow` 0.14.1 → 0.15.0 and `tidewave`
  0.8.1 → 0.8.4. `ex_ast` remains on 0.12.10 until Reach 2.8.2's
  compatibility with 0.13.1 has been measured.
- The Sobelow gate now uses `--exit low`, so findings fail CI instead of only
  being printed; the tracked skip fingerprints were regenerated from the
  reviewed false-positive baseline.
- CI now uses the family toolchain (Erlang 29.0.3 / Elixir 1.20.2-otp-29) and
  targets the unified `main` branch.

### Security

- Updated `ruint` to 1.20.0, removed the stale `tracing-subscriber` 0.2.25
  lock entry, and updated `lru` to 0.18.2. Both native lockfiles now pass
  `cargo audit` with zero vulnerabilities; only the upstream `derivative` and
  `paste` maintenance warnings remain.

## [0.4.0] — 2026-08-01

No public API change.

**Minor, not patch.** This was drafted as 0.3.1 while every dependency edit was
dev/test-scoped. It now narrows a *runtime* requirement (`descripex`), and
narrowing a runtime bound can fail resolution for a consumer pinned below the
new floor. That failure is loud rather than silent, but it is still a
compatibility break and semver should say so.

### Changed — `{:onchain, "~> 0.11"}` → `{:onchain, "~> 0.12"}`

onchain 0.12.0 is the release that raises `zen_websocket` to `~> 0.6.0`, which
*requires* the gun version carrying the GHSA-w4f7-4cxr-rv3c fix rather than
merely permitting it. `~> 0.11` admits 0.12.0 but does not require it, so this
package's lock would have kept resolving onchain 0.11.0 → zen_websocket 0.4.2,
whose looser gun bound only happens to have landed on a fixed 2.5.0 — a lock
entry that still satisfies its bound is never re-resolved.

The lock now carries onchain 0.12.0 and zen_websocket 0.6.0. onchain 0.12.0 also
narrows `descripex` to `~> 0.12.0`, matching what this package now declares
directly (below). No code change was needed: onchain 0.12.0 makes no public API
change, and the suite is green against it.

### Changed — hieroglyph 1.6.0 in the lock, `elixir: "~> 1.17"` → `"~> 1.18"`

`mix.exs` gains no `hieroglyph` line — it arrives transitively through
onchain/cartouche, whose published bounds already admit it — but the lock now
carries 1.6.0, which restores `ABI.Event.decode_event/4`'s documented total
contract (unnamed event inputs no longer raise; an array length prefix that
cannot fit the remaining payload is rejected before the element list is
allocated) and makes `decode_structs: true` work on the event path.

The Elixir floor moves with it: hieroglyph 1.6.0's encode path uses
`Enum.sum_by/2` (1.18+), so declaring `~> 1.17` here would let this package
resolve on 1.17 and then fail compiling a dependency. Same reasoning as the
`descripex` narrowing below — a loud resolution failure, but still a
compatibility break.

### Changed — `{:descripex, "~> 0.11"}` → `{:descripex, "~> 0.12.0"}`

descripex 0.12.0 changed `short_name` in `describe/1` output from an atom to a
string — a consumer-visible contract change shipped at a *minor* bump, which the
old two-segment `~> 0.11` (`>= 0.11.0 and < 1.0.0`) would have absorbed on any
fresh resolution without a version bump here. The requirement is now
three-segment (`< 0.13.0`): a 0.x package that breaks on minor earns the tighter
form, and the cap gets raised deliberately after reading its release notes.

The `short_name` in `lib/onchain/contract/generator.ex` is an unrelated local
variable in the ABI enum-constant codegen, not descripex's field — nothing here
reads `describe/1` output. The suite (220 tests) is green against descripex
0.12.0 with no code change; the break is in the *bound*, not the behaviour.

### Fixed — 28 `length/1` comparisons, and one redundant guard

`credo --strict` reported 28 findings, all
`ExSlop.Check.Refactor.LengthComparison` — comparing `length/1` against a
literal where a pattern match answers the question without the O(n) walk. 26
were assertions in test files, rewritten to `match?([_, _, ...], list)`; the
pass/fail boundary is unchanged and no assertion became vacuous. Two were in
`lib/`: a `match?([_], ...)` in `solidity/resolver.ex`, and in
`contract/generator.ex` the clause guard `collisions when length(collisions) > 1`
became a bare `collisions ->`. That last one is behaviour-preserving because
`groups` is built by `Enum.group_by` over the same list the element comes from,
so the lookup is never empty and everything not matching `[_single]` has two or
more members.

### Changed — reach smell findings cleared

`.reach.exs` now carries `smells: [strict: true]` — the flag is the point, since
`reach.check --smells` raises only when `opts[:strict] || config.smells.strict`
and otherwise reports findings and exits 0. Cleared: `@doc false` on three
private functions in `solidity/resolver.ex`, a `case` reducible to `match?/2` in
`trace.ex`, a repeated-shape map in `contract/generator.ex` replaced by a
`ResolvedInput` struct, an `Enum.at/2`-in-loop replaced by tuple indexing, and a
string-concat accumulation replaced by iodata. Findings get fixed, never
ignore-listed — including the pre-existing `smells: [ignore: [paths: ...]]`
entries, which were removed after confirming what they had been hiding.

### Changed — the rest of the quality gates now actually gate

- **`mix_audit` added and wired.** `deps.audit.gated` proves the advisory
  database is current *before* auditing — `mix_audit` discards its own sync exit
  status (mirego/mix_audit#61), so a database that can no longer sync still
  prints "No vulnerabilities found" and exits 0.
- **`agents.check`** fails when `AGENTS.md` has drifted from `CLAUDE.md`.
- **CI invokes `mix ci`** instead of a hand-maintained check list.

## [0.3.0] — 2026-06-25

### Changed — `{:onchain, "~> 0.10"}` → `{:onchain, "~> 0.11"}`

onchain 0.11.0 is the release that carries `cartouche ~> 0.6`, which is what
lifts cartouche's transitive `req < 0.7` cap. The old two-segment `~> 0.10`
bound already *permitted* 0.11.0 but did not *require* it — a consumer holding a
lock on onchain 0.10.0 would have gone on resolving cartouche 0.5.x, and
therefore req 0.6.x, through any number of `mix deps.get` runs, because a
lockfile entry that still satisfies its bound is never re-resolved. Raising the
floor invalidates that entry so the upgrade happens on its own.

Resolves here to onchain 0.11.0, cartouche 0.6.0, descripex 0.11.0, req 0.7.1.

### Added

- **Vibe analyzer stack** — adopted the onchain-family analyzer toolchain: `ex_dna`, `ex_ast`, `ex_slop`, and `reach` (dev/test only). New `.credo.exs` (ExSlop plugin, `Readability.Specs` scoped to the library + test support) and `.reach.exs` (arch/smell policy; the compile-time contract generator is scoped out of the smell detector since its `String.to_atom` calls create the identifiers they emit). Added `precommit` (fast local loop), `precommit.full`/`ci` (the harness reviewer's `check_command`), and `integration` mix aliases.
- **`@spec` coverage** — added typespecs to all private helpers in `Onchain.Contract.Generator` and `Onchain.Solidity`, the NIF stubs in `Onchain.EVM`, and the `Onchain.BangHelper` macro helpers, satisfying the newly-enabled `Credo.Check.Readability.Specs`.
- **Solidity resolution unit tests** — temp-fixture tests for `resolve_sol_file/2` (relative/absolute/remapped imports, `remappings.txt`, `:root_contract` override, and the error paths) plus a `parse_sol_file/2` single-file fallback test.

### Changed

- **Dependencies — onchain 0.10 / cartouche 0.5 line.** Bumped `onchain` `~> 0.8` → `~> 0.10` and `descripex` `~> 0.9` → `~> 0.11`; `onchain 0.10` pulls `cartouche 0.5.0` (was 0.4.0) and `req 0.6.2`. No public onchain_evm API changes — full suite green (218 unit + 30 integration).
- **Native dependencies** — bumped `rustler` `0.37` → `0.38` (both crates, with the matching `mix.exs` constraint) and `alloy-json-abi` `0.8` → `1.6` in `native/onchain_solidity`; `ex_doc` `~> 0.39` → `~> 0.40` (older pin held `makeup_elixir < 1.0`, conflicting with `reach`).
- **`native/onchain_evm` revm/alloy major bump (Task 55)** — bumped `revm` `19` → `41` (now splitting the `alloydb` feature into the new `revm-database` crate) and the `alloy-*` stack `0.7`/`0.8` → `2.1`/`1.6` (`reqwest` `0.12` → `0.13`), clearing the low-severity `lru` advisory. Migration rewrites the fork-DB type alias to `WrapDatabaseAsync<AlloyDB<…>>`, replaces the `Evm::builder().modify_tx_env(…)` flow with the revm 41 `TxEnv::builder()` + `Context::mainnet().build_mainnet()` API, and threads per-call nonces through `simulate_batch` (revm 41 makes `TxEnv.nonce` a required `u64`). Adds Rust unit tests for `build_tx`.
- **Post-audit revm 41 fixes** — restored revm-19 behavior the major bump silently changed: (1) the read-only single-tx paths (`simulate_call` / `simulate_transaction`) now set `disable_nonce_check = true`, since revm 41 made `TxEnv.nonce` a required `u64` with default checking and these model `eth_call`/`eth_estimateGas`, which never validate nonce — simulating from any EOA with tx history regressed to `NonceTooLow` (added a high-nonce-EOA integration test; the prior golden tests only used nonce-0 senders); (2) `simulate_batch([])` returns `{:ok, []}` before opening the fork DB, eliminating a stray `eth_getTransactionCount` RPC read for an empty no-op batch. Also documented a known limitation: revm 41 defaults to the latest hardfork spec (OSAKA), so historical-block forks execute under newer rules — not derived from the block because these NIFs fork arbitrary (non-mainnet) chains.
- **Cover-able validation siblings** — extracted the pure-Elixir input validation and NIF-param assembly out of the two NIF-backed modules into `Onchain.EVM.Params` and `Onchain.Solidity.Resolver`, so the coverage gate can instrument them (the NIF `on_load` is incompatible with cover's beam recompilation). Behavior-preserving; the thin NIF shells stay `ignore_modules` in `test_coverage`.
- **`Onchain.BangHelper`** — `defbang` now resolves the base name with `String.to_existing_atom/1` (the wrapped function's atom always exists by macro-expansion time), avoiding atom-table growth and turning a typo'd base name into a compile error.
- **`Onchain.Contract.Generator`** — extracted the shared bang-wrapper body (`build_bang_body/2`) used by generated read/write functions, removing the duplicated `case` template.
- **Sobelow false-positive suppression** — the generator's compile-time codegen creates the identifier atoms it emits (function names, struct field keys, param vars), so its 11 `String.to_atom` sites are now routed through a single documented `to_identifier_atom/1` helper, collapsing the `DOS.StringToAtom` finding to one skip-anchored line. The `code-scanning.yml` Sobelow step now runs `--skip` so the SARIF upload honors `.sobelow-skips` (matching `precommit.full`), and `.sobelow-skips` was regenerated against current line numbers — clearing the stale Code Scanning alerts while still surfacing any new finding.

## [0.2.0] — 2026-06-12

Hardening release on top of the v0.1.0 split: stricter input validation, named
error types, RPC timeouts, and three codegen correctness fixes — plus the upgrade
to the `onchain 0.8` / `descripex 0.9` / `cartouche 0.3` dependency line.

### Added

- **Task 30: RPC call timeouts** — `Onchain.EVM` now configures the underlying `reqwest::Client` with an explicit per-request timeout (default 30s) and a hard-coded 5s TCP connect timeout. Callers can override the request timeout per call with the new `:timeout_ms` option (positive integer, validated). Timeouts surface as `{:error, {:timeout, msg}}` — a new variant on the `nif_error()` union — so callers can distinguish slow/unreachable endpoints from execution errors. Previously, a hung RPC endpoint would block the dirty-IO scheduler indefinitely. Implementation switches `build_fork_db` from `ProviderBuilder::on_http(url)` to `on_client(RpcClient::new(Http::with_client(reqwest_client, url), is_local))` so the explicit `reqwest::Client` (with timeouts) is threaded through. Error classification walks the display string for `"timed out"` / `"deadline"` markers since the underlying `reqwest::Error` is reformatted by intermediate alloy/revm layers. `:timeout_ms` caps each individual RPC request, not aggregate simulation time — a single `simulate_transaction` may issue many RPC reads.
- **Task 34: String block tags in EVM** — `Onchain.EVM` now accepts `block: "latest"`, `"finalized"`, `"safe"`, `"pending"`, `"earliest"`, and `"0x..."` hex strings in addition to integers. Tag strings are passed to the NIF and resolved natively by Alloy's provider. Updated Rust `build_fork_db` to accept `BlockId` directly via a new `resolve_block_id` helper. Hex block parsing extracted to `parse_hex_block/2` with defensive `Integer.parse` handling (bare `"0x"` no longer crashes).
- **Task 35: rpc_url validation** — `require_rpc_url/1` now rejects empty strings, whitespace-only strings, non-HTTP(S) URLs, and hostless URLs (e.g. `"http://"`) with `{:error, {:invalid_rpc_url, reason}}` tuples. Missing rpc_url now returns `{:error, {:invalid_rpc_url, :missing}}` (was `{:error, {:evm_error, ...}}`). Previously, empty or malformed URLs passed through to the NIF and produced cryptic connection errors.
- **Task 36: Strict option validation** — `maybe_put_value/2`, `maybe_put_gas_limit/2`, and `maybe_put_state_overrides/2` now return `{:error, {:invalid_*, input}}` instead of silently dropping invalid inputs. Also fixed `Trace.maybe_put_value/2` to validate that `:value` is a binary string. All three functions integrated into the `with` chain for fail-fast behavior.
- **Task 37: `defbang` macro** — Created `Onchain.BangHelper` with `defbang/1-2` macro that generates bang functions from non-bang ok/error functions. Replaced 11 hand-written bang functions across `Onchain.EVM` (3), `Onchain.Trace` (3), and `Onchain.Solidity` (5) with macro calls. Supports simple error messages (Pattern A) and tagged error clauses with fallback (Pattern B/C). Case AST constructed manually to prevent Styler from rewriting multi-clause case expressions into pattern match assignments.
- **Task 38: Specific error union types** — Replaced `{:error, term()}` with named error type unions in `Onchain.EVM` and `Onchain.Trace`. EVM module defines `evm_error()` (union of `validation_error()` and `nif_error()`), Trace module defines `trace_error()` (union of `validation_error()` and `rpc_error()`). Per-function narrowing on `trace_transaction/2` and `storage_at/3` where the error surface is small. Added `@spec` to all private helper functions in both modules. Updated Descripex `api()` `returns.type` strings to match narrowed specs. Dialyzer can now verify error propagation through `with` chains end-to-end.
- **Task 39: Generator typespecs** — Added `@spec` to public `Onchain.Contract.Generator` functions: `resolve_abi/1`, `resolve_contract_input/2`, `to_snake_case/1`, `disambiguate/1`. `resolve_contract_input/2` spec documents the returned map shape (`:abi`, `:is_sol`, `:external_files`).
- **Task 49: Robust transport-error classification** — `classify_transport_error` (Rust NIF) now walks the `std::error::Error` source chain to recover the underlying `reqwest::Error` and classifies via `is_timeout()` / `is_connect()` instead of matching alloy/revm's reformatted display string. This makes `{:error, {:timeout, _}}` reliable (the Task 30 string-match missed reqwest timeouts that surfaced as `"database error: error sending request for url ..."`) and **restores `{:error, {:fork_error, _}}`** for connect failures (refused / DNS / unreachable), so callers can again distinguish transient infra failure (retry) from a simulation bug (don't retry). The chain is reached through revm's `EVMError::Database`, alloy's `#[error(transparent)]` `RpcError::Transport`, and `TransportErrorKind::Custom`'s `#[source]` box; display-string heuristics remain only as a fallback. Error messages now include the full source chain (e.g. `"... operation timed out"`). Covered by black-hole-timeout and connect-refused integration tests.

### Changed

- **Dependencies — onchain 0.8 / descripex 0.9 / cartouche 0.3 line.** Bumped `onchain` `~> 0.5` → `~> 0.8` and `descripex` `~> 0.6` → `~> 0.9` (onchain 0.8.0 relaxes its descripex floor; descripex 0.9.1's `safe_convert` fix keeps manifest/`describe` from crashing on unconvertible spec types). `onchain 0.8` pulls `cartouche 0.3.0`. Also bumped `rustler` `~> 0.37` → `~> 0.38`, `doctor` `~> 0.22` → `~> 0.23`, `ex_unit_json` → 0.5.0, and transitive HTTP-stack deps (`req`, `finch`, `mint`, `gun`, `decimal`). The onchain 0.5.3→0.8 path renamed the doc-private helper `Onchain.RPC.Helpers.to_signet_opts/1` → `to_rpc_opts/1`; `Onchain.Trace`'s 4 callsites were updated accordingly. No public onchain_evm API changes from the upgrade — compile clean under `--warnings-as-errors`, offline suite green.
- **Task 40: Removed dead Application module** — Deleted `lib/onchain_evm/application.ex` (empty supervision tree, never wired up) and the commented `mod:` line in `mix.exs`.
- **Task 41: Documented Generator options** — Added Options section to `Onchain.Contract.Generator` moduledoc covering all 6 input options (`:abi_json`, `:abi_file`, `:sol`, `:sol_file`, `:remappings`, `:root_contract`). Post-review fix: corrected three doc/implementation mismatches — "exactly one source required" → documents precedence order, `:abi_file` no longer claims project-root resolution, `:remappings` now correctly documented as Foundry-style string list.
- **Cleaned `.sobelow-skips`** — Regenerated from current code, removing stale entries from prior line-number shifts (30 → 15 entries).
- **Fixed ROADMAP.md Eff scores** — Recalculated all efficiency scores using the correct formula `(B + U) / (2 × D)`. Previous values were miscalculated (0.1–0.5 instead of 1.38–2.25).

### Fixed

- **High: Struct name collision across interfaces** — `qualify_user_type` now namespaces types from all contract types (interface, contract, abstract), not just libraries. Previously, `IA.Data` and `IB.Data` collapsed to `Data` in the type registry, causing wrong ABI encodings. Added context-aware type resolution (`resolve_struct`/`resolve_enum`) that tries `Owner.TypeName` before falling back to the short name.
- **Medium: Struct arrays in `from_raw/1`** — `build_struct_field_value` now strips array suffixes before checking struct names and wraps conversion in `Enum.map` for array types (`Item[]`, `Item[2]`). Previously, arrays of structs passed through as raw tuples.
- **Low: Enum constants inaccessible at runtime** — Replaced `Module.put_attribute/3` (compile-time only, discarded after compilation) with generated public functions (`def status_pending, do: 0`). Enum constants are now callable at runtime with `@spec` and `@doc`.

---

## [0.1.0] — Initial Release (Split from onchain)

Extracted from [onchain](../onchain) v0.3.0 monolith as a standalone package.

**What's included:**

- **Onchain.Solidity** — Rustler NIF: Alloy-powered Solidity ABI parser
- **Onchain.Contract.Generator** — macro: `.sol` → typed Elixir module at compile time, with import/remapping resolution
- **Onchain.EVM** — Rustler NIF: revm local EVM execution (fork mainnet state, simulate transactions)
- **Onchain.Trace** — debug/trace APIs (trace_transaction, trace_call, storage_at)
- **Native crates** — `native/onchain_evm/` (revm, alloy) and `native/onchain_solidity/` (alloy-json-abi, solang-parser)

**Why:** Consumers who don't need Rust NIFs no longer compile Rustler + two native crates. The core `onchain` package is now pure Elixir.
