---
name: sdk-delta-watch
description: >-
  Runs the onchain-stack upstream delta watch: compares the four native Rust crates
  (alloy, revm, solar-parse, tempo-primitives) against crates.io, checks Aerodrome
  (velodrome-finance/sugar, Sourcify ABIs) and Aave (aave-address-book, aave-v4)
  address and ABI drift, and pinned specs/oracles (execution-apis, ox, 3-segment Hex
  caps), then routes each finding under the repo's public-disclosure policy (private
  draft GHSA for unfixed security gaps, rmap task otherwise). Use when the user says
  "sdk-delta-watch", "check upstream", "check the crates", "ABI drift", "address drift",
  "watch upstream", or when the SessionStart hook reports the watch as pending or stale.
---

# sdk-delta-watch (onchain-stack)

API-, release- and ABI-based: no clones, no `refs/` directory. State lives in
`.sdk-watch.json` at the repo root. This skill **finds and routes** deltas; it never
bumps a crate, lock, ABI or address itself — fixes are separate tasks.

## 1. Disclosure policy — read and obey FIRST

`ZenHive/onchain-stack` is **PUBLIC**. `roadmap/tasks.toml`, `ROADMAP.md`, docs,
CHANGELOGs and commit messages publish on push. An **unfixed, exploitable security gap
must never be written to any committed or public file** (authority: `critical-rules.md`
§ "NEVER BROADCAST AN UNPATCHED VULNERABILITY").

- **Security gap** (signature malleability, ABI/RLP decode soundness, wrong contract
  address that would route funds, key-handling timing leak, DoS in a NIF, …):
  1. Dedupe: `gh api repos/ZenHive/onchain-stack/security-advisories --jq '.[] | {ghsa: .ghsa_id, state, summary}'`.
     Prefer updating an existing advisory.
  2. Write the advisory body to a scratch file **outside the repo** (summary, description
     with upstream link + our `packages/…:line` + fix to port + suggested severity,
     `severity`, `vulnerabilities: [{"package": {"ecosystem": "erlang", "name": "<hex pkg>"},
     "vulnerable_version_range": "<= <current>"}]`).
  3. **Always ask the user first.** Creating or updating an advisory (`-X POST`, or
     `-X PATCH` on `…/security-advisories/<ghsa>`) is a GitHub write action: present the
     proposed summary, severity, affected package and version range, and evidence inline,
     and wait for explicit approval. Reading/deduping with `GET` needs no approval.
  4. After approval: `gh api repos/ZenHive/onchain-stack/security-advisories -X POST --input <file>`,
     report the returned GHSA id inline, delete the scratch file. It stays draft until the
     fixed release ships.
- **Non-security gap** (new upstream version, new ABI function, redeploy already public
  upstream, spec addition): dedupe with `grep -niE '<crate|contract|keyword>' roadmap/tasks.toml`
  plus `rmap list`; prefer extending an existing task (hand-edit, then `rmap validate`).
  Otherwise `rmap new --from-stdin` per the `rmap` and `task-writing` skills
  (`target_repo` = the package, `touches` prefixed `packages/<name>/…`), then
  `rmap validate && rmap render`.
- A public upstream advisory that we already consume a fixed version of is not a gap.

## 2. Load state

`jq . .sdk-watch.json`. `checked_at: null` means the first run: treat every baseline as
untriaged and report the full delta from each `last_seen` / `baseline_date`.

When scanning release notes, changelogs and commits in both tracks, read entries matching
`.sdk-watch.json` `triage_keywords` (case-insensitive) first and in full; skim the rest.
`jq -r '.triage_keywords | join("|")' .sdk-watch.json` gives a `grep -iE` pattern.

## 3. Track 1 — native Rust crates

Version authority is **crates.io**; the in-repo authority is each crate's `Cargo.lock`
(what actually builds), read together with the `Cargo.toml` requirement (`=` pins mean a
bump is a manifest edit).

```bash
curl -s -A sdk-delta-watch "https://crates.io/api/v1/crates/<crate>" | jq -r '.crate.max_stable_version'
grep -A1 '^name = "<crate>"$' <lock>   # locked version
```

GitHub tags and changelogs supply release notes only (`gh release list -R <repo>`,
`gh api repos/<repo>/contents/CHANGELOG.md`). Watched crates (mirrored in `.sdk-watch.json`):

| Crate dir | Crates | Upstream |
|---|---|---|
| `packages/onchain/native/onchain_abi` | `alloy-dyn-abi`, `alloy-json-abi`, `alloy-primitives`, `alloy-sol-type-parser` | `alloy-rs/core` |
| | `alloy-consensus`, `alloy-eips` | `alloy-rs/alloy` |
| | `alloy-rlp` | `alloy-rs/rlp` |
| `packages/onchain_evm/native/onchain_evm` | `revm`, `revm-database` | `bluealloy/revm` |
| | `alloy-eips`, `alloy-provider` | `alloy-rs/alloy` |
| | `alloy-primitives` | `alloy-rs/core` |
| `packages/onchain_evm/native/onchain_solidity` | `solar-parse` | `paradigmxyz/solar` |
| `packages/onchain_tempo/native/onchain_tempo` | `tempo-primitives` | `tempoxyz/tempo` |
| | `alloy-consensus` | `alloy-rs/alloy` |
| | `alloy-primitives` | `alloy-rs/core` |

Gotchas:
- `bluealloy/revm` GitHub release tags (`v120`, …) are monorepo release numbers, not crate
  semver (`revm 4x.y`). Map a tag to crate versions through its release notes or crates.io,
  never compare the two numbers directly.
- `tempoxyz/tempo` tags per crate as `tempo-primitives@<ver>`.
- One alloy version line across all crate dirs is desirable but not required; report a
  divergence, do not invent a task for it unless it blocks something.

Two standing triggers — check both on every run:
- **(a) Tempo fee-payer marker.** Does a newer `tempo-primitives` decode its own `0x00`
  fee-payer placeholder (look for the marker in `AASigned`/`TempoTransaction` RLP decoding
  and its changelog)? If yes, the positional adapter in
  `packages/onchain_tempo/native/onchain_tempo/src/lib.rs:31-65` can go: update roadmap
  task 9053 (`rmap show 9053`) with the version and evidence; do not file a duplicate.
- **(b) `k256`/`p256` 0.14.** Have `alloy`, `revm` and `tempo-primitives` moved off
  `k256`/`p256 ^0.13` (which pin `crypto-bigint 0.5`) to `0.14`? Check each upstream's
  `Cargo.toml` on its latest release. Once all crates in a lock can resolve without
  `crypto-bigint 0.5`, note it on task 9056, which removes the `RUSTSEC-2026-0387`
  ignore from all four `packages/*/native/*/.cargo/audit.toml` files.

## 4. Track 2 — on-chain ABI, address and protocol spec drift

**Aerodrome (`onchain_aerodrome`).** `velodrome-finance/sugar` has no GitHub releases;
watch commits to `deployments/base.env` on `main`:

```bash
gh api "repos/velodrome-finance/sugar/commits?path=deployments/base.env&sha=main" --jq '.[] | {sha, date: .commit.committer.date, msg: .commit.message}'
gh api "repos/velodrome-finance/sugar/compare/<last_seen>...main" --jq '.files[] | select(.filename=="deployments/base.env") | .patch'
```

Check addresses **first**: a Sugar redeploy gets a new address, and
`packages/onchain_aerodrome/lib/onchain/aerodrome/contracts.ex` must follow. Then diff each
ABI against Sourcify v2 (Base = chain 8453), normalized:

```bash
T=$(mktemp -d)
curl -s "https://sourcify.dev/server/v2/contract/8453/<ADDR>?fields=abi" | jq -S '.abi' > "$T/remote.json"
jq -S . packages/onchain_aerodrome/priv/abis/<name>.json | diff - "$T/remote.json"
```

`rm -rf "$T"` afterwards. An unverified contract on
Sourcify is a finding to report, not a reason to skip.

**Aave (`onchain_aave`).** The address book is `aave-dao/aave-address-book` (not
`bgd-labs`): diff `safe.csv` from `last_seen` and skim releases since then. Compare against
`packages/onchain_aave/lib/onchain/aave/contracts.ex`. Non-DAO whitelabel deployments
(e.g. ether.fi Cash) are not in `safe.csv`; verify those on-chain or from their own docs.
V3 ABIs: `packages/onchain_aave/priv/abis/*.json` (`aave_addresses_provider`,
`aave_pool`, `aave_price_oracle`) are minimal subsets, not full ABIs. When the address book
shows a V3 Pool, PoolAddressesProvider or oracle upgrade or implementation change, check
that every pinned function/event signature still exists unchanged in the deployed
implementation ABI (Sourcify v2 on the implementation address, or `aave-dao/aave-v3-origin`
at the deployed version); compare per entry, since a full-ABI diff against a subset is noise:

```bash
jq -c '.[] | {type, name, inputs: [.inputs[]?.type], outputs: [.outputs[]?.type]}' <pinned.json>
```

For V4, review `aave/aave-v4` commits, interface changes and new audits since
`baseline_date` (or `last_seen` once set) against `packages/onchain_aave/V4_SCOPING.md`.

**Secondary pins.**
- `ethereum/execution-apis`: new tags after `last_seen_tag` vs
  `packages/onchain/priv/specs/openrpc-v1.0.0-beta.7.json`
  (`gh api repos/ethereum/execution-apis/tags --jq '.[].name'`).
- `wevm/ox`: npm latest (`npm view ox version` or the registry API) vs the pin in
  `packages/onchain_tempo/priv/verification/0x76/oracle/package.json`; read the ox
  changelog for 0x76/Tempo envelope changes.
- 3-segment Hex runtime caps: `quickbeam` in `packages/onchain_js/mix.exs`, `zen_websocket`
  in `packages/onchain/mix.exs`. `mix hex.info <dep>` — a newer minor outside the cap is a
  widening candidate per CLAUDE.md § Durable release-engineering rules.

## 5. CVE tooling caveat

`dep-audit@zenhive` currently scans only repo-root manifests. It does **not** cover
`packages/*/mix.lock`, `packages/*/native/*/Cargo.toml` or `packages/onchain_js/npm.lock`.
Until it is monorepo-aware, `bin/fleet-health.sh` and each package's `mix ci` /
`cargo audit` remain authoritative for CVEs; this watch covers upstream deltas, not
advisory databases.

## 6. Watermark and public-safe commit gate

1. Update `.sdk-watch.json`: `checked_at` = today (`YYYY-MM-DD`); each `onchain_sources`
   `last_seen` = the tip you triaged (`last_seen_tag` for execution-apis; set
   `aave/aave-v4.last_seen` to the triaged `main` SHA). `jq empty .sdk-watch.json`.
2. Before staging, run `git status --short` and `git diff --cached --name-only` (CLAUDE.md
   § "Another session may be working in the same package"). Edits or index entries that are
   not yours stay untouched: never stage, unstage or reset them. If one of them is on a path
   you need, stop and ask.
3. Stage strictly our explicit paths: `git add .sdk-watch.json`, plus `roadmap/tasks.toml`,
   `ROADMAP.md`, `roadmap/data.json` only if non-security tasks changed and `rmap render` ran.
4. **Gate:** `git diff --cached -- <our paths>` and confirm zero unfixed-security-gap detail
   is staged (no mechanism, affected function or trigger). If any is, `git restore --staged
   <that path>` (ours only), remove the detail, and move it into the draft advisory.
5. Commit/push only as the session's rules allow (`chore(sdk-watch): triage upstream deltas`).
   Private advisories are never commits.

## 7. Report inline

Per track: deltas seen (crate `locked → latest`, source commits), standing triggers (a)/(b)
verdict, GHSA ids created/updated, rmap tasks filed/updated, watermark values written.
