#!/usr/bin/env bash
# sync-agent-fragments.sh — one source of truth for text several agent prompts share.
#
# Agent files must stay self-contained (Claude Code loads agents/*.md as-is; the Copilot build copies
# their bodies), so shared rules can't be an include at runtime. Instead each agent carries a MARKED
# COPY of the shared text, and this script rewrites every marked copy from the fragment file:
#
#   <!-- se-harness:fragment load-conventions -->
#   ...replaced with templates/fragments/load-conventions.md...
#   <!-- /se-harness:fragment -->
#
# Edit the fragment, run this, commit both. tests/run-tests.sh runs `--check`, so a hand edit to one
# agent's copy (drift) fails CI instead of silently diverging.
#
# usage: sync-agent-fragments.sh [--check] [plugin-dir]
#   --check   change nothing; exit 1 and name each agent whose marked copy differs from its fragment
# exit: 0 in sync (or synced) · 1 drift found (--check) · 2 a marker names a missing fragment

set -u
CHECK=0
[ "${1:-}" = "--check" ] && { CHECK=1; shift; }
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
FRAG_DIR="$ROOT/templates/fragments"

STATUS=0
for f in "$ROOT"/agents/*.md; do
  grep -q '<!-- se-harness:fragment ' "$f" || continue
  out=$(awk -v dir="$FRAG_DIR" '
    /^<!-- se-harness:fragment [a-z0-9-]+ -->[[:space:]]*$/ {
      print
      name = $3; path = dir "/" name ".md"
      if ((getline line < path) <= 0) { print "MISSING-FRAGMENT " name > "/dev/stderr"; exit 2 }
      do { print line } while ((getline line < path) > 0)
      close(path)
      skipping = 1; next
    }
    /^<!-- \/se-harness:fragment -->[[:space:]]*$/ { skipping = 0; print; next }
    !skipping { print }
  ' "$f")
  rc=$?
  [ "$rc" -eq 2 ] && { echo "sync-agent-fragments: $f names a fragment missing from $FRAG_DIR" >&2; exit 2; }
  if [ "$out" != "$(cat "$f")" ]; then
    if [ "$CHECK" -eq 1 ]; then
      echo "drift: $(basename "$f") differs from its fragment(s) - run scripts/sync-agent-fragments.sh" >&2
      STATUS=1
    else
      printf '%s\n' "$out" > "$f"
      echo "synced: $(basename "$f")"
    fi
  fi
done
exit "$STATUS"
