<!-- Auto-generated from CLAUDE.md by claude-marketplace/scripts/sync-agents-md.sh — do not edit manually -->

# Onchain Stack — Monorepo

<!-- @-import: ~/.claude/includes/verification-policy.md -->
## Verification scope — focused runs, full post-merge QA

This is the canonical policy for **when** checks run. Project command catalogs describe **how** to run them; an alias name such as `precommit` or `check.dispatch` does not require its execution. Apply this policy to implementers, reviewers, orchestrators and hooks. Explicit operator requests and concrete task acceptance criteria can require additional checks.

| Work / role | Required verification |
|---|---|
| Docs, roadmap, comments, text-only changes | Validate the changed artifact (for example rmap validation or AGENTS generation); no code suite, coverage or analyzers. |
| Implementation | Format changed code, compile where relevant, and add/run focused tests for the changed behavior and regression. |
| Reviewer | Independently assess the diff and acceptance criteria; run focused checks for affected behavior and relevant integration boundaries. The reviewer remains the acceptance gate. |
| Post-merge audit + QA | On the landed revision, run the full project suite, coverage and applicable analyzers: Dialyzer, Reach, Sobelow, Credo, Doctor, clone detection and language-specific equivalents. Review the integrated surface against roadmap intent and domain invariants. |
| Scheduled (nightly / idle compute) | Project-defined long runs on the target branch: benchmarks compared against a stored baseline, property/fuzz/stress runs. Store results per revision; a regression against the baseline becomes a finding or task. Never a gate. Long runs belong here, not in implementer or reviewer runs. |

- **Commit, push, PR creation, reviewer handoff, branch switch, rebase, merge and `deps.get` are not by themselves reasons to run full QA.** Do not run full-project gates on every small change or every implementer/reviewer run. No project exception, including aave_sim.
- **Choose checks by changed behavior and risk.** Signing, money, authorization, crypto and external-provider changes still require their relevant security, boundary and live integration tests before acceptance. Missing credentials or failed checks are reported honestly, never converted into a green result. Preserve tests and thresholds; change when they run.
- **Depth scales with blast radius.** The acceptance bar is "as confident as if hand-written". Back-office UI gets focused checks; persisted formats, money, authorization, distribution/protocol paths and hot paths get deeper review plus benchmark or fuzz evidence. The task names its blast radius (`task-writing.md` § Blast Radius).
- **Running systems are evidence.** To diagnose, agents may read a staging runtime (remsh, `fly ssh console`, tracing, process/mailbox inspection). Any write or state change on a shared environment needs operator approval; production is read-only unless explicitly authorized.
- **Broaden only for a named reason:** explicit request/acceptance criterion, or concrete evidence that focused checks cannot resolve a cross-module regression. State that reason and run the smallest additional check that resolves it. “To be safe” or an alias name is not a reason.
- **Coverage belongs to full QA.** Keep project thresholds (at least 80% standard / 95% critical unless a documented project baseline applies). Do not demand a whole-module coverage uplift before an unrelated edit. Add meaningful tests for the behavior being changed.
- **Inspect aliases before using them.** If `check.dispatch`, `precommit`, `ci`, a registered hint or an inherited hook bundles full tests/coverage/analyzers, use the explicit scoped commands for the run and report the configuration mismatch. Do not claim the alias became lightweight merely because the instructions changed.
- **Reuse evidence for the same revision and scope.** Capture command output once; do not rerun solely for readable logs or to repeat a passed check. A reviewer supplies independent judgment and relevant verification, not an automatic full-suite repetition.
- **Full QA is a separate, nonblocking post-merge audit responsibility.** Record revision/range, commands, results and missing checks. Failures produce visible findings and repair work; they do not retroactively unmerge or become a blanket next-wave/deployment gate. If automatic QA is not configured or has not run, say so; never infer success from the existence of this policy.

Maintain this policy in `~/.claude/includes/verification-policy.md`. Import it from project `CLAUDE.md`; regenerate `AGENTS.md` with `claude-marketplace/scripts/sync-agents-md.sh`. Keep scheduling rules here, project-specific commands and justified risk checks in the project. Do not duplicate the policy in project prose.


Since **2026-08-27** the onchain library packages live in this one repo,
`packages/<name>/`, absorbed with full git history from their former standalone
checkouts. There are now eight packages: hieroglyph and cartouche were folded into onchain,
and faucet_ex was absorbed on 2026-10-02,
and onchain 0.16.0 renamed their `ABI.*` and `Cartouche.*` modules to `Onchain.*`. Each remaining package is its own Hex package with its own version,
`CHANGELOG.md`, and publish cycle — the repo boundary changed, the release unit
did not.

**Three packages stay standalone, deliberately**: `descripex` and `zen_websocket`
(`~/_DATA/code/descripex`, `~/_DATA/code/zen_websocket`) are first-party but
consumed *beyond* this family, so folding them in would mix an unrelated blast
radius into this repo's history; `mpp` (`~/_DATA/code/mpp`) is the top-level
Phoenix consumer app, structurally a leaf, not a library sibling. All three are
still coordinated from here for publish-ordering purposes (see the dependency
graph below) but are edited in their own checkouts.

**The old standalone checkouts of the eight absorbed packages are retired** —
GitHub repos archived, never deleted (`ZenHive/onchain_evm` still hosts NIF
release assets other tooling may reference). Their local checkouts were
removed; git bundles of every local branch are on the mac mini under
`code-archive/onchain-stack-premerge-bundles/` (faucet_ex's added 2026-10-31,
after a sweep session committed to the stale `~/_DATA/code/faucet_ex`). If a
`~/_DATA/code/<absorbed package>` directory ever reappears, it is a stale fork:
work in `packages/<name>/` here, and depend on Hex or `sibling/3`, never a
path to the old checkout.

This document is self-contained on purpose: it must be readable by **any** agent
(Claude, Codex, Cursor, Grok). After editing it, regenerate `AGENTS.md`:

```bash
cd ~/_DATA/code/onchain-stack
~/_DATA/code/claude-marketplace/scripts/sync-agents-md.sh          # write AGENTS.md
~/_DATA/code/claude-marketplace/scripts/sync-agents-md.sh --check  # freshness gate
```

Per-package work also loads `packages/<name>/CLAUDE.md` (Claude Code reads
CLAUDE.md from cwd upward), which carries only what is specific to that
package — architecture, module layout, coverage threshold, native build notes,
gotchas. Everything family-wide lives here, once.

---

## Layout

| Package (`packages/…`) | Hex package | Role | Native |
|---|---|---|---|
| onchain | `onchain` | Core primitives: RPC, ABI (`Onchain.ABI.*`), ERC, signing | Rust ABI/transaction/EIP-712 NIF; crypto NIF dependencies |
| onchain_aave | `onchain_aave` | Aave V3 + V4 wrappers | — |
| onchain_aerodrome | `onchain_aerodrome` | Aerodrome Finance (Base) bindings, Sugar-backed reads + analytics | — |
| onchain_evm | `onchain_evm` | EVM sim, Solidity parse/compile, trace, codegen | Rust (Rustler) |
| onchain_js | `onchain_js` | **Frozen (maintenance-only, 2026-12-20)** — npm packages on the BEAM (QuickBEAM); excluded from release cascades unless a JS-only need arises | Zig NIFs |
| onchain_solana | `onchain_solana` | Solana RPC, transactions, token programs, Ed25519 signing | — |
| onchain_tempo | `onchain_tempo` | Tempo chain primitives (0x76 tx, TIP-20) | Rust (Rustler) |
| faucet_ex | `faucet_ex` | Testnet funding for integration tests (CDP, Tempo, Solana, XRPL, ERC-20 mint, fork overrides) | — |

**Standalone siblings** (not in `packages/`): `descripex`, `zen_websocket`
(shared upstreams), `mpp` (leaf app) — see above.

The monorepo root itself (`mix.exs` at the top level) is **not a Hex package
and ships no runtime code**. It exists to hold `mix onchain.bounds`
(`lib/mix/tasks/onchain_bounds.ex`) and the serial `ci` alias that drives all
eight packages.

---

## Toolchain — one pin for the whole repo

```
erlang 29.1
elixir 1.20.4-otp-29
```

Lives in exactly one file, `.tool-versions` at the repo root. The eight
packages' individual `.tool-versions` files were deleted on migration — there
is now nowhere else a version can drift to. (Before the monorepo, ten separate
repos each pinned their own copy, and alignment sweeps periodically found
copies missing or diverged; that failure class is gone by construction now
that there is exactly one file.)

Default branch is `main` (was uniformly `main` across all ten standalone repos
before the merge too — see the old per-repo history if you need the
org-settings story; it is anecdote now, not a live concern).

---

## The sibling/3 mechanism — dual-mode in-family dependencies

In-family deps are declared in each package's `mix.exs` through a local
`sibling/2,3` helper, e.g. in `packages/onchain_aave/mix.exs`:

```elixir
sibling(:onchain, "~> 0.15")
sibling(:onchain_evm, "~> 0.6", only: [:dev, :test])
```

It resolves to `{name, path: "../<name>", override: true, ...opts}` inside this
checkout and to `{name, req, opts}` everywhere else. The rules are in
`docs/specs/onchain-distribution.md`. They stay here as one-liners because
breaking them fails silently:

- **DIST-9:** the path branch is chosen by the `.onchain-monorepo-root` marker
  (and `ONCHAIN_PUBLISH` not `1`), never by whether the sibling directory
  exists. In a consumer's `deps/` every package sits side by side, so an
  existence check would fire for exactly the stranger it must exclude.
- **DIST-10 (publish trap):** every publish runs with `ONCHAIN_PUBLISH=1` and
  aborts on "excluded from the package" in `mix hex.build` output. Hex ≥2.5
  silently drops a path dep from the tarball instead of failing; onchain_aave
  0.3.0 shipped unbuildable that way (`only:` does not help).
- **DIST-11:** every `sibling(:name, "req")` requirement admits that sibling's
  in-repo `@version`. Locally the path branch always wins, so a rotted
  requirement is otherwise invisible until publish or a consumer's `deps.get`.

Publish steps: set `ONCHAIN_PUBLISH=1`, run `mix deps.get`, grep `mix hex.build`
output for "excluded from the package", then restore the dev lock with
`git checkout -- mix.lock`. `bin/publish-prep.sh` does the first three.
`mix onchain.bounds` (the root gate's first step) checks DIST-11, either for
all packages or scoped with `mix onchain.bounds <pkg>...`.

---

## Dependency graph

```
descripex ──────┐
zen_websocket ─┴→ onchain ─┬→ onchain_aave
                           ├→ onchain_aerodrome
                           ├→ onchain_evm
                           ├→ onchain_js
                           ├→ onchain_solana
                           ├→ onchain_tempo → mpp (standalone)
                           └→ faucet_ex (optional onchain; test-only dep of mpp, aave_sim)
```

`onchain` owns the former `ABI.*` and `Cartouche.*` modules, renamed to
`Onchain.*` in 0.16.0, including shared HTTP, KMS and signer backends used by
`onchain_solana`. Publish onchain first. The `:cartouche` configuration keys
remain unchanged; onchain's CHANGELOG has the full module map.

Edges (the `sibling/3` calls in each `mix.exs` remain the source of truth):

- onchain → `descripex`, `zen_websocket`; no in-repo dependencies
- onchain_aave / onchain_aerodrome → `onchain`, plus dev/test-only `onchain_evm`
- onchain_evm / onchain_js / onchain_tempo / onchain_solana → `onchain`
- faucet_ex → `onchain` (optional; only the EVM sources need it)
- mpp (standalone) still needs a separate migration from its published
  `cartouche` dependency; its checkout is outside this task.

`descripex` and `zen_websocket` are roots — no first-party upstream of their
own — so a release there starts the whole cascade. Because they're consumed
beyond this family, bump them deliberately and note the wider blast radius
when you do.

---

## Release cascade rule

**Upstream-first, one published version at a time**, unchanged by the
monorepo move. A change at any node ripples *down* the graph. Publish the
upstream, `mix deps.update` the dependent's Hex-mode requirement (or just trust
the path dep in dev, but re-verify with `ONCHAIN_PUBLISH=1` before that
dependent's own publish), re-test, then publish the dependent.

Canonical order when the whole stack moves:

```
descripex ─┐
zen_websocket ─┴→ onchain → {onchain_aave, onchain_aerodrome, onchain_evm, onchain_js, onchain_solana, onchain_tempo, faucet_ex} → mpp
```

The seven mid-tier siblings are mutually independent once `onchain` ships and
can publish in any order. `mpp` is always last.

**What the monorepo changed:** a cross-package edit (e.g. widening a bound in
five `mix.exs` files) is now a single commit instead of five repo-scoped
commits — but the **Hex publish order is still upstream-first, one package at
a time**. The path-dep branch of `sibling/3` means the working tree always
resolves fine regardless of publish order; only `mix hex.publish` still
enforces the graph.

**Tags** are cut by the agent right after the human confirms a publish, and are now
package-scoped within one repo: `<pkg>-v<ver>` (e.g. `onchain-v0.15.0`), not
bare `v<ver>` — a bare tag would collide across packages sharing this repo.

---

## Durable release-engineering rules (carried forward from the standalone era)

These predate the monorepo and remain true; they are stated once here instead
of duplicated per package.

- **Diff the tarball, not the tag.** `mix hex.package fetch <pkg> <ver>
  --unpack` then `diff -rq <unpacked>/lib packages/<pkg>/lib` answers "is
  there unreleased code" definitively, in seconds. Tag distance does not — a
  tag is a lagging, hand-created record, not a boundary; a repo can carry
  100+ commits past its last tag while every one of them is already published.
- **Two-segment bounds (`~> 0.12`) for in-family and first-party deps by
  default; three-segment (`~> 0.12.0`) only where a 0.x package has actually
  broken consumers at a minor.** The reasoning: `mix.lock` is committed in
  every package, so an in-family upgrade can only land through a deliberate
  `mix deps.update` behind `mix ci` — there is no silent-upgrade path a
  three-segment cap would guard against. What a cap costs is real: raising a
  runtime bound is itself a minor version bump in the consumer (see below), so
  every one-segment-tighter cap turns each upstream minor into a forced
  release across every capped consumer. Widening a bound (`~> 0.12.0` →
  `~> 0.12`) is not a release — no version bump, no lock change — so it should
  ride along in a package's next release rather than force one.
  - **The near-miss to avoid:** `~> 0.13` is not the same as `~> 0.12` — the
    former *excludes* `0.12.x` and forces immediate adoption everywhere,
    recreating exactly the forced-cascade problem two-segment bounds exist to
    avoid. Two-segment means "accept the current major/minor line", never
    "require the newest minor."
  - **Where three-segment still earns its keep:** `zen_websocket` (0.5.0 and
    0.6.0 both narrowed runtime requirements at a minor — one consumer, one
    cheap bump if it breaks again), and native/0.x runtime deps whose minors
    change real behavior underneath a NIF (e.g. `quickbeam`). `mpp`, being a
    leaf nothing consumes, can afford either way — its caps are pure
    self-cost, not protection of a stranger, and are the next obvious
    widening candidates if left tight without a documented reason.
  - **A widened bound is inert while a *published* upstream still caps.**
    Resolution takes the intersection across the whole graph — widening
    onchain's own `descripex` bound changes nothing while cartouche and
    hieroglyph's *published* Hex versions still declare the old cap.
    `mix hex.outdated <dep>` names every capping source; run it before
    concluding a bound edit had any effect, and always derive publish order
    from the dependency graph, never from where the interesting code happens
    to sit.
  - **Narrowing a runtime requirement is itself a minor bump** in the
    consumer, even when nothing else in the package changed.
- **Third-party dev-tooling deps should not carry a three-segment self-cap**
  unless something upstream of *them* already caps tighter and you're
  documenting why (e.g. `ex_ast ~> 0.12.0` pinned by `reach`, not by any
  package here — a genuinely redundant self-cap would be pointless). A
  patch-line cap on an analyzer with no documented reason reads as
  forgotten drift, not a considered pin — it silently turns "update
  available" into "update not possible" and freezes the gate.
- **`mix.lock` is committed for every package, libraries included.** Mix only
  reads the top-level project's lock and Hex never ships one in a tarball, so
  a library's own lock never reaches a consumer either way — the only
  question is whether *this repo's own gate* resolves reproducibly, and there
  committing wins: `mix_audit` reads it (an uncommitted lock makes
  `deps.audit` grade whatever happened to resolve that run, with no diff to
  review), a transitive bump becomes a reviewable diff instead of a silent
  landing, and `git bisect` reproduces the exact dep set of a commit. The
  real cost: a committed lock means the gate only ever exercises **one**
  resolution, so a bound that has stopped holding can go unnoticed until a
  fresh consumer trips on it. Mitigate periodically with a scratch resolve
  (`mix deps.unlock --all && mix deps.get`, in a throwaway clone — never the
  working tree) and a test run against the newest versions the bounds admit.
  **Nothing automates this today** — see Open Items.

---

## Gates

### Root gate

```bash
cd ~/_DATA/code/onchain-stack && mix ci
```

runs, in order:

1. **`mix onchain.bounds`** — seconds of AST parsing; catches the one failure
   class the monorepo introduces (see sibling/3 above) before spending eight
   package gates discovering it downstream.
2. **`elixir test/alias_separation_test.exs`** (via `mix cmd`) — the alias
   regression check; a failure aborts before any package gate runs.
3. **`elixir test/dist_spec_test.exs`** (via `mix cmd`) — checks the monorepo
   dependency boundary, version bounds and native crate separation.
4. Each package's own `mix ci`, **strictly serial** — `packages_ci/1` in the
   root `mix.exs` shells into `packages/<name>` with `MIX_ENV`/`MIX_TARGET`
   cleared (so the package's own `def cli` env pins apply, not whatever the
   root process inherited) and raises on the first non-zero exit.

**Why serial, non-negotiable:** every package's `deps.audit.gated` step
touches **one shared external clone**,
`~/.local/share/elixir-security-advisories-mirego`, doing a `git pull --rebase`
in it via `bin/advisory-freshness.sh`. Two packages' gates running
concurrently interleave their fetches into one `FETCH_HEAD` and fail with

```
fatal: Cannot rebase onto multiple branches.
advisory-freshness: FAIL - 'git pull --rebase' failed in ~/.local/share/...
```

— a red on a package whose code is fine. The clone self-repairs on the next
serial run (no cleanup needed), but the failure is indistinguishable from a
real freshness problem until you've re-run it, so just never parallelize `mix
ci` across packages. (This constraint predates the monorepo — it was
"never run `mix ci` in more than one **repo** at a time" when these were ten
separate checkouts; the monorepo doesn't remove the hazard, it just moves it
one level down, from repos to packages sharing one working tree.) Parallelism
is safe for `deps.update`, `hex.audit`, and anything read-only.

### Per-package gate

Unchanged in shape from the standalone era — each package keeps its own
`.reach.exs`, `.doctor.exs`, sobelow config, and coverage threshold (see that
package's `CLAUDE.md`). `cd packages/<name> && mix ci` for full post-merge QA; that
alias is `precommit.full` under a different name in every package. Core, EVM
and Solana select `MIX_ENV=test` through `def cli`; Aave, Aerodrome, JS and
Tempo use the default dev environment for analyzers and explicitly select
`MIX_ENV=test` for their coverage command. Preserve those environments when
running individual steps after an alias failure.

**Shared gate helpers** live once at `shared/mix_helpers.exs`
(`OnchainMonorepo.MixHelpers`, `agents_check/1` + `advisory_freshness/1` +
`host_script/3`) instead of being copy-pasted into all eight `mix.exs` files
(pre-monorepo, they drifted — only one package's copy carried an
executable-bit guard). Every package loads it behind `Code.ensure_loaded?/1` +
`File.exists?/1` — the file is **not** part of any published tarball (Hex
ships a package's own `mix.exs`, never the monorepo root), so a consumer
evaluating a package's `mix.exs` in isolation gets a loud skip, not a crash.
Never edit a package's copy of `agents_check`/`advisory_freshness` inline —
there shouldn't be one; if you find one, it's drift from before this file
existed and should be migrated to load `shared/mix_helpers.exs` instead.

**Shared test helpers** live in `shared/test_support/` (today
`Onchain.TraceCase`, used by onchain and onchain_aave). A package opts in by
appending `shared_test_support()` to its `elixirc_paths(:test)`, which adds the
directory only when it exists, so Hex tarballs (which never ship test code)
are unaffected. Put a helper here once two packages carry identical copies;
`rpc_case`/`signer_case` still differ per package and stay local.

**Consolidated config, root-owned:** `.tool-versions`, `.mix_audit_ignore`
(one shared entry, eight per-package symlinks — see the adjudication below),
and the ExSlop/`.credo.exs` base policy now live once at the repo root instead
of eight near-identical copies. There is no per-package override left: every
`packages/<name>/.credo.exs` are symlinks to the root `.credo.exs`, so
editing the root policy is the only way to change any package's credo rules.

### Rust gates

Packages with native crates (onchain, onchain_evm, onchain_tempo) run
`cargo audit` for every `native/**/Cargo.toml` from `mix ci`. The shared
development helper lives in `shared/cargo.exs`, loaded by `shared/mix_helpers.exs`;
neither ships in a Hex tarball. Vulnerabilities and advisory-fetch failures
fail visibly. Unmaintained/yanked warnings retain cargo-audit's default
warning-only behavior; any ignore must be commented and per advisory in the
crate's `.cargo/audit.toml`, never a blanket ignore.

Missing Cargo retains the explicit skip path. With Cargo present, missing
cargo-audit fails with `cargo install cargo-audit --locked`. Offline fetches
are errors, never a clean audit. All three native packages also run `cargo test`
and `cargo clippy --all-targets -- -D warnings`. Missing Clippy skips visibly.
Production denies `unwrap_used`, test code is exempt, and `expect_used` is
not denied. These steps belong to full QA, not `check.dispatch`.

### The gates are real — do not re-decorate them

Four properties are easy to silently undo; carried forward from the
standalone era because the failure modes are still live:

- **`smells: [strict: true]` in each package's `.reach.exs`.**
  `reach.check --smells` raises only when `opts[:strict] || config.smells.strict`
  — without it, the check prints findings and exits 0 anyway. Fix smell
  findings; never add an ignore entry to make one disappear.
- **`deps.audit.gated` runs `bin/advisory-freshness.sh` before `deps.audit`.**
  `mix_audit` discards its own sync exit status
  (mirego/mix_audit#61) — a database that can no longer sync still prints "No
  vulnerabilities found" and exits 0. The script asserts a clean tracked tree,
  proves the clone is at upstream tip, and falls back offline to the last
  *verified* sync. It deliberately does not gate on upstream commit age
  (observed gaps between mirego commits reach 96 days — a short age limit
  would red every consumer during normal quiet periods).
- **`agents.check`** fails when a package's `AGENTS.md` has drifted from its
  `CLAUDE.md`, diffing rendered output (so drift inside a transitive
  `@`-import is caught too). The root has no such gate wired into `mix ci` —
  regenerate and check `AGENTS.md` here by hand after any edit to this file
  (see the command block at the top).
- **Sobelow needs `--exit low`** (or the `.sobelow-conf` equivalent
  `exit: "Low"`); a bare `sobelow --skip` exits 0 while still printing
  findings. This flag being silently dropped let one package carry four
  findings straight through a green `mix ci` for weeks before it was caught —
  if you ever see a sobelow step *print* findings and the alias still pass,
  the flag has been dropped.

**Regenerate `.sobelow-skips` wholesale; never let it accumulate.** Each entry
pins `FindingType,file:line,HASH` — the line number is part of the identity,
so inserting a line *above* a suppressed finding invalidates it silently while
looking unchanged. `--mark-skip-all` only appends, so a reflex re-run leaves a
drifted entry behind forever, suppressing nothing while looking like it
suppresses something. The cadence: confirm every outstanding finding
(`mix sobelow --format compact`, **without** `--skip`) is a genuine false
positive, then `rm .sobelow-skips && mix sobelow --mark-skip-all`, verify zero
with `--skip`, commit. Never regenerate while an unconfirmed finding is
outstanding. Note Sobelow colourises `--format compact`, so a naive
`grep '^\[+\]'` matches nothing and silently reports a clean repo — strip ANSI
first. A drift-check that used to diff a fresh `--mark-skip-all` against the
committed file in CI has no replacement since the workflow removal below; see
Open Items.

**There is no CI runner.** All GitHub Actions workflows were removed from
every package (and the coordination repos) on 2026-08-22, before the monorepo
merge, and none has been added back — this is a standing operator decision,
not a gap to fill. `mix ci` was always what graded a package; the workflows
only invoked it. What changed is *who* triggers it: nobody, automatically.
Check scheduling follows the imported verification policy; the commands above
describe the available QA entry points. Dependabot still opens bump PRs (it
reads the dependency graph, not a workflow run), but nothing grades them
automatically.

### Adjudicated findings — cite, don't re-derive

Two advisory findings recur on every fresh `deps.get`/`hex.audit` and have
been investigated repeatedly by different sessions. The verdicts below are
final; don't re-litigate them without a change to the trigger conditions
stated.

**cowlib / gun advisories are a mirror-grouping bug, not a real finding here.**
`GHSA-w4f7-4cxr-rv3c` (`EEF-CVE-2026-43966`) covers two Erlang packages with
different ranges — cowboy `< 2.16.0`, gun `< 2.4.0` — but the mirego mirror's
importer groups by `ghsaId` alone, so both collapse into one `gun` advisory
file carrying **cowboy's** range, and no `cowboy` file is written at all. This
repo resolves gun 2.8.0 (above gun's real fix) and cowlib 2.22.0, so the
finding is a false positive here. Filed upstream as
`mirego/elixir-security-advisories#8` (grouping fix) and `#9` (the one-line
`Dump.dump/1` patch), both still open on 2026-11-25 with the mirror clone at
upstream tip. The
single ignore entry lives at the **root** `.mix_audit_ignore`, symlinked into
all eight packages, each of whose dep tree resolves `gun` (onchain_solana gained
it when its cartouche edge became onchain → zen_websocket). Remove it once the importer fix lands
and the mirror splits the advisory — never add any *other* advisory id to
that file; every other finding it would report is real.

Separately: **every cowlib EEF-CVE now has a fixed release, and this repo
locks it.** cowlib 2.22.0 fixes `-43966` and `-113431` (OSV, verified
2026-11-25); 2.21.0 fixed `-43969`, 2.20.0 fixed `-43971`. The per-user Hex
ignore on the dev host (`ignore_advisories` in `~/.hex/hex.config`) was
removed on 2026-11-25. If `hex.audit` reports a cowlib id again, bump cowlib;
do not re-add an ignore. The harness user on blockwatch-one may still carry the
old `-43966` ignore; it is now inert and can be dropped there.

**`mix deps.audit` (the gate) and `mix hex.audit` do not see the same
advisories — run both when asked about security, trust only the first for the
gate.** `hex.audit` has reported HIGH/MEDIUM `bandit` advisories that exist
nowhere in the mirego mirror `deps.audit` reads — so a `deps.audit` green
means "nothing the mirego mirror knows about," not "no advisories anywhere."
If a real `bandit` fix is ever available (check `hex.audit` output against
the bandit CHANGELOG), bump it — never suppress a bandit finding via
`.mix_audit_ignore`.

**`reach`'s `--smells` crash on non-Elixir AST nodes (elixir-vibe/reach#36) is
fixed upstream in 2.8.3 — the onchain_js workaround is gone.** Up to `reach
2.8.2`, `Reach.Evidence.NilParameter`/`ParameterShape` read
`function.meta.module` with dot access, so a node with no `:module` — generated
Erlang, or a plugin-contributed JS node — raised and took the **entire smell
pass** down before reporting a single finding. 2.8.3's CHANGELOG records
"Smell evidence now handles functions without module metadata instead of
crashing during analysis"; both sites now use `function.meta[:module]`. What
remains:

- **onchain** retains `lib`, `dev`, `sol/src`, and `test/support` as
  hand-written sources in `.reach.exs`. The old `src/` yecc/leex parser was
  removed by the alloy migration; its generated-Erlang exclusion is now
  historical. Keep the hand-written scope intact.
- **onchain_js** ran `reach.check --arch` **only** for the same crash (JS nodes
  the QuickBEAM plugin contributes carry `source: nil`, and `plugins:` is not a
  `.reach.exs` key, so there was nothing to exclude). Restored 2026-09-16 under
  reach 2.8.4, verified green by running it.

**`--dead-code` is on in seven of eight packages; onchain is the exception.**
The gate flag is `reach.check --dead-code --arch --smells` everywhere except
onchain, which runs `--arch --smells`.

- **onchain cannot run `--dead-code` at all.** Inherited from cartouche (67
  files then); the merged 109-file scope reproduces it: the pass dies with
  `** (exit) exited in: Task.Supervised.stream(30000) ** (EXIT) time out` from
  `Reach.CLI.Pipe.safely/1`, after Architecture Policy has already printed OK.
  It is a reach-side timeout on the largest package in the family, not a
  finding. Do not "fix" it by narrowing `.reach.exs` scope — that would hide
  real analysis to satisfy a tool limit. Re-test the flag after any reach
  upgrade.
- **The reach 2.8.4 bump turned three gates red before the flag was added, and
  they were repaired rather than suppressed.** 2.8.4 ships smell detectors
  2.8.2 did not ("Repeated map shapes", "bare rescue", "Suboptimal patterns",
  "trivial forwarder"), so `51bc9f5` red-lit onchain_aave, onchain_aerodrome
  and onchain_tempo on pre-existing `test/support/` code nobody had touched.
  Fixed 2026-09-16: the two 11×-repeated map shapes became real structs
  (`Onchain.Aave.MathMutator.Site`, `Onchain.Tempo.Verification.Campaign.Mutant`),
  the trivial `flatten/1` forwarder was deleted, `Enum.at/2`-in-a-loop became
  `Enum.zip/2`, `String.split/2 |> hd/1` gained `parts: 2`, and a `receive`
  result is bound so `flunk/1`'s value is used. **Nothing was added to any
  `.reach.exs` ignore list.**
- **Both bare rescues became `catch kind, reason`, which is a fix and not a
  rename.** Both sites run deliberately-broken code — a mutated arithmetic
  expression, a recompiled mutated module — where every failure mode is a
  result to record. `rescue` catches only raises, so a mutant that exits or
  throws would have escaped and aborted the campaign; `catch` records it. If
  you ever see a bare `rescue` reintroduced there, it is a regression in
  behaviour, not just in style.


**Never hand-patch `deps/reach` (or anything under any package's `deps/`) to
work around this.** A hand-edited unpacked tarball makes `mix ci` pass on your
machine with nothing left to disagree — no CI runner exists to catch the
divergence on a fresh clone or a consumer anymore (see "There is no CI
runner" above). To test a candidate fix: patch it, confirm, then
`mix deps.clean reach && mix deps.get` to restore pristine in the same
session, and carry any real fix in `.reach.exs`, the alias, or a `mix.exs`
override — never in `deps/`.

**`ex_ast`'s override is measured, not assumed.** `reach 2.8.2` declares
`ex_ast ~> 0.12.0`, which would hold a package at 0.12.10 unless it declares
`{:ex_ast, "~> 0.13", override: true, only: [:dev, :test], runtime: false}`.
All eight packages carry that override today. It was withheld for five of them
for a while on the theory that `ex_ast` 0.13's subset-pattern matching "could"
make `reach`'s smell checks report fewer findings; running
`mix reach.check --dead-code --arch --smells` under both 0.12.10 and 0.13.1 in
the same package produced byte-identical output. Two measurement traps worth
remembering if this is ever re-litigated: comparing finding *counts* across
packages proves nothing (every package gates on `strict: true`, so every
package sits at zero by construction — zero-vs-zero is what both a working and
a blind detector look like); and a seeded probe only tests anything if it
targets what `reach` actually checks (Elixir 1.20's own type checker already
catches an unused-function or a `nil`-into-`String.upcase/1` seed at compile
time, so a `reach` `(none)` on those seeds was never evidence of anything).
The override is `only: [:dev, :test], runtime: false` everywhere, so it never
reaches a published tarball or a consumer's graph regardless.

---

## Capability specs

Normative rules for the native code live in `docs/specs/` and are registered in
`roadmap/tasks.toml` (`[specs.*]`). Tasks declare `spec_changes`, and tests tag
the rules they cover with `# spec-tags: ID`. List them with `rmap specs`.

- `onchain-native.md` (NIF-*, active): the core ABI NIF boundary
- `onchain-distribution.md` (DIST-*, active): precompiled distribution,
  sibling/3, publishing, Rust supply-chain gates
- `onchain-tempo-native.md` (TEMPO-*, active): Tempo 0x76 encoding

---

## Roadmap

One root rmap project, `roadmap/tasks.toml` (rendered to `ROADMAP.md` +
`roadmap/data.json`). The eight former per-package roadmaps were merged into
it; old per-package task IDs are offset to keep them unique and
recognizable in the merged numbering:

| Package | Offset |
|---|---|
| hieroglyph | +1000 |
| cartouche | +2000 |
| onchain | +3000 |
| onchain_aave | +4000 |
| onchain_aerodrome | +5000 |
| onchain_evm | +6000 |
| onchain_js | +7000 |
| onchain_tempo | +8000 |

faucet_ex had no roadmap of its own when it was absorbed; its tasks are new
root tasks with `target_repo = "faucet_ex"`.

Every task carries a `target_repo` field naming which package it belongs to,
and `touches` paths are `packages/<name>/…`-prefixed. Use the `tasks:rmap`
skill for picking/scoring/creating tasks; it operates on this one file
regardless of which package a task targets.

---

## Harness

One registered project, `onchain_stack`, source
`~/_DATA/code/onchain-stack` (server mirror
`/data/postgresql/code/onchain-stack`), `target_branch: main`, warm paths for
onchain_evm's Rust build artifacts
(`packages/onchain_evm/{native/*/target,priv/native}`) so a fresh dispatch
worktree doesn't pay a cold Rust build. The eight per-package harness
registrations from the standalone era are retired — write-set collisions that
used to require cross-repo coordination now happen naturally inside one repo,
and harness serializes overlapping waves on its own.

The alias inventory is **per package**: every package's `check.dispatch`
runs `format --check-formatted` and `compile --warnings-as-errors` only.
Invoke it with `cd packages/<name> && mix check.dispatch` for each touched
package; test and risk-check selection follows the imported verification policy.
Each package's `ci` → `precommit.full` retains its complete QA graph,
independent of `check.dispatch`. The root full-QA command is `mix ci`;
it checks bounds and runs every package's QA serially.

Aerodrome's full-QA test command prepends `$HOME/.foundry/bin` to PATH for
the independent calldata tests. Focused tests that use Foundry `cast` also
need that directory on PATH; missing cast fails with installation instructions.

The alias regression check is `elixir test/alias_separation_test.exs`
(no package dependency bootstrap); root `mix ci` runs it right after
`onchain.bounds`. Its baseline fixture records the pre-change
alias graph; it checks the expanded full-QA graph and the root dispatch guard.

The root `mix.exs` also defines `check.dispatch` — as a **loud failure** that
prints this instruction and exits nonzero, so a reviewer that runs it at the
root gets guidance instead of a silent "task not found" or a cheap green.

### MCP config

`tidewave` points at onchain's package port 4007. `tidewave_all` points at the
root aggregate on 4037, which loads all eight packages. The former hieroglyph
and cartouche package listeners are retired. The other packages retain their
own ports; do not start or control an operator's running server.
onchain_solana has no `mix tidewave` alias of its own: it is reachable only
through the 4037 aggregate (`tidewave_all`).

## Health & publish tooling

Both scripts are monorepo-aware (adapted 2026-08-27). They map the 7 packages
to `packages/<name>/` and the three external repos (descripex, zen_websocket,
mpp) to `~/_DATA/code/<name>`; root location overridable via
`ONCHAIN_STACK_DIR`.

- `fleet-health.sh` — one table: git state, toolchain pin, `mix hex.outdated`,
  `mix hex.audit`, `mix deps.audit`, open GitHub issues/PRs/Dependabot alerts.
  Read-only, no writes. The `onchain-stack` row owns git/fetch/toolchain/GitHub
  for the whole monorepo; the 7 indented package rows own the per-package
  hex/audit columns plus path-scoped dirty (their shared cells render `-`, not
  7 repeated numbers). It has no CI column (an absent gate must not read as a
  passing one) and never fails on outdated deps or a dirty tree — normal
  working state.
- `publish-prep.sh status` / `publish-prep.sh check <pkg> [--integration]` —
  local-vs-Hex version delta, and the deterministic pre-publish gauntlet
  (clean tree → version delta → deps.get → hex.audit → compile -Werror →
  tests → CHANGELOG → `hex.build` dry-run). For the 7 in-repo packages the
  whole gauntlet runs under `ONCHAIN_PUBLISH=1`, restores the package's
  `mix.lock` on exit, hard-fails on the Hex "excluded from the package"
  phrase, and positively checks that every declared `sibling/2` appears in
  `mix.lock` as a `{:hex, …}` entry. **Never publishes** — `mix hex.publish`
  (2FA) stays a human step, always.
- `nif-release.sh prep|finish <pkg>` — the precompiled-NIF release ceremony
  for onchain, onchain_evm and onchain_tempo (publish step 10). It builds the
  artifacts and checks the release and checksums. It only prints the
  `gh release create` and `mix hex.publish` commands for the human.

**"Is everything up to date?" has two independent axes — answer both:**
release parity (local `@version` vs Hex, from `publish-prep.sh status`) and
dependency currency (`fleet-health.sh`'s OUTDATED column, `possible`/`blocked`).
A package can sit at perfect Hex parity while its own gate runs a year-old
analyzer; a green publish-parity report says nothing about that.

### Publish workflow (per package)

1. `cd packages/<name>` — work happens inside the package directory.
2. Confirm no one else is mid-edit in this package (see "Another session may
   be working in this repo" below) — the monorepo makes this collision
   *more* likely than the standalone era, not less, because everyone now
   shares one `.git`.
3. `git fetch && git status` — clean tree; note local-vs-Hex version delta.
4. **Dep currency, before anything else ships:** `mix hex.outdated --all`
   must show no "Update possible" row (`--all` matters — a plain
   `hex.outdated` hides transitive deps). Bump, re-test, commit first if it
   does; "Update not possible" rows mean a bound caps the dep — widen it
   deliberately or document why it stays. `bin/publish-prep.sh check` hard-
   fails on this since 2026-08-27, but run the sweep at the *start* of a
   cascade, across all packages at once — not as a surprise mid-gauntlet.
5. Set `ONCHAIN_PUBLISH=1`, `mix deps.get` to pull the freshly published
   upstream (or confirm sibling/3 already resolves it in Hex mode).
6. Compile + full suite (incl. integration where the package has it). Green
   is the gate.
7. Bump `@version`/`version:` per semver against the **published** baseline,
   not the local tree.
8. Update `CHANGELOG.md` (and `README.md`/`SKILL.md` if surface changed).
9. Commit path-scoped to `packages/<name>/...`, push.
10. **Native packages only (onchain, onchain_evm, onchain_tempo): the
    precompiled-NIF GitHub release is a human step too.** RustlerPrecompiled
    downloads from `…/releases/download/<pkg>-v<ver>`, so every version,
    including a pure-Elixir patch, needs that release before Hex (DIST-16).
    From the monorepo root, after step 9's push:
    1. `bin/nif-release.sh prep <pkg>` refuses a dirty tree, an unpushed
       `HEAD` or a version not ahead of Hex. It then builds every artifact
       into an empty `packages/<pkg>/artifacts/precompiled/<pkg>-v<ver>-<sha>/`
       and prints the exact `gh release create … --target <HEAD sha>` command.
       Hand that command to the human. Never run `gh release create`/`upload`
       yourself: it creates a public tag and public binaries, the same class
       as `hex.publish`.
    2. After the human confirms it, `bin/nif-release.sh finish <pkg>` checks
       that the release carries every expected asset, then runs
       `mix rustler_precompiled.download <Native> --all --print` with the
       package's source-build variable set. It checks that the checksum file
       covers every `Onchain.Precompiled` target and prints the path-scoped
       commit plus the `ONCHAIN_PUBLISH=1 mix hex.publish` handoff. Commit,
       push, then go to step 11.
    The script never creates releases, tags or publishes;
    `test/nif_release_test.exs` covers its guards.
11. **Hand off to the human:** state the exact `mix hex.publish` command
   (run from inside `packages/<name>`) and that 2FA is required. Do **not**
   run it yourself.
12. After the human confirms, `mix hex.info <pkg>` should show the new
    version before starting the next downstream package.
13. Tag: once the human confirms the publish, the agent cuts and pushes
    `git tag -a <pkg>-v<ver> <published-commit> -m "<pkg> <ver>"` itself — do
    not hand this back. For a native package the step-10 release already
    created the tag; leave it alone. A missing tag says nothing about whether a
    version shipped — tags lag, they don't gate.

---

## After every task

Applies uniformly across all eight packages now that the roadmap is
root-owned — update all affected docs as part of the task, not as a
follow-up:

- **`roadmap/tasks.toml`** (root, via the `tasks:rmap` skill / `rmap`
  CLI) — mark status, not a hand-edit of the rendered `ROADMAP.md`.
- **`packages/<name>/CHANGELOG.md`** — add an entry under the latest
  `[Unreleased]`/version section for whichever package the task touched.
- **`packages/<name>/README.md`** — update if the task changed public
  modules or user-facing behavior.
- **This file or the touched package's `CLAUDE.md`** — update Module
  Layout if files were added/removed/renamed; update architecture notes if
  conventions changed.

Reviewers: reject a task as incomplete if these weren't touched where the
change warrants it.

## Operating rules

- **Verify live; the local tree can be ahead of Hex.** Read the package's own
  `mix.exs` *and* `mix hex.info <pkg>` / `mix hex.outdated` before any cascade
  decision — never trust a dated snapshot in this file or anywhere else.
- **Stage path-scoped.** Never `git add -A` / `git commit -a` — with one
  shared `.git` across all eight packages plus the root, this matters even
  more than it did in the standalone era. Stage explicit paths; verify
  `git diff --cached --name-only` before committing.
- **Another session may be working in the same package (or a different one)
  in this same repo — check before you stage.** `git add` of a path you
  edited also stages **anyone else's** uncommitted edits to that same path;
  "stage path-scoped" alone does not protect you if the paths collide.
  Before staging:
  ```bash
  git log --since='2 hours ago' --oneline   # commits you did not make
  git status --short                        # files you did not touch
  ```
  If either shows work that isn't yours, stop and leave it alone — do not
  commit, do not `reset --hard`, do not "tidy." Recovering a commit that
  swept up someone else's WIP is `git reset --soft HEAD~1 && git reset`,
  which restores their files unstaged and intact; anything harder risks
  their work.
- **No Co-Authored-By footers.** Title-only commit messages (`<scope>:
  <description>`).
- **Publish is human-gated (2FA), always**, and so is a native package's
  GitHub release (publish step 10). Your terminal state is
  *publish-ready* — green suite, bumped version, updated CHANGELOG, committed,
  pushed. Never assume a package is on Hex because the local tree looks done.
- **Never edit anything under any package's `deps/`.** See the reach #36
  adjudication above for why this specifically matters here: a hand-patched
  dependency makes `mix ci` pass locally with nothing left in the world to
  disagree, now that there's no CI runner to catch the divergence on a fresh
  clone.
- **`mix.lock` is committed per package** — see the durable release rule
  above for why.
- **Local cross-package dev needs no path-dep juggling any more** — the
  sibling/3 mechanism's path branch *is* the local-dev story; there is no
  separate `only: [:dev, :test]` path-dep convention left to reach for. If you
  ever see a raw `{:dep, path: "../dep"}` in a package's `deps()` for an
  in-family sibling instead of a `sibling/2,3` call, that's drift from before
  the mechanism existed.

---

## Security disclosure & sdk-delta-watch

`ZenHive/onchain-stack` is **public**: `roadmap/tasks.toml`, `ROADMAP.md`, docs,
CHANGELOGs and commit messages publish on push. An unfixed, exploitable security
gap is never written to any committed file. It goes to a **private draft GitHub
security advisory** (`gh api repos/ZenHive/onchain-stack/security-advisories`,
dedupe first), published only with the fixed release. Non-security findings go
through `rmap` as usual.

The `sdk-delta-watch` skill (`.agents/skills/sdk-delta-watch/`, symlinked into
`.claude/skills/`) applies that policy to upstream drift. It compares the four
native crates' `Cargo.lock` against crates.io and checks Aerodrome/Aave
addresses and ABIs (Sugar `deployments/base.env`, Sourcify, `aave-address-book`,
`aave-v4`) plus pinned specs and oracles. It uses APIs and releases only, no
clones. Its watermark is `.sdk-watch.json`. A SessionStart hook
(`.claude/hooks/sdk-watch-reminder.sh`, wired for Claude in
`.claude/settings.json` and for Antigravity in `.agents/hooks.json`) reminds
when `checked_at` is null or 7+ days old. `dep-audit@zenhive` scans only
repo-root manifests, so `bin/fleet-health.sh` and per-package `mix ci` /
`cargo audit` stay authoritative for CVEs.

---

## Open items

- **The `.sobelow-skips` drift check has no replacement.** A workflow used to
  run `--mark-skip-all` into a scratch copy and diff it against the committed
  file, failing on stale fingerprints; it was removed with the other GitHub
  Actions workflows and never rebuilt as a `mix ci`/`precommit.full` step. The
  mechanism needs nothing but a scratch dir, `--mark-skip-all`, and a `diff`
  — no runner required. Owed to every package still carrying a skips file
  (onchain, onchain_evm).
- **No package or the root tests a fresh dependency resolution.** Nothing
  runs `deps.unlock --all` against a scratch clone, so a bound that has
  stopped holding is invisible until a consumer trips on it. This is a
  natural growth point for `fleet-health.sh` once it's updated for the
  monorepo layout (a scratch-clone write-ish mode, never the working tree).
