#!/usr/bin/env bash
# SessionStart hook (Claude Code and Antigravity): remind to run the
# sdk-delta-watch skill when .sdk-watch.json has never been triaged
# (checked_at null) or was last triaged 7+ days ago.
#
#   --format claude   plain text, empty when fresh (default)
#   --format agy      Antigravity SessionStart protojson; {} when fresh
#   --state <path>    state file (default: $SDK_WATCH_STATE, else repo-root .sdk-watch.json)
#
# Fails open: always exits 0 and never blocks a session.
set -uo pipefail

THRESHOLD_DAYS=7
FORMAT=claude
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd) || exit 0
STATE="${SDK_WATCH_STATE:-$ROOT/.sdk-watch.json}"

while [ $# -gt 0 ]; do
  case "$1" in
    --format) FORMAT="${2:-claude}"; shift 2 || break ;;
    --state) STATE="${2:-$STATE}"; shift 2 || break ;;
    *) shift ;;
  esac
done

emit() {
  local msg="$1"
  if [ "$FORMAT" = agy ]; then
    if [ -n "$msg" ] && command -v jq >/dev/null 2>&1; then
      jq -cn --arg m "$msg" '{injectSteps: [{systemMessage: {systemMessage: $m}}]}'
    else
      echo '{}'
    fi
  elif [ -n "$msg" ]; then
    echo "$msg"
  fi
  exit 0
}

[ -f "$STATE" ] && command -v jq >/dev/null 2>&1 || emit ""

# Only JSON null means "never triaged"; only a YYYY-MM-DD string is aged.
# Anything else (missing key, false, "null", numbers, corrupt JSON) stays silent.
checked=$(jq -r 'if type == "object" and has("checked_at") then
    (.checked_at | if . == null then "__NULL__"
                   elif type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then .
                   else "__INVALID__" end)
  else "__INVALID__" end' "$STATE" 2>/dev/null) || emit ""

WHAT="upstream Rust crates (alloy, revm, solar, tempo-primitives), Aerodrome/Aave on-chain addresses and ABIs, and pinned specs/oracles"
POLICY="ZenHive/onchain-stack is PUBLIC: an unfixed security gap goes to a private draft GHSA, never a committed file."

case "$checked" in
  __NULL__)
    emit "SDK-delta watch: initial triage pending (.sdk-watch.json checked_at is null). Suggest the user run the sdk-delta-watch skill to check $WHAT. $POLICY" ;;
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
    last_s=$(date -d "$checked" +%s 2>/dev/null || date -j -f "%Y-%m-%d" "$checked" +%s 2>/dev/null) || emit ""
    days=$(( ($(date +%s) - last_s) / 86400 ))
    if [ "$days" -ge "$THRESHOLD_DAYS" ]; then
      emit "SDK-delta watch is stale: last triaged ${days} days ago (${checked}). Suggest the user run the sdk-delta-watch skill to check $WHAT. $POLICY"
    fi
    emit "" ;;
  *)
    emit "" ;;
esac
