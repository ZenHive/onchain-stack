#!/usr/bin/env bash
# Precompiled-NIF release ceremony for the native packages (DIST-16).
#
# onchain, onchain_evm and onchain_tempo download their NIFs from
# <repo>/releases/download/<pkg>-v<version>, so every Hex release, a
# pure-Elixir patch included, needs that GitHub release and a committed
# checksum file first. This script runs the agent-safe halves:
#
#   prep <pkg>     clean tree, HEAD pushed to origin, @version ahead of Hex,
#                  build every artifact into an empty OUT_DIR, print the
#                  `gh release create` command for the human.
#   finish <pkg>   the release exists with every expected asset, download
#                  the checksums, check they cover every target in
#                  Onchain.Precompiled, print the commit and publish commands.
#
# It NEVER creates a release, uploads an asset, tags, or publishes. Those are
# public surfaces and stay human steps; the script only prints them.
#
# Usage:
#   bin/nif-release.sh prep <onchain|onchain_evm|onchain_tempo>
#   bin/nif-release.sh finish <onchain|onchain_evm|onchain_tempo>
#
# Environment:
#   ONCHAIN_STACK_DIR   monorepo root (default: this script's parent directory)

set -euo pipefail
export LC_ALL=C   # one collation for every sort/comm below

STACK_DIR="${ONCHAIN_STACK_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PRECOMPILED="$STACK_DIR/packages/onchain/lib/onchain/precompiled.ex"

die() { printf 'nif-release: %s\n' "$*" >&2; exit 1; }
ok()  { printf '  ✓ %s\n' "$1"; }

# crate:NativeModule pairs per package — the `use RustlerPrecompiled` sites.
natives() {
  case "$1" in
    onchain) echo "onchain_abi:Onchain.ABI.Native" ;;
    onchain_evm) echo "onchain_evm:Onchain.EVM onchain_solidity:Onchain.Solidity" ;;
    onchain_tempo) echo "onchain_tempo:Onchain.Tempo.Native" ;;
    *) die "unknown native package '$1' (expected onchain, onchain_evm or onchain_tempo)" ;;
  esac
}

# The per-crate source-build switch. finish compiles the package against the
# OLD checksum file; a download there would fail on the new version's missing
# entries, so it must source-build (DIST-7 scoping).
build_env() {
  case "$1" in
    onchain) echo ONCHAIN_BUILD ;;
    onchain_evm) echo ONCHAIN_EVM_BUILD ;;
    onchain_tempo) echo ONCHAIN_TEMPO_BUILD ;;
  esac
}

# `~w(...)` word list of a module attribute in Onchain.Precompiled.
precompiled_words() {
  awk -v attr="@$1 ~w(" '
    index($0, attr) { on = 1; sub(/.*~w\(/, "") }
    on { done = sub(/\).*/, ""); printf "%s ", $0; if (done) exit }
  ' "$PRECOMPILED" | xargs
}

# owner/repo the NIFs download from, from Onchain.Precompiled's base_url.
release_repo() {
  grep -Eo 'github\.com/[^/"]+/[^/"]+/releases/download' "$PRECOMPILED" | head -1 \
    | sed -E 's#^github\.com/##; s#/releases/download$##'
}

package_version() {
  awk -F'"' '/^  @version / { print $2; exit }' "$STACK_DIR/packages/$1/mix.exs"
}

# Every version under "Recent releases:" (prerelease suffixes kept), or nothing
# when Hex genuinely has no such package. Any other failure aborts: a failed
# query must never read as "not published yet".
hex_versions() {
  local out status=0 vers
  out="$(cd "$STACK_DIR/packages/$1" && mix hex.info "$1" 2>&1)" || status=$?
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$out" | grep -qx "No package with name $1" && return 0
    die "mix hex.info $1 failed (exit $status) — cannot prove @version is ahead of Hex:
$out"
  fi
  vers="$(printf '%s\n' "$out" | sed -n '/^Recent releases:/,/^$/p' \
    | grep -Eo '^  [0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?' | xargs || true)"
  [ -n "$vers" ] || die "could not parse any release from mix hex.info $1:
$out"
  printf '%s\n' "$vers"
}

# "<gt|eq|lt> <highest Hex version>": the local version against Hex, as SemVer.
compare_to_hex() {
  elixir -e '
    [local | hex] = System.argv()
    max = hex |> Enum.map(&Version.parse!/1) |> Enum.max(Version)
    IO.puts("#{Version.compare(Version.parse!(local), max)} #{max}")
  ' "$@"
}

# Every asset name rustler_precompiled will request for this package/version.
expected_assets() {
  local pkg="$1" ver="$2" pair crate target nif
  for nif in $(precompiled_words nif_versions); do
    for pair in $(natives "$pkg"); do
      crate="${pair%%:*}"
      for target in $(precompiled_words targets); do
        printf 'lib%s-v%s-nif-%s-%s.so.tar.gz\n' "$crate" "$ver" "$nif" "$target"
      done
    done
  done | sort
}

# Shared preamble: validate the package, read its version and release facts.
load() {
  PKG="$1"
  natives "$PKG" >/dev/null
  PKG_DIR="$STACK_DIR/packages/$PKG"
  [ -f "$PKG_DIR/mix.exs" ] || die "no package at $PKG_DIR"
  [ -f "$PRECOMPILED" ] || die "missing $PRECOMPILED"
  VERSION="$(package_version "$PKG")"
  [ -n "$VERSION" ] || die "could not read @version from $PKG_DIR/mix.exs"
  TAG="$PKG-v$VERSION"
  REPO="$(release_repo)"
  [ -n "$REPO" ] || die "could not read the release repo from $PRECOMPILED"
  [ -n "$(precompiled_words targets)" ] || die "could not read @targets from $PRECOMPILED"
}

cmd_prep() {
  load "$1"
  cd "$STACK_DIR"
  printf '== nif-release prep: %s %s ==\n' "$PKG" "$VERSION"

  [ -z "$(git status --porcelain)" ] \
    || die "working tree is dirty — artifacts must come from a committed HEAD. Commit or remove:
$(git status --short)"
  ok "working tree clean"

  local sha
  sha="$(git rev-parse HEAD)"
  git fetch --quiet --prune origin || die "git fetch origin failed — cannot prove HEAD is pushed"
  [ -n "$(git for-each-ref --contains "$sha" refs/remotes/origin)" ] \
    || die "HEAD $sha is not on any origin branch — push it first (the release --target must exist on GitHub)"
  ok "HEAD $sha is pushed to origin"

  local hex cmp top
  hex="$(hex_versions "$PKG")" || exit 1
  if [ -n "$hex" ]; then
    # shellcheck disable=SC2086 # one argument per Hex version
    cmp="$(compare_to_hex "$VERSION" $hex)" || die "cannot compare @version $VERSION with Hex ($hex) as SemVer"
    top="${cmp#* }"
    [ "${cmp%% *}" = gt ] || die "@version $VERSION is not ahead of Hex ($top) — bump @version first"
    ok "@version $VERSION is ahead of Hex ($top)"
  else
    ok "@version $VERSION (not on Hex yet)"
  fi

  local out="$PKG_DIR/artifacts/precompiled/$TAG-${sha:0:12}"
  if [ -d "$out" ] && [ -n "$(ls -A "$out")" ]; then
    die "OUT_DIR $out is not empty — remove it so no stale artifact can reach the release"
  fi
  mkdir -p "$out"
  printf '  building into %s\n' "$out"
  # The build scripts read these from the environment; an inherited value could
  # build another checkout, other crates or other pins than this release's.
  env -u ONCHAIN_CRATES -u GLIBC_VERSION -u NIF_VERSION \
    ONCHAIN_PACKAGE_ROOT="$PKG_DIR" OUT_DIR="$out" "$PKG_DIR/scripts/build-precompiled.sh" || die "scripts/build-precompiled.sh failed"

  local built expected
  built="$(cd "$out" && ls -1 -- *.tar.gz 2>/dev/null | sort || true)"
  expected="$(expected_assets "$PKG" "$VERSION")"
  [ "$built" = "$expected" ] || die "built artifacts do not match Onchain.Precompiled:
$(diff <(printf '%s\n' "$expected") <(printf '%s\n' "$built") || true)"
  ok "built $(printf '%s\n' "$built" | wc -l | tr -d ' ') artifacts matching Onchain.Precompiled"

  printf '\nHUMAN STEP — create the release (public tag + binaries; never run by an agent):\n\n'
  printf '  gh release create %s \\\n' "$TAG"
  printf '%s\n' "$built" | while IFS= read -r f; do printf '    %q \\\n' "$out/$f"; done
  printf '    --repo %s --target %s \\\n' "$REPO" "$sha"
  printf '    --title %q \\\n' "$PKG $VERSION"
  printf '    --notes %q\n' "Precompiled NIF artifacts for $PKG $VERSION."
  printf '\nThen run: bin/nif-release.sh finish %s\n' "$PKG"
}

cmd_finish() {
  load "$1"
  printf '== nif-release finish: %s %s ==\n' "$PKG" "$VERSION"

  local assets expected missing err status=0
  err="$(mktemp)"
  assets="$(gh release view "$TAG" --repo "$REPO" --json assets --jq '.assets[].name' 2>"$err")" || status=$?
  if [ "$status" -ne 0 ]; then
    local msg; msg="$(cat "$err")"; rm -f "$err"
    printf '%s\n' "$msg" | grep -Eqi 'release not found|HTTP 404' \
      && die "GitHub release $TAG not found on $REPO — create it with the command from 'prep' first"
    die "gh could not query release $TAG on $REPO (auth or network?) — run 'gh auth status':
$msg"
  fi
  rm -f "$err"
  expected="$(expected_assets "$PKG" "$VERSION")"
  missing="$(comm -23 <(printf '%s\n' "$expected") <(printf '%s\n' "$assets" | sort))"
  [ -z "$missing" ] || die "release $TAG lacks expected assets:
$missing"
  ok "release $TAG carries all $(printf '%s\n' "$expected" | wc -l | tr -d ' ') expected assets"

  local env_var pair module file key
  env_var="$(build_env "$PKG")"
  cd "$PKG_DIR"
  for pair in $(natives "$PKG"); do
    module="${pair#*:}"
    env -u ONCHAIN_PUBLISH "$env_var=1" mix rustler_precompiled.download "$module" --all --print \
      || die "mix rustler_precompiled.download $module failed"
    file="checksum-Elixir.$module.exs"
    [ -f "$file" ] || die "$file was not written"
    while IFS= read -r key; do
      [[ "$key" == "lib${pair%%:*}-"* ]] || continue
      grep -Fq "\"$key\" => \"sha256:" "$file" || die "$file lacks a checksum for $key"
    done < <(expected_assets "$PKG" "$VERSION")
    ok "$file covers every Onchain.Precompiled target"
  done

  local files=""
  for pair in $(natives "$PKG"); do files="$files packages/$PKG/checksum-Elixir.${pair#*:}.exs"; done

  printf '\nNext (commit path-scoped, then the human publishes with 2FA):\n\n'
  printf '  cd %q && git add%s \\\n' "$STACK_DIR" "$files"
  printf '    && git commit -m %q --%s && git push\n' "$PKG: $VERSION precompiled NIF checksums" "$files"
  printf '\n  ONCHAIN_STACK_DIR=%q %q check %s     # ONCHAIN_PUBLISH=1 gauntlet incl. hex.build\n' \
    "$STACK_DIR" "$STACK_DIR/bin/publish-prep.sh" "$PKG"
  printf '\nHUMAN STEP — publish (2FA; never run by an agent):\n\n'
  printf '  cd %q \\\n    && ONCHAIN_PUBLISH=1 mix deps.get \\\n' "$PKG_DIR"
  printf '    && ONCHAIN_PUBLISH=1 mix hex.publish \\\n    && git checkout -- mix.lock && mix deps.get\n'
}

case "${1:-}" in
  prep | finish)
    [ $# -eq 2 ] || die "usage: $0 {prep|finish} <onchain|onchain_evm|onchain_tempo>"
    "cmd_$1" "$2"
    ;;
  -h | --help) awk 'NR>1 { if (/^#/) { sub(/^#[[:space:]]?/, ""); print } else exit }' "$0" ;;
  *) die "usage: $0 {prep|finish} <onchain|onchain_evm|onchain_tempo>" ;;
esac
